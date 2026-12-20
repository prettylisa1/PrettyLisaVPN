"""Short-lived route evidence for a single requested relay method."""

from datetime import datetime, timedelta
from enum import IntEnum
from uuid import UUID

from sqlalchemy import or_, select
from sqlalchemy.ext.asyncio import AsyncSession

from prettylisavpn.client_vpn.model import ClientLeaseRecord
from prettylisavpn.fleet.method_check_model import MethodCheckRecord, RelayCheckRecord
from prettylisavpn.fleet.model import FleetObservationRecord

type Pair = tuple[UUID, UUID]  # relay, exit
WINDOW = timedelta(hours=1)
RETRY = timedelta(minutes=5)
FAILURES = {"HANDSHAKE_FAILED", "DNS_FAILED", "HTTPS_FAILED", "EGRESS_IP_MISMATCH"}


class Rank(IntEnum):
    VERIFIED = 0
    UNKNOWN = 1
    RETRY = 2
    FAILED = 3


class Routes:
    def __init__(self, now: datetime) -> None:
        self.now = now
        self.latest: dict[Pair, tuple[datetime, bool]] = {}
        self.tried: set[Pair] = set()

    def record(self, pair: Pair, at: datetime, code: str) -> None:
        if at.tzinfo is None or not self.now - WINDOW <= at <= self.now:
            return
        if code not in FAILURES and code not in {
            "FULL_CHECK_PASSED",
            "MANAGED_CHECK_PASSED",
            "SERVICE_CHECK_PASSED",
            "VERIFIED",
        }:
            return
        if pair not in self.latest or at > self.latest[pair][0]:
            self.latest[pair] = at, code not in FAILURES

    def rank(self, pair: Pair) -> Rank:
        if pair in self.latest:
            at, passed = self.latest[pair]
            if not passed and self.now - at < timedelta(minutes=15):
                return Rank.FAILED
            if passed and pair not in self.tried:
                return Rank.VERIFIED
        return Rank.RETRY if pair in self.tried else Rank.UNKNOWN


async def route_history(
    session: AsyncSession, method: str, user: UUID, device: UUID, now: datetime
) -> Routes:
    routes = Routes(now)
    for row in await session.scalars(
        select(RelayCheckRecord).where(
            RelayCheckRecord.method == method,
            RelayCheckRecord.checked_at >= now - WINDOW,
            RelayCheckRecord.status.in_(("HEALTHY", "FAILED")),
        )
    ):
        if row.checked_at and row.code:
            routes.record((row.relay_id, row.exit_id), row.checked_at, row.code)
    # A probe initiated by a relay towards an exit tests the forwarding direction.
    # Reverse node checks and other managed protocols are not equivalent.
    if method == "wireguard_relay":
        obs = FleetObservationRecord
        for source, target, at, data in await session.execute(
            select(obs.source_id, obs.node_id, obs.observed_at, obs.data).where(
                obs.method == "wireguard", obs.observed_at >= now - WINDOW
            )
        ):
            if source and data.get("mode") == "SYNTHETIC" and data.get("cleanup_confirmed"):
                routes.record((source, target), at, str(data.get("code")))

    checks = await session.scalars(
        select(MethodCheckRecord.attempts).where(
            MethodCheckRecord.method == method,
            MethodCheckRecord.day >= now.date() - timedelta(days=1),
        )
    )
    for attempts in checks:
        for attempt in attempts:
            if attempt.get("tested") is not True:
                continue
            try:
                pair = UUID(str(attempt["relay"])), UUID(str(attempt["node"]))
                routes.record(
                    pair, datetime.fromisoformat(str(attempt["at"])), str(attempt["code"])
                )
            except (KeyError, ValueError):
                continue

    # Active leases and the account's own recent history use existing partial/quota indexes.
    lease = ClientLeaseRecord
    for relay, exit_id, verified, owner, removed in await session.execute(
        select(
            lease.relay_node_id, lease.node_id, lease.verified_at, lease.device_id, lease.removed_at
        ).where(
            lease.method == method,
            lease.relay_node_id.is_not(None),
            or_(
                lease.removed_at.is_(None),
                (lease.user_id == user) & (lease.created_at >= now - WINDOW),
            ),
        )
    ):
        if relay is None:
            continue
        if verified:
            routes.record((relay, exit_id), verified, "VERIFIED")
        elif owner == device and removed and now - RETRY <= removed <= now:
            # An interrupted setup is a retry hint for this device only.
            routes.tried.add((relay, exit_id))
    return routes
