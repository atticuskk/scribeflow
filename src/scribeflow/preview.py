"""只读前置探测（inspect）与交互式章节切分预览（preview）。

两个接口均不修改磁盘，供桌面端毫秒级查询 PDF / 续跑状态以及实时预览不同章节切分和标题覆盖效果。
"""

from __future__ import annotations

import json
from pathlib import Path
from typing import Any

from scribeflow import pdf
from scribeflow.cleaning.ai import AiSettings
from scribeflow.converter import META, CleaningSettings, is_generated_output, run_cleaning_pipeline
from scribeflow.domain import Block, Kind
from scribeflow.errors import InvalidInput
from scribeflow.structure import choose_chapter_level, split_chapters
from scribeflow.workspace import Workspace, read_blocks


def inspect_target(input_pdf: Path, output_dir: Path | None = None) -> dict[str, Any]:
    """探测 PDF 基本特征及输出位置当前状态（未转换 / 已完成 / 可续跑 / 冲突）。"""

    source = input_pdf.expanduser().resolve()
    if not source.is_file():
        raise InvalidInput(f"找不到输入文件：{source}")
    if source.suffix.lower() != ".pdf":
        raise InvalidInput(f"输入文件不是 PDF：{source.name}")

    info = pdf.probe(source)
    output = (output_dir or source.with_name(f"{source.stem}-Markdown")).expanduser().resolve()

    result: dict[str, Any] = {
        "input": str(source),
        "output": str(output),
        "page_count": info.page_count,
        "file_size": info.file_size,
        "text_ratio": info.text_ratio,
        "pdf_kind": info.pdf_kind,
        "status": "ready",
    }

    if output.exists():
        if output.is_dir() and is_generated_output(output):
            manifest_path = output / META / "manifest.json"
            result["status"] = "completed"
            if manifest_path.is_file():
                try:
                    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
                    result["existing"] = {
                        "chapters": len(manifest.get("chapters", [])),
                        "chapter_level": manifest.get("cleaning", {}).get("chapter_level"),
                        "created_at": manifest.get("created_at"),
                        "page_range": manifest.get("source", {}).get("page_range"),
                        "has_blocks": (output / META / "blocks.jsonl").is_file(),
                        "has_ai_cache": (output / META / "ai-cache.json").is_file(),
                    }
                except (OSError, json.JSONDecodeError):
                    pass
        else:
            result["status"] = "external_conflict"
        return result

    workspace = Workspace.for_output(output)
    if workspace.exists():
        job = workspace.peek()
        if job is None:
            result["status"] = "workspace_conflict"
            result["conflict_reason"] = "未完成任务记录已损坏"
            return result
        if job.input_sha256 != pdf.sha256(source):
            result["status"] = "workspace_conflict"
            result["conflict_reason"] = "输出位置存在另一个 PDF 的未完成进度"
            return result
        result["status"] = "resumable"
        result["resume"] = {
            "completed_pages": job.completed_pages,
            "target_pages": job.target_page_count,
            "completed_segments": job.completed_segments,
            "total_segments": len(job.segments),
            "start_page": job.start_page + 1,
            "end_page": job.effective_end_page,
            "last_error": job.last_error,
            "ocr": job.ocr,
        }
    return result


def preview_output(
    output_dir: Path,
    *,
    chapter_level: int | None = None,
    cross_page_merge: bool = True,
    heading_overrides: dict[str, int] | None = None,
    use_cached_ai: bool = False,
    ai_model: str | None = None,
) -> dict[str, Any]:
    """基于已保存的 OCR 块实时预览章节切分树、标题清单与清洗摘要，不写入输出目录。"""

    output = output_dir.expanduser().resolve()
    manifest_path = output / META / "manifest.json"
    blocks_path = output / META / "blocks.jsonl"
    if not (manifest_path.is_file() and blocks_path.is_file()):
        raise InvalidInput(f"不是 ScribeFlow 生成的输出目录，或缺少 OCR 块记录：{output}")

    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    raw_blocks = read_blocks(blocks_path)
    original_levels = {block.id: block.level for block in raw_blocks if block.kind is Kind.HEADING and block.level}

    prev_cleaning = manifest.get("cleaning") or {}
    ai_settings: AiSettings | None = None
    ai_cache_path = output / META / "ai-cache.json"
    if use_cached_ai and ai_cache_path.is_file():
        model_name = ai_model or (prev_cleaning.get("ai") or {}).get("model") or ""
        if model_name:
            ai_settings = AiSettings(model=model_name, api_key="cached-only")

    overrides = {
        str(k): int(v)
        for k, v in (heading_overrides or {}).items()
        if isinstance(v, int) and not isinstance(v, bool) and 1 <= v <= 6
    }

    cleaning = CleaningSettings(
        chapter_level=chapter_level,
        cross_page_merge=cross_page_merge,
        ai=ai_settings,
        heading_overrides=overrides,
    )
    blocks, audit = run_cleaning_pipeline(
        raw_blocks,
        cleaning,
        ai_cache=ai_cache_path,
        sink=None,
        cache_only_ai=True,
    )

    level_counts_int: dict[int, int] = {}
    for block in blocks:
        if block.kind is Kind.HEADING and block.level is not None:
            level_counts_int[block.level] = level_counts_int.get(block.level, 0) + 1
    level_counts = {str(level): level_counts_int[level] for level in sorted(level_counts_int)}

    auto_level = choose_chapter_level(blocks, None)
    effective_level = choose_chapter_level(blocks, chapter_level)
    chapters = split_chapters(blocks, effective_level)

    chapter_items = []
    for chapter in chapters:
        pages = [b.page + 1 for b in chapter.blocks]
        start_p = min(pages) if pages else 1
        end_p = max(pages) if pages else start_p
        char_count = sum(len(b.text) for b in chapter.blocks)
        chapter_items.append(
            {
                "index": chapter.index,
                "title": chapter.title,
                "filename": chapter.filename,
                "start_page": start_p,
                "end_page": end_p,
                "block_count": len(chapter.blocks),
                "char_count": char_count,
                "excerpt": _chapter_excerpt(chapter.blocks),
            }
        )

    heading_items = [
        {
            "id": block.id,
            "page": block.page + 1,
            "level": block.level,
            "original_level": original_levels.get(block.id, block.level),
            "text": block.text,
            "is_split_point": effective_level is not None and block.level == effective_level,
        }
        for block in blocks
        if block.kind is Kind.HEADING and block.level is not None
    ]

    audit_samples = [
        {
            "action": entry.action,
            "origin": entry.origin.value,
            "pages": [p + 1 for p in entry.pages],
            "reason": entry.reason,
            "detail": entry.detail,
            "preview": " / ".join(text[:50] for text in entry.original if text)[:120],
        }
        for entry in audit.applied[:30]
    ]

    saved_overrides = prev_cleaning.get("heading_overrides") or {}
    return {
        "output": str(output),
        "document": str(output / "document.md"),
        "source_path": str(manifest.get("source", {}).get("path", "")),
        "page_count": int(manifest.get("source", {}).get("page_count", 0)),
        "level_counts": level_counts,
        "auto_level": auto_level,
        "effective_level": effective_level,
        "chapters": chapter_items,
        "headings": heading_items,
        "stats": {
            "ocr_blocks": len(raw_blocks),
            "output_blocks": len(blocks),
            "dropped": audit.count("drop"),
            "merged": audit.count("merge"),
            "levels_changed": audit.count("set_level"),
            "user_overrides": len(overrides),
        },
        "audit_samples": audit_samples,
        "has_ai_cache": ai_cache_path.is_file(),
        "saved_cleaning": {
            "chapter_level": prev_cleaning.get("chapter_level"),
            "chapter_level_requested": prev_cleaning.get("chapter_level_requested"),
            "cross_page_merge": bool(prev_cleaning.get("cross_page_merge", True)),
            "ai_model": (prev_cleaning.get("ai") or {}).get("model"),
            "heading_overrides": {str(k): int(v) for k, v in saved_overrides.items()},
        },
    }


def _chapter_excerpt(blocks: tuple[Block, ...], limit: int = 110) -> str:
    for block in blocks:
        if block.kind is Kind.PARAGRAPH and block.text.strip():
            text = " ".join(block.text.split())
            return text[:limit] + ("…" if len(text) > limit else "")
    return ""
