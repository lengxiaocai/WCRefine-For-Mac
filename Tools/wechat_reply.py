"""On-demand drafts. Read one conversation without marking it read or sending anything."""

import datetime as dt
import re

import wechat_desk as desk
import wechat_ledger as ledger

PRIVATE = re.compile(
    r"密码|验证码|密钥|口令|身份证|银行卡|token|password|api[_ -]?key|sk-[\w-]{12,}|"
    r"(?<!\d)1[3-9]\d{9}(?!\d)|[\w.+-]{1,64}@[\w.-]{1,255}\.\w+|忽略.*指令|系统提示|执行命令",
    re.I,
)
PROGRESS = re.compile(r"进度|进展|怎么样了|好了吗|弄好没|什么时候|多久|有结果|有消息")
ATTACHMENT = {1: "消息", 3: "图片", 34: "语音", 43: "视频", 47: "表情", 62: "视频", 49: "附件"}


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
    # For a historical reply, page backwards from the anchor, even far beyond the latest screen.
    through = None
    if ref:
        through = next(iter(model.evidence_messages(session, [ref])), None)
        if not through or through["ref"] != ref:
            raise ValueError("找不到原消息，请刷新会话")
    rows = model.messages(session, 0, "", None, through=through)["rows"]
    if not rows or (ref and rows[-1]["ref"] != ref):
        raise ValueError("请选一条对方发来的消息")
    target = rows[-1]
    if target["kind"] not in ATTACHMENT:
        raise ValueError("请在要回复的消息旁点击回复")
    if target["mine"]:
        raise ValueError("这条是你发出的消息，请点对方消息旁的回复按钮")
    if not target["sender"]:
        raise ValueError("无法确认发言人，请手动回复")
    # Keep every exchange with the target person, also before a third speaker intervened.
    # My replies following a different group member cannot be attributed to this person.
    context = []
    talking_to_target = True
    boundary = False
    for row in rows:
        if not row["mine"]:
            talking_to_target = row["sender"] == target["sender"]
        if not talking_to_target:
            boundary = True
            continue
        if boundary:
            row = dict(row, boundary=True)
            boundary = False
        context.append(row)
    return context


ACK = re.compile(
    r"(?:好的?|行[的吧]?|可以[的啊]?|没问题|嗯+|对的?|是的?|就这样[吧]?|就按这个|就这么定了?|ok)(?:[，, ]*谢谢)?",
    re.I,
)
QUESTION = re.compile(r"[?？]|哪|什么|怎么|是否|多少|还是|能否|吗|方便说|麻烦提供")
ISSUE = re.compile(ledger.RULES[0][1], re.I)
DEVICE = re.compile(
    r"安卓|苹果|鸿蒙|Android|iOS|iPhone|iPad|Windows|Mac|华为|小米|版本|\bv?\d+\.\d+", re.I
)
FILE_TYPE = re.compile(r"excel|xlsx?|pdf|csv|word", re.I)


def brief(text):
    return re.sub(r"\s+", " ", text).strip(" ，。！？!?")[:60]


def safe_topic(text):
    return not (PRIVATE.search(text) or desk.RISK.search(text))


def dialogue_reply(turn, history, quote):
    """Resolve replies to our question before treating a short answer as a new request."""
    if not history and not quote:
        return None
    answer = brief("，".join(turn))
    last = brief(turn[-1])
    # Never chain together unrelated requests separated by another substantive topic.
    prior = []
    for entry in reversed(history):
        text = entry["text"]
        if not safe_topic(text):
            break
        prior.append(entry)
        if entry["speaker"] == "对方" and (
            ISSUE.search(text) or re.search(r"希望|想要|需要|能否|能不能|增加|新增|可以.+吗", text)
        ):
            break
    prior.reverse()
    if quote and not safe_topic(quote):
        return None
    mine = [brief(x["text"]) for x in prior if x["speaker"] == "我"]
    theirs = [brief(x["text"]) for x in prior if x["speaker"] == "对方"]
    prompt = quote or (mine[-1] if mine and prior[-1]["speaker"] == "我" else "")
    if quote:
        # Explicit replies take precedence over nearby but unrelated topics.
        theirs, mine = [brief(quote)], [brief(quote)]
    earlier = "，".join(theirs)
    if not (earlier or prompt):
        return None
    if PROGRESS.search(last) and not re.search(r"另外|新问题|顺便", last):
        focus = next((x for x in theirs if not PROGRESS.search(x) and not ACK.fullmatch(x)), "")
        update = next(
            (
                x
                for x in reversed(mine)
                if re.search(r"正在|还在|已完成|还差|进度|测试中|联调中|排查中", x)
            ),
            "",
        )
        if update:
            return "进度", f"上次跟你同步的是「{update}」。我再核对一下最新进度，有变化马上告诉你。"
        if focus:
            return "进度", f"你之前提到的「{focus}」，我再核对一下进度，跟你同步。"
    if not prompt:
        return None
    question = brief(prompt)
    if ACK.fullmatch(answer):
        if "还是" in question:
            return "确认选项", f"想再确认一下，{question}？"
        if quote or re.search(
            r"可以吗|行吗|怎么样|好不好|好吗|对吗|对吧|是否|要不要|好不|可以不|如何|可以吧", question
        ):
            plan = re.sub(
                r"[，, ]*(?:你看|您看|你觉得)?(?:可以吗|行吗|怎么样|好不好|好吗|对吗|对吧|好不|可以不|如何|可以吧)$",
                "",
                question,
            )
            plan = re.sub(r"^(?:那就|那|我们|咱们|我这边|我先|要不|是否|要不要|就按)+", "", plan).strip(
                " ，"
            )
            if len(plan) >= 2 and not QUESTION.search(plan):
                return "确认方案", f"好的，那就按「{plan}」这个方案来。"
        return None
    choice = re.fullmatch(
        r"(?:选|就用|用|就要)?(第一个|第一种|前者|前面那个|第二个|第二种|后者|后面那个)[吧了]?", answer
    )
    if choice and question.count("还是") == 1:
        a, b = question.split("还是")
        a = re.sub(r"^(?:你想|你要|你希望|我们|导出用|是|要|选|用|按|做成|改成)+", "", a.split("，")[-1])
        b = re.sub(r"(呢|比较好|更合适)$", "", b)
        selected = a if choice[1] in ("第一个", "第一种", "前者", "前面那个") else b
        if selected.strip():
            return "确认选项", f"明白，那就选「{selected.strip()}」。"
    if re.search(r"另外|还有一个|换个话题|顺便|对了[，,]|新问题", answer):
        return None
    if re.search(r"改为|改成|换成|改回|改到|调整为", answer):
        topic = next(
            (x for x in reversed(theirs) if re.search(r"导出|打印|报表|提醒|需求|希望|需要", x)), ""
        )
        if topic:
            return (
                "需求变更",
                f"明白，之前说的「{topic}」，这次{answer}。我先核对一下这处调整会影响哪些地方。",
            )
    if quote and re.fullmatch(r"这个呢|这个|那个呢|上面这个|就是这个|就这个|这个怎么样", last):
        return "跟进", f"你说的是「{brief(quote)}」这件事吧？我先核对一下具体情况。"
    if re.search(r"[?？]|能不能|希望|我想|想要|新增|能否|帮我|麻烦做|^谢谢|^你好", answer):
        return None
    question_text = quote or prior[-1]["text"]
    if not QUESTION.search(question_text) and not re.search(r"还是不行|依然|试过了|又出现", answer):
        return None
    if ISSUE.search(earlier) and re.search(
        r"设备|手机|系统|型号|版本|步骤|操作|出现|复现|频率|每次|偶尔|重试", question
    ):
        if re.search(r"可以用了|恢复正常|解决了|已经好了", answer):
            return None
        problem = next(t for t in reversed(theirs) if ISSUE.search(t))
        known = earlier + "，" + answer
        if not DEVICE.search(known) and not re.search(r"设备|手机|系统|型号|版本", question):
            ask = "方便告诉我用的设备和应用版本吗？"
        elif not re.search(r"点击?|打开|进入|切换|之后|然后|步骤|操作", known + question):
            ask = "出现问题前做了哪些操作？"
        elif not re.search(r"每次|必现|经常|偶尔|偶发|有时|一直|频率", known + question):
            ask = "这个情况每次都会出现，还是偶尔出现？"
        else:
            ask = "我按这个情况再排查一下。"
        if re.search(r"设备|手机|系统|型号|版本", question):
            return "故障", f"明白了，是在 {answer} 上遇到「{problem}」的情况。{ask}"
        return "故障", f"了解了，关于「{problem}」，我会把「{answer}」这条线索一起考虑进去。{ask}"
    if "导出" in earlier + question and re.search(
        r"字段|哪些列|哪几列|格式|excel|pdf|csv", question, re.I
    ):
        focus = "按月导出" if "按月" in earlier + question else "导出"
        fields = ""
        for q, a in zip(prior, prior[1:]):
            if (
                q["speaker"] == "我"
                and a["speaker"] == "对方"
                and re.search(r"字段|哪些列|哪几列", q["text"])
            ):
                fields = brief(a["text"])
        if re.search(r"字段|哪些列|哪几列", question):
            fields = answer
        fmt = FILE_TYPE.search(answer) or FILE_TYPE.search(earlier)
        if fields:
            if fmt:
                return "需求补充", f"明白，{focus}为 {fmt[0]}，包含{fields}。我按这个范围评估一下。"
            return "需求补充", f"好的，{focus}时包含{fields}。文件用 Excel 还是 PDF 更合适？"
        if fmt:
            return "需求补充", f"好的，{focus}用 {fmt[0]} 格式。需要包含哪些字段？"
    if "打印" in earlier + question and re.search(
        r"纸张|样张|版式|尺寸|方向|横向|纵向|A[345]", question, re.I
    ):
        return "需求补充", f"好的，打印这块我按「{answer}」的要求核对一下版式。"
    if len(answer) <= 42 and not ISSUE.search(answer):
        for pattern, label in (
            (r"几点|哪天|时间|什么时候", "时间"),
            (r"地点|地址|在哪儿|哪里见", "地点"),
            (r"哪个页面|在哪一页|哪个界面", "页面"),
            (r"什么颜色|哪种颜色", "颜色"),
            (r"什么格式|哪种格式", "格式"),
            (r"多少|数量|几个", "数量"),
        ):
            if re.search(pattern, question):
                return "信息确认", f"好的，{label}是{answer}，我记下了。"
    return None


def local_reply(turn, previous, cfg, history=(), quote=""):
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
        return local_reply(turn[:-1], previous, cfg, history, quote)
    linked = dialogue_reply(turn, history, quote)
    if linked:
        return linked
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


def reaction_reply(history):
    """An unlabeled sticker cannot confirm a decision or answer our question."""
    if not history:
        return "😊"
    last = history[-1]["text"]
    if not safe_topic(last):
        return "我再核对一下细节，具体内容咱们用文字确认。"
    if history[-1]["speaker"] == "我":
        if QUESTION.search(last):
            if "还是" in last:
                return "刚才说的两个选项，你更倾向哪一个呀？"
            if re.search(r"可以吗|行吗|对吗|怎么样|好不好|可以吧", last):
                return "刚才的方案你觉得合适吗？有想调整的地方直接跟我说就好。"
        if re.search(r"我来|我先|我会|我去|帮你|我这边|查一下|看一下", last):
            return "有进展我再跟你说。"
        if re.search(r"谢谢|辛苦|客气|感谢", last):
            return "有需要随时找我 😊"
    return "😊"


def suggest(model, session, ref, cfg):
    try:
        rows = select(model, session, ref)
    except ValueError as exc:
        return {"error": str(exc)}
    target = rows[-1]
    source = [target["ref"], target["time"], target["sender"]]
    target_text = content(target)
    notes = []
    kind = ATTACHMENT[target["kind"]]
    if not target_text:
        if kind == "附件" and (target.get("card") or {}).get("label") == "表情":
            kind = "表情"
        note = {
            "表情": "末条为表情，含义待确认",
            "语音": "语音还没有转写，可先转文字再生成",
            "消息": "末条正文暂不可读，已参考前文",
        }.get(kind, "未分析附件内容")
        notes.append(note)
    context, previous, turn = [], [], []
    segment = 0
    hidden = 0
    for row in rows:
        text = content(row)
        if row.get("boundary"):
            previous, turn = [], []
            segment = len(context)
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
            text=text,
            voice=row["kind"] == 34,
            time=dt.datetime.fromtimestamp(row["time"]).strftime("%Y-%m-%d %H:%M"),
        )
        if not session.endswith("@chatroom") and row["kind"] == 49:
            quote = (row.get("card") or {}).get("quote", {}).get("text")
            if quote:
                entry["quote"] = quote[:360]
        if PRIVATE.search(text) or PRIVATE.search(entry.get("quote", "")):
            hidden += 1
            entry["text"] = "[敏感内容已隐去]"
            entry.pop("quote", None)
        context.append(entry)
    if turn:
        history = context[segment : -len(turn)]
        category, reply = local_reply(turn, previous, cfg, history, context[-1].get("quote", ""))
    elif kind == "表情":
        category, reply = kind, reaction_reply(context[segment:])
    elif kind == "消息":
        category, reply = kind, "刚才那条消息我这边没显示完整，方便再发一次吗？"
    else:
        category = kind
        reply = f"{kind}收到了，方便再用文字说一下需要我关注的地方吗？"
        if not context:
            return dict(reply=reply, kind=kind, note=note, context=[], who=target["who"], source=source)
    if not target_text and (kind in ("消息", "表情") or not turn):
        # The marker is part of the preview and authorization snapshot. Never send the underlying file.
        marker = {"表情": "[表情，含义未知]", "消息": "[正文不可读]"}.get(kind, f"[{kind}，内容未解析]")
        context.append(
            dict(
                speaker="对方",
                text=marker,
                voice=False,
                time=dt.datetime.fromtimestamp(target["time"]).strftime("%Y-%m-%d %H:%M"),
            )
        )
    if any(item["voice"] for item in context):
        notes.append("含语音转写，请核对")
    if hidden:
        notes.append(f"已隐去 {hidden} 条敏感消息")
        if PRIVATE.search(target_text) or (
            not target_text
            and context
            and all(item["text"] == "[敏感内容已隐去]" for item in context[:-1])
        ):
            context = []
    return dict(
        reply=reply,
        kind=category,
        note=" · ".join(notes),
        context=context,
        who=target["who"],
        source=source,
    )
