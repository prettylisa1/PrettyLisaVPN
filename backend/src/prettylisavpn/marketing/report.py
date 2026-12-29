"""Aggregate only. Raw subject keys stay in the request's transaction."""

from collections import defaultdict
from datetime import date, datetime, time, timedelta
from typing import Any, Literal

from fastapi import HTTPException
from pydantic import BaseModel
from sqlalchemy import text
from sqlalchemy.ext.asyncio import AsyncSession

from prettylisavpn.marketing import ads, evidence
from prettylisavpn.product_analytics.domain import MOSCOW, day

type Row = dict[str, Any]


class Filters(BaseModel):
    start: date
    end: date
    sandbox: bool = False
    model: Literal["first", "last"] = "first"
    window: Literal["7", "30", "60", "90"] = "30"
    currency: Literal["USD", "RUB"] = "USD"
    source: str = ""
    campaign: str = ""
    country: str = ""
    platform: str = ""
    lang: str = ""
    version: str = ""
    plan: str = ""


def choose(touches: list[Row], at: datetime, f: Filters) -> Row:
    valid = [t for t in touches if at - timedelta(days=int(f.window)) <= t["created_at"] <= at]
    if not valid:
        return {}
    if f.model == "first":
        return min(valid, key=lambda v: v["created_at"])
    return max(
        [t for t in valid if t["source"] != "direct"] or valid, key=lambda v: v["created_at"]
    )


def facts(data: dict[str, list[Row]], f: Filters) -> list[Row]:
    touches = {t["id"]: t for t in data["touches"]}
    links: dict[Any, list[Row]] = defaultdict(list)
    for item in data["links"]:
        links[item["user_id"]].append(item)
    out: list[Row] = []

    def add(event: str, at: datetime, t: Row, info: Row, subject: Any = None, **extra: Any) -> None:
        row = dict(
            event=event,
            date=day(at),
            source=t.get("source", "unknown"),
            campaign=t.get("campaign", "unknown"),
            platform=info.get("platform") or "web",
            country=t.get("country") or info.get("country") or "ZZ",
            lang=t.get("lang") or info.get("lang") or "unknown",
            version=info.get("version") or "unknown",
            plan=info.get("plan") or "UNKNOWN",
            subject=subject,
            eligible=t.get("eligible", False),
            **extra,
        )
        out.append(row)

    for t in touches.values():
        add("visit", t["created_at"], t, {})
    for e in data["web"]:
        add(e["event"], e["created_at"], touches.get(e["touch"], {}), e)
    by_install = {
        x["installation"]: uid
        for uid, items in links.items()
        for x in items
        if not x["demo"] and x["installation"]
    }
    # A guest and a registered account may share an installation. Never
    # merge two registered accounts, even when a guest used both devices.
    aliases: dict[Any, set[Any]] = defaultdict(set)
    for uid, items in links.items():
        for item in items:
            if item["demo"] and item["installation"] in by_install:
                aliases[uid].add(by_install[item["installation"]])
    people = {uid: next(iter(ids)) for uid, ids in aliases.items() if len(ids) == 1}
    for i in data["installs"]:
        user = by_install.get(i["id"])
        web = [touches[x["touch"]] for x in links.get(user, []) if x["touch"] in touches]
        inferred = choose(web, i["created_at"], f)
        add(
            "existing" if i["existing"] else "install",
            i["created_at"],
            choose([touches[i["touch"]]], i["created_at"], f)
            if i["touch"] in touches
            else inferred,
            i,
        )
    payments: dict[Any, list[datetime]] = defaultdict(list)
    for p in data["payments"]:
        payments[p["user_id"]].append(p["at"])
    for group in ("users", "vpn", "payments", "gifts"):
        for e in data[group]:
            uid = e["user_id"]
            at = e["at"]
            owned = links.get(uid, []) if uid else []
            # The verified login can arrive after the account was created.
            candidates = [touches[x["touch"]] for x in owned if x["touch"] in touches]
            t = choose(candidates, at, f)
            installed = [
                x
                for x in owned
                if x["installed"]
                and x["installed"] <= at
                and (not t or not x["touch"] or x["touch"] == t["id"])
            ]
            info = {**max(installed, key=lambda x: x["installed"], default={}), **e}
            if not installed:
                info["platform"] = "unknown"
            add(
                e["event"],
                at,
                t,
                info,
                people.get(uid, uid),
                amount=e.get("amount", 0),
                currency=e.get("currency"),
            )
            if group == "gifts":
                for key, action in (("delivered_at", "delivered"), ("redeemed_at", "redeemed")):
                    if e[key]:
                        add(action, at, t, info)
                if e["redeemed_at"] and any(p > e["redeemed_at"] for p in payments[e["recipient"]]):
                    add("recipient_paid", at, t, info)
    return out


DIMS = ("source", "campaign", "country", "platform", "version", "lang", "plan")


def aggregate(rows: list[Row], costs: list[Row], f: Filters, today: date) -> Row:
    def match(r: Row) -> bool:
        return all(not getattr(f, k) or getattr(f, k) == r.get(k) for k in DIMS)

    rates = {c["day"]: float(c["rate"]) for c in costs if c["rate"]}

    def money(value: float, currency: str, d: date) -> float | None:
        if currency == f.currency:
            return value
        if not rates.get(d):
            return None
        return value * rates[d] if currency == "USD" else value / rates[d]

    groups: dict[tuple[str, str], Row] = {}

    def bucket(kind: str, key: str) -> Row:
        return groups.setdefault(
            (kind, key),
            dict(
                kind=kind,
                key=key,
                events={},
                spend=None,
                revenue=0.0,
                giftRevenue=0.0,
                clicks=0,
                impressions=0,
                missing=False,
                users=set(),
                payers=set(),
                active=set(),
                retention={},
                ltv={},
                eligible=0,
                returns=defaultdict(float),
                payback=None,
            ),
        )

    def common(r: Row, d: date) -> list[Row]:
        return [
            bucket("overview", "total"),
            bucket("day", d.isoformat()),
            bucket("campaign", r["source"] + " / " + r["campaign"]),
            bucket("source", r["source"]),
        ]

    bucket("overview", "total")
    for c in costs:
        if not match(c) or not f.start <= c["day"] <= f.end:
            continue
        for b in common(c, c["day"]):
            b["impressions"] += c["impressions"]
            b["clicks"] += c["clicks"]
            value = money(c["micros"] / 1000000, c["currency"], c["day"])
            if value is None:
                b["missing"] = True
            else:
                b["spend"] = (b["spend"] or 0) + value
            if b["kind"] == "campaign":
                b["name"] = c["name"]
    active: dict[Any, set[date]] = defaultdict(set)
    paid: dict[Any, list[Row]] = defaultdict(list)
    for r in rows:
        if r["event"] in ("connected", "reconnected"):
            active[r["subject"]].add(r["date"])
        if r["event"] in ("purchase", "renewal"):
            paid[r["subject"]].append(r)
    cohorts: set[tuple[str, str, Any]] = set()
    for r in rows:
        d = r["date"]
        if not f.start <= d <= f.end or not match(r):
            continue
        event = r["event"]
        subject = r["subject"]
        selected = common(r, d) + [
            bucket(k, r[k]) for k in ("country", "platform", "version", "lang", "plan")
        ]
        for b in selected:
            counts = b["events"]
            counts[event] = counts.get(event, 0) + 1
            if subject:
                b["users"].add(subject)
            if event in ("connected", "reconnected"):
                b["active"].add(subject)
            if event in ("purchase", "renewal", "gift"):
                if subject:
                    b["payers"].add(subject)
                revenue = money(r["amount"] / 100, r["currency"], d)
                if revenue is None:
                    b["missing"] = True
                else:
                    b["revenue"] += revenue
                    if event == "gift":
                        b["giftRevenue"] += revenue
            if r["eligible"] and event in ("connected", "purchase", "gift"):
                b["eligible"] += 1
            if event in ("registration", "demo"):
                member = (b["kind"], b["key"], subject)
                first_seen = member not in cohorts
                cohorts.add(member)
                for n in (1, 3, 7, 14, 30) if first_seen else ():
                    if d + timedelta(days=n) >= today:
                        continue
                    cohort = b["retention"].setdefault(str(n), [0, 0])
                    cohort[1] += 1
                    cohort[0] += int(d + timedelta(days=n) in active[subject])
                if event == "registration":
                    for payment in paid[subject]:
                        age = (payment["date"] - d).days
                        if 0 <= age < 90:
                            value = money(
                                payment["amount"] / 100, payment["currency"], payment["date"]
                            )
                            if value is not None:
                                b["returns"][age] += value
                            else:
                                b["missing"] = True
                    for n in (30, 60, 90):
                        if d + timedelta(days=n) > today:
                            continue
                        point = b["ltv"].setdefault(str(n), [0.0, 0])
                        point[1] += 1
                        for charge in paid[subject]:
                            if d <= charge["date"] < d + timedelta(days=n):
                                amount = money(
                                    charge["amount"] / 100, charge["currency"], charge["date"]
                                )
                                if amount is None:
                                    b["missing"] = True
                                else:
                                    point[0] += amount
    for b in groups.values():
        for k in ("users", "payers", "active"):
            b[k] = len(b[k])
        cumulative = 0.0
        for age, amount in sorted(b.pop("returns").items()):
            cumulative += amount
            if not b["missing"] and b["spend"] and cumulative >= b["spend"]:
                b["payback"] = age
                break
        if b["missing"]:
            b.update(spend=None, revenue=None, giftRevenue=None, ltv={})
    return dict(
        groups=list(groups.values()),
        options={k: sorted({r[k] for r in rows + costs if r.get(k)}) for k in DIMS},
    )


async def report(db: AsyncSession, f: Filters, origin: str) -> Row:
    if not 0 <= (f.end - f.start).days < 90 or f.start.year < 2020 or f.end.year > 2100:
        raise HTTPException(422, "period")
    today = datetime.now(MOSCOW).date()
    start = datetime.combine(f.start, time.min, MOSCOW)
    stop = min(datetime.now(MOSCOW), datetime.combine(f.end + timedelta(days=90), time.min, MOSCOW))
    data = await evidence.fetch(
        db, start, stop, start - timedelta(days=int(f.window)), origin, sandbox=f.sandbox
    )
    costs = await db.execute(
        text("""SELECT c.*,n.name FROM marketing_costs c
 JOIN marketing_campaigns n USING(source,campaign) WHERE day BETWEEN :start AND :end"""),
        dict(start=f.start, end=f.end + timedelta(days=90)),
    )
    result = aggregate(
        facts(data, f), [] if f.sandbox else [dict(v) for v in costs.mappings()], f, today
    )
    result["latest"] = await db.scalar(text("SELECT max(created_at) FROM marketing_imports"))
    result["configured"] = ads.configured()
    return result
