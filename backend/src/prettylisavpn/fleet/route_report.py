"""Dashboard-only aggregate outcomes; no session, device or account identifiers."""

from collections import Counter, defaultdict
from datetime import datetime, timedelta
from math import ceil
from typing import Any

from sqlalchemy import select, true
from sqlalchemy.ext.asyncio import AsyncSession

from prettylisavpn.client_vpn.model import ClientLeaseRecord as L
from prettylisavpn.client_vpn.route_quality import evidence_query, quality
from prettylisavpn.devices.model import DeviceRecord
from prettylisavpn.fleet.method_check_model import RelayCheckRecord
from prettylisavpn.fleet.model import FleetNodeRecord
from prettylisavpn.product_analytics.activity import is_test_account
from prettylisavpn.product_analytics.domain import PlanFilter, selected_plans
from prettylisavpn.product_analytics.plans import lease_plan_expression
from prettylisavpn.users.model import UserRecord

PERIODS = {"1h": (3600, 12), "24h": (86400, 24), "7d": (604800, 7), "30d": (2592000, 30)}


def metrics(times: list[float], errors: Counter[str]) -> dict[str, Any]:
    times.sort()
    return dict(
        success=len(times),
        failed=errors.total(),
        errors=dict(errors),
        mean=round(sum(times) / len(times), 2) if times else None,
        p95=round(times[ceil(len(times) * 0.95) - 1], 2) if times else None,
    )


async def route_report(session: AsyncSession, now: datetime, plan: PlanFilter) -> dict[str, Any]:
    nodes = dict(
        (await session.execute(select(FleetNodeRecord.id, FleetNodeRecord.name))).tuples().all()
    )
    query = (
        select(
            L.created_at,
            L.verified_at,
            L.code,
            L.method,
            L.relay_node_id,
            L.node_id,
            L.traffic_mode,
            DeviceRecord.platform,
            UserRecord.email,
            L.removed_at,
        )
        .select_from(L)
        .join(UserRecord, UserRecord.id == L.user_id)
        .join(DeviceRecord, DeviceRecord.id == L.device_id)
        .where(
            L.created_at >= now - timedelta(days=30),
            L.created_at <= now,
            true() if plan is None else lease_plan_expression().in_(selected_plans(plan)),
        )
    )
    type Group = tuple[str, str, str, str, str]
    groups: dict[str, dict[Group, tuple[list[float], Counter[str]]]] = {
        period: defaultdict(lambda: ([], Counter())) for period in PERIODS
    }
    trend = {k: [[0, 0] for _ in range(count)] for k, (_, count) in PERIODS.items()}
    omitted: Counter[str] = Counter()
    for created, v, code, m, r, n, mode, platform, email, end in await session.execute(query):
        if is_test_account(email):
            continue
        key = (m, nodes[r] if r else "—", nodes[n], mode or "unknown", platform.value)
        age = (now - created).total_seconds()
        for period, (seconds, count) in PERIODS.items():
            if age >= seconds:
                continue
            if not v and (
                not end
                or not code
                or code in {"VPN_SESSION_EXPIRED", "VPN_ACCESS_ENDED", "VPN_RESERVATION_EXPIRED"}
            ):
                omitted[period] += 1
                continue
            times, errors = groups[period][key]
            bucket = trend[period][count - 1 - int(age * count / seconds)]
            if v:
                times.append(max(0, (v - created).total_seconds()))
                bucket[0] += 1
            else:
                errors[code] += 1
                bucket[1] += 1
    periods = {
        k: dict(
            omitted=omitted[k],
            trend=trend[k],
            rows=[
                dict(method=m, relay=r, exit=n, mode=mode, platform=p, **metrics(*values))
                for (m, r, n, mode, p), values in sorted(group.items())
            ],
        )
        for k, group in groups.items()
    }
    current = quality(await session.scalar(select(evidence_query(now))), now)
    blocks = [
        dict(
            method=m,
            relay=nodes[r] if r else "—",
            exit=nodes[n],
            until=until.isoformat(),
            reason="MULTIPLE_DEVICES",
        )
        for (m, r, n), e in current.paths.items()
        if (until := e.block_until(now))
    ]
    checks = []
    for c in await session.scalars(
        select(RelayCheckRecord).where(RelayCheckRecord.checked_at >= now - timedelta(hours=1))
    ):
        if not c.checked_at:
            continue
        checks.append(
            dict(
                method=c.method,
                relay=nodes[c.relay_id],
                exit=nodes[c.exit_id],
                status=c.status,
                code=c.code,
                at=c.checked_at.isoformat(),
            )
        )
    return dict(periods=periods, quarantine=blocks, checks=checks)
