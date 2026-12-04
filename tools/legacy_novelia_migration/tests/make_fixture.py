#!/usr/bin/env python3
"""Generate the fictional .jfzbackup fixture used by the Dart import test.

Run from the repository root:
    python3 tools/legacy_novelia_migration/tests/make_fixture.py
"""
from __future__ import annotations

import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

import build_backup as bb  # noqa: E402

FIXED_US = 1_789_683_060_000_000
OUT = ROOT.parents[1] / "app" / "test" / "fixtures" / "legacy_download_migration.jfzbackup"


def row(
    novel_id: str,
    title: str,
    *,
    japanese: str = "",
    author: str = "",
    state: str = "unknown",
    chapters: int | None = None,
    words: int | None = None,
    tags: list[str] | None = None,
    synopsis: str = "",
) -> dict:
    return {
        "novel_id": novel_id,
        "provider": novel_id.split("/", 1)[0],
        "legacy_title": title,
        "chinese_title": title,
        "japanese_title": japanese,
        "author": author,
        "publication_state": state,
        "total_chapters": chapters,
        "word_count": words,
        "updated_at_us": FIXED_US,
        "tags": tags or [],
        "synopsis": synopsis,
        "points": 1,
        "views": 2,
    }


ROWS = [
    row(
        "kakuyomu/9000000000000000001",
        "同名测试书",
        japanese="同名テスト本・甲",
        author="作者甲",
        state="ongoing",
        chapters=3,
        words=1000,
        tags=["R18", "测试"],
        synopsis="第一本同名测试书。",
    ),
    row(
        "syosetu/n9999zz",
        "同名测试书",
        japanese="同名テスト本・乙",
        author="作者乙",
        state="completed",
        chapters=4,
        words=2000,
        tags=["测试"],
        synopsis="第二本同名测试书。",
    ),
    # Deliberately has no detail-page metadata: synopsis is empty and the
    # title is the only displayable field.
    row("hameln/900001", "无详情缓存书", chapters=10, words=None, tags=[], synopsis=""),
    # Cached metadata only, no download intent: must stay out of the Library
    # download shelf while remaining a cached novel.
    row(
        "syosetu/n9999aa",
        "只自动缓存书",
        japanese="自動キャッシュだけの本",
        author="作者丙",
        state="ongoing",
        chapters=2,
        words=300,
        tags=["测试"],
        synopsis="仅自动缓存。",
    ),
    row(
        "syosetu/n9999bb",
        "部分缓存书",
        japanese="部分キャッシュの本",
        author="作者丁",
        state="ongoing",
        chapters=10,
        words=800,
        tags=["测试"],
        synopsis="旧缓存只完成部分章节。",
    ),
    row(
        "pixiv/900002",
        "另一来源书",
        japanese="別ソースの本",
        author="作者戊",
        state="shortStory",
        chapters=5,
        words=500,
        tags=["测试"],
        synopsis="另一个来源。",
    ),
]

WANTED_INTENTS = {
    "kakuyomu/9000000000000000001",
    "syosetu/n9999zz",
    "hameln/900001",
    "syosetu/n9999bb",
    "pixiv/900002",
}


def main() -> None:
    novels = [bb.build_novel_row(item, FIXED_US) for item in ROWS]
    intents = [
        bb.build_intent(item["novel_id"], "sakura", FIXED_US)
        for item in ROWS
        if item["novel_id"] in WANTED_INTENTS
    ]
    bb.validate_rows(novels, intents)
    OUT.parent.mkdir(parents=True, exist_ok=True)
    bb.write_backup(OUT, novels, intents)
    print(f"wrote {OUT} ({OUT.stat().st_size} bytes)")


if __name__ == "__main__":
    main()
