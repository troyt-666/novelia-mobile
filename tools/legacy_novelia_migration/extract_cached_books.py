#!/usr/bin/env python3
"""Read the legacy Novelia cached-book list over ADB.

The script only taps a cached-book row, waits for the app's own log line
``StorageProvider: initForNovel <provider>/<novelId>``, and immediately goes
back. It never taps delete, select-all, download, or reading controls.

Opening a row can make the legacy app auto-cache a few chapters. The app
protects manually cached novels, and the script leaves the details page as fast
as it can; still, prefer running it only when the user is ready for that minor
side effect. Use ``--dry-run`` to only enumerate rows.

Usage:
    python3 extract_cached_books.py --output ~/novelia-export
    python3 extract_cached_books.py --output ~/novelia-export --dry-run
"""
from __future__ import annotations

import argparse
import html
import json
import os
import re
import shutil
import subprocess
import sys
import time
import xml.etree.ElementTree as ET
from pathlib import Path

PACKAGE = "com.example.novelia"
STATE_NAME = "extraction-state.json"


class ExtractionError(Exception):
    pass


def find_adb(explicit: str | None) -> str:
    if explicit:
        return explicit
    env_sdk = os.environ.get("ANDROID_HOME") or os.environ.get("ANDROID_SDK_ROOT")
    candidates = [
        shutil.which("adb"),
        str(Path(env_sdk) / "platform-tools" / "adb") if env_sdk else None,
        str(Path.home() / "Library" / "Android" / "sdk" / "platform-tools" / "adb"),
        str(Path.home() / "Android" / "Sdk" / "platform-tools" / "adb"),
    ]
    for candidate in candidates:
        if candidate and os.path.exists(candidate):
            return candidate
    return "adb"


class Adb:
    def __init__(self, executable: str, serial: str):
        self.executable = executable
        self.serial = serial

    def run(self, args: list[str], timeout: int = 45) -> tuple[int, bytes, bytes]:
        result = subprocess.run(
            [self.executable, "-s", self.serial, *args],
            capture_output=True,
            timeout=timeout,
        )
        return result.returncode, result.stdout, result.stderr

    def text(self, args: list[str], timeout: int = 45, check: bool = False) -> str:
        code, stdout, stderr = self.run(args, timeout)
        if check and code != 0:
            raise ExtractionError(
                f"adb {' '.join(args)} failed (exit {code}): "
                f"{stderr.decode('utf-8', 'replace').strip()}"
            )
        return stdout.decode("utf-8", "replace")

    def dump(self) -> str:
        out = self.text(
            ["shell", "uiautomator", "dump", "/sdcard/nv_extract.xml"],
            check=True,
        )
        if "ERROR:" in out:
            raise ExtractionError(f"uiautomator dump failed: {out.strip()}")
        return self.text(["exec-out", "cat", "/sdcard/nv_extract.xml"], check=True)


def devices(adb: str) -> list[str]:
    result = subprocess.run(
        [adb, "devices"],
        capture_output=True,
        text=True,
        timeout=15,
    )
    if result.returncode != 0:
        raise ExtractionError(f"adb devices failed: {result.stderr.strip()}")
    found = []
    for line in result.stdout.splitlines()[1:]:
        parts = line.split()
        if len(parts) >= 2 and parts[1] == "device":
            found.append(parts[0])
    return found


def package_version(adb: Adb) -> str | None:
    output = adb.text(["shell", "dumpsys", "package", PACKAGE])
    match = re.search(r"versionName=(\S+)", output)
    return match.group(1) if match else None


def parse_nodes(xml_text: str) -> list[dict]:
    result = []
    try:
        root = ET.fromstring(xml_text)
    except ET.ParseError:
        return result
    for elem in root.iter("node"):
        attributes = dict(elem.attrib)
        bounds = re.match(
            r"\[(\d+),(\d+)\]\[(\d+),(\d+)\]",
            attributes.get("bounds", ""),
        )
        if not bounds:
            continue
        attributes["desc"] = html.unescape(attributes.get("content-desc", ""))
        attributes["x1"], attributes["y1"], attributes["x2"], attributes["y2"] = map(
            int, bounds.groups()
        )
        result.append(attributes)
    return result


def parse_rows(xml: str) -> list[dict]:
    rows = []
    for node in parse_nodes(xml):
        description = node["desc"]
        if "缓存章节" not in description:
            continue
        lines = description.splitlines()
        rows.append(
            {
                "desc": description,
                "title": re.sub(r"^\d+%,\s*", "", lines[0]).strip() if lines else "",
                "x1": node["x1"],
                "y1": node["y1"],
                "x2": node["x2"],
                "y2": node["y2"],
            }
        )
    return rows


def screen_size(xml: str) -> tuple[int, int]:
    nodes = parse_nodes(xml)
    width = max((node["x2"] for node in nodes), default=2268)
    height = max((node["y2"] for node in nodes), default=2440)
    return width, height


def new_id(adb: Adb) -> str | None:
    for _ in range(6):
        output = adb.text(["logcat", "-d", "-s", "flutter"])
        ids = re.findall(r"initForNovel\s+(\S+)", output)
        if not ids:
            ids = re.findall(r"found \d+ records for\s+(\S+)", output)
        if ids:
            return ids[-1]
        time.sleep(0.7)
    return None


def normalize_id(raw: str | None) -> str | None:
    if not raw or "/" not in raw:
        return None
    provider, novel = raw.strip().split("/", 1)
    if not provider or not novel or "/" in novel:
        return None
    return f"{provider}/{novel}"


def save_state(path: Path, state: dict) -> None:
    temporary = path.with_suffix(".tmp")
    temporary.write_text(json.dumps(state, ensure_ascii=False, indent=1), encoding="utf-8")
    temporary.replace(path)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", required=True, type=Path, help="directory outside the repository")
    parser.add_argument("--serial", help="ADB serial; required when several devices are attached")
    parser.add_argument("--adb", help="adb executable (defaults to PATH or the Android SDK)")
    parser.add_argument("--limit", type=int, default=0, help="stop after this many taps")
    parser.add_argument("--max-taps", type=int, default=250, help="hard safety limit")
    parser.add_argument("--details", action="store_true", help="also store detail-page semantics")
    parser.add_argument("--dry-run", action="store_true", help="only list rows, do not tap")
    parser.add_argument("--reset", action="store_true", help="ignore an existing state file")
    parser.add_argument("--force", action="store_true", help="do not stop when the screen check fails")
    args = parser.parse_args()

    adb_path = find_adb(args.adb)
    attached = devices(adb_path)
    if not attached:
        raise ExtractionError("没有找到已授权的 ADB 设备。请解锁手机并确认 USB 调试授权。")
    serial = args.serial or (attached[0] if len(attached) == 1 else None)
    if serial is None:
        raise ExtractionError(f"连接了多台设备，请用 --serial 指定：{', '.join(attached)}")
    if serial not in attached:
        raise ExtractionError(f"设备 {serial} 不在已授权列表中：{', '.join(attached)}")

    adb = Adb(adb_path, serial)
    version = package_version(adb)
    if version is None:
        raise ExtractionError(f"设备上没有找到 {PACKAGE}。")
    if version != "0.7.7":
        print(f"提示：旧 APP 版本为 {version}，审计基于 0.7.7；继续但请核对结果。", file=sys.stderr)

    xml = adb.dump()
    if "缓存书籍" not in xml and not args.force:
        raise ExtractionError(
            "当前不是旧 APP 的缓存书籍页面。请打开旧 Novelia 的「下载管理」并切换到"
            "「缓存书籍」标签，保持屏幕常亮后重试；或加 --force 跳过检查。"
        )

    args.output.mkdir(parents=True, exist_ok=True)
    state_path = args.output / STATE_NAME
    if args.reset or not state_path.exists():
        state = {
            "device": serial,
            "package": PACKAGE,
            "version": version,
            "startedAt": time.strftime("%Y-%m-%dT%H:%M:%S%z"),
            "records": {},
            "rows_seen": {},
            "row_order": [],
        }
    else:
        state = json.loads(state_path.read_text(encoding="utf-8"))
        if state.get("device") != serial:
            raise ExtractionError(
                f"现有状态文件来自设备 {state.get('device')}，与 {serial} 不一致；"
                "请换一个输出目录或加 --reset。"
            )
    records = state["records"]
    rows_seen = state["rows_seen"]

    width, height = screen_size(xml)
    center_x = width // 2
    # Bring the Flutter list to the top. This is scrolling only.
    for _ in range(25):
        adb.text([
            "shell", "input", "swipe", str(center_x), str(int(height * 0.28)),
            str(center_x), str(int(height * 0.92)), "100",
        ])
        time.sleep(0.08)
    time.sleep(0.8)

    if args.dry_run:
        xml = adb.dump()
        rows = parse_rows(xml)
        print(f"dry run: {len(rows)} visible rows")
        for row in rows:
            print(row["title"])
        return 0

    tapped = 0
    no_move = 0
    while True:
        xml = adb.dump()
        rows = parse_rows(xml)
        if not rows:
            print("没有可读的缓存书籍行；停止。请在 APP 中确认页面后重试。", file=sys.stderr)
            save_state(state_path, state)
            return 1
        width, height = screen_size(xml)
        center_x = width // 2
        top_limit = height * 0.16
        bottom_limit = height * 0.98
        row_min_height = height * 0.08

        for row in rows:
            if row["y1"] < top_limit or row["y2"] > bottom_limit:
                continue
            if row["y2"] - row["y1"] < row_min_height:
                continue
            key = row["desc"]
            if key in rows_seen:
                continue
            if tapped >= args.max_taps or (args.limit and tapped >= args.limit):
                save_state(state_path, state)
                print(f"已停止：本次点击 {tapped} 本，共 {len(records)} 个 ID。")
                return 0
            tap_x = (row["x1"] + row["x2"]) // 2
            tap_y = (row["y1"] + row["y2"]) // 2
            adb.text(["logcat", "-c"])
            time.sleep(0.15)
            adb.text(["shell", "input", "tap", str(tap_x), str(tap_y)])
            time.sleep(0.75)
            raw_id = new_id(adb)
            novel_id = normalize_id(raw_id)
            detail = []
            if args.details:
                time.sleep(0.6)
                detail = [
                    node["desc"] for node in parse_nodes(adb.dump()) if node["desc"]
                ]
            lines = key.splitlines()
            record = {
                "novel_id": novel_id,
                "raw_log_id": raw_id,
                "legacy_title": re.sub(r"^\d+%,\s*", "", lines[0]).strip() if lines else "",
                "legacy_row": lines,
                "detail_desc": detail,
                "collected_at": time.strftime("%Y-%m-%d %H:%M:%S"),
            }
            rows_seen[key] = novel_id
            state["row_order"].append(key)
            if novel_id:
                records.setdefault(novel_id, record)
            save_state(state_path, state)
            print(f"{record['legacy_title'][:46]} -> {novel_id or 'NO ID'}", flush=True)
            adb.text(["shell", "input", "keyevent", "KEYCODE_BACK"])
            time.sleep(0.65)
            tapped += 1

        adb.text([
            "shell", "input", "swipe", str(center_x), str(int(height * 0.90)),
            str(center_x), str(int(height * 0.36)), "400",
        ])
        time.sleep(0.8)
        after = parse_rows(adb.dump())
        current_keys = [row["desc"] for row in rows]
        after_keys = [row["desc"] for row in after]
        if after_keys == current_keys:
            no_move += 1
            adb.text([
                "shell", "input", "swipe", str(center_x), str(int(height * 0.90)),
                str(center_x), str(int(height * 0.60)), "500",
            ])
            time.sleep(0.8)
            moved = parse_rows(adb.dump())
            if [row["desc"] for row in moved] == current_keys:
                save_state(state_path, state)
                print(f"到达列表底部：{len(records)} 个 ID。")
                return 0
        else:
            no_move = 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except ExtractionError as error:
        print(f"错误：{error}", file=sys.stderr)
        raise SystemExit(2)
