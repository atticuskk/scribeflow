"""MinerU 适配器。

默认先启动一个带资源治理的常驻 ``mineru-api`` 服务，并通过进程内 HTTP 客户端直接提交
``/tasks`` 请求（仅回传 ``content_list`` 和图片，跳过客户端子进程冷启与调试框可视化渲染），
整本书只加载一次模型，并在每段结束后巡检内存，超阈值时于段边界平滑重启服务。

``shared_server=False`` 或 ``direct_api=False`` 时回退到 ``mineru`` 命令行子进程模式。
"""

from __future__ import annotations

import importlib.util
import logging
import os
import re
import shutil
import socket
import subprocess
import sys
import tempfile
import time
import zipfile
from collections.abc import Callable
from pathlib import Path
from types import TracebackType
from typing import Any, Self
from urllib.parse import urljoin

import httpx

from scribeflow.domain import Block
from scribeflow.errors import ErrorCode, OcrError
from scribeflow.ocr.engine import OcrSettings, SegmentJob
from scribeflow.ocr.mineru_format import find_content_list, load_blocks
from scribeflow.ocr.process import (
    close_gracefully,
    group_rss_bytes,
    popen_group,
    pump_output,
    run_streaming,
    terminate_group,
)
from scribeflow.ocr.profile import PerformanceProfile, build_profile

logger = logging.getLogger(__name__)

CLIENT_MODULE = "mineru.cli.client"
SERVER_MODULE = "mineru.cli.fast_api"
TIMEOUT_ENV = "MINERU_TASK_RESULT_TIMEOUT_SECONDS"
POLL_INTERVAL_SECONDS = 0.4
_MODEL_DOWNLOAD_RE = re.compile(
    r"Downloading\s+(?:Model|file|from)|Fetching\s+\d+\s+files|snapshot_download",
    re.IGNORECASE,
)


def _module_available(name: str) -> bool:
    try:
        return importlib.util.find_spec(name) is not None
    except ModuleNotFoundError:
        return False


def resolve_commands(explicit: Path | None) -> tuple[list[str], list[str]]:
    """返回 (客户端命令, 服务端命令)。优先显式路径，其次当前解释器可导入的模块，最后 PATH。"""

    if explicit is not None:
        if not (explicit.is_file() and os.access(explicit, os.X_OK)):
            raise OcrError(f"指定的 MinerU 程序不可执行：{explicit}", code=ErrorCode.OCR_UNAVAILABLE)
        server = explicit.with_name("mineru-api")
        return [str(explicit)], [str(server)] if server.is_file() else [sys.executable, "-m", SERVER_MODULE]
    if _module_available(CLIENT_MODULE) or _module_available(SERVER_MODULE):
        return [sys.executable, "-m", CLIENT_MODULE], [sys.executable, "-m", SERVER_MODULE]
    client_path, server_path = shutil.which("mineru"), shutil.which("mineru-api")
    if client_path and server_path:
        return [client_path], [server_path]
    raise OcrError(
        "找不到 MinerU。请安装 scribeflow[ocr]，或用 --mineru 指定 mineru 程序路径。", code=ErrorCode.OCR_UNAVAILABLE
    )


def _free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        sock.bind(("127.0.0.1", 0))
        return int(sock.getsockname()[1])


def _extract_zip_safely(zip_path: Path, destination: Path) -> None:
    """安全解压 ZIP 到 destination，防止路径穿越（Zip Slip）。"""

    root = destination.resolve()
    with zipfile.ZipFile(zip_path) as archive:
        for member in archive.infolist():
            if member.is_dir():
                continue
            target = (root / member.filename).resolve()
            if not target.is_relative_to(root):
                raise OcrError(f"MinerU 返回的压缩包包含非法路径：{member.filename}")
            target.parent.mkdir(parents=True, exist_ok=True)
            with archive.open(member) as src, target.open("wb") as dst:
                shutil.copyfileobj(src, dst)


class MinerUServer:
    """一个常驻的 mineru-api 进程，带调度降级、自动清理和 RSS 采样能力。"""

    def __init__(
        self,
        command: list[str],
        env: dict[str, str],
        *,
        profile: PerformanceProfile,
        rss_recycle_mb: int | None = None,
        startup_timeout: float = 600.0,
        on_status: Callable[[str], None] | None = None,
    ) -> None:
        self._command = command
        self._env = env
        self._profile = profile
        self._rss_recycle_mb = profile.rss_recycle_mb if rss_recycle_mb is None else max(0, rss_recycle_mb)
        self._startup_timeout = startup_timeout
        self._on_status = on_status
        self._notified_download = False
        self._process: subprocess.Popen[str] | None = None
        self._output_root: tempfile.TemporaryDirectory[str] | None = None
        self.url = ""

    @property
    def running(self) -> bool:
        return self._process is not None and self._process.poll() is None

    @property
    def pid(self) -> int | None:
        return self._process.pid if self._process is not None else None

    def rss_mb(self) -> int | None:
        if not self.running or self._process is None:
            return None
        rss = group_rss_bytes(self._process.pid)
        return rss // (1024 * 1024) if rss > 0 else None

    def needs_recycle(self) -> tuple[bool, int | None]:
        rss = self.rss_mb()
        if rss is None or self._rss_recycle_mb <= 0:
            return False, rss
        return rss >= self._rss_recycle_mb, rss

    def start(self) -> None:
        self.stop()
        port = _free_port()
        self.url = f"http://127.0.0.1:{port}"
        self._output_root = tempfile.TemporaryDirectory(prefix="scribeflow-mineru-api-")
        env = self._profile.server_env(self._env)
        env.update(
            {
                "MINERU_API_OUTPUT_ROOT": self._output_root.name,
                "MINERU_API_DISABLE_ACCESS_LOG": "1",
                "MINERU_API_SHUTDOWN_ON_STDIN_EOF": "1",  # 关闭 stdin 即请求服务正常退出
            }
        )
        logger.info("启动 MinerU 服务：%s（%s）", self.url, self._profile.describe())
        command = [*self._command, "--host", "127.0.0.1", "--port", str(port)]
        self._process = popen_group(command, env=env, stdin_pipe=True, niceness=self._profile.niceness)
        pump_output(
            self._process,
            logging.getLogger("scribeflow.mineru"),
            "MinerU 服务",
            on_line=self._inspect_server_line,
        )
        self._wait_until_healthy()

    def _inspect_server_line(self, line: str) -> None:
        if not self._notified_download and self._on_status is not None and _MODEL_DOWNLOAD_RE.search(line):
            self._notified_download = True
            self._on_status("首次运行正在下载 OCR 模型，请保持联网…")

    def _wait_until_healthy(self) -> None:
        deadline = time.monotonic() + self._startup_timeout
        last_error = ""
        with httpx.Client(timeout=5.0, trust_env=False) as client:
            while time.monotonic() < deadline:
                if not self.running:
                    raise OcrError("MinerU 服务启动失败，详情见日志。", code=ErrorCode.OCR_SERVER)
                try:
                    response = client.get(f"{self.url}/health")
                    if response.status_code == 200:
                        payload = response.json()
                        if isinstance(payload, dict) and payload.get("status") == "healthy":
                            logger.info("MinerU 服务就绪（版本 %s）", payload.get("version", "未知"))
                            return
                except (OSError, httpx.HTTPError, ValueError) as exc:
                    last_error = str(exc)
                time.sleep(0.5)
        raise OcrError(f"等待 MinerU 服务就绪超时：{last_error}", code=ErrorCode.OCR_SERVER)

    def stop(self, *, graceful: bool = False) -> None:
        """正常结束时请服务自行退出；取消或出错时立即结束整个进程组。"""

        if self._process is not None:
            if graceful and self.running:
                logger.info("关闭 MinerU 服务")
                close_gracefully(self._process)
            else:
                terminate_group(self._process)
            self._process = None
        if self._output_root is not None:
            self._output_root.cleanup()
            self._output_root = None


class MinerUEngine:
    def __init__(self, settings: OcrSettings) -> None:
        self.settings = settings
        self.profile = build_profile(settings.performance_mode)
        self._client: list[str] = []
        self._server: MinerUServer | None = None
        self._env: dict[str, str] = {}
        self._needs_recycle = False
        self._on_status: Callable[[str], None] | None = None
        self.last_rss_mb: int | None = None

    def set_status_callback(self, callback: Callable[[str], None] | None) -> None:
        self._on_status = callback

    @property
    def _use_direct_api(self) -> bool:
        return self._server is not None and self.settings.direct_api

    def __enter__(self) -> Self:
        self._client, server_command = resolve_commands(self.settings.mineru)
        self._env = {**os.environ, "MINERU_MODEL_SOURCE": self.settings.model_source}
        if self.settings.shared_server:
            self._server = MinerUServer(
                server_command,
                self._env,
                profile=self.profile,
                rss_recycle_mb=self.settings.rss_recycle_mb,
                on_status=self._on_status,
            )
            try:
                self._server.start()
            except BaseException:
                self._server.stop()
                raise
        return self

    def __exit__(
        self,
        exc_type: type[BaseException] | None,
        exc: BaseException | None,
        tb: TracebackType | None,
    ) -> None:
        if self._server is not None:
            self._server.stop(graceful=exc_type is None)

    def memory_mb(self) -> int | None:
        return self.last_rss_mb

    def diagnostics(self) -> dict[str, str]:
        mode = "HTTP 直连" if self._use_direct_api else ("CLI 共享服务" if self._server else "每段临时启动")
        formula_flag = "开" if self.settings.formula_enable else "关"
        table_flag = "开" if self.settings.table_enable else "关"
        return {
            "引擎": "MinerU",
            "通信模式": mode,
            "性能档位": self.profile.describe(),
            "服务": self._server.url if self._server else "无",
            "backend": self.settings.backend,
            "method": self.settings.method,
            "language": self.settings.language,
            "公式 / 表格": f"{formula_flag} / {table_flag}",
            "模型源": self.settings.model_source,
            "模型缓存": _model_cache_hint(self.settings.model_source),
            "Python": sys.executable,
        }

    def recognize(self, job: SegmentJob) -> list[Block]:
        if self._needs_recycle and self._server is not None:
            logger.info("正在段边界平滑重启 MinerU 服务以释放内存…")
            self._server.stop(graceful=True)
            self._server.start()
            self._needs_recycle = False

        try:
            self._dispatch_segment(job)
        except OcrError as exc:
            if self._server is None or (self._server.running and exc.code is not ErrorCode.OCR_SERVER):
                raise
            logger.warning("MinerU 服务异常（%s），重启后重试第 %d 段", exc, job.index)
            self._server.start()
            self._dispatch_segment(job)

        if self._server is not None:
            should_recycle, rss = self._server.needs_recycle()
            self.last_rss_mb = rss
            if should_recycle:
                logger.info(
                    "MinerU 服务内存占用 %s MB 已达回收阈值，将在下一段前平滑重启释放内存",
                    rss,
                )
                self._needs_recycle = True

        content_list = find_content_list(job.output_dir)
        return load_blocks(
            content_list,
            id_prefix=job.key,
            page_offset=job.first_page,
            assets_dir=job.assets_dir,
            asset_namespace=job.key,
        )

    def _dispatch_segment(self, job: SegmentJob) -> None:
        if self._use_direct_api:
            self._run_http_client(job)
        else:
            self._run_cli_client(job)

    def _segment_timeout(self, page_count: int) -> int:
        if TIMEOUT_ENV in os.environ:
            try:
                return max(1, int(os.environ[TIMEOUT_ENV]))
            except ValueError:
                pass
        return self.settings.task_timeout_seconds or max(3600, 300 * page_count)

    def _run_http_client(self, job: SegmentJob) -> None:
        assert self._server is not None
        if job.output_dir.exists():
            shutil.rmtree(job.output_dir)
        job.output_dir.mkdir(parents=True)

        timeout_seconds = self._segment_timeout(job.page_count)
        base_url = self._server.url
        data: dict[str, str] = {
            "lang_list": self.settings.language,
            "backend": self.settings.backend,
            "parse_method": self.settings.method,
            "formula_enable": "true" if self.settings.formula_enable else "false",
            "table_enable": "true" if self.settings.table_enable else "false",
            "image_analysis": "false",
            "return_content_list": "true",
            "return_images": "true",
            "response_format_zip": "true",
            "return_md": "true" if job.keep_ocr_output else "false",
            "return_middle_json": "true" if job.keep_ocr_output else "false",
            "return_model_output": "false",
            "return_original_file": "false",
        }

        http_timeout = httpx.Timeout(connect=10.0, read=120.0, write=120.0, pool=10.0)
        try:
            with httpx.Client(timeout=http_timeout, trust_env=False) as client:
                with job.pdf.open("rb") as pdf_stream:
                    submit = client.post(
                        f"{base_url}/tasks",
                        data=data,
                        files=[("files", (job.pdf.name, pdf_stream, "application/pdf"))],
                    )
                if submit.status_code in (502, 503, 504):
                    raise OcrError("MinerU 服务不可用，通常与内存不足有关。", code=ErrorCode.OCR_SERVER)
                if submit.status_code >= 400:
                    raise OcrError(f"第 {job.index} 段提交 OCR 失败（HTTP {submit.status_code}）：{submit.text[:300]}")
                submitted = _json_object(submit)
                task_id = str(submitted.get("task_id") or "")
                if not task_id:
                    raise OcrError(f"第 {job.index} 段未收到 MinerU 任务 ID。")

                status_url = urljoin(f"{base_url}/", str(submitted.get("status_url") or f"/tasks/{task_id}"))
                result_url = urljoin(f"{base_url}/", str(submitted.get("result_url") or f"/tasks/{task_id}/result"))

                deadline = time.monotonic() + timeout_seconds
                while True:
                    if not self._server.running:
                        raise OcrError("MinerU 服务不可用，通常与内存不足有关。", code=ErrorCode.OCR_SERVER)
                    status_resp = client.get(status_url)
                    if status_resp.status_code in (502, 503, 504):
                        raise OcrError("MinerU 服务不可用，通常与内存不足有关。", code=ErrorCode.OCR_SERVER)
                    if status_resp.status_code >= 400:
                        raise OcrError(
                            f"第 {job.index} 段查询状态失败（HTTP {status_resp.status_code}）：{status_resp.text[:300]}"
                        )
                    payload = _json_object(status_resp)
                    state = str(payload.get("status") or "").lower()
                    if state == "completed":
                        break
                    if state in {"failed", "cancelled", "canceled", "error"}:
                        detail = str(payload.get("error") or payload.get("message") or state)
                        raise OcrError(f"第 {job.index} 段 OCR 失败：{detail}")
                    if time.monotonic() >= deadline:
                        raise OcrError(
                            f"第 {job.index} 段 OCR 超时（{timeout_seconds} 秒）。",
                            code=ErrorCode.OCR_TIMEOUT,
                        )
                    time.sleep(POLL_INTERVAL_SECONDS)

                zip_path = job.output_dir / ".result.zip"
                try:
                    with client.stream("GET", result_url) as response:
                        if response.status_code in (502, 503, 504):
                            raise OcrError("MinerU 服务不可用，通常与内存不足有关。", code=ErrorCode.OCR_SERVER)
                        if response.status_code >= 400:
                            body = response.read().decode("utf-8", errors="replace")[:300]
                            raise OcrError(f"第 {job.index} 段下载结果失败（HTTP {response.status_code}）：{body}")
                        with zip_path.open("wb") as handle:
                            for chunk in response.iter_bytes(chunk_size=1 << 20):
                                handle.write(chunk)
                    _extract_zip_safely(zip_path, job.output_dir)
                finally:
                    zip_path.unlink(missing_ok=True)
        except httpx.TimeoutException as exc:
            if not self._server.running:
                raise OcrError("MinerU 服务不可用，通常与内存不足有关。", code=ErrorCode.OCR_SERVER) from exc
            raise OcrError(f"第 {job.index} 段 OCR 通信超时：{exc}", code=ErrorCode.OCR_TIMEOUT) from exc
        except httpx.HTTPError as exc:
            raise OcrError(f"MinerU 服务连接中断（{exc}），通常与内存不足有关。", code=ErrorCode.OCR_SERVER) from exc

    def _run_cli_client(self, job: SegmentJob) -> None:
        if job.output_dir.exists():
            shutil.rmtree(job.output_dir)
        job.output_dir.mkdir(parents=True)
        command = [
            *self._client,
            "-p",
            str(job.pdf),
            "-o",
            str(job.output_dir),
            "-b",
            self.settings.backend,
            "-m",
            self.settings.method,
            "-l",
            self.settings.language,
        ]
        if not self.settings.formula_enable:
            command += ["-f", "False"]
        if not self.settings.table_enable:
            command += ["-t", "False"]
        if self._server is not None:
            command += ["--api-url", self._server.url]
        env = self.profile.server_env(self._env)
        if TIMEOUT_ENV not in os.environ:
            env[TIMEOUT_ENV] = str(self._segment_timeout(job.page_count))

        flags = {"timeout": False, "server": False}

        def classify(line: str) -> None:
            if "Timed out waiting for result of task" in line:
                flags["timeout"] = True
            if "Failed to query task status" in line or "Local mineru-api exited" in line:
                flags["server"] = True

        result = run_streaming(
            command,
            env=env,
            logger=logging.getLogger("scribeflow.mineru"),
            prefix="MinerU",
            on_line=classify,
            niceness=self.profile.niceness,
        )
        if result.returncode == 0:
            return
        if flags["timeout"]:
            raise OcrError(f"第 {job.index} 段 OCR 超时（{env.get(TIMEOUT_ENV)} 秒）。", code=ErrorCode.OCR_TIMEOUT)
        if flags["server"] or (self._server is not None and not self._server.running):
            raise OcrError("MinerU 服务不可用，通常与内存不足有关。", code=ErrorCode.OCR_SERVER)
        detail = result.tail[-1] if result.tail else "无输出"
        raise OcrError(f"第 {job.index} 段 OCR 失败（退出码 {result.returncode}）：{detail}")


def _json_object(response: httpx.Response) -> dict[str, Any]:
    try:
        payload = response.json()
    except ValueError as exc:
        raise OcrError(f"MinerU 返回了无效 JSON：{exc}") from exc
    if not isinstance(payload, dict):
        raise OcrError("MinerU 返回的响应格式异常（应为 JSON 对象）。")
    return payload


def _model_cache_hint(model_source: str) -> str:
    home = Path.home()
    candidates = {
        "modelscope": [home / ".cache/modelscope/hub", home / ".cache/modelscope"],
        "huggingface": [home / ".cache/huggingface/hub"],
    }.get(model_source, [])
    for path in candidates:
        if path.exists():
            return str(path)
    return "未找到（首次运行会下载）" if candidates else "由 MinerU 配置决定"
