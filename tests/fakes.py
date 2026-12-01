"""测试用的 MinerU 替身：支持 HTTP 直连（/tasks）与旧 CLI 模式，按真实 content_list 格式写出结果。"""

from __future__ import annotations

import inspect
import json
import sys
from pathlib import Path
from types import TracebackType
from typing import Self

from pypdf import PdfWriter

from scribeflow.domain import Block
from scribeflow.ocr.engine import OcrSettings, SegmentJob
from scribeflow.ocr.mineru_format import find_content_list, load_blocks

FIXTURES = Path(__file__).parent / "fixtures"
BOOK_PAGES = FIXTURES / "book_pages.json"


def book_pages() -> list[list[dict[str, object]]]:
    return json.loads(BOOK_PAGES.read_text(encoding="utf-8"))


def make_pdf(path: Path, pages: int) -> Path:
    writer = PdfWriter()
    for _ in range(pages):
        writer.add_blank_page(width=595, height=842)
    with path.open("wb") as stream:
        writer.write(stream)
    return path


def write_mineru_output(
    pages: list[list[dict[str, object]]], first_page: int, page_count: int, output_dir: Path, stem: str
) -> None:
    """按 MinerU 的目录结构写出 content_list 和图片；伪造的 mineru 脚本也复用这段源码。"""
    import json
    from pathlib import Path

    result = Path(output_dir) / stem / "ocr"
    (result / "images").mkdir(parents=True, exist_ok=True)
    items = []
    for local, page in enumerate(pages[first_page : first_page + page_count]):
        for item in page:
            item = dict(item, page_idx=local)
            image = item.get("img_path")
            if isinstance(image, str) and image:
                (result / image).write_bytes(("image:" + image).encode())
            items.append(item)
    (result / f"{stem}_content_list.json").write_text(json.dumps(items, ensure_ascii=False), encoding="utf-8")


WRITER_SOURCE = "from __future__ import annotations\n" + inspect.getsource(write_mineru_output)


class FakeEngine:
    """进程内的 OCR 替身。``fail_once`` 中的分段第一次识别时抛出异常。"""

    def __init__(self, settings: OcrSettings, *, fail_once: set[int] | None = None) -> None:
        self.settings = settings
        self.fail_once = set(fail_once or ())
        self.calls: list[int] = []
        self.page_ranges: list[tuple[int, int]] = []
        self.entered = 0

    def __call__(self, settings: OcrSettings) -> Self:
        self.settings = settings
        return self

    def __enter__(self) -> Self:
        self.entered += 1
        return self

    def __exit__(
        self, exc_type: type[BaseException] | None, exc: BaseException | None, tb: TracebackType | None
    ) -> None:
        pass

    def diagnostics(self) -> dict[str, str]:
        return {"引擎": "fake"}

    def memory_mb(self) -> int:
        return 512

    def recognize(self, job: SegmentJob) -> list[Block]:
        self.calls.append(job.index)
        self.page_ranges.append((job.first_page, job.first_page + job.page_count))
        if job.index in self.fail_once:
            self.fail_once.discard(job.index)
            raise RuntimeError(f"simulated failure in segment {job.index}")
        stem = job.key
        write_mineru_output(book_pages(), job.first_page, job.page_count, job.output_dir, stem)
        return load_blocks(
            find_content_list(job.output_dir),
            id_prefix=stem,
            page_offset=job.first_page,
            assets_dir=job.assets_dir,
            asset_namespace=stem,
        )


FAKE_CLIENT = (
    WRITER_SOURCE
    + r"""
import argparse, json, os, sys, time, urllib.request
from pathlib import Path

parser = argparse.ArgumentParser()
parser.add_argument("-p"); parser.add_argument("-o"); parser.add_argument("-b"); parser.add_argument("-m")
parser.add_argument("-l"); parser.add_argument("--api-url")
parser.add_argument("-f", default="True"); parser.add_argument("-t", default="True")
args = parser.parse_args()
state = Path(os.environ["FAKE_MINERU_STATE"])
with (state / "client-calls.jsonl").open("a") as log:
    log.write(json.dumps({"pdf": args.p, "api_url": args.api_url, "pid": os.getpid(),
                          "method": args.m, "formula": args.f, "table": args.t,
                          "timeout": os.environ.get("MINERU_TASK_RESULT_TIMEOUT_SECONDS"),
                          "model_source": os.environ.get("MINERU_MODEL_SOURCE")}) + "\n")
print("fake mineru client starting", flush=True)
if args.api_url:
    try:
        urllib.request.urlopen(args.api_url + "/health", timeout=5).read()
    except Exception as exc:
        print(f"Failed to query task status for {args.p}: {exc}", flush=True)
        sys.exit(3)
stem = Path(args.p).stem
index = int(stem[1:])
kill_marker = state / f"killed-{index}"
if os.environ.get("FAKE_MINERU_KILL_SERVER") == str(index) and not kill_marker.exists():
    import signal
    kill_marker.write_text("x")
    server_pid = int((state / "server-starts.txt").read_text().split()[-1])
    os.kill(server_pid, signal.SIGKILL)  # 只杀服务主进程，同组子进程会残留
    print(f"Failed to query task status for {args.p}: 502 Bad Gateway", flush=True)
    sys.exit(3)
sleep = float(os.environ.get("FAKE_MINERU_SLEEP", "0"))
if sleep:
    (state / "client.pid").write_text(str(os.getpid()))
    time.sleep(sleep)
progress = int(os.environ.get("FAKE_MINERU_PROGRESS", "0"))
for done in range(progress + 1 if progress else 0):  # 模拟 tqdm：用 \r 原地重绘，结束时重复输出最后一行
    bar = "█" * (10 * done // progress)
    line = f"OCR-rec Predict: {100 * done // progress:3d}%|{bar:10}| {done}/{progress} [00:00<00:00, 99.0it/s]"
    print("\r" + line, end="", flush=True)
if progress:
    print(f"\rOCR-rec Predict: 100%|{'█' * 10}| {progress}/{progress} [00:00<00:00, 99.0it/s]", flush=True)
fail_marker = state / f"failed-{index}"
if os.environ.get("FAKE_MINERU_FAIL") == str(index) and not fail_marker.exists():
    fail_marker.write_text("x")
    print("simulated OCR crash", flush=True)
    sys.exit(2)
pages = json.loads(Path(os.environ["FAKE_MINERU_PAGES"]).read_text(encoding="utf-8"))
size = int(os.environ["FAKE_MINERU_SEGMENT_PAGES"])
first = (index - 1) * size
write_mineru_output(pages, first, min(size, len(pages) - first), args.o, stem)
print("fake mineru client done", flush=True)
"""
)

FAKE_SERVER = (
    WRITER_SOURCE
    + r"""
import argparse, email, io, json, os, signal, subprocess, sys, tempfile, threading, time, uuid, zipfile
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

parser = argparse.ArgumentParser()
parser.add_argument("--host"); parser.add_argument("--port", type=int)
args = parser.parse_args()
state = Path(os.environ["FAKE_MINERU_STATE"])
with (state / "server-starts.txt").open("a") as log:
    log.write(f"{os.getpid()}\n")
with (state / "server-env.jsonl").open("a") as log:
    log.write(json.dumps({
        "pid": os.getpid(),
        "nice": os.nice(0),
        "window": os.environ.get("MINERU_PROCESSING_WINDOW_SIZE"),
        "vram": os.environ.get("MINERU_VIRTUAL_VRAM_SIZE"),
        "retention": os.environ.get("MINERU_API_TASK_RETENTION_SECONDS"),
        "omp": os.environ.get("OMP_NUM_THREADS"),
        "model_source": os.environ.get("MINERU_MODEL_SOURCE"),
    }) + "\n")
# 模拟 multiprocessing 的 resource_tracker：与服务同一进程组，服务被强杀时不会自行退出
child = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(600)"])
with (state / "server-children.txt").open("a") as log:
    log.write(f"{child.pid}\n")

TASKS = {}
LOCK = threading.Lock()


def parse_multipart(content_type: str, body: bytes):
    raw = f"Content-Type: {content_type}\r\nMIME-Version: 1.0\r\n\r\n".encode() + body
    msg = email.message_from_bytes(raw)
    fields = {}
    filename = "segment.pdf"
    file_bytes = b""
    for part in msg.walk():
        disp = part.get("Content-Disposition") or ""
        if not disp.startswith("form-data"):
            continue
        name = part.get_param("name", header="content-disposition")
        fname = part.get_param("filename", header="content-disposition")
        payload = part.get_payload(decode=True) or b""
        if fname:
            filename = fname
            file_bytes = payload
        elif name:
            fields[name] = payload.decode("utf-8", errors="replace")
    return fields, filename, file_bytes


def run_task(task_id: str, fields: dict, filename: str, file_bytes: bytes):
    stem = Path(filename).stem
    index = int(stem[1:]) if stem.startswith("s") and stem[1:].isdigit() else 1
    with (state / "http-calls.jsonl").open("a") as log:
        log.write(json.dumps({
            "filename": filename,
            "pid": os.getpid(),
            "fields": fields,
            "pdf_bytes": len(file_bytes),
        }) + "\n")

    kill_marker = state / f"killed-{index}"
    if os.environ.get("FAKE_MINERU_KILL_SERVER") == str(index) and not kill_marker.exists():
        kill_marker.write_text("x")
        os.kill(os.getpid(), signal.SIGKILL)

    sleep = float(os.environ.get("FAKE_MINERU_SLEEP", "0"))
    if sleep:
        (state / "server-busy.pid").write_text(str(os.getpid()))
        time.sleep(sleep)

    progress = int(os.environ.get("FAKE_MINERU_PROGRESS", "0"))
    for done in range(progress + 1 if progress else 0):
        bar = "█" * (10 * done // progress)
        line = f"OCR-rec Predict: {100 * done // progress:3d}%|{bar:10}| {done}/{progress} [00:00<00:00, 99.0it/s]"
        print("\r" + line, end="", flush=True)
    if progress:
        print(f"\rOCR-rec Predict: 100%|{'█' * 10}| {progress}/{progress} [00:00<00:00, 99.0it/s]", flush=True)

    fail_marker = state / f"failed-{index}"
    if os.environ.get("FAKE_MINERU_FAIL") == str(index) and not fail_marker.exists():
        fail_marker.write_text("x")
        with LOCK:
            TASKS[task_id] = {"status": "failed", "error": "simulated OCR crash"}
        return

    pages = json.loads(Path(os.environ["FAKE_MINERU_PAGES"]).read_text(encoding="utf-8"))
    size = int(os.environ["FAKE_MINERU_SEGMENT_PAGES"])
    first = (index - 1) * size
    with tempfile.TemporaryDirectory() as td:
        out_root = Path(td)
        write_mineru_output(pages, first, min(size, len(pages) - first), out_root, stem)
        buf = io.BytesIO()
        with zipfile.ZipFile(buf, "w") as zf:
            for p in sorted(out_root.rglob("*")):
                if p.is_file():
                    zf.write(p, p.relative_to(out_root))
        zip_bytes = buf.getvalue()
    with LOCK:
        TASKS[task_id] = {"status": "completed", "zip": zip_bytes}
    print(f"fake mineru-api finished {filename}", flush=True)


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == "/health":
            self._send_json(200, {"status": "healthy", "version": "fake-3.4.4"})
            return
        if self.path.startswith("/tasks/") and self.path.endswith("/result"):
            task_id = self.path[len("/tasks/"):-len("/result")]
            with LOCK:
                info = TASKS.get(task_id)
            if not info or info.get("status") != "completed":
                self._send_json(404, {"detail": "not ready"})
                return
            data = info["zip"]
            self.send_response(200)
            self.send_header("Content-Type", "application/zip")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
            return
        if self.path.startswith("/tasks/"):
            task_id = self.path[len("/tasks/"):]
            with LOCK:
                info = TASKS.get(task_id)
            if not info:
                self._send_json(404, {"detail": "Task not found"})
                return
            payload = {"task_id": task_id, "status": info["status"]}
            if "error" in info:
                payload["error"] = info["error"]
            self._send_json(200, payload)
            return
        self._send_json(404, {"detail": "not found"})

    def do_POST(self):
        if self.path != "/tasks":
            self._send_json(404, {"detail": "not found"})
            return
        length = int(self.headers.get("Content-Length") or "0")
        body = self.rfile.read(length)
        fields, filename, file_bytes = parse_multipart(self.headers.get("Content-Type", ""), body)
        task_id = uuid.uuid4().hex
        with LOCK:
            TASKS[task_id] = {"status": "processing"}
        threading.Thread(target=run_task, args=(task_id, fields, filename, file_bytes), daemon=True).start()
        self._send_json(202, {
            "task_id": task_id,
            "status": "pending",
            "status_url": f"/tasks/{task_id}",
            "result_url": f"/tasks/{task_id}/result",
        })

    def _send_json(self, code: int, payload: dict):
        body = json.dumps(payload).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


server = ThreadingHTTPServer((args.host, args.port), Handler)
if os.environ.get("MINERU_API_SHUTDOWN_ON_STDIN_EOF") == "1":
    def watch_stdin():
        sys.stdin.read()
        (state / "server-graceful.txt").open("a").write(f"{os.getpid()}\n")
        child.terminate()  # 正常退出时自己清理子进程
        child.wait()
        server.shutdown()

    threading.Thread(target=watch_stdin, daemon=True).start()
print("fake mineru-api listening", flush=True)
server.serve_forever()
"""
)


def install_fake_mineru(directory: Path) -> Path:
    directory.mkdir(parents=True, exist_ok=True)
    for name, source in (("mineru", FAKE_CLIENT), ("mineru-api", FAKE_SERVER)):
        script = directory / name
        script.write_text(f"#!{sys.executable}\n{source}", encoding="utf-8")
        script.chmod(0o755)
    return directory / "mineru"
