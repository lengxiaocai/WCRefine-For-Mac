"""Read a live snapshot or explicitly selected local group history files."""
import csv
import argparse
import datetime
import json
import os
import re
import subprocess
import sqlite3
from pathlib import Path


def read_history(path, room):
    if path.suffix.lower() == ".csv":
        with path.open(encoding="utf-8-sig", newline="") as stream:
            reader = csv.DictReader(stream)
            if not {"room", "time", "outgoing", "text"} <= set(reader.fieldnames or []):
                raise ValueError("CSV 需要 room,time,outgoing,text 列")
            for row in reader:
                if row["room"] != room:
                    continue
                if row["outgoing"] not in ("0", "1"):
                    raise ValueError("outgoing 必须是 0 或 1")
                yield dict(time=int(row["time"]), outgoing=row["outgoing"] == "1", text=row["text"])
    else:
        data = json.loads(path.read_text(encoding="utf-8-sig"))
        if not isinstance(data, dict) or data.get("room") != room:
            raise ValueError("快照不属于指定群")
        yield from data["messages"]


def history(paths, room, keyword):
    # Keep the maximum multiplicity across overlapping snapshots. Two equal
    # messages in one second within a single snapshot can be distinct.
    from collections import Counter
    seen = Counter()
    for path in paths:
        counts = Counter()
        for row in read_history(path, room):
            if (not isinstance(row, dict) or type(row.get("time")) is not int
                    or type(row.get("outgoing")) is not bool or not isinstance(row.get("text"), str)):
                raise ValueError("消息字段无效")
            if keyword.casefold() not in row["text"].casefold():
                continue
            datetime.datetime.fromtimestamp(row["time"])
            counts[row["time"], row["outgoing"], row["text"]] += 1
        seen |= counts
    return [dict(time=t, outgoing=o, text=b)
            for t, o, b in sorted(seen.elements(), key=lambda item: item[0])]


def cache_dir():
    return (Path.home() / "Library/Containers/com.tencent.xinWeChat/Data/Library/Caches"
            / "WCRGroupQuery")


def cached_paths(directory, room):
    # Old snapshots contain no account identifier. Only scan on explicit opt-in.
    paths = []
    for path in directory.glob("*.json"):
        if not path.stem.isdecimal() or path.is_symlink() or not path.is_file():
            continue
        try:
            data = json.loads(path.read_text(encoding="utf-8"))
        except FileNotFoundError:
            continue
        if isinstance(data, dict) and data.get("room") == room:
            paths.append(path)
    return sorted(paths)


def date_filter(rows, start, end):
    if start and end and start > end:
        raise ValueError("起始日期不能晚于结束日期")
    return [row for row in rows
            if (not start or datetime.date.fromtimestamp(row["time"]) >= start)
            and (not end or datetime.date.fromtimestamp(row["time"]) <= end)]


def live_path():
    pids = subprocess.run(["pgrep", "-x", "WeChat"], capture_output=True, text=True).stdout.split()
    if len(pids) != 1:
        raise ValueError("需要且仅支持一个运行中的微信")
    path = cache_dir() / (pids[0] + ".json")
    started = subprocess.run(["ps", "-p", pids[0], "-o", "lstart="],
                             env={**os.environ, "LC_ALL": "C"}, capture_output=True,
                             text=True).stdout.strip()
    if not started:
        raise ValueError("微信进程已退出")
    start_time = datetime.datetime.strptime(started, "%a %b %d %H:%M:%S %Y").timestamp()
    if not path.is_file() or path.stat().st_mtime < start_time:
        print("当前进程暂无快照，无法判断是否有消息")
        return
    return path


def main():
    parser = argparse.ArgumentParser(description="查询当前快照或指定的本地群历史文件")
    parser.add_argument("room")
    parser.add_argument("--keyword", default="")
    parser.add_argument("--limit", type=int, default=20)
    parser.add_argument("--count", action="store_true")
    parser.add_argument("--since", type=datetime.date.fromisoformat, help="起始日期 YYYY-MM-DD（含）")
    parser.add_argument("--until", type=datetime.date.fromisoformat, help="结束日期 YYYY-MM-DD（含）")
    sources = parser.add_mutually_exclusive_group()
    sources.add_argument("--cached", action="store_true", help="查询历次插件快照，无法区分同群不同账号")
    sources.add_argument("--history", type=Path, action="append", help="本地快照 JSON 或 CSV，可重复指定")
    sources.add_argument("--sqlite-export", type=Path, help="已授权的明文 SQLite 导出文件")
    sources.add_argument(
        "--wechat-account",
        type=Path,
        help="本机微信账号目录（含 db_storage）或 db_storage，按需只读解密查询历史文字",
    )
    parser.add_argument("--account", help="导出文件中的账号标识")
    parser.add_argument("--keys-file", type=Path, help="wechat-find-keys 生成的 all_keys.json（配合 --wechat-account）")
    parser.add_argument("--self-wxid", help="当前微信账号 wxid，用于判断消息方向（可选）")
    args = parser.parse_args()
    if bool(args.sqlite_export) != bool((args.account or "").strip()):
        parser.error("--sqlite-export 和 --account 需要一起指定")
    if args.wechat_account:
        if not args.keys_file:
            parser.error("--wechat-account 需要同时指定 --keys-file")
        if (args.account or "").strip():
            parser.error("--account 仅用于 --sqlite-export；微信账号请用 --self-wxid")
    elif args.keys_file or args.self_wxid:
        parser.error("--keys-file 和 --self-wxid 仅用于 --wechat-account")
    if not re.fullmatch(r"[0-9]{1,24}@chatroom", args.room) or args.limit < 1:
        parser.error("群 ID 或条数无效，条数须大于零")
    try:
        if args.wechat_account:
            from wechat_history import read_wechat_room
            from wechat_sqlcipher import load_keys

            keys = load_keys(args.keys_file)
            keyword = args.keyword.casefold()
            rows = date_filter((row for row in read_wechat_room(
                args.wechat_account, keys, args.room, args.self_wxid)
                if keyword in row["text"].casefold()), args.since, args.until)
        elif args.sqlite_export:
            from history_source import read_export
            keyword = args.keyword.casefold()
            rows = date_filter((row for row in read_export(args.sqlite_export, args.account, args.room)
                                if keyword in row["text"].casefold()), args.since, args.until)
        else:
            if args.cached:
                paths = cached_paths(cache_dir(), args.room)
                if not paths:
                    print("没有该群的插件快照，无法判断是否有消息")
                    return
            else:
                paths = args.history or [live_path()]
            if not paths[0]:
                return
            rows = date_filter(history(paths, args.room, args.keyword), args.since, args.until)
    except (ValueError, OSError, KeyError, TypeError, OverflowError, csv.Error, sqlite3.Error) as exc:
        parser.error(str(exc))
    source = "指定的历史文件" if args.history else "当前插件快照"
    if args.wechat_account:
        source = "本地微信账号数据库"
    elif args.sqlite_export:
        source = "指定账号的 SQLite 导出文件"
    if args.cached:
        source = f"{len(paths)} 份同群插件快照（无法区分账号）"
    print(f"{source}中匹配 {len(rows)} 条，仅覆盖来源中已有的文字")
    if not args.count:
        for row in rows[-args.limit:]:
            stamp = datetime.datetime.fromtimestamp(row["time"]).isoformat(" ")
            print(stamp, "我" if row["outgoing"] else "群成员", json.dumps(row["text"], ensure_ascii=False))


if __name__ == "__main__":
    main()
