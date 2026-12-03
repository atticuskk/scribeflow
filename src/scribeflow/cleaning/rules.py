"""确定性清洗规则。每条规则只“提议”操作，由 apply_operations 统一执行。"""

from __future__ import annotations

import re
from collections.abc import Sequence
from itertools import pairwise
from typing import Protocol

from scribeflow.cleaning.operations import Drop, Merge, Operation, SetLevel
from scribeflow.domain import Block, Kind


class Rule(Protocol):
    name: str

    def propose(self, blocks: Sequence[Block]) -> list[Operation]: ...


SENTENCE_END_RE = re.compile(r"[。！？.!?；;：:）)\]】”’\"'…]$")
TOP_MARGIN_MAX_Y = 110.0
BOTTOM_MARGIN_MIN_Y = 890.0


def _margin_band(block: Block) -> str | None:
    if block.bbox is None:
        return None
    if block.bbox[3] <= TOP_MARGIN_MAX_Y:
        return "top"
    if block.bbox[1] >= BOTTOM_MARGIN_MIN_Y:
        return "bottom"
    return None


class DropMarginals:
    """删除 MinerU 标记为页眉、页脚、页码的块。"""

    name = "marginals"

    def propose(self, blocks: Sequence[Block]) -> list[Operation]:
        return [
            Drop(block.id, f"MinerU 标记为 {block.source_type or 'marginal'}")
            for block in blocks
            if block.kind is Kind.MARGINAL
        ]


class DropPageNumbers:
    """删除内容只有页码的正文块，如“第 3 页”“- 3 -”“3/120”，以及位于页眉/页脚边缘的独立数字或罗马页码。"""

    name = "page_numbers"
    pattern = re.compile(
        r"^\s*(?:第\s*\d{1,4}\s*页|Page\s+\d{1,4}|[-—–]\s*\d{1,4}\s*[-—–]|\d{1,4}\s*/\s*\d{1,4})\s*$",
        re.IGNORECASE,
    )
    bare_pattern = re.compile(r"^\s*(?:\d{1,4}|[ivxlcdm]{1,6})\s*$", re.IGNORECASE)

    def propose(self, blocks: Sequence[Block]) -> list[Operation]:
        operations: list[Operation] = []
        for block in blocks:
            if block.kind is not Kind.PARAGRAPH:
                continue
            if self.pattern.fullmatch(block.text):
                operations.append(Drop(block.id, "规则识别为独立页码"))
            elif _margin_band(block) is not None and self.bare_pattern.fullmatch(block.text):
                operations.append(Drop(block.id, "规则识别为页边独立页码"))
        return operations


class DropRepeatedMarginals:
    """删除位于页眉/页脚边缘区域、且在至少 3 页上完全重复出现的短文本（兜底 MinerU 漏标页眉/页脚）。"""

    name = "repeated_marginals"
    min_pages = 3
    max_length = 60

    def propose(self, blocks: Sequence[Block]) -> list[Operation]:
        grouped: dict[tuple[str, str], list[Block]] = {}
        for block in blocks:
            if block.kind is not Kind.PARAGRAPH:
                continue
            band = _margin_band(block)
            if band is None:
                continue
            normalized = " ".join(block.text.split())
            if not normalized or len(normalized) > self.max_length:
                continue
            grouped.setdefault((band, normalized), []).append(block)

        operations: list[Operation] = []
        for (band, _), members in grouped.items():
            if len({b.page for b in members}) < self.min_pages:
                continue
            label = "页眉" if band == "top" else "页脚"
            for block in members:
                operations.append(Drop(block.id, f"规则识别为跨页重复{label}"))
        return operations


class DropAdvertisements:
    """删除以明确广告词开头或带导流特征的短块，尽量避免误删教材中解释“广告/商业合作”的正文。"""

    name = "advertisements"
    max_length = 160
    strong_pattern = re.compile(
        r"(?:^|\s)(?:ADVERTISEMENT|赞助内容|扫码关注|点击购买|关注公众号|长按二维码)(?:\s|[:：]|$)",
        re.IGNORECASE,
    )
    soft_pattern = re.compile(r"(?:^|\s)(?:广告|推广|商业合作)(?:\s|[:：]|$)")
    cta_pattern = re.compile(
        r"(?:扫码|关注|微信|公众号|购买|优惠|领取|链接|联系|电话|客服|下单|二维码|http|www\.)",
        re.IGNORECASE,
    )
    standalone_words = frozenset({"广告", "推广", "商业合作"})

    def propose(self, blocks: Sequence[Block]) -> list[Operation]:
        operations: list[Operation] = []
        for block in blocks:
            if block.kind is not Kind.PARAGRAPH or len(block.text) > self.max_length:
                continue
            text = block.text.strip()
            if self.strong_pattern.search(text) or (
                self.soft_pattern.search(text) and (text in self.standalone_words or self.cta_pattern.search(text))
            ):
                operations.append(Drop(block.id, "规则识别为广告或推广文字"))
        return operations


def _continues(previous: Block, following: Block, starts: re.Pattern[str]) -> bool:
    return (
        previous.kind is Kind.PARAGRAPH
        and following.kind is Kind.PARAGRAPH
        and bool(previous.text)
        and bool(following.text)
        and not SENTENCE_END_RE.search(previous.text)
        and starts.match(following.text) is not None
    )


class MergeEnglishContinuations:
    """合并英文小写续行和连字符断词，连续多行会合并为一组。"""

    name = "english_continuations"
    lowercase_start = re.compile(r"^[a-z]")

    def propose(self, blocks: Sequence[Block]) -> list[Operation]:
        groups: list[list[str]] = []
        for previous, following in pairwise(blocks):
            if not _continues(previous, following, self.lowercase_start):
                continue
            if groups and groups[-1][-1] == previous.id:
                groups[-1].append(following.id)
            else:
                groups.append([previous.id, following.id])
        return [Merge(tuple(group), "英文小写续行或连字符断词") for group in groups]


class MergeCrossPageSentences:
    """合并被分页截断的中文句子（支持连续跨多页链式合并）。

    条件同时满足才合并：前一块是某页最后一个块、后一块是下一页第一个块，
    两者都是正文且至少一侧含汉字；前一块不以句末标点结束，
    后一块以汉字、数字、字母或开引号/书名号开头；有坐标时前一块位于页面下部、后一块位于页面上部。
    """

    name = "cross_page_sentences"
    previous_end = re.compile(r"[㐀-鿿豈-﫿，、0-9A-Za-z《（“‘—]$")
    following_start = re.compile(r"^[㐀-鿿豈-﫿0-9A-Za-z《（“‘]")
    cjk_re = re.compile(r"[㐀-鿿豈-﫿]")
    lower_half = 500.0

    def propose(self, blocks: Sequence[Block]) -> list[Operation]:
        groups: list[list[str]] = []
        for previous, following in pairwise(blocks):
            if following.page != previous.page + 1:
                continue
            if not _continues(previous, following, self.following_start):
                continue
            if not self.previous_end.search(previous.text):
                continue
            if not (self.cjk_re.search(previous.text) or self.cjk_re.search(following.text)):
                continue
            if previous.bbox and previous.bbox[3] < self.lower_half:
                continue
            if following.bbox and following.bbox[1] > self.lower_half:
                continue
            if groups and groups[-1][-1] == previous.id:
                groups[-1].append(following.id)
            else:
                groups.append([previous.id, following.id])
        return [Merge(tuple(group), "分页截断的中文句子") for group in groups]


class NormalizeHeadingLevels:
    """根据中英文书籍常见编号模式归一化已有标题的层级（不改写正文，也不改动已有清晰层级的文档）。"""

    name = "heading_levels"
    _CN_NUM = r"[一二三四五六七八九十百千万零〇0-9]+"
    _PATTERNS: tuple[tuple[int, re.Pattern[str]], ...] = (
        (
            1,
            re.compile(
                rf"^(?:第\s*{_CN_NUM}\s*[编部篇卷]|(?:PART|BOOK)\s+(?:[IVXLC]+|\d+))(?:\s|[:：、.．—-]|$)",
                re.IGNORECASE,
            ),
        ),
        (
            2,
            re.compile(
                rf"^(?:第\s*{_CN_NUM}\s*章|CHAPTER\s+(?:[IVXLC]+|\d+))(?:\s|[:：、.．—-]|$)",
                re.IGNORECASE,
            ),
        ),
        (
            3,
            re.compile(
                rf"^(?:第\s*{_CN_NUM}\s*节|SECTION\s+(?:\d+(?:\.\d+)*|[IVXLC]+))(?:\s|[:：、.．—-]|$)",
                re.IGNORECASE,
            ),
        ),
        (
            4,
            re.compile(r"^(?:[一二三四五六七八九十百]+[、.．]\s*\S|\d+\.\d+(?!\.\d)(?:\s|、|$))"),
        ),
        (
            5,
            re.compile(r"^(?:[（(][一二三四五六七八九十百]+[)）]\s*\S|\d+\.\d+\.\d+(?!\.\d)(?:\s|、|$))"),
        ),
    )

    def _classify(self, text: str) -> int | None:
        cleaned = text.strip()
        for rank, pattern in self._PATTERNS:
            if pattern.match(cleaned):
                return rank
        return None

    def propose(self, blocks: Sequence[Block]) -> list[Operation]:
        matched: list[tuple[Block, int]] = []
        for block in blocks:
            if block.kind is not Kind.HEADING or block.level is None:
                continue
            rank = self._classify(block.text)
            if rank is not None:
                matched.append((block, rank))

        present_ranks = sorted({rank for _, rank in matched})
        if len(matched) < 2 or len(present_ranks) < 2:
            return []

        # 若每个结构层级已有唯一且严格递增的现有级别（如 书名 H1 / 章 H2 / 节 H3），保持现状不强行覆盖
        rank_existing_levels: dict[int, set[int]] = {rank: set() for rank in present_ranks}
        for block, rank in matched:
            assert block.level is not None
            rank_existing_levels[rank].add(block.level)
        if all(len(levels) == 1 for levels in rank_existing_levels.values()):
            ordered_levels = [next(iter(rank_existing_levels[rank])) for rank in present_ranks]
            if ordered_levels == sorted(set(ordered_levels)):
                return []

        target_for_rank = {rank: min(6, index) for index, rank in enumerate(present_ranks, start=1)}
        operations: list[Operation] = []
        for block, rank in matched:
            target = target_for_rank[rank]
            if block.level != target:
                operations.append(SetLevel(block.id, target, "规则按书籍编号结构推断标题层级"))
        return operations


def default_rules(*, cross_page_merge: bool = True, heading_normalize: bool = True) -> list[Rule]:
    rules: list[Rule] = [
        DropMarginals(),
        DropPageNumbers(),
        DropRepeatedMarginals(),
        DropAdvertisements(),
        MergeEnglishContinuations(),
    ]
    if cross_page_merge:
        rules.append(MergeCrossPageSentences())
    if heading_normalize:
        rules.append(NormalizeHeadingLevels())
    return rules
