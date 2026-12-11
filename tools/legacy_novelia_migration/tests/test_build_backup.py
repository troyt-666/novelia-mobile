from __future__ import annotations

import gzip
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

import build_backup as bb  # noqa: E402


def legacy_row(title: str, done: int, total: int | None, percent: int | None = 100) -> str:
    head = f"{percent}%, {title}" if percent is not None else title
    count = f"缓存章节: {done}" + (f" / {total}" if total is not None else "")
    return f"{head}\n{count}\n2026-09-01 12:00"


def extraction(items: list[dict]) -> dict:
    records, rows_seen, row_order = {}, {}, []
    for item in items:
        key = legacy_row(
            item["title"],
            item.get("done", 10),
            item.get("total", 10),
            item.get("percent", 100),
        )
        rows_seen[key] = item["id"]
        row_order.append(key)
        record = {
            "novel_id": item["id"],
            "legacy_title": item["title"],
            "legacy_row": key.splitlines(),
            "detail_desc": item.get("detail", []),
        }
        if item.get("status"):
            record["legacy_status"] = item["status"]
        records[item["id"]] = record
    return {"records": records, "rows_seen": rows_seen, "row_order": row_order}


GROUPED_DETAIL = [
    "返回",
    "小说详情",
    "中文书名",
    "日本語の書名",
    "作者名",
    "状态",
    "PT",
    "浏览",
    "字数",
    "连载中",
    "6",
    "614",
    "221825",
    "最新更新: 2026-09-18 06:11",
    "R18",
    "测试",
    "展开更多标签 (1)",
    "简介",
    "这是简介。",
    "展开",
    "评论",
]

INTERLEAVED_DETAIL = [
    "返回",
    "小说详情",
    "中文书名",
    "日本語の書名",
    "作者名",
    "状态",
    "连载中",
    "PT",
    "61615",
    "浏览",
    "14802",
    "字数",
    "5731518",
    "最新更新: 2026-10-17 00:58",
    "残酷描写",
    "R18",
    "简介",
    "简介正文。",
    "评论",
]


class ParseDetailTest(unittest.TestCase):
    def test_grouped_stats_and_tags(self) -> None:
        detail = bb.parse_detail(GROUPED_DETAIL, "回退书名")
        self.assertTrue(detail["detail_available"])
        self.assertEqual(detail["chinese_title"], "中文书名")
        self.assertEqual(detail["japanese_title"], "日本語の書名")
        self.assertEqual(detail["author"], "作者名")
        self.assertEqual(detail["publication_state"], "ongoing")
        self.assertEqual(detail["points"], 6)
        self.assertEqual(detail["views"], 614)
        self.assertEqual(detail["word_count"], 221825)
        self.assertEqual(detail["tags"], ["R18", "测试"])
        self.assertEqual(detail["synopsis"], "这是简介。")
        self.assertIsNotNone(detail["updated_at_us"])

    def test_interleaved_stats(self) -> None:
        detail = bb.parse_detail(INTERLEAVED_DETAIL, "回退书名")
        self.assertEqual(detail["publication_state"], "ongoing")
        self.assertEqual(detail["points"], 61615)
        self.assertEqual(detail["views"], 14802)
        self.assertEqual(detail["word_count"], 5731518)
        self.assertEqual(detail["tags"], ["残酷描写", "R18"])
        self.assertEqual(detail["synopsis"], "简介正文。")

    def test_missing_detail_falls_back_to_list_title(self) -> None:
        detail = bb.parse_detail([], "列表书名")
        self.assertFalse(detail["detail_available"])
        self.assertEqual(detail["chinese_title"], "列表书名")
        self.assertEqual(detail["japanese_title"], "")
        self.assertEqual(detail["synopsis"], "")


class CollectRowsTest(unittest.TestCase):
    def test_same_title_different_ids_are_both_kept(self) -> None:
        data = extraction(
            [
                {"id": "kakuyomu/9000000000000000001", "title": "同名书", "done": 10, "total": 10},
                {"id": "syosetu/n9999zz", "title": "同名书", "done": 4, "total": 4},
            ]
        )
        rows, failures = bb.collect_rows(data)
        self.assertEqual([row["novel_id"] for row in rows], ["kakuyomu/9000000000000000001", "syosetu/n9999zz"])
        self.assertEqual(failures, [])

    def test_duplicate_id_is_reported_not_duplicated(self) -> None:
        data = extraction(
            [
                {"id": "syosetu/n9999zz", "title": "第一行"},
                {"id": "syosetu/n9999zz", "title": "滚动重叠"},
            ]
        )
        rows, failures = bb.collect_rows(data)
        self.assertEqual(len(rows), 1)
        self.assertEqual(len(failures), 1)
        self.assertIn("重复", failures[0]["reason"])

    def test_missing_id_and_failed_task_become_candidates(self) -> None:
        data = extraction(
            [
                {"id": None, "title": "无 ID 书"},
                {"id": "syosetu/n9999yy", "title": "失败任务书", "status": "failed"},
            ]
        )
        rows, failures = bb.collect_rows(data)
        self.assertEqual(rows, [])
        self.assertEqual(len(failures), 2)
        self.assertTrue(any("失败" in item["reason"] for item in failures))

    def test_unsupported_provider_is_a_candidate(self) -> None:
        data = extraction([{"id": "unknown/123", "title": "未知来源"}])
        rows, failures = bb.collect_rows(data)
        self.assertEqual(rows, [])
        self.assertEqual(failures[0]["reason"], "不支持的来源或 ID 格式")


class BackupTest(unittest.TestCase):
    def test_columns_and_roundtrip(self) -> None:
        row = {
            "novel_id": "syosetu/n9999zz",
            "provider": "syosetu",
            "legacy_title": "测试书",
            "chinese_title": "测试书",
            "japanese_title": "",
            "author": "",
            "publication_state": "unknown",
            "total_chapters": 5,
            "word_count": None,
            "updated_at_us": None,
            "tags": [],
            "synopsis": "",
            "points": None,
            "views": None,
            "detail_available": False,
        }
        novels = [bb.build_novel_row(row, 1_789_683_060_000_000)]
        intents = [bb.build_intent(row["novel_id"], "sakura", 1_789_683_060_000_000)]
        bb.validate_rows(novels, intents)
        self.assertEqual(set(novels[0]), set(bb.CACHED_NOVEL_COLUMNS))
        self.assertEqual(set(intents[0]), set(bb.INTENT_COLUMNS))
        self.assertEqual(intents[0]["enabled"], 0)
        self.assertIsNone(intents[0]["chapter_id"])

        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "legacy.jfzbackup"
            bb.write_backup(path, novels, intents)
            decoded = json.loads(gzip.decompress(path.read_bytes()))
        self.assertEqual(decoded["format"], "jfz-reader-backup")
        self.assertEqual(decoded["version"], 3)
        self.assertFalse(decoded["includesContent"])
        self.assertEqual(set(decoded["tables"]), set(bb.TABLE_NAMES))
        self.assertEqual(decoded["tables"]["cached_novels"], novels)
        self.assertEqual(decoded["tables"]["download_intents"], intents)
        self.assertEqual(decoded["wenku"], [])

    def test_complete_scope_excludes_partial_books(self) -> None:
        data = extraction(
            [
                {"id": "syosetu/n9999aa", "title": "完整", "done": 10, "total": 10},
                {"id": "syosetu/n9999bb", "title": "部分", "done": 3, "total": 10, "percent": 30},
            ]
        )
        with tempfile.TemporaryDirectory() as directory:
            directory = Path(directory)
            source = directory / "state.json"
            source.write_text(json.dumps(data, ensure_ascii=False), encoding="utf-8")
            result = subprocess.run(
                [
                    sys.executable,
                    str(ROOT / "build_backup.py"),
                    "--input",
                    str(source),
                    "--output-dir",
                    str(directory / "out"),
                    "--scope",
                    "complete",
                    "--source",
                    "gpt",
                ],
                capture_output=True,
                text=True,
                check=True,
            )
            report = json.loads((directory / "out" / "migration-report.json").read_text())
            backup = json.loads(
                gzip.decompress((directory / "out" / "legacy-novelia-complete.jfzbackup").read_bytes())
            )
        self.assertEqual(report["totals"]["selected"], 1)
        self.assertEqual(report["totals"]["excluded"], 1)
        self.assertEqual(len(backup["tables"]["cached_novels"]), 1)
        self.assertEqual(len(backup["tables"]["download_intents"]), 1)
        self.assertEqual(backup["tables"]["download_intents"][0]["translation_source"], "gpt")
        self.assertIn("selected", result.stdout + report["backup"])

    def test_none_scope_omits_intents_and_zero_chapters_not_complete(self) -> None:
        self.assertFalse(bb.is_complete({"cached_chapters": 0, "total_chapters": 0}))
        data = extraction(
            [
                {"id": "syosetu/n0000zz", "title": "零章", "done": 0, "total": 5, "percent": 0},
            ]
        )
        with tempfile.TemporaryDirectory() as directory:
            directory = Path(directory)
            source = directory / "state.json"
            source.write_text(json.dumps(data, ensure_ascii=False), encoding="utf-8")
            subprocess.run(
                [
                    sys.executable,
                    str(ROOT / "build_backup.py"),
                    "--input",
                    str(source),
                    "--output-dir",
                    str(directory / "out"),
                    "--scope",
                    "none",
                    "--source",
                    "sakura",
                ],
                capture_output=True,
                text=True,
                check=True,
            )
            report = json.loads((directory / "out" / "migration-report.json").read_text())
            backup = json.loads(
                gzip.decompress((directory / "out" / "legacy-novelia-metadata.jfzbackup").read_bytes())
            )
            partial_csv = (directory / "out" / "partial_cache.csv").read_text(encoding="utf-8-sig")
        self.assertIsNone(report["translationSource"])
        self.assertEqual(backup["tables"]["download_intents"], [])
        self.assertEqual(len(backup["tables"]["cached_novels"]), 1)
        self.assertIn(",0,5,0,", partial_csv)


if __name__ == "__main__":
    unittest.main()
