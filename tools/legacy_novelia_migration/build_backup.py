#!/usr/bin/env python3
"""Convert a legacy Novelia cached-book extraction into review files and a
JFZ Reader ``.jfzbackup``.

The extraction JSON is produced by ``extract_cached_books.py``. This script
only reads that JSON; it never talks to the phone and never modifies the
legacy app. Titles are labels only: every merge key is the old app's
``provider/novelId`` string, which is also the current JFZ Reader stable ID.
"""
from __future__ import annotations

import argparse
import csv
import gzip
import hashlib
import json
import re
import sys
from datetime import datetime, timedelta, timezone
from pathlib import Path

BACKUP_FORMAT = "jfz-reader-backup"
BACKUP_VERSION = 3
TABLE_NAMES = [
    "cached_novels",
    "cached_toc_sections",
    "cached_toc_chapters",
    "reading_progress",
    "bookmarks",
    "app_settings",
    "recent_searches",
    "download_intents",
    "cached_chapter_payloads",
    "offline_chapter_copies",
]
CACHED_NOVEL_COLUMNS = [
    "id",
    "chinese_title",
    "japanese_title",
    "author",
    "content_source",
    "publication_state",
    "chapter_count",
    "word_count",
    "updated_at_us",
    "tags_json",
    "coverage_json",
    "synopsis",
    "points",
    "views",
    "original_url",
    "fetched_at_us",
    "record_revision",
    "etag",
]
INTENT_COLUMNS = [
    "id",
    "novel_id",
    "intent_kind",
    "chapter_id",
    "translation_source",
    "created_at_us",
    "enabled",
]
SUPPORTED_PROVIDERS = {
    "kakuyomu",
    "syosetu",
    "novelup",
    "hameln",
    "pixiv",
    "alphapolis",
}
SOURCE_NAMES = {"sakura", "gpt", "youdao"}
STATE_NAMES = {
    "连载中": "ongoing",
    "連載中": "ongoing",
    "已完结": "completed",
    "已完結": "completed",
    "完結": "completed",
    "完结": "completed",
    "短篇": "shortStory",
    "短編": "shortStory",
}
TIME_ZONE = timezone(timedelta(hours=8))
TITLE_STOPWORDS = {
    "文库版",
    "文庫版",
    "展开",
    "收起",
    "评论",
    "暂无评论",
    "发表评论",
    "收藏",
    "目录",
    "開始閱讀",
    "开始阅读",
}


class ConversionError(Exception):
    pass


def now_us() -> int:
    return int(datetime.now(timezone.utc).timestamp() * 1_000_000)


def parse_int(text: str) -> int | None:
    digits = re.sub(r"[^\d]", "", text)
    return int(digits) if digits else None


def parse_updated_us(text: str) -> int | None:
    match = re.search(r"最新更新:\s*(\d{4}-\d{2}-\d{2} \d{2}:\d{2})", text)
    if not match:
        return None
    local = datetime.strptime(match.group(1), "%Y-%m-%d %H:%M").replace(
        tzinfo=TIME_ZONE
    )
    return int(local.timestamp() * 1_000_000)


def split_legacy_row(lines: list[str]) -> dict:
    if not lines:
        return {
            "legacy_title": "",
            "percent": None,
            "cached_chapters": None,
            "total_chapters": None,
            "last_cached_at": None,
        }
    head = lines[0].strip()
    percent = None
    match = re.match(r"^(\d+)%,\s*(.*)$", head)
    if match:
        percent = int(match.group(1))
        head = match.group(2).strip()
    done = total = None
    for line in lines[1:]:
        match = re.search(r"缓存章节:\s*(\d+)(?:\s*/\s*(\d+))?", line)
        if match:
            done = int(match.group(1))
            total = int(match.group(2)) if match.group(2) else None
            break
    last_cached_at = None
    for line in reversed(lines[1:]):
        match = re.match(r"^(\d{4}-\d{2}-\d{2} \d{2}:\d{2})$", line.strip())
        if match:
            last_cached_at = line.strip()
            break
    return {
        "legacy_title": head,
        "percent": percent,
        "cached_chapters": done,
        "total_chapters": total,
        "last_cached_at": last_cached_at,
    }


def split_header(header: list[str], fallback_title: str) -> tuple[str, str, str]:
    items = [item.strip() for item in header if item.strip() and item not in TITLE_STOPWORDS]
    if not items:
        return fallback_title, "", ""
    if len(items) >= 3:
        return items[0], items[1], items[2]
    if len(items) == 2:
        chinese, second = items
        # A missing author is common on sparse detail pages; a missing Japanese
        # title is less common. Prefer the author interpretation unless the
        # second line is clearly Japanese prose.
        if re.search(r"[\u3040-\u30ff]", second) and not re.search(
            r"[\u3040-\u30ff]", chinese
        ):
            return chinese, second, ""
        if len(second) > 40 and not re.search(r"[、,，]", second):
            return chinese, second, ""
        return chinese, "", second
    return items[0], "", ""


def parse_detail(detail_desc: list[str], fallback_title: str) -> dict:
    result = {
        "chinese_title": fallback_title,
        "japanese_title": "",
        "author": "",
        "publication_state": "unknown",
        "points": None,
        "views": None,
        "word_count": None,
        "updated_at_us": None,
        "tags": [],
        "synopsis": "",
        "detail_available": False,
    }
    if "小说详情" not in detail_desc:
        return result
    result["detail_available"] = True
    start = detail_desc.index("小说详情") + 1
    try:
        stat = detail_desc.index("状态", start)
    except ValueError:
        stat = None
    if stat is None:
        return result

    header = detail_desc[start:stat]
    chinese, japanese, author = split_header(header, fallback_title)
    result["chinese_title"] = chinese or fallback_title
    result["japanese_title"] = japanese
    result["author"] = author

    end = len(detail_desc)
    for index in range(stat + 1, len(detail_desc)):
        if detail_desc[index].startswith("最新更新:") or detail_desc[index] == "简介":
            end = index
            break
    values = [
        item for item in detail_desc[stat:end] if item.strip() and item not in TITLE_STOPWORDS
    ]
    state_raw = None
    numbers: list[int | None] = []
    for item in values:
        if item in STATE_NAMES and state_raw is None:
            state_raw = item
            continue
        if re.fullmatch(r"[\d,]+", item):
            numbers.append(int(item.replace(",", "")))
        elif item in {"-", "—", "N/A", "暂无"}:
            numbers.append(None)
    if state_raw is not None:
        result["publication_state"] = STATE_NAMES[state_raw]
    padded = (numbers + [None, None, None])[:3]
    result["points"], result["views"], result["word_count"] = padded

    result["updated_at_us"] = parse_updated_us(" ".join(detail_desc))

    try:
        intro = detail_desc.index("简介")
    except ValueError:
        intro = None
    if intro is not None:
        update_index = next(
            (
                index
                for index, item in enumerate(detail_desc)
                if item.startswith("最新更新:")
            ),
            stat,
        )
        tags: list[str] = []
        for item in detail_desc[update_index + 1 : intro]:
            if item in {"文库版", "文庫版"} or item.startswith("展开更多标签"):
                continue
            if item.strip():
                tags.append(item.strip())
        result["tags"] = list(dict.fromkeys(tags))
        synopsis_parts: list[str] = []
        for item in detail_desc[intro + 1 :]:
            if item in TITLE_STOPWORDS:
                break
            if item.strip():
                synopsis_parts.append(item.strip())
        result["synopsis"] = "\n".join(synopsis_parts).strip()
    return result


def is_complete(row: dict) -> bool:
    total = row.get("total_chapters")
    done = row.get("cached_chapters")
    if total is not None and done is not None:
        return total > 0 and done >= total
    return row.get("percent") == 100


def valid_novel_id(raw: str | None) -> tuple[str, str] | None:
    if not raw or "/" not in raw:
        return None
    provider, novel = raw.split("/", 1)
    if not provider or not novel or "/" in novel:
        return None
    if provider not in SUPPORTED_PROVIDERS:
        return None
    return provider, novel


def collect_rows(extraction: dict) -> tuple[list[dict], list[dict]]:
    """Return stable-id rows and rows whose id could not be read."""
    records = extraction.get("records") or {}
    rows: list[dict] = []
    failures: list[dict] = []
    seen_ids: set[str] = set()
    row_order = extraction.get("row_order") or []
    rows_seen = extraction.get("rows_seen") or {}

    ordered_keys = list(row_order)
    for key in rows_seen:
        if key not in ordered_keys:
            ordered_keys.append(key)

    for key in ordered_keys:
        novel_id = rows_seen.get(key)
        legacy = split_legacy_row(key.splitlines())
        record = records.get(novel_id or "") if novel_id else None
        if record is not None:
            legacy["legacy_title"] = record.get("legacy_title") or legacy["legacy_title"]
            if record.get("legacy_row"):
                legacy.update(split_legacy_row(record["legacy_row"]))
        detail = parse_detail(
            (record or {}).get("detail_desc") or [], legacy["legacy_title"]
        )
        legacy_status = (record or {}).get("legacy_status")
        if legacy_status in {"failed", "error"}:
            failures.append(
                {
                    **legacy,
                    "novel_id": novel_id,
                    "reason": "旧下载任务失败或中断，需人工确认",
                }
            )
            continue
        if not novel_id:
            failures.append(
                {
                    **legacy,
                    "novel_id": None,
                    "reason": "未能从旧 APP 日志读取 novel ID",
                }
            )
            continue
        parsed = valid_novel_id(novel_id)
        if parsed is None:
            failures.append(
                {
                    **legacy,
                    "novel_id": novel_id,
                    "reason": "不支持的来源或 ID 格式",
                }
            )
            continue
        if novel_id in seen_ids:
            failures.append(
                {
                    **legacy,
                    "novel_id": novel_id,
                    "reason": "重复的 novel ID（列表滚动重叠）",
                }
            )
            continue
        seen_ids.add(novel_id)
        provider, _ = parsed
        rows.append(
            {
                "novel_id": novel_id,
                "provider": provider,
                **legacy,
                **detail,
            }
        )
    return rows, failures


def build_novel_row(row: dict, fetched_at_us: int) -> dict:
    return {
        "id": row["novel_id"],
        "chinese_title": row["chinese_title"] or row["legacy_title"] or row["novel_id"],
        "japanese_title": row["japanese_title"],
        "author": row["author"],
        "content_source": row["provider"],
        "publication_state": row["publication_state"],
        "chapter_count": row["total_chapters"],
        "word_count": row["word_count"],
        "updated_at_us": row["updated_at_us"],
        "tags_json": json.dumps(row["tags"], ensure_ascii=False),
        "coverage_json": "[]",
        "synopsis": row["synopsis"],
        "points": row["points"],
        "views": row["views"],
        "original_url": None,
        "fetched_at_us": fetched_at_us,
        "record_revision": None,
        "etag": None,
    }


def build_intent(novel_id: str, source: str, created_at_us: int) -> dict:
    digest = hashlib.sha256(novel_id.encode("utf-8")).hexdigest()[:16]
    return {
        "id": f"legacy-{digest}",
        "novel_id": novel_id,
        "intent_kind": "novel",
        "chapter_id": None,
        "translation_source": source,
        "created_at_us": created_at_us,
        "enabled": 0,
    }


def validate_rows(novels: list[dict], intents: list[dict]) -> None:
    for row in novels:
        if set(row) != set(CACHED_NOVEL_COLUMNS):
            raise ConversionError(f"cached_novels columns mismatch: {row['id']}")
        for key, value in row.items():
            if value is not None and not isinstance(value, (str, int)):
                raise ConversionError(f"invalid value for {row['id']}.{key}: {value!r}")
        json.loads(row["tags_json"])
        json.loads(row["coverage_json"])
    for row in intents:
        if set(row) != set(INTENT_COLUMNS):
            raise ConversionError(f"download_intents columns mismatch: {row['id']}")
        if row["intent_kind"] == "novel" and row["chapter_id"] is not None:
            raise ConversionError(f"novel intent with chapter: {row['id']}")
        if row["translation_source"] not in SOURCE_NAMES:
            raise ConversionError(f"bad translation source: {row['translation_source']}")


def write_backup(path: Path, novels: list[dict], intents: list[dict]) -> None:
    tables = {name: [] for name in TABLE_NAMES}
    tables["cached_novels"] = novels
    tables["download_intents"] = intents
    payload = {
        "format": BACKUP_FORMAT,
        "version": BACKUP_VERSION,
        "createdAt": datetime.now(timezone.utc).isoformat().replace("+00:00", "Z"),
        "includesContent": False,
        "tables": tables,
        "wenku": [],
    }
    raw = json.dumps(payload, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
    if len(raw) > 128 * 1024 * 1024:
        raise ConversionError("backup exceeds 128 MiB")
    path.write_bytes(gzip.compress(raw, mtime=0))


def write_csv(path: Path, rows: list[dict]) -> None:
    columns = [
        "novel_id",
        "provider",
        "legacy_title",
        "chinese_title",
        "japanese_title",
        "author",
        "publication_state",
        "cached_chapters",
        "total_chapters",
        "percent",
        "complete",
        "last_cached_at",
        "detail_available",
        "notes",
    ]
    with path.open("w", newline="", encoding="utf-8-sig") as handle:
        writer = csv.DictWriter(handle, fieldnames=columns, extrasaction="ignore")
        writer.writeheader()
        for row in rows:
            notes = []
            if not row.get("detail_available"):
                notes.append("无详情页数据")
            if row.get("total_chapters") is None:
                notes.append("章节总数未知")
            if row.get("provider") not in SUPPORTED_PROVIDERS:
                notes.append("来源不支持")
            writer.writerow(
                {
                    **row,
                    "percent": "" if row.get("percent") is None else f"{row['percent']}%",
                    "complete": "yes" if is_complete(row) else "no",
                    "detail_available": "yes" if row.get("detail_available") else "no",
                    "notes": "; ".join(notes),
                }
            )


def write_candidates(path: Path, rows: list[dict], failures: list[dict]) -> None:
    with path.open("w", newline="", encoding="utf-8-sig") as handle:
        writer = csv.writer(handle)
        writer.writerow(
            [
                "novel_id",
                "provider",
                "legacy_title",
                "cached_chapters",
                "total_chapters",
                "percent",
                "reason",
            ]
        )
        for row in failures:
            writer.writerow(
                [
                    row.get("novel_id") or "",
                    "",
                    row.get("legacy_title", ""),
                    "" if row.get("cached_chapters") is None else row["cached_chapters"],
                    "" if row.get("total_chapters") is None else row["total_chapters"],
                    "" if row.get("percent") is None else row["percent"],
                    row.get("reason", "未确认"),
                ]
            )
        for row in rows:
            writer.writerow(
                [
                    row["novel_id"],
                    row["provider"],
                    row["legacy_title"],
                    "" if row["cached_chapters"] is None else row["cached_chapters"],
                    "" if row["total_chapters"] is None else row["total_chapters"],
                    "" if row["percent"] is None else row["percent"],
                    row.get("exclude_reason", "未纳入本次备份"),
                ]
            )



def write_partial(path: Path, rows: list[dict], selected_ids: set[str]) -> None:
    with path.open("w", newline="", encoding="utf-8-sig") as handle:
        writer = csv.writer(handle)
        writer.writerow(
            [
                "novel_id",
                "provider",
                "legacy_title",
                "cached_chapters",
                "total_chapters",
                "percent",
                "last_cached_at",
                "included",
                "note",
            ]
        )
        for row in rows:
            if is_complete(row):
                continue
            included = row["novel_id"] in selected_ids
            writer.writerow(
                [
                    row["novel_id"],
                    row["provider"],
                    row["legacy_title"],
                    "" if row["cached_chapters"] is None else row["cached_chapters"],
                    "" if row["total_chapters"] is None else row["total_chapters"],
                    "" if row["percent"] is None else row["percent"],
                    row.get("last_cached_at") or "",
                    "yes" if included else "no",
                    "已按整书意图导入；启用后会继续获取后续章节"
                    if included
                    else "未纳入本次备份",
                ]
            )

def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--input", required=True, type=Path, help="extraction state.json")
    parser.add_argument("--output-dir", required=True, type=Path)
    parser.add_argument(
        "--scope",
        choices=["all", "complete", "ids", "none"],
        default="all",
        help="which books receive a disabled novel download intent",
    )
    parser.add_argument("--ids-file", type=Path, help="one novel id per line (scope=ids)")
    parser.add_argument(
        "--source",
        choices=sorted(SOURCE_NAMES),
        default="sakura",
        help="translation source stored on imported intents (they stay disabled)",
    )
    parser.add_argument(
        "--no-intents",
        action="store_true",
        help="write metadata only; books will not appear in the Library download shelf",
    )
    parser.add_argument("--label", default="legacy-novelia")
    args = parser.parse_args()

    extraction = json.loads(args.input.read_text(encoding="utf-8"))
    rows, failures = collect_rows(extraction)
    rows.sort(key=lambda row: row.get("last_cached_at") or "", reverse=True)

    selected: list[dict] = []
    excluded: list[dict] = []
    if args.no_intents or args.scope == "none":
        selected = rows
        for row in rows:
            row["exclude_reason"] = "仅元数据（未生成下载意图）"
        excluded = []
    elif args.scope == "complete":
        for row in rows:
            if is_complete(row):
                selected.append(row)
            else:
                row["exclude_reason"] = "缓存未完成，未自动升级为整书下载"
                excluded.append(row)
    elif args.scope == "ids":
        if args.ids_file is None:
            parser.error("--ids-file is required with --scope ids")
        wanted = {
            line.strip()
            for line in args.ids_file.read_text(encoding="utf-8").splitlines()
            if line.strip() and not line.strip().startswith("#")
        }
        for row in rows:
            if row["novel_id"] in wanted:
                selected.append(row)
            else:
                row["exclude_reason"] = "不在指定的 ID 清单中"
                excluded.append(row)
        missing = wanted - {row["novel_id"] for row in selected}
        if missing:
            print(f"warning: {len(missing)} requested IDs were not found", file=sys.stderr)
    else:
        selected = rows

    fetched_at_us = now_us()
    omit_intents = args.no_intents or args.scope == "none"
    novels = [build_novel_row(row, fetched_at_us) for row in selected]
    intents = (
        []
        if omit_intents
        else [build_intent(row["novel_id"], args.source, fetched_at_us) for row in selected]
    )
    validate_rows(novels, intents)

    args.output_dir.mkdir(parents=True, exist_ok=True)
    suffix = {
        "all": "all",
        "complete": "complete",
        "ids": "selected",
        "none": "metadata",
    }[args.scope]
    if args.no_intents:
        suffix = "metadata"
    backup_path = args.output_dir / f"{args.label}-{suffix}.jfzbackup"
    write_backup(backup_path, novels, intents)
    write_csv(args.output_dir / "cached_books.csv", rows)
    write_candidates(args.output_dir / "candidates.csv", excluded, failures)
    write_partial(
        args.output_dir / "partial_cache.csv",
        rows,
        {row["novel_id"] for row in selected},
    )

    report = {
        "generatedAt": datetime.now(timezone.utc).isoformat(),
        "input": str(args.input),
        "scope": args.scope,
        "translationSource": None if omit_intents else args.source,
        "totals": {
            "rows": len(rows) + len(failures),
            "withNovelId": len(rows),
            "complete": sum(1 for row in rows if is_complete(row)),
            "partial": sum(1 for row in rows if not is_complete(row)),
            "selected": len(selected),
            "excluded": len(excluded),
            "failed": len(failures),
        },
        "providerCounts": {
            provider: sum(1 for row in rows if row["provider"] == provider)
            for provider in sorted(SUPPORTED_PROVIDERS)
        },
        "backup": str(backup_path),
        "backupBytes": backup_path.stat().st_size,
        "warnings": [
            "导入的整书下载意图默认处于暂停状态，需在下载管理中手动启用。",
            "部分缓存书目若启用整书意图，会继续获取后续章节。",
            "标题仅用于展示，匹配键始终为 provider/novelId。",
        ],
    }
    (args.output_dir / "migration-report.json").write_text(
        json.dumps(report, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
    )
    print(json.dumps(report["totals"], ensure_ascii=False))
    print(f"backup: {backup_path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
