"""PostgreSQL regressions for customer admission and confirmed revocation."""

import os
from datetime import UTC, datetime, timedelta
from uuid import UUID, uuid4

import pytest
from sqlalchemy import select, update
from test_client_vpn_integration import connect, vpn_state  # noqa: F401
from test_fleet_integration import fleet_state  # noqa: F401

from prettylisavpn.client_vpn.model import ClientLeaseRecord
from prettylisavpn.client_vpn.node_admission import can_admit
from prettylisavpn.fleet.domain import FleetError
from prettylisavpn.fleet.model import FleetNodeRecord, FleetObservationRecord, FleetOperationRecord

pytestmark = [
    pytest.mark.integration,
    pytest.mark.skipif(os.getenv("RUN_INTEGRATION_TESTS") != "1", reason="Disposable PostgreSQL"),
]


async def record(postgres, node_id, other_id, at, kind):
    operation_id = uuid4()
    failed = kind == "target-failure"
    synthetic = kind in {"healthy", "inconclusive"}
    code = "FULL_CHECK_PASSED" if kind == "healthy" else "NODE_COMMAND_FAILED"
    async with postgres.session() as session, session.begin():
        session.add(
            FleetOperationRecord(
                id=operation_id,
                node_id=node_id,
                method="wireguard",
                kind="CHECK",
                request_key=str(operation_id),
                status="FAILED" if failed else "SUCCEEDED",
                result={"code": code} if failed else {},
                created_at=at,
            )
        )
        await session.flush()
        session.add(
            FleetObservationRecord(
                operation_id=operation_id,
                node_id=node_id,
                source_id=other_id if synthetic else None,
                method="wireguard",
                observed_at=at,
                data={
                    "mode": "SYNTHETIC" if synthetic else "CONTROL",
                    "status": "HEALTHY" if kind == "healthy" else "UNKNOWN",
                    "code": code,
                    "cleanup_confirmed": kind == "healthy",
                },
            )
        )


@pytest.mark.parametrize("hop", ["relay", "exit"])
async def test_quarantined_hop_blocks_new_relay_without_touching_existing(vpn_state, hop, caplog):  # noqa: F811
    postgres, service, worker, provider, _ = vpn_state
    provider.grant_relay = provider.grant_access
    provider.revoke_relay = provider.revoke_access
    async with postgres.session() as session, session.begin():
        relay = await session.scalar(
            select(FleetNodeRecord).where(FleetNodeRecord.host == "9.9.9.9")
        )
        exit_node = await session.scalar(
            select(FleetNodeRecord).where(FleetNodeRecord.host == "1.1.1.1")
        )
        relay.group, relay.country_code = "INTERMEDIATE", "RU"
        relay_id, exit_id = relay.id, exit_node.id
    existing = UUID((await connect(service, country="DE", method="wireguard_relay"))["id"])
    assert await worker.tick()
    target, other = (relay_id, exit_id) if hop == "relay" else (exit_id, relay_id)
    now = datetime.now(UTC)
    for age in (240, 180, 150):
        await record(postgres, target, other, now - timedelta(seconds=age), "target-failure")
    await record(postgres, target, other, now - timedelta(seconds=120), "inconclusive")
    async with postgres.session() as session:
        assert (
            await session.scalar(
                select(FleetNodeRecord.id).where(FleetNodeRecord.id == target, can_admit(now))
            )
            is None
        )
    assert (await service.get("token", existing))["status"] == "READY"
    await service.get("token", existing, "revoke")
    with pytest.raises(FleetError, match="VPN_CLEANUP_PENDING"):
        await connect(service, country="DE", method="wireguard_relay")
    async with postgres.session() as session, session.begin():
        await session.execute(
            update(ClientLeaseRecord)
            .where(ClientLeaseRecord.id == existing)
            .values(disconnected_at=now - timedelta(seconds=61))
        )
    await worker.report_delayed_cleanup(now)
    assert "client_vpn_cleanup_delayed pending=1" in caplog.text
    assert await worker.tick()
    assert (await service.get("token", existing))["status"] == "CLOSED"
    with pytest.raises(FleetError, match="VPN_NO_AVAILABLE"):
        await connect(service, country="DE", method="wireguard_relay")
    await record(postgres, target, other, now - timedelta(seconds=30), "healthy")
    replacement = await connect(service, country="DE", method="wireguard_relay")
    assert replacement["status"] == "PROVISIONING"


async def test_non_target_errors_and_unknowns_never_quarantine(vpn_state):  # noqa: F811
    postgres, _, _, _, _ = vpn_state
    async with postgres.session() as session:
        node_ids = (await session.scalars(select(FleetNodeRecord.id))).all()
    target, observer = node_ids[:2]
    now = datetime.now(UTC)
    for idx in range(4):
        await record(postgres, target, observer, now - timedelta(seconds=idx + 1), "inconclusive")
    async with postgres.session() as session:
        assert (
            await session.scalar(
                select(FleetNodeRecord.id).where(FleetNodeRecord.id == target, can_admit(now))
            )
            == target
        )


async def test_new_direct_connection_uses_healthy_alternative(vpn_state):  # noqa: F811
    postgres, service, worker, provider, _ = vpn_state
    async with postgres.session() as session, session.begin():
        preferred = await session.scalar(
            select(FleetNodeRecord).where(FleetNodeRecord.host == "1.1.1.1")
        )
        alternate = await session.scalar(
            select(FleetNodeRecord).where(FleetNodeRecord.host == "9.9.9.9")
        )
        alternate.group, alternate.is_available_for_free = "FREE", True
        preferred_id, alternate_id = preferred.id, alternate.id
    service.fleet.monitoring.return_value = {
        "nodes": [
            {"id": str(preferred_id), "available": True, "quality": 100},
            {"id": str(alternate_id), "available": True, "quality": 70},
        ]
    }
    now = datetime.now(UTC)
    for age in (240, 180, 120):
        await record(
            postgres, preferred_id, alternate_id, now - timedelta(seconds=age), "target-failure"
        )
    replacement = await connect(service, country="DE")
    assert await worker.tick()
    assert provider.grant_access.await_args.args[0].id == alternate_id
    assert (await service.get("token", UUID(replacement["id"])))["status"] == "READY"
