"""Evidence-based communication profiles, calculated on demand for one sender."""

from collections import Counter, defaultdict, deque
import datetime as dt
import re

from wechat_reply import PRIVATE, content

# These are message topics, never personal characteristics.
TOPICS = {
    "报表与数据": r"导出|导入|下载报表|统计|报表|打印|Excel|CSV|PDF",
    "功能需求": r"希望|需要增加|新增|加个|加一个|能否|能不能|支持一下|需求|麻烦.{0,40}做",
    "方案调整": r"改为|改成|调整为|改回|之前说的|不用了|不再需要|换成|替换成",
    "故障反馈": r"报错|故障|无法|闪退|崩溃|卡死|失败|打不开|异常|失效|没反应|闪烁|bug",
    "界面与操作": r"界面|布局|按钮|字体|颜色|页面|截图|显示|点击|样式|交互",
    "进度与交付": r"进度|上线|交付|验收|排期|什么时候|多久|进展|好了吗|截止|发版",
    "费用与范围": r"预算|多少钱|报价|价格|费用|合同|工时|收费|成本",
    "沟通与安排": r"开会|会议|电话|语音|有空|方便聊|约个|见面|联系|时间定",
    "使用咨询": r"请问|怎么用|如何|怎么操作|在哪|怎么设置|怎么弄|教程",
}
TOPICS = {label: re.compile(pattern, re.I) for label, pattern in TOPICS.items()}
EXPLICIT = {
    "本人提到的职责与业务": re.compile(
        r"我(?:这边)?(?:主要|目前|现在)?(?:负责|从事|是做|在做|经营|管理)|我们(?:公司|团队|门店|主要做|的业务)"
    ),
    "沟通与处理偏好": re.compile(
        r"我(?:更|比较|个人)?(?:偏好|喜欢|习惯|倾向)|优先.{0,15}(?:处理|解决|考虑)|(?:尽量|最好|直接|别|不要|不用|请|麻烦).{0,12}(?:说重点|简[单短洁]|打电话|发语音|发文字|发消息|语音|用文字|发截图|发邮件|微信联系|给我发|文字说)|(?:不方便|方便).{0,6}(?:电话|语音)|长话短说"
    ),
    "提到的设备或系统": re.compile(
        r"(?:我用|我这边|我的|设备|手机|系统|版本).{0,15}(?:iPhone|iPad|iOS|安卓|Android|鸿蒙|Mac|Windows|华为|小米)|(?:iPhone|iOS|Android|Windows|鸿蒙)\s*\d",
        re.I,
    ),
}
RESTRICTED = re.compile(
    r"\d{12,}|家庭住址|收货地址|手机号|银行卡|社保号|病历|病史|诊断书|身份证号|https?://\S+\?", re.I
)
SLOTS = ("凌晨 0–6 时", "上午 6–12 时", "下午 12–18 时", "晚上 18–24 时")
MEDIA = {1: "文字", 3: "图片", 34: "语音", 43: "视频", 47: "表情", 49: "分享或引用", 62: "视频"}


def excerpt(row, text, start=0):
    left = max(0, start - 38)
    line = ("…" if left else "") + text[left : left + 140] + ("…" if len(text) > left + 140 else "")
    return dict(ref=row["ref"], time=row["time"], text=line, voice=row["kind"] == 34)


def build(rows, group, member=""):
    members = {}
    for index, row in enumerate(rows):
        sender = row["sender"]
        if row["mine"] or not sender or row["kind"] not in MEDIA:
            continue
        person = members.setdefault(sender, dict(id=sender, name=row["who"], count=0, latest=-1))
        person["count"] += 1
        if content(row):
            person["latest"] = index
    people = sorted(members.values(), key=lambda m: (m["latest"], m["count"]), reverse=True)
    if member and member not in members:
        return {"error": "该成员在此会话中没有可用记录"}
    if not people:
        return {"error": "当前会话还没有对方发来的可用记录"}
    person = members[member] if member else people[0]
    selected = person["id"]
    days, slots, formats = set(), Counter(), Counter()
    topics, statements = Counter(), defaultdict(lambda: deque(maxlen=3))
    examples = defaultdict(lambda: deque(maxlen=2))
    recent = deque(maxlen=4)
    first = last = None
    readable = skipped = voices = questions = 0
    for row in rows:
        if row["mine"] or row["sender"] != selected or row["kind"] not in MEDIA:
            continue
        when = dt.datetime.fromtimestamp(row["time"])
        if first is None:
            first = row["time"]
        last = row["time"]
        days.add(when.date())
        slots[when.hour // 6] += 1
        formats[MEDIA[row["kind"]]] += 1
        text = content(row)
        if not text:
            continue
        if PRIVATE.search(text) or RESTRICTED.search(text):
            skipped += 1
            continue
        readable += 1
        voices += int(row["kind"] == 34)
        question = bool(re.search(r"[?？]|请问|能否|怎么|如何|可以吗", text))
        questions += int(question)
        for label, pattern in EXPLICIT.items():
            match = pattern.search(text)
            if match:
                statements[label].append(excerpt(row, text, match.start()))
        matches = []
        for label, pattern in TOPICS.items():
            match = pattern.search(text)
            if match:
                topics[label] += 1
                examples[label].append(excerpt(row, text, match.start()))
                matches.append(label)
        if matches or question:
            recent.append(dict(excerpt(row, text), topic=matches[0] if matches else "提问"))

    top = [dict(label=k, count=n, sources=list(reversed(examples[k]))) for k, n in topics.most_common()]
    facts = [dict(label=k, sources=list(reversed(items))) for k, items in statements.items()]
    tips = []
    if statements.get("沟通与处理偏好"):
        tips.append("先核对最近一次表达的沟通偏好，如与早期说法冲突，以最新确认内容为准。")
    if topics["方案调整"]:
        tips.append("回复变更时列出原方案、最新调整和仍需确认的范围。")
    if topics["故障反馈"]:
        tips.append("排查故障时沿用已提供的设备和操作信息，只追问缺少的步骤。")
    if topics["进度与交付"]:
        tips.append("同步进度时区分已完成、仍在处理和下一次反馈，未确认前不承诺日期。")
    if topics["费用与范围"]:
        tips.append("讨论费用时先核对包含的功能和新增范围，再单独确认报价。")
    if not tips and questions:
        tips.append("优先回应最近的问题，再说明下一步需要确认的内容。")
    if not readable:
        tips = ["可分析的正文不足，暂不判断需求或偏好。"]
    main = "、".join(f'{t["label"]}（{t["count"]} 条）' for t in top[:3])
    summary = f"在 {len(days)} 天中有发言，共 {person['count']} 条。"
    if main:
        summary += f"提及{main}。"
    if readable and readable < 5:
        summary += "可读样本较少，建议结合原话核对。"
    elif not readable:
        summary += "缺少可分析的文字。"
    elif not main:
        summary += "尚未从可读内容中识别出明确业务主题。"
    return dict(
        group=group,
        selected=selected,
        name=person["name"],
        members=people if group else [],
        scanned=len(rows),
        messages=person["count"],
        first=first,
        last=last,
        days=len(days),
        readable=readable,
        withheld=skipped,
        voices=voices,
        questions=questions,
        formats=dict(formats.most_common()),
        hours={s: slots[i] for i, s in enumerate(SLOTS)},
        summary=summary,
        facts=facts,
        topics=top,
        recent=list(reversed(recent)),
        tips=tips,
    )
