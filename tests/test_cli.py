"""通过真实子进程运行 CLI，并用伪造的 mineru / mineru-api 覆盖 HTTP 直连、资源治理、断点与新命令。"""

from __future__ import annotations

import json
import os
import signal
import subprocess
import sys
import time
from pathlib import Path
from typing import Any

import pytest

from fakes import BOOK_PAGES, book_pages, install_fake_mineru, make_pdf

ROOT = Path(__file__).parents[1]
pytestmark = pytest.mark.skipif(sys.platform == "win32", reason="依赖 POSIX 进程组")


class Harness:
    def __init__(self, tmp_path: Path) -> None:
        self.state = tmp_path / "state"
        self.state.mkdir()
        self.mineru = install_fake_mineru(tmp_path / "bin")
        self.pdf = make_pdf(tmp_path / "book.pdf", len(book_pages()))
        self.output = tmp_path / "out" / "book-Markdown"
        self.env = {
            **os.environ,
            "PYTHONPATH": str(ROOT / "src"),
            "FAKE_MINERU_STATE": str(self.state),
            "FAKE_MINERU_PAGES": str(BOOK_PAGES),
            "FAKE_MINERU_SEGMENT_PAGES": "2",
        }
        self.env.pop("MINERU_TASK_RESULT_TIMEOUT_SECONDS", None)

    def command(self, *extra: str) -> list[str]:
        return [
            sys.executable,
            "-m",
            "scribeflow",
            "convert",
            str(self.pdf),
            "-o",
            str(self.output),
            "--segment-pages",
            "2",
            "--mineru",
            str(self.mineru),
            "--events",
            "jsonl",
            *extra,
        ]

    def run(self, *extra: str, **env: str) -> tuple[int, list[dict[str, Any]], str]:
        completed = subprocess.run(
            self.command(*extra), env={**self.env, **env}, capture_output=True, text=True, timeout=60
        )
        return completed.returncode, parse(completed.stdout), completed.stderr

    def run_raw(self, *args: str, **env: str) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            [sys.executable, "-m", "scribeflow", *args],
            env={**self.env, **env},
            capture_output=True,
            text=True,
            timeout=60,
        )

    def client_calls(self) -> list[dict[str, Any]]:
        path = self.state / "client-calls.jsonl"
        return [json.loads(line) for line in path.read_text().splitlines()] if path.exists() else []

    def http_calls(self) -> list[dict[str, Any]]:
        path = self.state / "http-calls.jsonl"
        return [json.loads(line) for line in path.read_text().splitlines()] if path.exists() else []

    def server_envs(self) -> list[dict[str, Any]]:
        path = self.state / "server-env.jsonl"
        return [json.loads(line) for line in path.read_text().splitlines()] if path.exists() else []

    def server_pids(self) -> list[int]:
        return self._pids("server-starts.txt")

    def server_children(self) -> list[int]:
        return self._pids("server-children.txt")

    def _pids(self, name: str) -> list[int]:
        path = self.state / name
        return [int(pid) for pid in path.read_text().split()] if path.exists() else []


def parse(stdout: str) -> list[dict[str, Any]]:
    return [json.loads(line) for line in stdout.splitlines() if line.strip()]


def alive(pid: int) -> bool:
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    return True


def any_alive(pids: list[int], *, within: float = 3.0) -> bool:
    """给被结束的进程一点时间被回收，再判断是否仍有存活。"""
    deadline = time.monotonic() + within
    while time.monotonic() < deadline:
        if not any(alive(pid) for pid in pids):
            return False
        time.sleep(0.05)
    return True


@pytest.fixture
def harness(tmp_path: Path) -> Harness:
    return Harness(tmp_path)


def test_convert_uses_direct_http_shared_server_with_resource_governance(harness: Harness) -> None:
    code, events, stderr = harness.run("--profile", "quiet", "--no-formula")
    assert code == 0, stderr
    assert events[-1]["event"] == "completed"
    assert events[-1]["chapters"] == 4
    # 默认 HTTP 直连：零 CLI 客户端子进程，全部直连 /tasks
    assert harness.client_calls() == []
    calls = harness.http_calls()
    assert [call["filename"] for call in calls] == ["s001.pdf", "s002.pdf", "s003.pdf"]
    first_fields = calls[0]["fields"]
    assert first_fields["formula_enable"] == "false"
    assert first_fields["return_content_list"] == "true"
    assert first_fields["return_md"] == "false"
    assert first_fields["return_original_file"] == "false"

    # 资源治理环境变量与进程优先级降级已注入服务进程
    envs = harness.server_envs()
    assert len(envs) == 1
    assert envs[0]["retention"] == "30"
    assert envs[0]["window"] == "8"
    assert envs[0]["omp"] is not None
    assert envs[0]["nice"] >= 10

    assert len(harness.server_pids()) == 1
    assert not alive(harness.server_pids()[0])
    assert not any_alive(harness.server_children())
    graceful = harness.state / "server-graceful.txt"
    assert graceful.read_text().split() == [str(harness.server_pids()[0])]
    diagnostics = next(e for e in events if e["event"] == "diagnostics")
    assert diagnostics["values"]["通信模式"] == "HTTP 直连"
    assert diagnostics["values"]["服务"].startswith("http://127.0.0.1:")
    done_segments = [e for e in events if e["event"] == "segment" and e["state"] == "done"]
    assert len(done_segments) == 3
    assert done_segments[0]["seconds"] is not None
    assert done_segments[0]["eta_seconds"] is not None


def test_rss_threshold_recycles_server_between_segments(harness: Harness) -> None:
    # 设为 1 MB 触发每次段边界平滑重启（最后一段之后不再多余重启，3 段共启动 3 次）
    code, _, stderr = harness.run("--rss-recycle-mb", "1")
    assert code == 0, stderr
    assert len(harness.server_pids()) == 3
    assert "段边界平滑重启" in stderr
    assert not any_alive(harness.server_pids() + harness.server_children())


def test_progress_bar_redraws_are_not_logged_one_by_one(harness: Harness) -> None:
    code, _, stderr = harness.run(FAKE_MINERU_PROGRESS="500")
    assert code == 0, stderr
    progress = [line for line in stderr.splitlines() if "OCR-rec Predict" in line]
    assert any("100%" in line for line in progress)
    assert len(progress) <= 2 * 3


def test_legacy_cli_and_per_segment_mode(harness: Harness) -> None:
    code, _, stderr = harness.run("--no-shared-server")
    assert code == 0, stderr
    assert [call["api_url"] for call in harness.client_calls()] == [None, None, None]
    assert harness.server_pids() == []


def test_crashed_server_is_restarted_and_segment_retried(harness: Harness) -> None:
    code, _, stderr = harness.run(FAKE_MINERU_KILL_SERVER="2")
    assert code == 0, stderr
    assert len(harness.server_pids()) == 2
    assert len(harness.server_children()) == 2
    assert not any_alive(harness.server_pids() + harness.server_children())
    assert [call["filename"] for call in harness.http_calls()] == [
        "s001.pdf",
        "s002.pdf",
        "s002.pdf",
        "s003.pdf",
    ]
    assert "重启后重试第 2 段" in stderr


def test_failure_then_resume_with_http_direct_api(harness: Harness) -> None:
    code, events, _ = harness.run(FAKE_MINERU_FAIL="2")
    assert code == 1
    failed = events[-1]
    assert failed["event"] == "failed" and failed["code"] == "ocr_failed" and failed["resumable"]
    assert "simulated OCR crash" in failed["message"]
    assert Path(failed["log"]).is_file()

    # 中途前置 inspect 应直接识别为 resumable
    inspected = harness.run_raw("inspect", str(harness.pdf), "-o", str(harness.output))
    assert inspected.returncode == 0
    info = json.loads(inspected.stdout)
    assert info["status"] == "resumable"
    assert info["resume"]["completed_pages"] == 2
    assert info["resume"]["target_pages"] == 6

    code, events, stderr = harness.run()
    assert code == 0, stderr
    started = next(e for e in events if e["event"] == "started")
    assert started["resumed"] is True
    assert [call["filename"] for call in harness.http_calls()] == [
        "s001.pdf",
        "s002.pdf",
        "s002.pdf",
        "s003.pdf",
    ]


def test_sigterm_cancels_and_leaves_no_processes(harness: Harness) -> None:
    process = subprocess.Popen(
        harness.command(),
        env={**harness.env, "FAKE_MINERU_SLEEP": "60"},
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
        text=True,
    )
    pid_file = harness.state / "server-busy.pid"
    deadline = time.monotonic() + 30
    while not pid_file.exists() and time.monotonic() < deadline:
        time.sleep(0.1)
    assert pid_file.exists(), "fake mineru-api never started task"
    process.send_signal(signal.SIGTERM)
    stdout, _ = process.communicate(timeout=30)
    assert process.returncode == 130
    failed = parse(stdout)[-1]
    assert failed["event"] == "failed" and failed["code"] == "cancelled"
    time.sleep(0.2)
    assert not any_alive(harness.server_pids() + harness.server_children())
    assert not (harness.state / "server-graceful.txt").exists()


LAUNCHER = """
import subprocess, sys
child = subprocess.Popen(sys.argv[1:], stdout=subprocess.PIPE, stderr=subprocess.PIPE)
print(child.pid, flush=True)
child.wait()
"""


def test_backend_stops_when_gui_dies(harness: Harness) -> None:
    """GUI 被强制结束（不会发送 SIGTERM）时，后端应自行取消，不留下 MinerU 进程。"""
    gui = subprocess.Popen(
        [sys.executable, "-c", LAUNCHER, *harness.command()],
        env={**harness.env, "FAKE_MINERU_SLEEP": "60"},
        stdout=subprocess.PIPE,
        text=True,
    )
    assert gui.stdout is not None
    backend_pid = int(gui.stdout.readline())
    pid_file = harness.state / "server-busy.pid"
    deadline = time.monotonic() + 30
    while not pid_file.exists() and time.monotonic() < deadline:
        time.sleep(0.1)
    assert pid_file.exists(), "fake mineru-api never started task"
    gui.kill()
    gui.wait()
    assert not any_alive([backend_pid], within=15), "GUI 退出后后端仍在运行"
    assert not any_alive([*harness.server_pids(), *harness.server_children()])
    job = json.loads((harness.output.parent / ".book-Markdown.scribeflow-work" / "job.json").read_text())
    assert job["last_error"] == "任务已取消。"


def test_ai_without_configuration_fails_fast(harness: Harness) -> None:
    env = {"SCRIBEFLOW_AI_API_KEY": "", "OPENAI_API_KEY": "", "SCRIBEFLOW_AI_MODEL": "", "OPENAI_MODEL": ""}
    code, events, _ = harness.run("--ai", **env)
    assert code == 1
    assert events == [
        {"event": "failed", "code": "ai_config", "message": events[0]["message"], "resumable": False, "log": None}
    ]
    assert harness.http_calls() == []


def test_preview_and_reprocess_with_overrides(harness: Harness, tmp_path: Path) -> None:
    assert harness.run()[0] == 0

    # inspect 已完成目录
    inspected = harness.run_raw("inspect", str(harness.pdf), "-o", str(harness.output))
    assert inspected.returncode == 0
    info = json.loads(inspected.stdout)
    assert info["status"] == "completed"
    assert info["existing"]["chapters"] == 4

    # preview 返回层级分布、章节树和标题列表
    previewed = harness.run_raw("preview", str(harness.output), "--chapter-level", "2")
    assert previewed.returncode == 0, previewed.stderr
    preview = json.loads(previewed.stdout)
    assert preview["effective_level"] == 2
    assert len(preview["chapters"]) == 2
    assert len(preview["headings"]) >= 4

    # 覆盖单个 H2 标题为 H1 后 reprocess
    h2_heading = next(h for h in preview["headings"] if h["level"] == 2)
    overrides_path = tmp_path / "overrides.json"
    overrides_path.write_text(json.dumps({h2_heading["id"]: 1}), encoding="utf-8")

    completed = harness.run_raw(
        "reprocess",
        str(harness.output),
        "--chapter-level",
        "1",
        "--overrides-json",
        str(overrides_path),
    )
    assert completed.returncode == 0, completed.stderr
    assert "章节：5 个" in completed.stdout


def test_test_ai_validates_missing_key(harness: Harness) -> None:
    env = {"SCRIBEFLOW_AI_API_KEY": "", "OPENAI_API_KEY": ""}
    completed = harness.run_raw("test-ai", "--ai-model", "deepseek-chat", **env)
    assert completed.returncode == 1
    payload = json.loads(completed.stdout)
    assert payload["ok"] is False
    assert "密钥" in payload["error"]
