"""Bounded local contact settings via a user-configured USB debug session."""

import collections
import json
from pathlib import Path
import re
import time

from wechat_mac import usb

SUPPORTED = ("8.0.81",)
FIELDS = ("mute", "pin", "remark", "add-label", "remove-label")


def roster(args):
    if args.roster:
        doc = json.loads(args.roster.read_text(encoding="utf-8"))
        if not isinstance(doc, dict) or doc.get("owner") != args.owner:
            raise ValueError("名单账号不匹配，需 owner 和 usernames")
        ids = doc.get("usernames")
    else:
        ids = args.contact
    valid = lambda s: isinstance(s, str) and re.fullmatch(r"[A-Za-z0-9_-]{5,128}", s)
    if not valid(args.owner) or not isinstance(ids, list) or not 1 <= len(ids) <= 500:
        raise ValueError("请提供账号和 1 到 500 个好友 ID")
    if any(not valid(x) or x in (args.owner, "filehelper") or x.startswith("gh_") for x in ids):
        raise ValueError("名单含无效或不支持的好友")
    if len(ids) != len(set(ids)) or (args.expect is not None and len(ids) != args.expect):
        raise ValueError("名单重复或与期望人数不符")
    return ids


def desired(action, value, count):
    if action in ("mute", "pin"):
        if value not in ("on", "off"):
            raise ValueError("免打扰和置顶请指定 on 或 off")
        return value == "on"
    if action == "remark" and count != 1:
        raise ValueError("备注只允许单个联系人")
    if (
        action not in FIELDS
        or not value
        or not value.strip()
        or len(value) > 32
        or any(ord(ch) < 32 for ch in value)
    ):
        raise ValueError("请指定有效备注或现有标签名")
    return value.strip()


def batch(api, owner, ids, action, value, apply):
    if not api.matches(owner):
        raise ValueError("当前微信账号不匹配，未操作")
    target = False if action == "remove-label" else True if action == "add-label" else value
    label = value if action.endswith("label") else ""
    statuses = ["未执行"] * len(ids)
    verify = []
    try:
        for i, uid in enumerate(ids):
            before = api.read(owner, uid, action, label)
            if before is None:
                statuses[i] = "不可用"
            elif before == target:
                statuses[i] = "无需修改"
            elif not apply:
                statuses[i] = "待修改"
            else:
                statuses[i] = "结果未知"
                accepted = api.change(owner, uid, action, label, before, target)
                if not accepted:
                    statuses[i] = "未受理"
                    break
                verify.append(i)
                time.sleep(0.10)
        if verify:
            time.sleep(0.65)
            for i in verify:
                current = api.read(owner, ids[i], action, label)
                statuses[i] = "已验证" if current == target else "未验证"
    except Exception:
        # A disconnect may happen after submission. Never retry automatically.
        if not verify and "结果未知" not in statuses:
            raise ValueError("设备或账号状态变化，已停止") from None
    counts = collections.Counter(statuses)
    return {
        "total": len(ids),
        "preview": not apply,
        "counts": dict(counts),
        "rows": [{"row": n, "status": s} for n, s in enumerate(statuses, 1)],
    }


def device_info(suffix):
    devices = usb() or []
    if suffix:
        if not re.fullmatch("[a-fA-F0-9]{4,40}", suffix):
            raise ValueError("设备尾号无效")
        devices = [d for d in devices if d.lower().endswith(suffix.lower())]
    if len(devices) != 1:
        raise ValueError("请连接唯一的 USB iPhone 或用 --device 指定唯一尾号")
    import frida

    device = frida.get_device(devices[0], timeout=4)
    if device.type != "usb" or device.query_system_parameters()["os"]["id"] != "ios":
        raise ValueError("设备不是 USB iPhone")
    apps = device.enumerate_applications(identifiers=["com.tencent.xin"], scope="full")
    if len(apps) != 1:
        raise ValueError("未找到微信")
    app = apps[0]
    front = device.get_frontmost_application()
    return (
        device,
        app,
        dict(
            device=devices[0][-4:],
            version=app.parameters.get("version"),
            foreground=bool(app.pid and front and front.pid == app.pid),
        ),
    )


def run(args):
    try:
        device, app, info = device_info(args.device)
        if not info["foreground"] or info["version"] not in SUPPORTED:
            if args.action != "probe":
                raise ValueError("请在支持的 iPhone 微信 8.0.81 前台操作")
            print(json.dumps(info))
            return 1
        if args.action != "probe":
            ids = roster(args)
            value = desired(args.action, args.value, len(ids))
            if args.apply and (not args.device or args.expect != len(ids)):
                raise ValueError("执行需核对 --device 和 --expect")
        session = device.attach(app.pid)
        try:
            script = session.create_script(Path(__file__).with_suffix(".js").read_text())
            script.load()
            bridge = script.exports_sync
            info["capabilities"] = bridge.capabilities()
            if args.action == "probe":
                result = info
            else:
                if not info["capabilities"].get(args.action):
                    raise ValueError("当前设备不支持该设置")
                result = batch(bridge, args.owner, ids, args.action, value, args.apply)
        finally:
            session.detach()
    except ValueError:
        raise
    except Exception:
        raise ValueError("USB 调试会话不可用或已中断，请先只读核对状态，不要重复提交") from None
    print(json.dumps(result, ensure_ascii=False))
    return int(bool(set(result.get("counts", {})) - {"已验证", "无需修改", "待修改"}))


def register(sub):
    p = sub.add_parser("ios", help="USB 微信好友设置，默认只读预览")
    p.add_argument("action", choices=("probe", *FIELDS))
    p.add_argument("--device", help="唯一 USB 设备尾号")
    p.add_argument("--owner", help="本人当前原始微信 ID")
    group = p.add_mutually_exclusive_group()
    group.add_argument("--roster", type=Path, help="带 owner、usernames 的本地 JSON")
    group.add_argument("--contact", action="append", help="好友原始 ID，可重复传入")
    p.add_argument("--expect", type=int)
    p.add_argument("--value", help="on / off、备注或已有标签名")
    p.add_argument("--apply", action="store_true")
    p.set_defaults(handler=run)
