"""Bounded fleet-wide verification of each relay, exit and supported protocol."""

import asyncio
import logging
import secrets
from dataclasses import dataclass
from datetime import UTC, datetime, timedelta
from uuid import UUID, uuid4

from sqlalchemy import or_, select, text, update
from sqlalchemy.ext.asyncio import AsyncSession

from prettylisavpn.client_vpn.methods import METHODS, base_method
from prettylisavpn.client_vpn.model import ClientLeaseRecord
from prettylisavpn.connections import Postgres
from prettylisavpn.fleet.availability import outcome
from prettylisavpn.fleet.domain import Node, Observation
from prettylisavpn.fleet.managed import ManagedVpnMethod
from prettylisavpn.fleet.method_check_model import MethodCheckRecord, RelayCheckRecord
from prettylisavpn.fleet.model import FleetMethodRecord, FleetNodeRecord, FleetObservationRecord
from prettylisavpn.fleet.service import node_value
from prettylisavpn.fleet.wireguard import WireGuardMethod

logger = logging.getLogger(__name__)
type Route = tuple[UUID, UUID, str]
REFRESH = timedelta(minutes=45)
FRESH = timedelta(hours=1)
METHODS_TO_CHECK = sorted(m for m in METHODS if m.endswith("_relay"))


def roster(nodes: dict[UUID, Node], ready: set[tuple[UUID, str]], managed: bool) -> list[Route]:
    relays = [
        n.id for n in nodes.values() if n.group == "INTERMEDIATE" and (n.id, "wireguard") in ready
    ]
    return [
        (relay, target.id, method)
        for method in METHODS_TO_CHECK
        if managed or method == "wireguard_relay"
        for target in nodes.values()
        if target.group != "INTERMEDIATE"
        and (target.id, "wireguard" if base_method(method) == "wireguard" else "managed") in ready
        for relay in relays
    ]


@dataclass
class Matrix:
    nodes: dict[UUID, Node]
    ready: set[tuple[UUID, str]]
    routes: list[Route]
    checks: dict[Route, RelayCheckRecord]

    @classmethod
    async def load(cls, session: AsyncSession, managed: bool) -> "Matrix":
        nodes = {
            n.id: node_value(n)
            for n in await session.scalars(
                select(FleetNodeRecord).where(FleetNodeRecord.enabled).order_by(FleetNodeRecord.id)
            )
        }
        ready = {
            (m.node_id, m.method)
            for m in await session.scalars(
                select(FleetMethodRecord).where(
                    FleetMethodRecord.state == "READY",
                    FleetMethodRecord.public_key.is_not(None),
                    FleetMethodRecord.configured_at.is_not(None),
                )
            )
        }
        checks = {
            (r.relay_id, r.exit_id, r.method): r
            for r in await session.scalars(select(RelayCheckRecord))
        }
        return cls(nodes, ready, roster(nodes, ready, managed), checks)

    def summary(self, now: datetime) -> dict[str, int]:
        counts = dict(total=len(self.routes), healthy=0, failed=0, unknown=0, pending=0, running=0)
        for key in self.routes:
            row = self.checks.get(key)
            if row and row.claim_until and row.claim_until > now:
                counts["running"] += 1
            if row and row.checked_at and now - FRESH <= row.checked_at <= now:
                counts[
                    {"HEALTHY": "healthy", "FAILED": "failed"}.get(row.status or "", "unknown")
                ] += 1
            else:
                counts["pending"] += 1
        return counts

    def route_summary(self, now: datetime) -> dict[str, int]:
        groups: dict[tuple[UUID, UUID], list[Route]] = {}
        for key in self.routes:
            groups.setdefault((key[0], key[1]), []).append(key)
        counts = dict(total=len(groups), healthy=0, failed=0, unknown=0, pending=0, running=0)
        for keys in groups.values():
            rows = [self.checks[k] for k in keys if k in self.checks]
            if any(r.claim_until and r.claim_until > now for r in rows):
                counts["running"] += 1
            states = [
                r.status or "UNKNOWN"
                for r in rows
                if r.checked_at and now - FRESH <= r.checked_at <= now
            ]
            if not states:
                counts["pending"] += 1
                continue
            status = outcome(states, len(states) == len(keys))
            counts[status.lower() if status in ("HEALTHY", "FAILED") else "unknown"] += 1
        return counts

    def due(self, now: datetime) -> list[Route]:
        due = []
        for key in self.routes:
            row = self.checks.get(key)
            if row and row.reserved_until and row.reserved_until > now:
                continue
            if row and row.checked_at and now - row.checked_at < REFRESH:
                continue
            due.append(key)
        return sorted(
            due,
            key=lambda k: (
                (self.checks[k].checked_at if k in self.checks else None)
                or datetime.min.replace(tzinfo=UTC)
            ),
        )


@dataclass(frozen=True)
class Claim:
    key: Route
    token: UUID
    source: Node
    relay: Node
    target: Node
    port: int


class RelayCheckWorker:
    def __init__(self, postgres: Postgres, wireguard: WireGuardMethod, managed: ManagedVpnMethod):
        self.postgres, self.wireguard, self.managed = postgres, wireguard, managed

    async def claim(self, now: datetime) -> Claim | None:
        async with self.postgres.session() as session, session.begin():
            # The two controllers share a database. Serialize only selection, never SSH.
            if not await session.scalar(text("SELECT pg_try_advisory_xact_lock(860120067)")):
                return None
            matrix = await Matrix.load(session, self.managed.key is not None)
            due = matrix.due(now)
            if (
                not due
                or sum(bool(r.claim_until and r.claim_until > now) for r in matrix.checks.values())
                >= 2
            ):
                return None
            # A node with a failed control command remains a target, but cannot
            # provide evidence about unrelated routes until it recovers.
            obs = FleetObservationRecord
            unreachable = {
                node_id
                for node_id, code in await session.execute(
                    select(obs.node_id, obs.data["code"].astext)
                    .where(obs.observed_at.between(now - 2 * FRESH, now))
                    .distinct(obs.node_id)
                    .order_by(obs.node_id, obs.observed_at.desc(), obs.id.desc())
                )
                if code == "NODE_COMMAND_FAILED"
            }
            # Use the same short row locks as admissions. Never compete with a customer claim.
            available = {
                n.id: n
                for n in await session.scalars(
                    select(FleetNodeRecord)
                    .where(
                        FleetNodeRecord.enabled,
                        or_(FleetNodeRecord.lock_until.is_(None), FleetNodeRecord.lock_until < now),
                        ~select(ClientLeaseRecord.id)
                        .where(
                            or_(
                                ClientLeaseRecord.node_id == FleetNodeRecord.id,
                                ClientLeaseRecord.relay_node_id == FleetNodeRecord.id,
                            ),
                            ClientLeaseRecord.claim_until > now,
                        )
                        .exists(),
                    )
                    .order_by(FleetNodeRecord.id)
                    .with_for_update(skip_locked=True)
                    .execution_options(populate_existing=True)
                )
                if n.id in matrix.nodes and n.group == matrix.nodes[n.id].group
            }
            for key in due:
                relay, target, method = key
                if relay not in available or target not in available:
                    continue
                engine = "wireguard" if method == "wireguard_relay" else "managed"
                sources = [
                    i
                    for i in available
                    if i not in unreachable
                    and i not in (relay, target)
                    and (i, engine) in matrix.ready
                ]
                if not sources:
                    continue
                previous = matrix.checks.get(key)
                source = secrets.choice(
                    [i for i in sources if not previous or i != previous.source_id] or sources
                )
                ports = set(
                    await session.scalars(
                        select(ClientLeaseRecord.relay_port).where(
                            ClientLeaseRecord.relay_node_id == relay,
                            ClientLeaseRecord.removed_at.is_(None),
                        )
                    )
                )
                ports.update(
                    await session.scalars(
                        select(MethodCheckRecord.relay_port).where(
                            MethodCheckRecord.relay_node_id == relay,
                            MethodCheckRecord.reserved_until > now,
                        )
                    )
                )
                ports.update(
                    r.relay_port
                    for r in matrix.checks.values()
                    if r.relay_id == relay and r.reserved_until and r.reserved_until > now
                )
                port = next((p for p in range(28999, 27999, -1) if p not in ports), None)
                if port is None:
                    continue
                row = previous or RelayCheckRecord(relay_id=relay, exit_id=target, method=method)
                session.add(row)
                token = uuid4()
                row.source_id, row.claim_token, row.claim_until = (
                    source,
                    token,
                    now + timedelta(seconds=150),
                )
                row.relay_port, row.reserved_until = port, now + timedelta(minutes=5)
                for i in (source, relay, target):
                    available[i].lock_owner, available[i].lock_until = token, row.claim_until
                return Claim(
                    key,
                    token,
                    node_value(available[source]),
                    node_value(available[relay]),
                    node_value(available[target]),
                    port,
                )
            return None

    async def finish(self, claim: Claim, result: Observation | None, now: datetime) -> None:
        async with self.postgres.session() as session, session.begin():
            row = await session.get(RelayCheckRecord, claim.key, with_for_update=True)
            if (
                not row
                or row.claim_token != claim.token
                or not row.claim_until
                or row.claim_until <= now
            ):
                return
            row.checked_at = now
            row.claim_until = row.claim_token = None
            row.status, row.code = "UNKNOWN", "CHECK_INTERRUPTED"
            if result and result.cleanup_confirmed:
                row.reserved_until = None
                row.status, row.code = result.status, result.code
            elif result:
                row.code = "CLEANUP_UNCONFIRMED"
            await session.execute(
                update(FleetNodeRecord)
                .where(FleetNodeRecord.lock_owner == claim.token)
                .values(lock_owner=None, lock_until=None)
            )

    async def tick(self) -> bool:
        claim = await self.claim(datetime.now(UTC))
        if not claim:
            return False
        result = None
        try:
            async with asyncio.timeout(110):
                if claim.key[2] == "wireguard_relay":
                    result = await self.wireguard.probe(
                        claim.source,
                        claim.target,
                        claim.token,
                        relay=claim.relay,
                        relay_port=claim.port,
                    )
                else:
                    result = await self.managed.probe(
                        claim.source,
                        claim.target,
                        claim.token,
                        selected_method=claim.key[2],
                        relay=claim.relay,
                        relay_port=claim.port,
                    )
        except Exception:
            logger.warning("relay_check_interrupted")
        await self.finish(claim, result, datetime.now(UTC))
        return True

    async def run(self, stop: asyncio.Event) -> None:
        while not stop.is_set():
            delay = 10
            try:
                if await self.tick():
                    delay = 2
            except Exception:
                logger.error("relay_check_cycle_failed")
            try:
                await asyncio.wait_for(stop.wait(), timeout=delay)
            except TimeoutError:
                pass
