"""PDF 文件操作：页数、快速探测、哈希、页码范围解析、单会话复用按页拆分。"""

from __future__ import annotations

import contextlib
import hashlib
import re
from dataclasses import dataclass
from pathlib import Path
from types import TracebackType
from typing import Self

from pypdf import PdfReader, PdfWriter

from scribeflow.errors import InvalidInput

_PAGE_RANGE_RE = re.compile(r"^\s*(\d*)\s*(?:[-–—~]\s*(\d*))?\s*$")
_TEXT_PAGE_MIN_CHARS = 30


@dataclass(frozen=True, slots=True)
class PdfProbe:
    """对 PDF 的毫秒级只读探测结果（不运行 OCR）。"""

    page_count: int
    file_size: int
    text_ratio: float
    pdf_kind: str  # "scanned" | "mixed" | "text"


def page_count(path: Path) -> int:
    try:
        count = len(PdfReader(path, strict=False).pages)
    except Exception as exc:  # pypdf 对损坏文件会抛出多种异常
        raise InvalidInput(f"无法读取 PDF：{path.name}（{exc}）") from exc
    if count < 1:
        raise InvalidInput(f"PDF 没有页面：{path.name}")
    return count


def probe(path: Path, *, sample_limit: int = 8) -> PdfProbe:
    """探测页数、文件大小及文字层占比（抽样最多 ``sample_limit`` 页）。"""

    try:
        file_size = path.stat().st_size
        reader = PdfReader(path, strict=False)
        total = len(reader.pages)
    except Exception as exc:
        raise InvalidInput(f"无法读取 PDF：{path.name}（{exc}）") from exc
    if total < 1:
        raise InvalidInput(f"PDF 没有页面：{path.name}")

    indices = _sample_indices(total, max(1, sample_limit))
    text_pages = 0
    for idx in indices:
        text = ""
        with contextlib.suppress(Exception):
            text = reader.pages[idx].extract_text() or ""
        non_space = "".join(text.split())
        if len(non_space) >= _TEXT_PAGE_MIN_CHARS:
            text_pages += 1

    ratio = round(text_pages / len(indices), 2)
    if ratio < 0.2:
        kind = "scanned"
    elif ratio >= 0.8:
        kind = "text"
    else:
        kind = "mixed"
    return PdfProbe(page_count=total, file_size=file_size, text_ratio=ratio, pdf_kind=kind)


def _sample_indices(total: int, limit: int) -> list[int]:
    if total <= limit:
        return list(range(total))
    step = (total - 1) / (limit - 1)
    return sorted({round(i * step) for i in range(limit)})


def parse_page_range(spec: str | None, total_pages: int) -> tuple[int, int]:
    """把 1-based 页码范围字符串（如 ``1-10``、``5``、``15-``）转为 0-based 半开区间 ``[start, end)``。"""

    if spec is None or not spec.strip():
        return 0, total_pages
    raw = spec.strip()
    match = _PAGE_RANGE_RE.fullmatch(raw)
    if match is None or (not match.group(1) and not match.group(2)):
        raise InvalidInput(f"页码范围格式无效：{spec}（示例：1-10、15-200 或 5）")

    has_dash = any(sep in raw for sep in ("-", "–", "—", "~"))
    start_str, end_str = match.group(1), match.group(2)
    start_1 = int(start_str) if start_str else 1
    end_1 = start_1 if not has_dash else (int(end_str) if end_str else total_pages)

    if start_1 < 1 or end_1 < start_1 or end_1 > total_pages:
        raise InvalidInput(f"页码范围超出文档范围：{spec}（该 PDF 共 {total_pages} 页）")
    return start_1 - 1, end_1


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


class PdfSession:
    """单次解析源 PDF 并在整个转换过程中复用，避免每切一段重新读取几百 MB 原文件。"""

    def __init__(self, source: Path) -> None:
        self._source = source
        self._reader: PdfReader | None = None

    def __enter__(self) -> Self:
        return self

    def __exit__(
        self,
        exc_type: type[BaseException] | None,
        exc: BaseException | None,
        tb: TracebackType | None,
    ) -> None:
        self._reader = None

    def write_pages(self, target: Path, start: int, end: int, *, overwrite: bool = True) -> None:
        """把 [start, end) 页写入 target；写入过程原子化，默认覆写以防复用中断残留的旧分段。"""

        if not overwrite and target.is_file():
            return
        if self._reader is None:
            self._reader = PdfReader(self._source, strict=False)
        writer = PdfWriter()
        for page in self._reader.pages[start:end]:
            writer.add_page(page)
        target.parent.mkdir(parents=True, exist_ok=True)
        temporary = target.with_name(target.name + ".tmp")
        with temporary.open("wb") as stream:
            writer.write(stream)
        temporary.replace(target)


def write_pages(source: Path, target: Path, start: int, end: int, *, overwrite: bool = True) -> None:
    """把 [start, end) 页写入 target；写入过程原子化，默认覆写以防复用中断残留的旧分段。"""

    with PdfSession(source) as session:
        session.write_pages(target, start, end, overwrite=overwrite)
