"""Local attribution, workload and financial summaries. No model or network calls."""

from collections import defaultdict
from decimal import Decimal
import json
import re

import wechat_ledger as ledger

FOLLOW = re.compile(
    r"上次|之前|又出现|又来了|还是不行|还没好|还没解决|老问题|同样的问题|仍然|进展如何|处理得怎么样"
)
ADDENDUM = re.compile(
    r"^(?:上次|之前|那个|这个|同样的|老|的|又|问题|故障|bug|还没解决|出现|来了|还是不行|还没好|仍然|进展如何|处理得怎么样|了|吗|呢|[？?，,。！!\s])+$",
    re.I,
)


def link(db, session, project, sender, body, item, first, now, allow):
    if not sender:
        return None, ""
    follow = FOLLOW.search(body)
    exact = item["category"] in ("需求", "故障")
    if not follow and not exact:
        return None, ""
    category = "故障" if follow and item["category"] == "跟进" else item["category"]
    candidates = db.execute(
        """SELECT t.* FROM tasks t JOIN changes c ON t.id=c.task AND c.version=1
            WHERE t.session=? AND t.project=? AND c.sender=? AND t.category=? AND t.status!='已归档'
            AND coalesce(t.requested,t.created)<=? AND (t.title=? OR ?)
            ORDER BY t.updated DESC LIMIT 20""",
        (session, project, sender, category, first["stamp"], item["title"], int(bool(follow))),
    ).fetchall()
    if not candidates:
        return None, ""
    matches = [r for r in candidates if r["detail"] == body and exact]
    recent = [
        r
        for r in candidates
        if r["status"] != "已完成"
        and 0 <= first["stamp"] - (r["requested"] or r["created"]) <= 7 * 86400
    ]
    targets = [r for r in recent if r in matches] if matches else recent
    if (
        allow
        and len(targets) == 1
        and (
            matches
            or (
                follow
                and len(body) < 80
                and ADDENDUM.fullmatch(body)
                and len(candidates) == 1
                and re.search("问题|故障|不行|出现|还没好|bug", body, re.I)
            )
        )
    ):
        t = targets[0]
        if t["severity"] != "P0":
            saved = ledger.save(
                db,
                session,
                dict(
                    id=t["id"],
                    version=t["version"],
                    sender=sender,
                    reason="同一发言人追问 · " + body[:500],
                    changeSource=first["ref"],
                    occurred=first["stamp"],
                ),
                now,
            )
            return saved, "追加到原工单 #" + str(t["id"])
    choices = matches or candidates
    return (
        None,
        ("疑似复发 " if choices[0]["status"] == "已完成" else "可能关联 ")
        + "、".join("#" + str(t["id"]) for t in choices[:3])
        + "，请核对",
    )


def memory(db, session, project):
    rows = db.execute(
        """SELECT t.id,t.title,t.category,t.status,t.updated,t.due,t.environment,t.scope,t.version,
                (SELECT count(*) FROM desk_sources i WHERE i.task=t.id) evidence
            FROM tasks t WHERE t.session=? AND t.project=? AND t.status!='已归档'
            ORDER BY t.updated DESC,t.id DESC""",
        (session, project),
    ).fetchall()
    contexts = list(dict.fromkeys(r["environment"] for r in rows if r["environment"]))[:5]
    return dict(
        project=project,
        total=len(rows),
        open=sum(r["status"] != "已完成" for r in rows),
        environments=contexts,
        history=[dict(r) for r in rows[:30]],
    )


def accumulate(wallet, t):
    for key in ("fee", "quote", "paid", "cost"):
        if not t[key]:
            wallet.setdefault("missing", set()).add(key)
        else:
            wallet[key] = wallet.get(key, Decimal()) + Decimal(t[key])


def amounts(wallet):
    missing = wallet.get("missing", set())
    result = {
        k: format(wallet[k], ".2f") + ("（部分）" if k in missing else "") if k in wallet else "未填"
        for k in ("quote", "paid", "cost", "fee")
    }
    result["estimate"] = result.pop("fee")
    for k, a, b in (("balance", "quote", "paid"), ("net", "paid", "cost")):
        result[k] = "待核对" if a in missing or b in missing else format(wallet[a] - wallet[b], ".2f")
    return result


def workload(rows, today):
    groups = {}
    load = defaultdict(list)
    for t in rows:
        if t["parent"]:
            continue
        key = t["session"], t["project"]
        g = groups.setdefault(
            key,
            dict(
                session=key[0],
                project=key[1],
                hours=Decimal(),
                spent=Decimal(),
                money={},
                pending=0,
                late=0,
                blocked=0,
                overrun=0,
                unpriced=0,
                critical=0,
                open=0,
                conflicts=[],
                deadlines=[],
            ),
        )
        estimate = Decimal(t["hours"] or 0)
        spent = Decimal(t["spent"] or 0)
        g["hours"] += estimate
        g["spent"] += spent
        if t["hours"] and spent > estimate:
            g["overrun"] += 1
        if t["currency"] and any(t[k] for k in ("fee", "quote", "paid", "cost")):
            accumulate(g["money"].setdefault(t["currency"], {}), t)
        if t["status"] in ("已完成", "已归档"):
            continue
        g["open"] += 1
        g["pending"] += t["status"] == "待确认"
        g["blocked"] += bool(t["blocker"])
        g["critical"] += t["severity"] == "P0"
        g["unpriced"] += t["scope"] == "新增待报价" and not t["quote"]
        if t["due"]:
            g["late"] += t["due"] < today
            g["deadlines"].append(dict(id=t["id"], title=t["title"], date=t["due"], owner=t["assignee"]))
            if t["assignee"]:
                load[t["assignee"], t["due"]].append((key, t["id"], max(Decimal(), estimate - spent)))
    for (who, day), items in load.items():
        hours = sum(i[2] for i in items)
        if len(items) > 1 or hours > 8:
            for key in set(i[0] for i in items):
                groups[key]["conflicts"].append(
                    dict(
                        owner=who,
                        date=day,
                        hours=str(hours),
                        count=len(items),
                        ids=[i[1] for i in items if i[0] == key],
                    )
                )
    for g in groups.values():
        g["deadlines"].sort(key=lambda r: (r["date"], r["id"]))
        g["conflicts"].sort(key=lambda r: r["date"])
        g["money"] = {code: amounts(wallet) for code, wallet in g["money"].items()}
        for k in ("hours", "spent"):
            g[k] = format(g[k], ".2f")
    return sorted(
        groups.values(),
        key=lambda g: (-g["critical"], -g["late"], -g["blocked"], -g["open"], g["project"]),
    )


def tasks_at(db, session, end):
    """Use a ticket's last recorded version strictly before the report cutoff."""
    rows = db.execute(
        """SELECT t.id,t.session,coalesce(t.created,initial.at,t.updated) AS created,
                  t.category,t.status,t.hours,t.fee,t.currency,t.project,t.blocker,t.updated,t.parent,
                  (SELECT min(at) FROM changes WHERE task=t.id AND version>1 AND at<?) AS first_update
           FROM tasks t LEFT JOIN changes initial ON t.created IS NULL
             AND initial.task=t.id AND initial.version=1
           WHERE coalesce(t.created,initial.at,t.updated)<? AND (? IS NULL OR t.session=?)""",
        (end, end, session, session),
    )
    for row in rows:
        ticket = dict(row)
        if row["updated"] >= end:
            # Current dashboards usually need no snapshot reads. Older snapshots
            # may lack fields added later, which must not inherit today's values.
            change = db.execute(
                "SELECT snapshot FROM changes WHERE task=? AND at<? ORDER BY version DESC LIMIT 1",
                (row["id"], end),
            ).fetchone()
            if not change:
                continue
            snapshot = json.loads(change[0])
            for field in ("category", "status", "hours", "fee", "currency", "project", "blocker"):
                ticket[field] = snapshot.get(field, "")
            # parent is set only at the final, read-only merge revision.
            ticket["parent"] = None
        yield ticket


def activity(db, start, end, session):
    """Sum recorded changes of cumulative figures, including work on older tickets."""
    actual = Decimal()
    finance = {}
    figures = {}
    rows = db.execute(
        """SELECT c.task,c.snapshot,p.snapshot FROM changes c
        JOIN tasks t ON t.id=c.task
        LEFT JOIN changes p ON p.task=c.task AND p.version=c.version-1
        WHERE c.at>=? AND c.at<? AND (? IS NULL OR c.session=?)
        AND (t.parent IS NULL OR c.version<t.version)""",
        (start, end, session, session),
    )
    for task, new, old in rows:
        current = json.loads(new)
        previous = json.loads(old) if old else {}
        actual += Decimal(current.get("spent") or 0) - Decimal(previous.get("spent") or 0)
        for code in set((previous.get("currency"), current.get("currency"))):
            if not code:
                continue
            changes = figures.setdefault((task, code), {})
            for k in ("quote", "paid", "cost", "fee"):
                before = previous.get(k, "") if previous.get("currency") == code else ""
                after = current.get(k, "") if current.get("currency") == code else ""
                if before != after:
                    changes[k] = changes.get(k, Decimal()) + Decimal(after or 0) - Decimal(before or 0)
    for (_, code), amount in figures.items():
        if any(k in amount for k in ("quote", "paid", "cost")):
            accumulate(
                finance.setdefault(code, {}),
                {k: str(amount[k]) if k in amount else "" for k in ("quote", "paid", "cost", "fee")},
            )
    return actual, {code: amounts(w) for code, w in finance.items()}


def response_metrics(db, opened, session, end, statuses):
    """First response belongs to the original report. Overdue checks use the latest follow-up."""
    opened_ids = {t["id"] for t in opened}
    delays = []
    unanswered = 0
    stale = []
    latest = {}
    first = {}
    for r in db.execute(
        """SELECT i.task,i.session,i.seq,i.stamp,i.state
        FROM desk_sources i
        WHERE i.stamp<? AND (? IS NULL OR i.session=?) ORDER BY i.stamp,i.seq""",
        (end, session, session),
    ):
        if r["task"] not in statuses:
            continue
        if r["state"] != "已关联":
            first.setdefault(r["task"], r)
        latest[r["task"]] = r

    def response(r):
        if r["session"].endswith("@chatroom"):
            hit = db.execute(
                """SELECT stamp FROM desk_responses WHERE task=? AND stamp<?
                AND (stamp,seq)>(?,?) ORDER BY stamp,seq LIMIT 1""",
                (r["task"], end, r["stamp"], r["seq"]),
            ).fetchone()
        else:
            hit = db.execute(
                """SELECT stamp FROM desk_inbox WHERE session=? AND state='人工接管'
                AND stamp<? AND (stamp,seq)>(?,?) ORDER BY stamp,seq LIMIT 1""",
                (r["session"], end, r["stamp"], r["seq"]),
            ).fetchone()
        return hit[0] if hit else None

    for key, last in latest.items():
        origin = first.get(key, last)
        if key in opened_ids:
            answered = response(origin)
            if answered is not None:
                delays.append(answered - origin["stamp"])
            elif end - origin["stamp"] >= 86400:
                unanswered += 1
        if (
            statuses[key] not in ("已完成", "已归档")
            and 86400 <= end - last["stamp"] <= 30 * 86400
            and response(last) is None
        ):
            stale.append(key)
    return delays, unanswered, stale
