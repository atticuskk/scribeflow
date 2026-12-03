"""把块序列渲染为 Markdown，并生成章节目录索引（TOC.md）。"""

from __future__ import annotations

import re
from collections.abc import Iterable, Sequence

from scribeflow.domain import Block, Kind
from scribeflow.structure import Chapter

_BACKTICK_RUN_RE = re.compile(r"`+")


def render_markdown(blocks: Iterable[Block], *, assets_prefix: str) -> str:
    parts = [part for part in (_render(block, assets_prefix) for block in blocks) if part]
    return "\n\n".join(parts).strip() + "\n"


def render_toc(title: str, chapters: Sequence[Chapter]) -> str:
    """生成带相对路径链接的章节目录（TOC.md），便于 Obsidian / Typora 浏览。"""

    lines = [
        f"# {title} — 目录",
        "",
        "- [完整文档（document.md）](document.md)",
        "",
        "## 章节列表",
        "",
    ]
    for chapter in chapters:
        pages = [b.page + 1 for b in chapter.blocks]
        page_hint = (
            f"（第 {min(pages)}–{max(pages)} 页）"
            if pages and min(pages) != max(pages)
            else (f"（第 {pages[0]} 页）" if pages else "")
        )
        link = _escape_link_target(f"chapters/{chapter.filename}")
        label = chapter.title.replace("[", "\\[").replace("]", "\\]")
        lines.append(f"{chapter.index}. [{label}]({link}){page_hint}")
    return "\n".join(lines).strip() + "\n"


def _render(block: Block, prefix: str) -> str:
    match block.kind:
        case Kind.HEADING:
            return f"{'#' * (block.level or 1)} {block.text}" if block.text else ""
        case Kind.LIST:
            return "\n".join(f"- {item}" for item in block.items)
        case Kind.EQUATION:
            if block.text:
                return block.text if block.text.startswith("$$") else f"$$\n{block.text}\n$$"
            return _image(block, prefix, "公式")
        case Kind.TABLE:
            body = block.table_html or _image(block, prefix, "表格")
            return _join(f"**{block.caption}**" if block.caption else "", body, _note(block.footnote)) if body else ""
        case Kind.IMAGE:
            image = _image(block, prefix, block.caption or "图片")
            caption = f"*{block.caption}*" if block.caption else ""
            return _join(image, caption, _note(block.footnote)) if image else ""
        case Kind.CODE:
            if not block.text:
                return ""
            fence = _code_fence(block.text)
            return _join(f"**{block.caption}**" if block.caption else "", f"{fence}\n{block.text}\n{fence}")
        case _:
            return block.text


def _code_fence(text: str) -> str:
    longest = max((len(match.group(0)) for match in _BACKTICK_RUN_RE.finditer(text)), default=0)
    return "`" * max(3, longest + 1)


def _escape_link_target(target: str) -> str:
    return target.replace(" ", "%20").replace("(", "%28").replace(")", "%29")


def _image(block: Block, prefix: str, alt: str) -> str:
    if not block.image:
        return ""
    alt = alt.replace("[", "\\[").replace("]", "\\]")
    target = _escape_link_target(f"{prefix}/{block.image}")
    return f"![{alt}]({target})"


def _note(text: str) -> str:
    return f"> {text}" if text else ""


def _join(*parts: str) -> str:
    return "\n\n".join(part for part in parts if part)
