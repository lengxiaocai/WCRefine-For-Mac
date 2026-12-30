"""Skill commands and local screenshot OCR using the console's account and ledger."""

import argparse
import datetime as dt
import json
import os
from pathlib import Path
import shutil
import sqlite3
import subprocess
import sys
import time

import wechat_console as console
import wechat_events as events
import wechat_ledger as ledger
import wechat_mac as mac
import wechat_desk as desk
import wechat_jobs
import wechat_share
import wechat_native


def model_for(store):
    args = mac.installed(store)
    with console.connect(args.store) as db:
        row = db.execute("SELECT account FROM monitor WHERE id=1").fetchone()
    if not row or row[0] not in events.history._accounts_candidates(args.wechat_account.parent, None):
        raise ValueError("监听账号与配置不一致")
    return console.Console(args)


def validate_session(model, session):
    if not session:
        raise ValueError("需要指定 --session")
    with console.connect(model.store) as db:
        if not db.execute("SELECT 1 FROM cursors WHERE session=?", (session,)).fetchone():
            raise ValueError("当前账号不存在此会话")


def ocr(payload):
    exe = shutil.which("tesseract") or "/opt/homebrew/bin/tesseract"
    if not os.path.isfile(exe):
        raise ValueError("未找到 Tesseract，未安装任何依赖")
    if not payload or len(payload) > 30 * 1024 * 1024:
        raise ValueError("图片为空或超过 30 MB")
    result = subprocess.run(
        [exe, "stdin", "stdout", "-l", "chi_sim+eng"],
        input=payload,
        capture_output=True,
        timeout=50,
        env=dict(os.environ, OMP_THREAD_LIMIT="1"),
    )
    if result.returncode:
        raise ValueError("本地 OCR 失败，请检查图片与中英文语言包")
    return result.stdout.decode("utf-8", errors="replace").strip()[:6000]


def screenshot(model, session, ref, download, wait=32):
    rows = model.messages(session, 0, "", 5000)["rows"]
    msg = next(
        (
            r
            for r in reversed(rows)
            if (not ref or r["ref"] == ref)
            and (r["kind"] == 3 or r.get("card", {}).get("quote", {}).get("imageRef"))
        ),
        None,
    )
    if not msg:
        raise ValueError("在最近 5000 条消息中未找到对应图片")
    ref = msg["ref"] if msg["kind"] == 3 else msg["card"]["quote"]["imageRef"]
    pic = model.picture(session, ref, False)
    notice = ""
    if download and not pic.get("original"):
        result = model.load_image(session, ref)
        notice = result.get("error", "")
        until = time.monotonic() + wait
        while not notice and time.monotonic() < until:
            current = model.picture(session, ref, False)
            if current.get("image_bytes") and (
                not current.get("thumbnail") or pic.get("thumbnail") or not pic.get("image_bytes")
            ):
                pic = current
            if pic.get("original") or (
                pic.get("image_bytes") and not pic.get("thumbnail") and not result.get("original")
            ):
                break
            time.sleep(1)
        else:
            notice = notice or "下载超时，使用已有缓存"
    if not pic.get("image_bytes"):
        raise ValueError(notice or pic.get("image_error") or pic.get("error") or "本地无图片")
    quality = "原图" if pic.get("original") else ("预览图" if pic["thumbnail"] else "普通大图")
    return dict(ref=ref, quality=quality, notice=notice, ocr=ocr(pic["image_bytes"]), time=msg["time"])


def projects_for(model, session, text):
    import wechat_skill as skill

    registry = skill.load_projects(model.store.parent / "projects.json")
    with console.connect(model.data) as db:
        row = db.execute("SELECT project FROM clients WHERE session=?", (session,)).fetchone()
    matches = skill.match_projects(
        registry, text=text, session=session, project_name=row[0] if row else ""
    )
    return [dict(name=m["name"], path=m["path"], reasons=m["reasons"]) for m in matches]


def send(args, model):
    """Single explicit attempt. Text submission and interactive sharing have distinct results."""
    session = args.session
    validate_session(model, session)
    def request():
        peer = next((s for s in model.overview()["sessions"] if s["id"] == session), None)
        if not peer:
            raise ValueError("当前账号找不到此会话")
        return dict(session=session, name=peer["name"], replyScope=model.reply_scope)

    if args.direct:
        if not args.file:
            raise ValueError("--direct 仅用于附件，文字默认直发")
        import wechat_direct
        return wechat_direct.direct(model, request(), args.file, execute=args.execute)
    if args.file:
        paths, size = wechat_share.local_files(args.file)
        target = model.share_target(request()) if args.execute else ""
        result = wechat_share.present(paths, target, probe=not args.execute)
        return dict(mode="wechat-share", recipientConfirmation=True, count=len(paths), bytes=size, **result)
    text = sys.stdin.read(4001) if args.stdin else args.text
    if not text.strip() or "\0" in text or len(text.encode()) > 4000:
        raise ValueError("回复需要 1 至 4000 个 UTF-8 字节")
    if not wechat_native.supported(session, model.account):
        raise ValueError("当前会话不支持文字直发")
    if not args.execute:
        available = "send" in model.bridge.probe()[1]
        return dict(mode="text", bytes=len(text.encode()), ready=available)
    result = model.handle("send", dict(request(),text=text.strip()))
    return dict(mode="text", **result)


def run_send(args):
    try:
        result = send(args, model_for(args.store))
    except (ValueError, OSError, sqlite3.Error) as error:
        result = {"error": str(error) if isinstance(error, ValueError) and str(error)
                  else "请检查本机会话、文件和访问权限"}
    print(json.dumps(result, ensure_ascii=False))
    if result.get("unknown"):
        return 3
    if result.get("error") or result.get("ready") is False:
        return 2
    return 1 if result.get("cancelled") else 0


def execute(args, model):
    session = args.session
    if args.command == "desk":
        if args.operation in ("diagnose", "repair"):
            if not args.approve_model or not session or not args.id or not args.version:
                raise ValueError("需明确授权模型并指定会话、编号和版本")
            if args.operation == "repair" and not args.approve_patch:
                raise ValueError("需明确授权在独立工作树修改和测试")
            return wechat_jobs.assisted(
                model,
                session,
                args.id,
                args.version,
                args.providers,
                args.operation == "repair",
                args.test,
                args.budget,
                args.adaptive,
            )
        return desk.control(
            model,
            "desk" if args.operation == "status" else args.operation,
            dict(vars(args), session=session or ""),
        )
    if args.command == "ledger" and args.operation in ("agenda", "journal"):
        with console.connect(model.data) as db:
            if args.operation == "journal":
                return ledger.journal(db, session, args.project)
            return ledger.agenda(
                db.execute("SELECT * FROM tasks"), dt.date.today(), session, args.project
            )
    if args.command == "ledger" and args.operation == "progress":
        with console.connect(model.data) as db:
            return ledger.project_view(db, args.project, session)
    if args.command == "daily":
        return ledger.daily(model, args.date, session)
    if args.command == "ledger" and args.operation in ("list", "export"):
        with console.connect(model.data) as db:
            db.execute("BEGIN")
            rows = [dict(r) for r in db.execute("SELECT * FROM tasks ORDER BY updated DESC,id DESC")]
            rows = [
                t
                for t in rows
                if all(
                    getattr(args, k) is None or getattr(args, k) == t[k]
                    for k in (
                        "session",
                        "project",
                        "status",
                        "category",
                        "priority",
                        "assignee",
                        "milestone",
                    )
                )
            ]
            if args.operation == "export":
                for t in rows:
                    t["history"] = ledger.timeline(db, t["session"], t["id"])
            return rows
    if args.command == "ledger" and args.operation == "history":
        with console.connect(model.data) as db:
            return ledger.timeline(db, session, args.id)
    validate_session(model, session)
    if args.command == "portrait":
        return model.handle("portrait", dict(session=session, replyScope=model.reply_scope, member=args.member))
    if args.command == "screen":
        result = screenshot(model, session, args.ref, args.download)
        result["candidate"] = ledger.classify(result["ocr"], result["time"])
        result["projects"] = projects_for(model, session, result["ocr"])
        if args.record:
            if not result["ocr"]:
                raise ValueError("未识别到文字，未登记")
            candidate = result["candidate"] or dict(title="核对截图内容", category="跟进")
            with console.connect(model.data, True) as db:
                db.execute("BEGIN IMMEDIATE")
                if db.execute(
                    "SELECT 1 FROM tasks WHERE session=? AND source=?", (session, result["ref"])
                ).fetchone():
                    raise ValueError("图片已登记")
                result["task"] = ledger.save(
                    db,
                    session,
                    dict(
                        candidate,
                        detail=result["ocr"][:4000],
                        status="待确认",
                        project=args.project
                        or ledger.default_project(
                            model,
                            session,
                            db.execute(
                                "SELECT project FROM clients WHERE session=?", (session,)
                            ).fetchone(),
                        ),
                        source=result["ref"],
                        occurred=result["time"],
                        reason="本机 OCR 提取，待核对",
                    ),
                )
        return result
    if args.command == "client":
        fields = {
            k: getattr(args, k)
            for k in ("notes", "preference", "project", *desk.DEFAULT)
            if getattr(args, k) is not None
        }
        if args.watch is not None:
            fields["watching"] = args.watch == "on"
        if args.authorize_faq:
            fields["authorizeFaq"] = True
        if fields:
            model.handle("client", dict(fields, session=session))
        with console.connect(model.data) as db:
            row = db.execute("SELECT * FROM clients WHERE session=?", (session,)).fetchone()
            tasks = db.execute(
                "SELECT id,title,status,project,version,due FROM tasks WHERE session=? ORDER BY updated DESC",
                (session,),
            )
            return dict(
                profile={**dict(row), **desk.policy(db, session)} if row else {},
                tasks=[dict(t) for t in tasks],
                projects=projects_for(model, session, ""),
            )
    if args.command == "scan":
        if args.days:
            batch = model.messages(session, args.days, "", args.limit)
            with console.connect(model.data, args.commit) as db:
                c = db.execute("SELECT project FROM clients WHERE session=?", (session,)).fetchone()
                items = ledger.propose(
                    db, session, batch["rows"], ledger.default_project(model, session, c), args.commit
                )
                return dict(items=items, more=batch["more"], cursorChanged=False)
        return ledger.incremental(model, session, args.commit, args.limit)
    params = {
        k: getattr(args, k)
        for k in [*ledger.LIMITS, "source", "reason", "version", "id", "change"]
        if getattr(args, k) is not None
    }
    if args.when:
        params["occurred"] = int(dt.datetime.fromisoformat(args.when).timestamp())
    if args.operation == "add":
        if "project" not in params:
            with console.connect(model.data) as db:
                client = db.execute("SELECT project FROM clients WHERE session=?", (session,)).fetchone()
            params["project"] = ledger.default_project(model, session, client)
        if args.id or args.change:
            raise ValueError("新增事项不接受原事项编号")
    elif not args.id or not args.version:
        raise ValueError("编辑需要 --id 和 --version")
    if args.operation == "merge":
        if not args.change or not args.change_version:
            raise ValueError("需要 --change 和 --change-version")
        params["changeVersion"] = args.change_version
    elif args.operation == "edit" and "source" in params:
        params["changeSource"] = params.pop("source")
    return model.handle(
        "applychange" if args.operation == "merge" else "task", dict(params, session=session)
    )


def run(args):
    result = execute(args, model_for(args.store))
    if getattr(args, "operation", None) == "export":
        if not args.output:
            raise ValueError("导出需指定 --output，已有文件不会覆盖")
        with os.fdopen(os.open(args.output, os.O_CREAT | os.O_WRONLY | os.O_EXCL, 0o600), "w") as file:
            json.dump(result, file, ensure_ascii=False, indent=2)
        result = {"count": len(result)}
    print(json.dumps(result, ensure_ascii=False, indent=2))
    return int(isinstance(result, dict) and result.get("state") in ("失败", "测试失败", "未复现"))


def register(sub):
    def parser(name, help):
        p = sub.add_parser(name, help=help)
        p.set_defaults(handler=run)
        p.add_argument("--store", type=Path, default=events.DEFAULT_STORE)
        p.add_argument("--session", required=name not in ("ledger", "daily", "desk"))
        return p

    p = parser("send", "检查文字回复或附件分享，显式 --execute 才执行，输出 JSON")
    p.allow_abbrev = False
    p.set_defaults(handler=run_send)
    content = p.add_mutually_exclusive_group(required=True)
    content.add_argument("--text", help="指定纯文字，敏感内容建议使用 --stdin")
    content.add_argument("--stdin", action="store_true", help="从标准输入读取文字")
    content.add_argument("--file", action="append", type=Path, help="文件、图片、视频路径，可重复指定最多 9 次")
    p.add_argument("--direct", action="store_true", help="附件经自己的微信机器人中转到指定会话，全程无弹窗；默认只做本地检查")
    p.add_argument("--execute", action="store_true", help="执行发送；附件未指定 --direct 时打开官方分享窗口")

    p = parser("portrait", "按当前会话全部历史在本机生成用户画像")
    p.add_argument("--member", default="", help="指定群成员原始 ID")
    p = parser("client", "读取或更新客户项目、沟通偏好、背景和增量提取设置")
    for k in (
        "project",
        "preference",
        "notes",
        "contacts",
        "contract",
        "release",
        "environment",
        "maintenance",
        "question",
        "answer",
    ):
        p.add_argument("--" + k)
    p.add_argument("--mode", choices=desk.MODES)
    p.add_argument("--media", action=argparse.BooleanOptionalAction, default=None)
    p.add_argument("--window", type=int, choices=(20, 30, 45, 60))
    p.add_argument("--quota", type=int)
    p.add_argument("--model-limit", type=int)
    p.add_argument("--authorize-faq", action="store_true")
    p.add_argument("--watch", choices=("on", "off"))
    p = parser("desk", "客服中心、处理进度、人工接管及授权项目排查")
    p.add_argument(
        "operation",
        choices=(
            "status",
            "schedule",
            "retrycase",
            "retryjob",
            "takeover",
            "evidence",
            "diagnose",
            "repair",
            "ack",
            "audit",
            "memory",
        ),
    )
    for k in ("id", "version", "minutes", "seq", "hour"):
        p.add_argument("--" + k, type=int)
    p.add_argument("--project")
    p.add_argument("--providers", default="codex")
    p.add_argument("--approve-model", action="store_true")
    p.add_argument("--approve-patch", action="store_true")
    p.add_argument("--budget", type=int, default=3)
    p.add_argument("--adaptive", action="store_true")
    p.add_argument("--test", nargs=argparse.REMAINDER)
    p = parser("ledger", "管理项目台账，查询、关联变更、导出版本记录")
    p.add_argument(
        "operation",
        choices=("list", "progress", "agenda", "journal", "history", "add", "edit", "merge", "export"),
    )
    for k in ("id", "version", "change", "change-version"):
        p.add_argument("--" + k, type=int)
    for k in [*ledger.LIMITS, "reason", "source", "when"]:
        p.add_argument(
            "--" + k,
            choices={
                "category": ledger.TYPES,
                "status": ledger.STATES,
                "priority": ledger.PRIORITIES,
            }.get(k),
        )
    p.add_argument("--output", type=Path)
    p = parser("scan", "仅分析新增文字，--days 改为指定时段回查，--commit 保存至待确认")
    p.add_argument("--commit", action="store_true")
    p.add_argument("--days", type=int, choices=(1, 7, 30))
    p.add_argument("--limit", type=int, default=300, choices=(80, 300, 1000, 5000))
    p = parser("daily", "本机生成当日工作简报")
    p.add_argument("--date", type=dt.date.fromisoformat, default=dt.date.today())
    p = parser("screen", "按消息引用读取截图并本机识别中英文")
    p.add_argument("--ref", help="原消息分库名#行号，省略选最近图片")
    p.add_argument("--download", action="store_true", help="缓存缺少原图时请求此图片一次")
    p.add_argument("--record", action="store_true", help="将识别结果登记为待确认事项")
    p.add_argument("--project")
