"""针对 v0.3 新增能力的单元测试：性能档位、页码探测与范围、按页灵活续跑、预览引擎与并发 AI。"""

from __future__ import annotations

import json
import threading
from pathlib import Path

import pytest

from fakes import FakeEngine, book_pages, make_pdf
from scribeflow.cleaning.ai import AiPlanner, AiSettings, JsonCache
from scribeflow.cleaning.ai import test_connection as check_ai_connection
from scribeflow.converter import META, CleaningSettings, ConvertRequest, convert, reprocess
from scribeflow.domain import Block, Kind
from scribeflow.errors import InvalidInput, ScribeflowError
from scribeflow.ocr.profile import PerformanceMode, build_profile
from scribeflow.pdf import parse_page_range, probe
from scribeflow.preview import inspect_target, preview_output
from scribeflow.workspace import Workspace


def test_performance_profiles_adapt_to_16gb_mac() -> None:
    quiet = build_profile(PerformanceMode.QUIET, total_ram_gb=16.0, cpu_count=10)
    balanced = build_profile(PerformanceMode.BALANCED, total_ram_gb=16.0, cpu_count=10)
    turbo = build_profile(PerformanceMode.TURBO, total_ram_gb=16.0, cpu_count=10)

    assert quiet.segment_pages == 8 and quiet.niceness == 10 and quiet.cpu_threads == 4
    assert balanced.segment_pages == 12 and balanced.niceness == 5 and balanced.cpu_threads == 6
    assert turbo.segment_pages == 16 and turbo.niceness == 0 and turbo.cpu_threads is None
    assert quiet.virtual_vram_gb < balanced.virtual_vram_gb < turbo.virtual_vram_gb
    assert quiet.rss_recycle_mb < balanced.rss_recycle_mb < turbo.rss_recycle_mb

    env = quiet.server_env({"MINERU_VIRTUAL_VRAM_SIZE": "12"})
    assert env["MINERU_VIRTUAL_VRAM_SIZE"] == "12"  # 不覆盖用户显式配置
    assert env["MINERU_PROCESSING_WINDOW_SIZE"] == "8"
    assert env["MINERU_API_TASK_RETENTION_SECONDS"] == "30"
    assert env["OMP_NUM_THREADS"] == "4"


@pytest.mark.parametrize(
    ("spec", "expected"),
    [
        (None, (0, 20)),
        ("", (0, 20)),
        ("1-10", (0, 10)),
        ("5", (4, 5)),
        ("15-", (14, 20)),
        ("-8", (0, 8)),
    ],
)
def test_parse_page_range_valid(spec: str | None, expected: tuple[int, int]) -> None:
    assert parse_page_range(spec, 20) == expected


@pytest.mark.parametrize("spec", ["0-5", "10-5", "1-21", "abc", "-"])
def test_parse_page_range_invalid(spec: str) -> None:
    with pytest.raises(InvalidInput):
        parse_page_range(spec, 20)


def test_probe_scanned_pdf(tmp_path: Path) -> None:
    pdf_path = make_pdf(tmp_path / "blank.pdf", 12)
    info = probe(pdf_path)
    assert info.page_count == 12
    assert info.file_size > 0
    assert info.pdf_kind == "scanned"
    assert info.text_ratio == 0.0


def test_flexible_resume_preserves_completed_pages_when_segment_size_changes(tmp_path: Path) -> None:
    book = make_pdf(tmp_path / "thick.pdf", len(book_pages()))
    output = tmp_path / "thick-Markdown"

    # 先按每段 2 页跑，在第 2 段失败（前 2 页已完成）
    engine = FakeEngine(settings=None, fail_once={2})  # type: ignore[arg-type]
    with pytest.raises(ScribeflowError):
        convert(ConvertRequest(input_pdf=book, output_dir=output, segment_pages=2), engine_factory=engine)
    assert engine.page_ranges == [(0, 2), (2, 4)]

    # 切档位改为每段 3 页续跑：前 2 页 [0, 2) 必须跳过，剩余 [2, 6) 重排为 [2, 5) 和 [5, 6)
    # 回归验证：第 2 段失败时磁盘上残留的旧 2 页 segments/s002.pdf 不得被复用到新 3 页段中
    ws = Workspace.for_output(output)
    stale_seg_pdf = ws.root / "segments" / "s002.pdf"
    assert stale_seg_pdf.is_file()

    seen_pdf_pages: list[int] = []
    from pypdf import PdfReader

    class VerifyingEngine(FakeEngine):
        def recognize(self, job):  # type: ignore[no-untyped-def]
            seen_pdf_pages.append(len(PdfReader(job.pdf).pages))
            return super().recognize(job)

    engine2 = VerifyingEngine(settings=None)  # type: ignore[arg-type]
    result = convert(ConvertRequest(input_pdf=book, output_dir=output, segment_pages=3), engine_factory=engine2)
    assert engine2.page_ranges == [(2, 5), (5, 6)]
    assert seen_pdf_pages == [3, 1]
    assert result.chapters == 4
    assert (output / "TOC.md").is_file()
    assert not ws.root.exists()


def test_page_range_trial_only_warns_inside_range(tmp_path: Path) -> None:
    book = make_pdf(tmp_path / "book.pdf", len(book_pages()))
    output = tmp_path / "trial-Markdown"
    engine = FakeEngine(settings=None)  # type: ignore[arg-type]
    # 第 5 页才是空白页；试转前 3 页不应报第 5 页空白警告
    result = convert(
        ConvertRequest(input_pdf=book, output_dir=output, segment_pages=2, page_range="1-3"),
        engine_factory=engine,
    )
    assert engine.page_ranges == [(0, 2), (2, 3)]
    assert result.warnings == []
    manifest = json.loads((output / META / "manifest.json").read_text(encoding="utf-8"))
    assert manifest["source"]["page_range"] == "1-3"


def test_inspect_and_preview_with_user_heading_overrides(tmp_path: Path) -> None:
    book = make_pdf(tmp_path / "book.pdf", len(book_pages()))
    output = tmp_path / "book-Markdown"

    # 转换前 inspect
    before = inspect_target(book, output)
    assert before["status"] == "ready"
    assert before["page_count"] == 6

    convert(
        ConvertRequest(input_pdf=book, output_dir=output, segment_pages=2), engine_factory=FakeEngine(settings=None)
    )  # type: ignore[arg-type]

    # 转换后 inspect
    after = inspect_target(book, output)
    assert after["status"] == "completed"
    assert after["existing"]["chapters"] == 4

    # 预览自动切分 vs 指定第 2 级
    auto_preview = preview_output(output)
    assert auto_preview["auto_level"] == 1
    assert auto_preview["level_counts"] == {"1": 4, "2": 1}
    assert len(auto_preview["chapters"]) == 4

    h2 = next(h for h in auto_preview["headings"] if h["level"] == 2)
    overridden = preview_output(output, chapter_level=1, heading_overrides={h2["id"]: 1})
    assert len(overridden["chapters"]) == 5
    assert overridden["stats"]["user_overrides"] == 1

    # 应用用户覆盖（含 1..6 调级、0 降格为正文、-1 删除误标标题）到 reprocess，并验证 --use-saved 单次预览
    h1_first = next(h for h in auto_preview["headings"] if h["level"] == 1)
    h1_last = [h for h in auto_preview["headings"] if h["level"] == 1][-1]
    mixed_overrides = {h2["id"]: 1, h1_first["id"]: 0, h1_last["id"]: -1}
    mixed_preview = preview_output(output, chapter_level=1, heading_overrides=mixed_overrides)
    # 已降格(0)和已删除(-1)的原始标题仍保留在 headings 列表中，方便用户随时还原
    levels_by_id = {h["id"]: h["level"] for h in mixed_preview["headings"]}
    assert levels_by_id[h2["id"]] == 1
    assert levels_by_id[h1_first["id"]] == 0
    assert levels_by_id[h1_last["id"]] == -1
    assert mixed_preview["stats"]["demoted"] == 1

    redone = reprocess(output, CleaningSettings(chapter_level=1, heading_overrides=mixed_overrides))
    assert redone.chapters == len(mixed_preview["chapters"])
    assert (output / "TOC.md").is_file()
    audit = json.loads((output / META / "audit.json").read_text(encoding="utf-8"))
    assert any(entry["origin"] == "user" and entry["action"] == "set_level" for entry in audit["applied"])
    assert any(entry["origin"] == "user" and entry["action"] == "demote" for entry in audit["applied"])
    assert any(entry["origin"] == "user" and entry["action"] == "drop" for entry in audit["applied"])

    saved_preview = preview_output(output, use_saved=True)
    assert saved_preview["saved_cleaning"]["heading_overrides"] == mixed_overrides
    assert {h["id"]: h["level"] for h in saved_preview["headings"]}[h1_first["id"]] == 0
    assert saved_preview["effective_level"] == 1


def test_concurrent_ai_planner_preserves_order_and_reports_progress(tmp_path: Path) -> None:
    blocks = [Block(f"b{i}", Kind.PARAGRAPH, 0, text=f"段落{i}") for i in range(6)]
    lock = threading.Lock()
    progress_events: list[tuple[int, int]] = []

    def completion(messages: list[dict[str, str]], *, json_mode: bool) -> str:
        payload = json.loads(messages[1]["content"])
        first_id = payload["blocks"][0]["id"]
        return json.dumps({"drop_ids": [first_id]})

    def on_progress(done: int, total: int) -> None:
        with lock:
            progress_events.append((done, total))

    settings = AiSettings(model="test-model", api_key="sk-test", chunk_blocks=2, max_concurrency=3)
    planner = AiPlanner(settings, completion=completion, cache=JsonCache(tmp_path / "ai.json"), on_progress=on_progress)
    ops = planner.propose(blocks)
    # 无论线程池完成先后，返回顺序必须按 chunk 顺序确定性排列
    assert [getattr(op, "block_id", None) for op in ops] == ["b0", "b2", "b4"]
    assert progress_events[0] == (0, 3)
    assert progress_events[-1] == (3, 3)


def test_ai_test_connection_helper() -> None:
    settings = AiSettings(model="deepseek-chat", api_key="sk-secret", base_url="https://api.deepseek.com/v1")
    ok_res = check_ai_connection(settings, completion=lambda messages, *, json_mode: '{"ok": true}')
    assert ok_res["ok"] is True
    assert "sk-secret" not in json.dumps(ok_res)

    def broken(messages: list[dict[str, str]], *, json_mode: bool) -> str:
        raise RuntimeError("boom")

    err_res = check_ai_connection(settings, completion=broken)
    assert err_res["ok"] is False
    assert "boom" in err_res["error"]
