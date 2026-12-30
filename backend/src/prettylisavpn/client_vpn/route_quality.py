"""Short-lived scoring. No durable device blacklist or traffic inspection."""

from collections import Counter, defaultdict
from dataclasses import dataclass, field
from datetime import datetime, timedelta
from typing import Any
from uuid import UUID

from sqlalchemy import func, or_, select
from sqlalchemy.sql import ColumnElement

from prettylisavpn.client_vpn.model import ClientLeaseRecord as Lease
from prettylisavpn.fleet.method_check_model import MethodCheckRecord
from prettylisavpn.fleet.method_check_model import RelayCheckRecord as Check

type PathKey = tuple[str, UUID | None, UUID]
COOLDOWN = timedelta(minutes=15)
FAILURES = {"VPN_SETUP_TIMEOUT", "VPN_NODE_UNAVAILABLE"}
type Priority = tuple[bool, bool, bool, float, float]


@dataclass
class Evidence:
    successes: int = 0
    failures: dict[UUID, datetime] = field(default_factory=dict)
    recovered: datetime | None = None
    personal: datetime | None = None
    last_success: datetime | None = None

    def block_until(self, now: datetime) -> datetime | None:
        recent = sorted(
            (
                at
                for at in self.failures.values()
                if now - COOLDOWN < at <= now and (not self.recovered or at > self.recovered)
            ),
            reverse=True,
        )
        if len(recent) >= 3 and len(recent) >= self.successes * 2:
            return recent[2] + COOLDOWN
        return None

    def score(self) -> float:
        return (self.successes + 1) / (self.successes + len(self.failures) + 2)


class Quality:
    def __init__(self, now: datetime):
        self.now = now
        self.paths: dict[PathKey, Evidence] = defaultdict(Evidence)
        self.probes: Counter[tuple[str, UUID, bool]] = Counter()
        self.retries: Counter[tuple[str, UUID]] = Counter()

    def priority(self, key: PathKey, verified: bool = False) -> Priority:
        method, relay, _ = key
        e = self.paths[key]
        passed = self.probes[method, relay, True] if relay else 0
        failed = self.probes[method, relay, False] if relay else 0
        return (
            bool(e.personal and (not e.last_success or e.personal > e.last_success)),
            bool(relay and self.retries[method, relay] >= 2),
            not verified,
            -e.score(),
            -(passed + 1) / (passed + failed + 2),
        )


def evidence_query(now: datetime, method: str | None = None) -> ColumnElement[Any]:
    """Include short-lived route hints in the existing account-lock round trip."""
    start = now - COOLDOWN
    leases = select(
        func.jsonb_agg(
            func.jsonb_build_array(
                Lease.method,
                Lease.relay_node_id,
                Lease.node_id,
                Lease.device_id,
                Lease.verified_at,
                Lease.removed_at,
                Lease.code,
                Lease.activated_at.is_not(None),
            )
        )
    ).where(Lease.created_at <= now, or_(Lease.verified_at > start, Lease.removed_at > start))
    checks = select(
        func.jsonb_agg(
            func.jsonb_build_array(
                Check.method, Check.relay_id, Check.exit_id, Check.checked_at, Check.status
            )
        )
    ).where(
        Check.checked_at > now - timedelta(hours=1),
        Check.checked_at <= now,
        Check.status.in_(("HEALTHY", "FAILED")),
        Check.code.in_(
            (
                "FULL_CHECK_PASSED",
                "MANAGED_CHECK_PASSED",
                "HANDSHAKE_FAILED",
                "DNS_FAILED",
                "HTTPS_FAILED",
                "EGRESS_IP_MISMATCH",
            )
        ),
    )
    daily = select(
        func.jsonb_agg(func.jsonb_build_array(MethodCheckRecord.method, MethodCheckRecord.attempts))
    ).where(MethodCheckRecord.day >= now.date() - timedelta(days=1))
    if method:
        leases = leases.where(Lease.method == method)
        checks = checks.where(Check.method == method)
        daily = daily.where(MethodCheckRecord.method == method)
    return func.jsonb_build_array(
        leases.scalar_subquery(), checks.scalar_subquery(), daily.scalar_subquery()
    )


def quality(data: list[Any] | None, now: datetime, device: UUID | None = None) -> Quality:
    result = Quality(now)
    start = now - COOLDOWN
    if not data:
        return result
    for m, relay, node, owner, verified, removed, code, active in data[0] or []:
        r, n, d = UUID(relay) if relay else None, UUID(node), UUID(owner)
        v = datetime.fromisoformat(verified) if verified else None
        end = datetime.fromisoformat(removed) if removed else None
        if v and start < v <= now:
            e = result.paths[m, r, n]
            e.successes += 1
            if device == d:
                e.last_success = max(v, e.last_success or v)
        elif not v and end and start < end <= now:
            if active and device == d:
                e = result.paths[m, r, n]
                e.personal = max(end, e.personal or end)
                if r:
                    result.retries[m, r] += 1
            if code in FAILURES:
                e = result.paths[m, r, n]
                e.failures[d] = max(end, e.failures.get(d, end))
    for name, relay, node, checked, status in data[1] or []:
        result.probes[name, UUID(relay), status == "HEALTHY"] += 1
        if status != "HEALTHY":
            continue
        result.paths[name, UUID(relay), UUID(node)].recovered = datetime.fromisoformat(checked)
    for name, attempts in data[2] or []:
        for a in attempts:
            if a.get("tested") is not True or a.get("code") != "SERVICE_CHECK_PASSED":
                continue
            try:
                at = datetime.fromisoformat(a["at"])
                if at.tzinfo and start < at <= now:
                    entry = result.paths[
                        name, UUID(a["relay"]) if a.get("relay") else None, UUID(a["node"])
                    ]
                    entry.recovered = max(entry.recovered or at, at)
            except (KeyError, TypeError, ValueError):
                continue
    return result
