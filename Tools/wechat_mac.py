"""Local device routing, Mac diagnostics and compatibility checks."""

import argparse
import contextlib
import json
from pathlib import Path
import platform
import plistlib
import re
import shutil
import sqlite3
import subprocess

import wechat_events as events
import wechat_native as native
from wechat_sqlcipher import load_keys

REPO = Path(__file__).resolve().parents[1]
APP = Path.home() / "Applications/WCRefine-WeChat.app"
WEB = Path(__file__).with_name("wechat_web")
REQUIRED = (
    "WCRConsoleStart",
    "WCRConsoleLoadImage",
    "WCRConsoleImagesReady",
    "WCRConsoleSessionsReady",
    "WCRCodexGeneration",
    "loadimage",
)


def installed(store=events.DEFAULT_STORE):
    store = store.expanduser().absolute()
    with (store.parent / "events-config.plist").open("rb") as f:
        conf = plistlib.load(f)
    if not all(isinstance(conf.get(k), str) for k in ("Database", "Keys")):
        raise ValueError("监听配置不完整")
    return argparse.Namespace(
        store=store, wechat_account=Path(conf["Database"]), keys_file=Path(conf["Keys"])
    )


def usb():
    if not shutil.which("idevice_id"):
        return None
    try:
        return subprocess.check_output(
            ["idevice_id", "-l"], text=True, stderr=subprocess.DEVNULL, timeout=4
        ).split()
    except (OSError, subprocess.SubprocessError):
        return None


def processes():
    lines = subprocess.check_output(["ps", "-axo", "comm="], text=True, timeout=5).splitlines()
    return [Path(p).parents[2] for p in lines if p.endswith(".app/Contents/MacOS/WeChat")]


def route(prompt, count, mac):
    query = prompt.lower()
    phone = bool(re.search("iphone|usb|苹果手机|ios|手机微信|微信手机端", query))
    desktop = bool(re.search("mac|电脑端|电脑微信|桌面微信", query))
    web = bool(re.search("会话簿|网页|18768|管理台", query))
    management = bool(re.search("免打扰|置顶|标签|备注|好友管理|批量好友", query))
    if (
        re.search(
            "台账|自动客服|客服中心|人工接管|全天候|24 小时|24小时|bug 中心|项目看板|项目管理|项目进度|项目时间线|变更时间线|时间节点|跟进清单|跟进计划|跟进日程|阻塞事项|里程碑|交期|交付|验收|延期|需求|总结|简报|工单|客户档案|用户画像|客户画像|客户记忆|拟稿|日报|分析截图|截图分析|未回复|客户.*(?:改成|改为|反馈|报错)",
            query,
        )
        and not management
    ):
        return "wechat-assistant"
    if (phone and (desktop or web)) or (management and not (phone or desktop or web) and mac and count):
        return "clarify"
    if web:
        return "wechat-web"
    if phone or (management and not desktop and count):
        return "wechat-ios" if count == 1 else "select-usb"
    if management and not desktop:
        return "clarify"
    return "wechat-mac"


def inspect_plugin(path, version):
    result = {"present": path.is_file(), "expectedVersion": version}
    if not path.is_file():
        return result
    blob = path.read_bytes()
    result["missing"] = [s for s in REQUIRED if s.encode() not in blob]
    result["versionMatches"] = b"\0" + version.encode() + b"\0" in blob
    result["signed"] = (
        subprocess.run(
            ["codesign", "--verify", "--strict", path], capture_output=True, timeout=10
        ).returncode
        == 0
    )
    return result


def expected_version():
    with (REPO / "Resources/Info.plist").open("rb") as f:
        return plistlib.load(f)["CFBundleShortVersionString"]


def guard(path):
    check = inspect_plugin(path, expected_version())
    if check.get("missing") or not check.get("signed") or not check.get("versionMatches"):
        raise ValueError("插件版本、签名或会话簿接口不完整，已阻止升级")
    return check


def doctor(store, deep=False):
    devices, running = usb(), processes()
    result = {
        "usbCount": None if devices is None else len(devices),
        "macCount": len(running),
        "enhancedRunning": APP in running,
        "ocr": bool(shutil.which("tesseract")),
        "actions": [],
        "database": False,
        "console": False,
    }
    app = running[0] if len(running) == 1 else APP
    plugin = app / "Contents/Resources/WCRefineMac.dylib"
    result["plugin"] = inspect_plugin(plugin, expected_version())
    if (app / "Contents/Info.plist").is_file():
        with (app / "Contents/Info.plist").open("rb") as f:
            result["build"] = plistlib.load(f).get("CFBundleVersion")
    result["listener"] = bool(events.running_pid(Path(str(store) + ".pid")))
    try:
        args = installed(store)
        with contextlib.closing(sqlite3.connect(args.store.as_uri() + "?mode=ro", uri=True)) as db:
            account, checked, error = db.execute("SELECT account,checked,error FROM monitor").fetchone()
            result.update(checked=checked, scanError=bool(error))
        root = args.wechat_account
        if account not in events.history._accounts_candidates(root.parent, None):
            raise ValueError("账号不一致")
        result["actions"] = native.Bridge(root, account).probe()[1]
        keys = load_keys(args.keys_file)
        paths = events.history._message_db_paths(root)
        if deep:
            paths += [root / "contact/contact.db", root / "session/session.db"]
        for path in paths if deep else paths[:1]:
            with events.history._open_db(path, root, keys) as c:
                c.execute("SELECT count(*) FROM sqlite_master").fetchone()
        result["database"] = bool(paths)
    except (OSError, sqlite3.Error, ValueError, TypeError, KeyError, plistlib.InvalidFileException) as e:
        result["databaseError"] = type(e).__name__
    try:
        # Do not send a token or follow redirects. Only compare public static files.
        import http.client

        for file in ("app.js", "ledger.js", "desk.js", "projects.js", "share.js", "digest.js"):
            with contextlib.closing(http.client.HTTPConnection("127.0.0.1", 18768, timeout=2)) as conn:
                conn.request("GET", "/" + file)
                r = conn.getresponse()
                if r.status != 200 or r.read(200000) != (WEB / file).read_bytes():
                    break
        else:
            result["console"] = True
    except (OSError, http.client.HTTPException):
        pass
    issues = []
    if not result["listener"] or not result["database"] or result.get("scanError"):
        issues.append("检查监听状态、读取权限和账号配置")
    if not result["console"]:
        issues.append("会话簿未启动或网页资源过旧，检查监听服务")
    if (
        not result["plugin"].get("signed")
        or not result["plugin"].get("versionMatches")
        or result["plugin"].get("missing")
    ):
        issues.append("请使用本仓库构建并安装含会话簿的插件")
    if not result["actions"]:
        issues.append("未连接同账号微信，请核对登录和插件开关")
    if "loadimage" not in result["actions"]:
        issues.append("原图接口不可用，当前仅支持 Apple Silicon 微信构建 270692")
    result.update(issues=issues, healthy=not issues)
    return result


def run(args):
    if args.command == "route":
        ids, running = usb(), processes()
        count = None if ids is None else len(ids)
        target = route(args.prompt, count, bool(running))
        result = dict(target=target, usbCount=count, macCount=len(running), executed=False)
    elif args.command == "upgrade-check":
        result = guard(args.plugin)
        if args.build and (args.build != "270692" or platform.machine() != "arm64"):
            raise ValueError("目标微信不支持当前原图接口，保留现有版本")
    else:
        result = doctor(args.store, args.deep)
    print(json.dumps(result, ensure_ascii=False, indent=2))
    return 0 if result.get("healthy", True) else 1


def register(sub):
    p = sub.add_parser("doctor", help="只读检查监听、账号、插件、下载接口和网页版本")
    p.add_argument("--store", type=Path, default=events.DEFAULT_STORE)
    p.add_argument("--deep", action="store_true")
    p.set_defaults(handler=run)
    p = sub.add_parser("route", help="判断设备和模块，不执行操作")
    p.add_argument("prompt")
    p.set_defaults(handler=run)
    p = sub.add_parser("upgrade-check", help="升级前验证已构建的插件")
    p.add_argument("--plugin", type=Path, default=REPO / "build/WCRefineMac.dylib")
    p.add_argument("--build", help="目标微信构建号")
    p.set_defaults(handler=run)
