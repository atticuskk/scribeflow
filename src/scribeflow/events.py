"""进度事件与 JSON Lines 协议（GUI 与后端之间的唯一接口）。

每行一个 JSON 对象，``event`` 字段区分类型。协议示例见
``app/Tests/ScribeFlowCoreTests/Resources/events.jsonl``，Python 与 Swift 两侧的测试都以它为准。
"""

from __future__ import annotations

import json
import sys
import threading
from dataclasses import asdict, dataclass, field
from enum import StrEnum
from typing import Any, ClassVar, Protocol, TextIO

PROTOCOL_VERSION = 1


class Stage(StrEnum):
    PREPARE = "prepare"
    OCR = "ocr"
    CLEAN = "clean"
    AI = "ai"
    RENDER = "render"
    PUBLISH = "publish"


class SegmentState(StrEnum):
    RUNNING = "running"
    DONE = "done"
    SKIPPED = "skipped"


@dataclass(frozen=True, slots=True)
class Started:
    name: ClassVar[str] = "started"
    input: str
    output: str
    page_count: int
    segment_count: int
    resumed: bool
    version: int = PROTOCOL_VERSION


@dataclass(frozen=True, slots=True)
class StageChanged:
    name: ClassVar[str] = "stage"
    stage: Stage
    message: str


@dataclass(frozen=True, slots=True)
class SegmentProgress:
    name: ClassVar[str] = "segment"
    index: int
    count: int
    start_page: int
    end_page: int
    state: SegmentState
    seconds: float | None = None
    rss_mb: int | None = None
    eta_seconds: float | None = None


@dataclass(frozen=True, slots=True)
class AiProgress:
    name: ClassVar[str] = "ai_progress"
    done: int
    total: int


@dataclass(frozen=True, slots=True)
class Diagnostics:
    name: ClassVar[str] = "diagnostics"
    section: str
    values: dict[str, str]


@dataclass(frozen=True, slots=True)
class Completed:
    name: ClassVar[str] = "completed"
    output: str
    document: str
    markdown_files: int
    chapters: int
    log: str
    warnings: list[str] = field(default_factory=list)


@dataclass(frozen=True, slots=True)
class Failed:
    name: ClassVar[str] = "failed"
    code: str
    message: str
    resumable: bool
    log: str | None = None


Event = Started | StageChanged | SegmentProgress | AiProgress | Diagnostics | Completed | Failed


def to_json(event: Event) -> dict[str, Any]:
    raw = asdict(event)
    if isinstance(event, SegmentProgress):
        for optional_key in ("seconds", "rss_mb", "eta_seconds"):
            if raw.get(optional_key) is None:
                raw.pop(optional_key, None)
    return {"event": event.name, **raw}


class EventSink(Protocol):
    def emit(self, event: Event) -> None: ...


class NullSink:
    def emit(self, event: Event) -> None:
        pass


class JsonLinesSink:
    def __init__(self, stream: TextIO | None = None) -> None:
        self._stream = stream or sys.stdout
        self._closed = False
        self._lock = threading.Lock()

    def emit(self, event: Event) -> None:
        with self._lock:
            if self._closed:
                return
            try:
                self._stream.write(json.dumps(to_json(event), ensure_ascii=False) + "\n")
                self._stream.flush()
            except (BrokenPipeError, ValueError):  # GUI 已退出，读端关闭：丢弃事件，不打断清理流程
                self._closed = True


class RecordingSink:
    def __init__(self) -> None:
        self.events: list[Event] = []

    def emit(self, event: Event) -> None:
        self.events.append(event)
