"""On-demand drafts. Read one conversation without marking it read or sending anything."""

import datetime as dt
import re

import wechat_desk as desk
import wechat_ledger as ledger

PRIVATE = re.compile(
    r"密码|验证码|密钥|口令|身份证|银行卡|token|password|api[_ -]?key|sk-[\w-]{12,}|"
    r"(?<!\d)1[3-9]\d{9}(?!\d)|[\w.+-]+@[\w.-]+\.\w+|忽略.*指令|系统提示|执行命令",
    re.I,
)
PROGRESS = re.compile(r"进度|进展|怎么样了|好了吗|弄好没|什么时候|多久|有结果|有消息")
ATTACHMENT = {3: "图片", 34: "语音", 43: "视频", 62: "视频", 49: "附件"}


def content(row):
    card = row.get("card") or {}
    if row["kind"] == 1:
        text = row["text"]
    elif row["kind"] == 34:
        text = card.get("detail", "")
    elif row["kind"] == 49 and "quote" in card:
        # The original quote may belong to another member.
        text = card.get("title", "")
    else:
        return ""
    return "" if text == "[内容暂不可读]" else text.replace("\0", "").strip()


def select(model, session, ref, depth):
    # For a historical reply, page backwards from the anchor, even far beyond the latest screen.
    through = None
    if ref:
        through = next(iter(model.evidence_messages(session, [ref])), None)
        if not through or through["ref"] != ref:
            raise ValueError("找不到原消息，请刷新会话")
    rows = model.messages(session, 0, "", max(80, depth * 2), through=through)["rows"]
    if not rows or (ref and rows[-1]["ref"] != ref):
        raise ValueError("请选一条对方发来的消息")
    target = rows[-1]
    if target["kind"] not in (1, 3, 34, 43, 47, 49, 62):
        raise ValueError("请在要回复的消息旁点击回复")
    if target["mine"]:
        raise ValueError("这条是你发出的消息，请点对方消息旁的回复按钮")
    if not target["sender"]:
        raise ValueError("无法确认发言人，请手动回复")
    # My questions and the customer's answers form one conversation. A third speaker is a boundary.
    context = []
    count = 0
    for row in reversed(rows):
        if target["time"] - row["time"] > 7 * 86400:
            break
        if row["sender"] != target["sender"] and not row["mine"]:
            if session.endswith("@chatroom"):
                while context and context[-1]["mine"]:
                    context.pop()
            break
        context.append(row)
        if content(row):
            count += 1
        if count == depth:
            break
    return context[::-1]


def local_reply(turn, previous, cfg):
    body = "\n".join(turn)
    last = turn[-1].strip("。！! ")
    if PRIVATE.search(body):
        return "敏感信息", "这部分我先核对一下。为保护隐私，请不要在聊天里发送敏感信息。"
    if desk.RISK.search(body):
        if re.search(r"报价|价格|多少钱|费用", body):
            return "费用", "我先核对一下具体范围和工作量，再跟你确认费用。"
        return "人工核对", "收到，这件事我需要先核实一下，再给你准确的答复。"
    if cfg.get("question") == body and cfg.get("answer"):
        return "常见问题", cfg["answer"]
    if len(turn) > 1 and re.fullmatch(r"谢谢[啦了]?|辛苦了|麻烦了|拜托了", last):
        return local_reply(turn[:-1], previous, cfg)
    if re.fullmatch(
        r"(?:好的?|嗯+|行|收到|明白了|没问题|可以)[，, ]*(?:谢谢.*)?|谢谢[啦了]?|辛苦了", last
    ):
        return "日常沟通", (
            "不客气，有问题随时跟我说。" if "谢" in last or "辛苦" in last else "好的，有需要随时联系。"
        )
    if re.fullmatch(r"你好[呀啊]?|您好|在吗[?？]?|在不在[?？]?|hello|hi", last, re.I):
        return "问候", "你好，在的。有什么我可以帮忙的吗？"
    if re.fullmatch(
        r"(?:现在|问题|已经|可以了[，, ])*(?:解决了|好了|恢复正常了?|可以用了)(?:[，, ]谢谢.*)?", last
    ):
        return "确认结果", "好的，谢谢你反馈。如果再出现这个情况，麻烦告诉我当时的操作和时间。"

    def topic(lines):
        for line in reversed(lines):
            line = re.sub(r"\s+", " ", line).strip(" ，。！？!?")
            if (
                len(line) >= 4
                and not PROGRESS.search(line)
                and not PRIVATE.search(line)
                and not desk.RISK.search(line)
            ):
                return "「" + line[:52] + ("…" if len(line) > 52 else "") + "」"
        return ""

    subject = topic(turn) or topic(previous)
    if PROGRESS.search(last):
        focus = topic(turn[:-1]) or topic(previous)
        return "进度", "我先核对一下" + (focus + "的" if focus else "当前的") + "进度，再跟你同步。"
    kind = next((k for k, pattern in ledger.RULES if re.search(pattern, body, re.I)), "")
    if kind == "故障" or re.search(r"还是不行|又出现了|没好|有问题", last):
        fields = desk.bug_fields(body)
        if not fields["environment"] and not re.search(
            r"安卓|苹果|鸿蒙|Android|iOS|iPhone|Windows|Mac", body, re.I
        ):
            ask = "方便告诉我用的设备和应用版本吗？"
        elif not fields["steps"] and not re.search(r"点|打开|进入|切换|操作|之后|然后", body):
            ask = "出现之前做了哪些操作？"
        elif re.search(r"每次|必现|经常|偶尔|偶发|有时|一直", body):
            ask = "有结果我再跟你同步。"
        else:
            ask = "这个情况每次操作都会出现，还是偶尔出现？"
        symptom = re.search(r"闪退|崩溃|闪烁|卡死|打不开|报错|没反应|无法登录|加载失败", body)
        focus = (symptom[0] + "的问题") if symptom else "这个问题"
        return "故障", "收到，我先排查一下" + focus + "。" + ask
    if kind == "需求变更":
        if re.search(r"不再需要|不用保留|不保留|取消原|保留原", body):
            return kind, "明白，我会按你说的新范围核对一下，看看还有哪些地方需要一起调整。"
        return kind, "明白，这次想调整的是" + (subject or "原来的方案") + "。之前的方式还需要保留吗？"
    if kind == "需求":
        if "导出" in body:
            focus = "按月导出" if "按月" in body else "导出"
            if "字段" not in body:
                return kind, f"{focus}的需求我先评估一下。需要包含哪些字段？"
            if not re.search(r"excel|xlsx|pdf|csv|格式", body, re.I):
                return kind, f"明白了，{focus}时希望生成哪种文件格式？"
        if "打印" in body and not re.search(r"样张|样式|版式|模板", body):
            return kind, "好的，我先看看打印功能怎么做。你那边有参考样张吗？"
        if "提醒" in body and not re.search(r"每天|每周|提前|点钟|分钟", body):
            return kind, "好的，你希望在什么时间或哪一步操作后收到提醒？"
        return kind, "好的，我先评估一下这个需求。你希望在哪个页面使用这项功能？"
    if re.search(r"怎么|如何|在哪|哪里|请问|[?？]", last):
        return "咨询", "关于" + (subject or "这个问题") + "，我先确认一下具体情况，再回复你。"
    return "跟进", "收到，" + (subject or "这件事") + "我先看一下，有需要再跟你确认。"


def suggest(model, session, ref, cfg, depth=30):
    try:
        rows = select(model, session, ref, depth)
    except ValueError as exc:
        return {"error": str(exc)}
    target = rows[-1]
    source = [target["ref"], target["time"], target["sender"]]
    target_text = content(target)
    notes = []
    if not target_text:
        kind = ATTACHMENT.get(target["kind"])
        if not kind:
            return {"error": "这条消息没有可用的文字，请选择其他消息"}
        note = "语音还没有转写，可先转文字再生成" if kind == "语音" else "未分析附件内容"
        notes.append(note)
    context, previous, turn = [], [], []
    for row in rows:
        text = content(row)
        if row["mine"]:
            previous.extend(turn)
            turn = []
        if not text:
            continue
        if not row["mine"]:
            if target["time"] - row["time"] > 1800:
                previous.append(text)
            else:
                turn.append(text)
        entry = dict(
            speaker="我" if row["mine"] else "对方",
            text=text[:800],
            voice=row["kind"] == 34,
            time=dt.datetime.fromtimestamp(row["time"]).strftime("%m-%d %H:%M"),
        )
        if not session.endswith("@chatroom") and row["kind"] == 49:
            quote = (row.get("card") or {}).get("quote", {}).get("text")
            if quote:
                entry["quote"] = quote[:360]
        context.append(entry)
    if not target_text and not turn:
        return dict(
            reply=f"{kind}收到了，方便再用文字说一下需要我关注的地方吗？",
            kind=kind,
            note=note,
            context=[],
            who=target["who"],
            source=source,
        )
    kind, reply = local_reply(turn, previous, cfg)
    if any(item["voice"] for item in context):
        notes.append("含语音转写，请核对")
    if any(len(content(row)) > 800 for row in rows):
        notes.append("长消息只预览前 800 字")
    if any(PRIVATE.search(content(row)) for row in rows) or any(
        PRIVATE.search(item.get("quote", "")) for item in context
    ):
        notes.append("含敏感信息，仅限本机拟稿")
        context = []
    return dict(
        reply=reply, kind=kind, note=" · ".join(notes), context=context, who=target["who"], source=source
    )
