"""任务工作区：OCR 分段的灵活断点、日志和中间产物。

工作区位于输出目录旁边，名字固定为 ``.<输出目录名>.scribeflow-work``，
同一个输出目标再次运行时会自动找到并续跑。成功发布后工作区被删除。

Schema v2 支持按已完成页区间灵活续跑：切换性能档位（改变 ``segment_pages``）或扩大页码范围时，
已识别的页区间全部保留，仅对剩余未完成页重新规划分段。
"""

from __future__ import annotations

import json
import shutil
from collections.abc import Iterator
from dataclasses import asdict, dataclass, field
from datetime import datetime
from pathlib import Path
from typing import Any

from scribeflow.domain import Block
from scribeflow.errors import ErrorCode, ScribeflowError

SCHEMA_VERSION = 2
SUPPORTED_SCHEMAS = frozenset({1, 2})


def now() -> str:
    return datetime.now().astimezone().isoformat(timespec="seconds")


@dataclass(slots=True)
class SegmentRecord:
    index: int
    start: int  # 源 PDF 中的起始页（从 0 开始，含）
    end: int  # 结束页（不含）
    done: bool = False
    blocks: int = 0
    seconds: float | None = None
    storage_key: str = ""  # 对应的 blocks/<key>.jsonl 与 assets/<key>/；为空时退回 sNNN

    @property
    def page_count(self) -> int:
        return self.end - self.start

    @property
    def key(self) -> str:
        return self.storage_key or f"s{self.index:03d}"

    def to_json(self) -> dict[str, Any]:
        data = asdict(self)
        if not self.storage_key:
            data.pop("storage_key", None)
        return data

    @classmethod
    def from_json(cls, data: dict[str, Any]) -> SegmentRecord:
        return cls(
            index=int(data["index"]),
            start=int(data["start"]),
            end=int(data["end"]),
            done=bool(data.get("done", False)),
            blocks=int(data.get("blocks", 0)),
            seconds=float(data["seconds"]) if data.get("seconds") is not None else None,
            storage_key=str(data.get("storage_key", "")),
        )


@dataclass(slots=True)
class JobState:
    input_path: str
    input_sha256: str
    page_count: int
    segment_pages: int
    ocr: dict[str, str]
    segments: list[SegmentRecord]
    start_page: int = 0  # 目标转换区间起（0-based 含）
    end_page: int | None = None  # 目标转换区间止（0-based 不含；None 表示全书）
    schema: int = SCHEMA_VERSION
    created_at: str = field(default_factory=now)
    updated_at: str = field(default_factory=now)
    last_error: str | None = None

    @property
    def effective_end_page(self) -> int:
        return self.page_count if self.end_page is None else self.end_page

    @property
    def target_page_count(self) -> int:
        return max(0, self.effective_end_page - self.start_page)

    @property
    def completed_segments(self) -> int:
        return sum(1 for segment in self.segments if segment.done)

    @property
    def completed_pages(self) -> int:
        return sum(segment.page_count for segment in self.segments if segment.done)

    def to_json(self) -> dict[str, Any]:
        return {
            "schema": SCHEMA_VERSION,
            "input_path": self.input_path,
            "input_sha256": self.input_sha256,
            "page_count": self.page_count,
            "start_page": self.start_page,
            "end_page": self.effective_end_page,
            "segment_pages": self.segment_pages,
            "ocr": self.ocr,
            "segments": [segment.to_json() for segment in self.segments],
            "created_at": self.created_at,
            "updated_at": self.updated_at,
            "last_error": self.last_error,
        }

    @classmethod
    def from_json(cls, data: dict[str, Any]) -> JobState:
        page_count = int(data["page_count"])
        segments = [SegmentRecord.from_json(item) for item in data["segments"]]
        return cls(
            input_path=str(data["input_path"]),
            input_sha256=str(data["input_sha256"]),
            page_count=page_count,
            start_page=int(data.get("start_page", 0)),
            end_page=int(data["end_page"]) if data.get("end_page") is not None else page_count,
            segment_pages=int(data["segment_pages"]),
            ocr={str(k): str(v) for k, v in dict(data["ocr"]).items()},
            segments=segments,
            schema=int(data.get("schema", 1)),
            created_at=str(data.get("created_at") or now()),
            updated_at=str(data.get("updated_at") or now()),
            last_error=str(data["last_error"]) if data.get("last_error") is not None else None,
        )


def plan_segments(
    page_count: int,
    segment_pages: int,
    *,
    start_page: int = 0,
    end_page: int | None = None,
) -> list[SegmentRecord]:
    if segment_pages < 1:
        raise ScribeflowError("每段页数必须是正整数。", code=ErrorCode.INVALID_INPUT)
    limit = page_count if end_page is None else end_page
    return [
        SegmentRecord(
            index=index,
            start=start,
            end=min(start + segment_pages, limit),
            storage_key=f"s{index:03d}",
        )
        for index, start in enumerate(range(start_page, limit, segment_pages), start=1)
    ]


def replan_remaining_segments(
    existing_done: list[SegmentRecord],
    *,
    start_page: int,
    end_page: int,
    segment_pages: int,
) -> list[SegmentRecord]:
    """保留目标区间内已完成的页段，仅把尚未覆盖的空白页按新 ``segment_pages`` 重新切段。"""

    kept = sorted(
        (seg for seg in existing_done if seg.done and seg.start >= start_page and seg.end <= end_page),
        key=lambda seg: (seg.start, seg.end),
    )
    # 防止任何极端重叠
    normalized: list[SegmentRecord] = []
    used_keys: set[str] = set()
    cursor = start_page
    for seg in kept:
        if seg.start < cursor:
            continue
        key = seg.key
        seg.storage_key = key
        used_keys.add(key)
        normalized.append(seg)
        cursor = seg.end

    # 计算未覆盖的页区间
    gaps: list[tuple[int, int]] = []
    pos = start_page
    for seg in normalized:
        if seg.start > pos:
            gaps.append((pos, seg.start))
        pos = seg.end
    if pos < end_page:
        gaps.append((pos, end_page))

    next_key_num = _next_storage_number(used_keys)
    new_segments: list[SegmentRecord] = []
    for gap_start, gap_end in gaps:
        for cur in range(gap_start, gap_end, segment_pages):
            key = f"s{next_key_num:03d}"
            while key in used_keys:
                next_key_num += 1
                key = f"s{next_key_num:03d}"
            used_keys.add(key)
            next_key_num += 1
            new_segments.append(
                SegmentRecord(index=0, start=cur, end=min(cur + segment_pages, gap_end), storage_key=key)
            )

    combined = sorted([*normalized, *new_segments], key=lambda seg: (seg.start, seg.end))
    for index, seg in enumerate(combined, start=1):
        seg.index = index
    return combined


def _next_storage_number(used_keys: set[str]) -> int:
    highest = 0
    for key in used_keys:
        if key.startswith("s") and key[1:].isdigit():
            highest = max(highest, int(key[1:]))
    return highest + 1


class Workspace:
    def __init__(self, root: Path) -> None:
        self.root = root

    @classmethod
    def for_output(cls, output: Path) -> Workspace:
        return cls(output.parent / f".{output.name}.scribeflow-work")

    @property
    def job_file(self) -> Path:
        return self.root / "job.json"

    @property
    def log_file(self) -> Path:
        return self.root / "run.log"

    @property
    def assets_dir(self) -> Path:
        return self.root / "assets"

    @property
    def ai_cache_file(self) -> Path:
        return self.root / "ai-cache.json"

    def segment_pdf(self, segment: SegmentRecord) -> Path:
        return self.root / "segments" / f"{segment.key}.pdf"

    def segment_ocr_dir(self, segment: SegmentRecord) -> Path:
        return self.root / "ocr" / segment.key

    def segment_blocks_file(self, segment: SegmentRecord) -> Path:
        return self.root / "blocks" / f"{segment.key}.jsonl"

    @property
    def ocr_dir(self) -> Path:
        return self.root / "ocr"

    def exists(self) -> bool:
        return self.job_file.is_file()

    def load(self) -> JobState:
        try:
            data = json.loads(self.job_file.read_text(encoding="utf-8"))
            if data.get("schema") not in SUPPORTED_SCHEMAS:
                raise ValueError(f"不支持的工作区版本 {data.get('schema')}")
            return JobState.from_json(data)
        except (OSError, ValueError, TypeError, KeyError) as exc:
            raise ScribeflowError(
                f"未完成任务的记录已损坏：{self.job_file}（{exc}）。可选择重新开始。",
                code=ErrorCode.WORKSPACE_CONFLICT,
            ) from exc

    def peek(self) -> JobState | None:
        """只读探查未完成工作区状态；不存在或损坏时返回 None。"""

        if not self.exists():
            return None
        try:
            return self.load()
        except ScribeflowError:
            return None

    def save(self, job: JobState) -> None:
        job.updated_at = now()
        self.root.mkdir(parents=True, exist_ok=True)
        temporary = self.job_file.with_suffix(".tmp")
        temporary.write_text(json.dumps(job.to_json(), ensure_ascii=False, indent=2), encoding="utf-8")
        temporary.replace(self.job_file)

    def open(self, fresh_job: JobState, *, fresh: bool) -> tuple[JobState, bool]:
        """返回 (任务状态, 是否续跑)。同一 PDF + 同一 OCR 参数允许动态改变分段大小或扩大页码范围。"""

        if self.root.exists() and fresh:
            self.discard()
        if self.exists():
            job = self.load()
            mismatch = _describe_mismatch(job, fresh_job)
            if mismatch:
                raise ScribeflowError(
                    f"输出位置已有一个未完成的任务，但{mismatch}。可选择放弃旧任务重新开始。",
                    code=ErrorCode.WORKSPACE_CONFLICT,
                )
            done_segments = [seg for seg in job.segments if seg.done and self.segment_blocks_file(seg).is_file()]
            target_start = fresh_job.start_page
            target_end = fresh_job.effective_end_page
            same_plan = (
                job.segment_pages == fresh_job.segment_pages
                and job.start_page == target_start
                and job.effective_end_page == target_end
                and len(done_segments) == job.completed_segments
            )
            if not same_plan:
                job.segments = replan_remaining_segments(
                    done_segments,
                    start_page=target_start,
                    end_page=target_end,
                    segment_pages=fresh_job.segment_pages,
                )
                job.segment_pages = fresh_job.segment_pages
                job.start_page = target_start
                job.end_page = target_end
                job.schema = SCHEMA_VERSION
            job.input_path = fresh_job.input_path
            job.last_error = None
            self.cleanup_stale_files(job)
            self.save(job)
            return job, job.completed_segments > 0
        self.root.mkdir(parents=True, exist_ok=True)
        self.save(fresh_job)
        return fresh_job, False

    def cleanup_stale_files(self, job: JobState) -> None:
        """清理未完成段残留的分段 PDF，以及不再属于已完成段的孤立 blocks / assets / ocr 文件。"""

        segments_dir = self.root / "segments"
        if segments_dir.is_dir():
            shutil.rmtree(segments_dir, ignore_errors=True)

        keep_keys = {seg.key for seg in job.segments if seg.done}
        blocks_dir = self.root / "blocks"
        if blocks_dir.is_dir():
            for path in blocks_dir.iterdir():
                if path.suffix != ".jsonl" or path.stem not in keep_keys:
                    if path.is_dir():
                        shutil.rmtree(path, ignore_errors=True)
                    else:
                        path.unlink(missing_ok=True)

        for directory in (self.assets_dir, self.ocr_dir):
            if not directory.is_dir():
                continue
            for entry in directory.iterdir():
                if entry.name not in keep_keys:
                    if entry.is_dir():
                        shutil.rmtree(entry, ignore_errors=True)
                    else:
                        entry.unlink(missing_ok=True)

    def write_segment_blocks(self, segment: SegmentRecord, blocks: list[Block]) -> None:
        path = self.segment_blocks_file(segment)
        path.parent.mkdir(parents=True, exist_ok=True)
        temporary = path.with_suffix(".tmp")
        write_blocks(temporary, blocks)
        temporary.replace(path)

    def read_all_blocks(self, job: JobState) -> list[Block]:
        ordered = sorted(job.segments, key=lambda segment: (segment.start, segment.end))
        return [block for segment in ordered for block in read_blocks(self.segment_blocks_file(segment))]

    def discard(self) -> None:
        shutil.rmtree(self.root, ignore_errors=True)


def _describe_mismatch(existing: JobState, wanted: JobState) -> str:
    if existing.input_sha256 != wanted.input_sha256:
        return "它来自另一个 PDF 文件"
    if existing.ocr != wanted.ocr:
        return "它使用了不同的 OCR 参数"
    return ""


def write_blocks(path: Path, blocks: list[Block]) -> None:
    with path.open("w", encoding="utf-8") as stream:
        for block in blocks:
            stream.write(json.dumps(block.to_json(), ensure_ascii=False) + "\n")


def read_blocks(path: Path) -> list[Block]:
    return list(_iter_blocks(path))


def _iter_blocks(path: Path) -> Iterator[Block]:
    with path.open(encoding="utf-8") as stream:
        for line in stream:
            if line.strip():
                yield Block.from_json(json.loads(line))
