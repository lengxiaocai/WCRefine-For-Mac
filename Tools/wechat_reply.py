"""On-demand drafts. Read one conversation without marking it read or sending anything."""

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


def select(model, session, ref):
    rows = model.messages(session, 0, "", 80)["rows"]
    if ref:
        end = next((i for i, row in enumerate(rows) if row["ref"] == ref), None)
        rows = rows[: end + 1] if end is not None else list(model.evidence_messages(session, [ref]))
    rows = [r for r in rows if r["kind"] in (1, 3, 34, 43, 47, 49, 62)]
    if not rows or (ref and rows[-1]["ref"] != ref):
        raise ValueError("请选一条对方发来的消息")
    target = rows[-1]
    if target["mine"]:
        raise ValueError("这条是你发出的消息，请点对方消息旁的回复按钮")
    if not target["sender"]:
        raise ValueError("无法确认发言人，请手动回复")
    # Stop at another participant. In a group our replies may address somebody else.
    context = []
    for row in reversed(rows):
        if target["time"] - row["time"] > 86400:
            break
        if row["sender"] != target["sender"] and (not row["mine"] or session.endswith("@chatroom")):
            break
        context.append(row)
        if len(context) == 12:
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
    if re.fullmatch(r"(?:好的?|嗯+|行|收到|明白了|没问题|可以)[，, ]*(?:谢谢.*)?|谢谢.*|辛苦了", last):
        return "日常沟通", (
            "不客气，有问题随时跟我说。" if "谢" in last or "辛苦" in last else "好的，有需要随时联系。"
        )
    if re.fullmatch(r"你好[呀啊]?|您好|在吗[?？]?|在不在[?？]?|hello|hi", last, re.I):
        return "问候", "你好，在的。有什么我可以帮忙的吗？"
    if re.search(r"解决了|已经好了|恢复正常|可以用了", last):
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
        else:
            ask = "这个情况每次操作都会出现，还是偶尔出现？"
        return "故障", "收到，" + (subject or "这个问题") + "我会再核对一下。" + ask
    if kind == "需求变更":
        return kind, "明白，这次想调整的是" + (subject or "原来的方案") + "。之前的方式还需要保留吗？"
    if kind == "需求":
        ask = (
            "导出时需要包含哪些字段？"
            if "导出" in body and "字段" not in body
            else "这项功能主要在哪个场景下使用？"
        )
        return kind, "收到，" + (subject or "这个需求") + "我先评估一下。" + ask
    if re.search(r"怎么|如何|在哪|哪里|请问|[?？]", last):
        return "咨询", "关于" + (subject or "这个问题") + "，我先确认一下具体情况，再回复你。"
    return "跟进", "收到，" + (subject or "这件事") + "我先看一下，有需要再跟你确认。"


def suggest(model, session, ref, cfg):
    try:
        rows = select(model, session, ref)
    except ValueError as exc:
        return {"error": str(exc)}
    target = rows[-1]
    source = [target["ref"], target["time"], target["sender"]]
    target_text = content(target)
    if not target_text:
        kind = ATTACHMENT.get(target["kind"])
        if not kind:
            return {"error": "这条消息没有可用的文字，请选择其他消息"}
        note = "语音还没有转写，可先转文字再生成" if kind == "语音" else "未分析附件内容"
        return dict(
            reply=f"{kind}收到了，方便再用文字说一下需要我关注的地方吗？",
            kind=kind,
            note=note,
            context=[],
            who=target["who"],
            source=source,
        )
    context, previous, turn = [], [], []
    for row in rows:
        text = content(row)
        if row["mine"] or target["time"] - row["time"] > 1800:
            previous.extend(turn)
            turn = []
        if not text:
            continue
        if not row["mine"]:
            turn.append(text)
        context.append(
            dict(speaker="我" if row["mine"] else "对方", text=text[:800], voice=row["kind"] == 34)
        )
    kind, reply = local_reply(turn, previous, cfg)
    notes = []
    if any(item["voice"] for item in context):
        notes.append("含语音转写，请核对")
    if any(len(content(row)) > 800 for row in rows):
        notes.append("长消息只预览前 800 字")
    if any(PRIVATE.search(content(row)) for row in rows):
        notes.append("含敏感信息，仅限本机拟稿")
        context = []
    return dict(
        reply=reply, kind=kind, note=" · ".join(notes), context=context, who=target["who"], source=source
    )
