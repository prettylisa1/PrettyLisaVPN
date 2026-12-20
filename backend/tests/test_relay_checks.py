import os
from datetime import UTC, datetime, timedelta
from types import SimpleNamespace
from unittest.mock import AsyncMock
from uuid import uuid4

import pytest
from test_client_vpn_integration import vpn_state  # noqa: F401
from test_fleet import healthy, node
from test_fleet_integration import fleet_state  # noqa: F401
from test_relay_quota_integration import prepare_relay

from prettylisavpn.client_vpn.relay_routes import Rank, route_history
from prettylisavpn.fleet.method_check_model import RelayCheckRecord
from prettylisavpn.fleet.model import FleetObservationRecord, FleetOperationRecord
from prettylisavpn.fleet.relay_checks import Matrix, RelayCheckWorker, roster


def test_all_routes_and_freshness():
    fleet = [node(group="INTERMEDIATE") for _ in range(2)] + [node() for _ in range(8)]
    nodes = {n.id: n for n in fleet}
    ready = {(i, m) for i in nodes for m in ("wireguard", "managed")}
    keys = roster(nodes, ready, True)
    assert len(set(keys)) == len(keys) == 176
    assert len(roster(nodes, ready, False)) == 16
    assert len(roster(nodes, ready - {(fleet[0].id, "wireguard")}, True)) == 88
    now = datetime.now(UTC)
    rows = {
        k: RelayCheckRecord(status=s, checked_at=now)
        for k, s in zip(keys[:3], ["HEALTHY", "FAILED", "UNKNOWN"], strict=True)
    }
    matrix = Matrix(nodes, ready, keys, rows)
    assert matrix.summary(now) == dict(
        total=176, healthy=1, failed=1, unknown=1, pending=173, running=0
    )
    assert matrix.due(now) == keys[3:]
    later = now + timedelta(minutes=61)
    assert matrix.summary(later)["pending"] == 176
    assert matrix.due(later) == keys[3:] + keys[:3]


@pytest.mark.integration
@pytest.mark.skipif(os.getenv("RUN_INTEGRATION_TESTS") != "1", reason="Disposable PostgreSQL")
async def test_claim_fencing_cleanup_and_method_isolation(vpn_state):  # noqa: F811
    postgres, _, _, provider, _ = vpn_state
    relay = await prepare_relay(postgres, provider)
    now = datetime.now(UTC)
    provider.probe = AsyncMock(return_value=healthy(now))
    worker = RelayCheckWorker(postgres, provider, SimpleNamespace(key=None))
    first = await worker.claim(now)
    assert first and first.relay.id == relay
    assert await worker.claim(now) is None
    await worker.finish(first, None, now)
    await worker.finish(first, healthy(now), now)
    assert await worker.tick()
    args = provider.probe.await_args
    assert args.kwargs["relay"].id == relay and args.kwargs["relay_port"] != first.port
    pair = relay, args.args[1].id
    async with postgres.session() as session:
        matrix = await Matrix.load(session, False)
        assert matrix.checks[first.key].status == "UNKNOWN"
        assert matrix.summary(datetime.now(UTC))["healthy"] == 1
        for method, expected in [("wireguard_relay", Rank.VERIFIED), ("vless_relay", Rank.UNKNOWN)]:
            routes = await route_history(session, method, uuid4(), uuid4(), datetime.now(UTC))
            assert routes.rank(pair) == expected


@pytest.mark.integration
@pytest.mark.skipif(os.getenv("RUN_INTEGRATION_TESTS") != "1", reason="Disposable PostgreSQL")
async def test_failed_control_node_remains_a_target_but_not_a_source(vpn_state):  # noqa: F811
    postgres, _, _, provider, _ = vpn_state
    await prepare_relay(postgres, provider)
    now = datetime.now(UTC)
    async with postgres.session() as session, session.begin():
        matrix = await Matrix.load(session, False)
        failed = matrix.routes[-1][1]
        op = FleetOperationRecord(
            node_id=failed, method="wireguard", kind="CHECK", request_key=str(uuid4())
        )
        session.add(op)
        await session.flush()
        session.add(
            FleetObservationRecord(
                node_id=failed,
                operation_id=op.id,
                method="wireguard",
                observed_at=now,
                data={"code": "NODE_COMMAND_FAILED"},
            )
        )
    worker = RelayCheckWorker(postgres, provider, SimpleNamespace(key=None))
    claim = await worker.claim(now)
    assert claim and claim.target.id == failed and claim.source.id != failed
    await worker.finish(claim, None, now)
    assert await worker.claim(now) is None
    recovered = await worker.claim(now + timedelta(hours=3))
    assert recovered and recovered.source.id == failed
    await worker.finish(recovered, None, now + timedelta(hours=3))
