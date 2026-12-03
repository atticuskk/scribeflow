from __future__ import annotations

from scribeflow.cleaning.operations import Audit
from scribeflow.cleaning.pipeline import run_rules
from scribeflow.cleaning.rules import (
    DropAdvertisements,
    DropPageNumbers,
    DropRepeatedMarginals,
    MergeCrossPageSentences,
    MergeEnglishContinuations,
    NormalizeHeadingLevels,
    default_rules,
)
from scribeflow.domain import Block, Kind


def para(block_id: str, text: str, page: int = 0, bbox: tuple[float, float, float, float] | None = None) -> Block:
    return Block(block_id, Kind.PARAGRAPH, page, text=text, bbox=bbox)


def test_marginals_page_numbers_and_ads_are_dropped() -> None:
    blocks = [
        Block("m", Kind.MARGINAL, 0, text="书名页眉", source_type="header"),
        para("n", "- 12 -"),
        para("ad", "广告：扫码关注"),
        para("body", "正文中提到推广普通话，不是广告。"),
    ]
    audit = Audit()
    result = run_rules(blocks, default_rules(), audit)
    assert [b.id for b in result] == ["body"]
    assert [e.reason for e in audit.applied] == [
        "MinerU 标记为 header",
        "规则识别为独立页码",
        "规则识别为广告或推广文字",
    ]


def test_page_number_patterns() -> None:
    rule = DropPageNumbers()
    texts = ["第 3 页", "Page 12", "— 7 —", "3/120", "第三章", "2024 年"]
    dropped = {op.block_id for op in rule.propose([para(str(i), t) for i, t in enumerate(texts)])}  # type: ignore[union-attr]
    assert dropped == {"0", "1", "2", "3"}


def test_long_text_with_ad_word_is_kept() -> None:
    assert DropAdvertisements().propose([para("a", "广告 " + "正文" * 100)]) == []


def test_english_continuations_chain() -> None:
    blocks = [
        para("a", "The principle re-"),
        para("b", "quires parties to act"),
        para("c", "honestly."),
        para("d", "next"),
    ]
    audit = Audit()
    result = run_rules(blocks, [MergeEnglishContinuations()], audit)
    assert [b.text for b in result] == ["The principle requires parties to act honestly.", "next"]


def test_cross_page_sentence_merge() -> None:
    blocks = [
        para("a", "按照自己的意思设立、变更、终止民事", page=0, bbox=(60, 700, 540, 780)),
        para("b", "法律关系。", page=1, bbox=(60, 60, 540, 80)),
    ]
    audit = Audit()
    result = run_rules(blocks, [MergeCrossPageSentences()], audit)
    assert [b.text for b in result] == ["按照自己的意思设立、变更、终止民事法律关系。"]
    assert audit.applied[0].pages == (0, 1)


def test_cross_page_merge_requires_page_boundary_and_open_sentence() -> None:
    rule = MergeCrossPageSentences()
    same_page = [para("a", "没有结束", 0), para("b", "继续", 0)]
    closed = [para("a", "已经结束。", 0), para("b", "新段落", 1)]
    top_of_page = [para("a", "位于页面上方", 0, (60, 100, 540, 150)), para("b", "继续", 1)]
    assert rule.propose(same_page) == []
    assert rule.propose(closed) == []
    assert rule.propose(top_of_page) == []


def test_cross_page_merge_can_be_disabled() -> None:
    assert not any(isinstance(rule, MergeCrossPageSentences) for rule in default_rules(cross_page_merge=False))


def test_margin_bare_page_numbers_and_repeated_headers() -> None:
    blocks = [
        para("h1", "民法总论", page=0, bbox=(60, 20, 300, 45)),
        para("body1", "12", page=0, bbox=(60, 300, 100, 330)),  # 正文区数字不应删除
        para("p1", "12", page=0, bbox=(280, 910, 320, 940)),  # 页底纯数字页码
        para("h2", "民法总论", page=1, bbox=(60, 22, 300, 46)),
        para("p2", "iv", page=1, bbox=(280, 30, 320, 55)),  # 页顶罗马页码
        para("h3", "民法总论", page=2, bbox=(60, 21, 300, 45)),
        para("once", "只出现两次", page=0, bbox=(60, 20, 200, 40)),
        para("twice", "只出现两次", page=1, bbox=(60, 20, 200, 40)),
    ]
    audit = Audit()
    result = run_rules(blocks, [DropPageNumbers(), DropRepeatedMarginals()], audit)
    assert [b.id for b in result] == ["body1", "once", "twice"]


def test_advertisements_keeps_textbook_definition() -> None:
    definition = para("def", "广告：指商品经营者或者服务提供者承担费用介绍商品或服务的活动。")
    promo = para("promo", "商业合作：请加微信联系客服获取报价")
    standalone = para("solo", "广告")
    ops = DropAdvertisements().propose([definition, promo, standalone])
    assert {op.block_id for op in ops} == {"promo", "solo"}  # type: ignore[union-attr]


def test_cross_page_sentence_chains_across_three_pages_and_symbols() -> None:
    blocks = [
        para("a", "根据《", page=0, bbox=(60, 720, 540, 790)),
        para("b", "民法典》第 2024", page=1, bbox=(60, 60, 540, 780)),
        para("c", "条之规定执行。", page=2, bbox=(60, 60, 540, 110)),
    ]
    audit = Audit()
    result = run_rules(blocks, [MergeCrossPageSentences()], audit)
    assert len(result) == 1
    assert result[0].text == "根据《民法典》第 2024 条之规定执行。"
    assert audit.rejected == []


def test_normalize_heading_levels_fixes_flat_book_and_preserves_clean_hierarchy() -> None:
    flat_book = [
        Block("b1", Kind.HEADING, 0, text="第一编 总论", level=1),
        Block("b2", Kind.HEADING, 1, text="第一章 民法概述", level=1),
        Block("b3", Kind.HEADING, 2, text="第一节 民法的概念", level=1),
        Block("b4", Kind.HEADING, 2, text="一、民法的含义", level=1),
        Block("b5", Kind.HEADING, 3, text="（一）形式民法", level=1),
    ]
    audit = Audit()
    normalized = run_rules(flat_book, [NormalizeHeadingLevels()], audit)
    assert [b.level for b in normalized] == [1, 2, 3, 4, 5]

    already_clean = [
        Block("t", Kind.HEADING, 0, text="民法学", level=1),
        Block("c1", Kind.HEADING, 1, text="第一章 民法概述", level=2),
        Block("s1", Kind.HEADING, 2, text="第一节 民法的概念", level=3),
    ]
    assert NormalizeHeadingLevels().propose(already_clean) == []
    assert not any(isinstance(rule, NormalizeHeadingLevels) for rule in default_rules(heading_normalize=False))
