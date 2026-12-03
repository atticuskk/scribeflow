"""命令行入口：``scribeflow convert`` / ``reprocess`` / ``inspect`` / ``preview`` / ``test-ai``。

GUI 通过 ``--events jsonl`` 调用转换与重新生成，通过 ``inspect`` / ``preview`` / ``test-ai``
获取毫秒级前置状态、实时章节切分预览和 AI 连通性诊断。
"""

from __future__ import annotations

import argparse
import json
import logging
import os
import signal
import sys
import threading
import time
from pathlib import Path
from types import FrameType

from scribeflow import __version__
from scribeflow.cleaning.ai import AiSettings, test_connection
from scribeflow.converter import CleaningSettings, ConversionResult, ConvertRequest, convert, reprocess
from scribeflow.errors import Cancelled, ErrorCode, InvalidInput, ScribeflowError
from scribeflow.events import EventSink, Failed, JsonLinesSink, NullSink
from scribeflow.logs import configure_console
from scribeflow.ocr.engine import OcrSettings
from scribeflow.ocr.profile import PerformanceMode
from scribeflow.preview import inspect_target, preview_output


def _env(*names: str) -> str | None:
    for name in names:
        value = os.environ.get(name, "").strip()
        if value:
            return value
    return None


def _load_overrides(path: Path | None) -> dict[str, int]:
    if path is None:
        return {}
    try:
        raw = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        raise InvalidInput(f"无法读取标题覆盖文件：{path}（{exc}）") from exc
    if not isinstance(raw, dict):
        raise InvalidInput("标题覆盖文件必须是 JSON 对象（block_id -> -1..6）。")
    overrides: dict[str, int] = {}
    for key, value in raw.items():
        if not isinstance(key, str) or not isinstance(value, int) or isinstance(value, bool) or not -1 <= value <= 6:
            raise InvalidInput(f"无效的标题层级覆盖：{key!r} -> {value!r}")
        overrides[key] = value
    return overrides


def _add_cleaning_options(parser: argparse.ArgumentParser) -> None:
    group = parser.add_argument_group("清洗与章节")
    group.add_argument(
        "--chapter-level", type=int, choices=range(1, 7), metavar="1-6", help="在第几级标题处切分章节；默认自动选择"
    )
    group.add_argument("--no-cross-page-merge", action="store_true", help="不合并被分页截断的中文句子")
    group.add_argument("--no-heading-normalize", action="store_true", help="不按书籍编号结构自动归一化标题层级")
    group.add_argument(
        "--overrides-json",
        type=Path,
        help="用户手动标题微调 JSON 文件（block_id -> 1..6 调级、0 降格为正文、-1 删除）",
    )
    group.add_argument("--ai", action="store_true", help="启用在线 AI 清洗（默认关闭，会把内容块发送给服务）")
    group.add_argument("--ai-model", help="模型名；也可用 SCRIBEFLOW_AI_MODEL 或 OPENAI_MODEL")
    group.add_argument("--ai-base-url", help="OpenAI 兼容接口地址；也可用 SCRIBEFLOW_AI_BASE_URL 或 OPENAI_BASE_URL")
    group.add_argument("--ai-concurrency", type=int, default=4, help="AI 清洗并发数，默认 4")
    parser.add_argument("--events", choices=["jsonl"], help="以 JSON Lines 向 stdout 输出进度事件（供 GUI 使用）")


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(prog="scribeflow", description="扫描版 PDF → 保真清洗 → 章节 Markdown")
    parser.add_argument("--version", action="version", version=f"%(prog)s {__version__}")
    commands = parser.add_subparsers(dest="command", required=True)

    run = commands.add_parser("convert", help="转换 PDF（同一输出位置的未完成任务会自动续跑）")
    run.add_argument("input", type=Path, help="输入 PDF")
    run.add_argument("-o", "--output", type=Path, required=True, help="输出目录")
    run.add_argument("--overwrite", action="store_true", help="替换 ScribeFlow 之前生成的同名输出")
    run.add_argument("--fresh", action="store_true", help="放弃该输出位置的未完成任务，重新开始")
    run.add_argument(
        "--profile",
        default=PerformanceMode.QUIET.value,
        choices=[mode.value for mode in PerformanceMode],
        help="资源治理性能档位（quiet=省心后台，balanced=均衡，turbo=全速），默认 quiet",
    )
    run.add_argument("--segment-pages", type=int, default=None, help="每段 OCR 页数；省略时按性能档位自动设定")
    run.add_argument("--page-range", help="仅转换指定 1-based 页码范围，例如 1-10 或 20-100")
    run.add_argument("--keep-ocr-output", action="store_true", help="在输出目录中保留 MinerU 原始结果")
    run.add_argument("--discard-ocr-output", action="store_true", help="不在输出目录中保留 MinerU 原始结果（默认）")
    ocr = run.add_argument_group("OCR")
    ocr.add_argument("--backend", default="pipeline", help="MinerU 后端，默认 pipeline")
    ocr.add_argument("--method", default="auto", choices=["auto", "txt", "ocr"], help="解析方式，默认 auto")
    ocr.add_argument("--lang", default="ch", help="OCR 语言，默认 ch")
    ocr.add_argument("--model-source", default="modelscope", choices=["modelscope", "huggingface", "local"])
    ocr.add_argument("--no-formula", action="store_true", help="关闭公式识别（纯人文/法学厚书可显著省内存提速）")
    ocr.add_argument("--no-table", action="store_true", help="关闭表格识别")
    ocr.add_argument("--mineru", type=Path, help="mineru 可执行文件路径；默认使用当前 Python 环境中的 MinerU")
    ocr.add_argument("--no-shared-server", action="store_true", help="每段单独启动 MinerU（旧方式，较慢）")
    ocr.add_argument("--legacy-client", action="store_true", help="通过 mineru CLI 子进程而非 HTTP 直连访问服务")
    ocr.add_argument("--rss-recycle-mb", type=int, default=None, help="MinerU 服务段边界内存重启阈值（MB），0 关闭")
    _add_cleaning_options(run)

    redo = commands.add_parser("reprocess", help="用已有 OCR 结果重新清洗和生成 Markdown，不再 OCR")
    redo.add_argument("output", type=Path, help="之前生成的输出目录")
    _add_cleaning_options(redo)

    inspect_cmd = commands.add_parser("inspect", help="快速探测 PDF 信息及输出目录/断点状态（输出 JSON）")
    inspect_cmd.add_argument("input", type=Path, help="输入 PDF")
    inspect_cmd.add_argument("-o", "--output", type=Path, default=None, help="目标输出目录")

    preview_cmd = commands.add_parser("preview", help="基于已有 OCR 块实时预览章节切分与清洗统计（输出 JSON）")
    preview_cmd.add_argument("output", type=Path, help="ScribeFlow 生成的输出目录")
    preview_cmd.add_argument("--chapter-level", type=int, choices=range(1, 7), metavar="1-6")
    preview_cmd.add_argument("--no-cross-page-merge", action="store_true")
    preview_cmd.add_argument("--no-heading-normalize", action="store_true")
    preview_cmd.add_argument("--overrides-json", type=Path, default=None)
    preview_cmd.add_argument("--use-saved", action="store_true", help="直接读取并应用已保存的清洗与标题微调配置")
    preview_cmd.add_argument("--use-cached-ai", action="store_true", help="若存在对应模型的 AI 缓存，一并纳入预览")
    preview_cmd.add_argument("--ai-model", default=None)

    test_ai_cmd = commands.add_parser("test-ai", help="测试 AI 服务连通性（密钥从环境变量读取，输出 JSON）")
    test_ai_cmd.add_argument("--ai-model", help="模型名；也可用 SCRIBEFLOW_AI_MODEL 或 OPENAI_MODEL")
    test_ai_cmd.add_argument("--ai-base-url", help="接口地址；也可用 SCRIBEFLOW_AI_BASE_URL 或 OPENAI_BASE_URL")
    return parser


def _cleaning(args: argparse.Namespace) -> CleaningSettings:
    ai = None
    if args.ai:
        model = args.ai_model or _env("SCRIBEFLOW_AI_MODEL", "OPENAI_MODEL")
        api_key = _env("SCRIBEFLOW_AI_API_KEY", "OPENAI_API_KEY")
        if not model or not api_key:
            raise ScribeflowError(
                "启用 AI 清洗需要模型名和 API 密钥（SCRIBEFLOW_AI_API_KEY 或 OPENAI_API_KEY）。",
                code=ErrorCode.AI_CONFIG,
            )
        base_url = args.ai_base_url or _env("SCRIBEFLOW_AI_BASE_URL", "OPENAI_BASE_URL")
        ai = AiSettings(
            model=model,
            api_key=api_key,
            base_url=base_url,
            max_concurrency=max(1, int(args.ai_concurrency)),
        )
    return CleaningSettings(
        chapter_level=args.chapter_level,
        cross_page_merge=not args.no_cross_page_merge,
        heading_normalize=not args.no_heading_normalize,
        ai=ai,
        heading_overrides=_load_overrides(args.overrides_json),
    )


def _raise_cancelled(signum: int, frame: FrameType | None) -> None:
    signal.signal(signal.SIGTERM, signal.SIG_IGN)  # 只取消一次：再次收到 SIGTERM 不能打断正在进行的清理
    raise Cancelled()


def _cancel_when_parent_exits(interval: float = 0.5) -> None:
    """GUI 被强制结束时不会发来 SIGTERM，后端会变成孤儿进程继续占用内存。
    父进程一变就给自己发 SIGTERM，走与“停止”按钮相同的取消流程。"""

    parent = os.getppid()

    def watch() -> None:
        while os.getppid() == parent:
            time.sleep(interval)
        logging.getLogger("scribeflow").warning("界面已退出，停止任务")
        os.kill(os.getpid(), signal.SIGTERM)

    threading.Thread(target=watch, name="parent-watch", daemon=True).start()


def _print_json(payload: dict[str, object]) -> None:
    print(json.dumps(payload, ensure_ascii=False))


def _run_utility(args: argparse.Namespace) -> int:
    try:
        if args.command == "inspect":
            _print_json(inspect_target(args.input, args.output))
            return 0
        if args.command == "preview":
            overrides = _load_overrides(args.overrides_json) if args.overrides_json is not None else None
            _print_json(
                preview_output(
                    args.output,
                    chapter_level=args.chapter_level,
                    cross_page_merge=not args.no_cross_page_merge,
                    heading_normalize=not args.no_heading_normalize,
                    heading_overrides=overrides,
                    use_cached_ai=bool(args.use_cached_ai),
                    ai_model=args.ai_model,
                    use_saved=bool(args.use_saved),
                )
            )
            return 0
        if args.command == "test-ai":
            model = args.ai_model or _env("SCRIBEFLOW_AI_MODEL", "OPENAI_MODEL")
            api_key = _env("SCRIBEFLOW_AI_API_KEY", "OPENAI_API_KEY")
            base_url = args.ai_base_url or _env("SCRIBEFLOW_AI_BASE_URL", "OPENAI_BASE_URL")
            if not model:
                _print_json({"ok": False, "error": "请先填写模型名称。"})
                return 1
            if not api_key:
                _print_json({"ok": False, "error": "请先填写 API 密钥。"})
                return 1
            result = test_connection(AiSettings(model=model, api_key=api_key, base_url=base_url))
            _print_json(result)
            return 0 if result.get("ok") else 1
    except ScribeflowError as exc:
        _print_json({"ok": False, "code": exc.code.value, "error": exc.message})
        return 1
    return 1


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    if args.command in ("inspect", "preview", "test-ai"):
        return _run_utility(args)

    configure_console()
    signal.signal(signal.SIGTERM, _raise_cancelled)
    if args.events == "jsonl":  # 由 GUI 启动；终端里用 nohup 等方式后台运行时不受影响
        _cancel_when_parent_exits()
    sink: EventSink = JsonLinesSink() if args.events == "jsonl" else NullSink()
    try:
        cleaning = _cleaning(args)
    except ScribeflowError as exc:
        sink.emit(Failed(exc.code.value, exc.message, False, None))
        if args.events is None:
            print(f"错误：{exc}", file=sys.stderr)
        return 1
    try:
        result = _run(args, cleaning, sink)
    except ScribeflowError as exc:
        if args.events is None:
            print(f"错误：{exc}", file=sys.stderr)
        return 130 if exc.code is ErrorCode.CANCELLED else 1
    except KeyboardInterrupt:
        return 130
    if args.events is None:
        print(f"完成：{result.output_dir}")
        print(f"  完整文档：{result.document}")
        print(f"  章节：{result.chapters} 个")
        for warning in result.warnings:
            print(f"  注意：{warning}")
    return 0


def _run(args: argparse.Namespace, cleaning: CleaningSettings, sink: EventSink) -> ConversionResult:
    if args.command == "reprocess":
        return reprocess(args.output, cleaning, sink)
    keep_ocr = bool(args.keep_ocr_output) and not bool(args.discard_ocr_output)
    request = ConvertRequest(
        input_pdf=args.input,
        output_dir=args.output,
        ocr=OcrSettings(
            backend=args.backend,
            method=args.method,
            language=args.lang,
            model_source=args.model_source,
            mineru=args.mineru,
            shared_server=not args.no_shared_server,
            direct_api=not args.legacy_client,
            formula_enable=not args.no_formula,
            table_enable=not args.no_table,
            performance_mode=PerformanceMode(args.profile),
            rss_recycle_mb=args.rss_recycle_mb,
        ),
        cleaning=cleaning,
        segment_pages=args.segment_pages,
        page_range=args.page_range,
        overwrite=args.overwrite,
        fresh=args.fresh,
        keep_ocr_output=keep_ocr,
    )
    return convert(request, sink)
