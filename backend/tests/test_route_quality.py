from collections import Counter
from datetime import UTC, datetime, timedelta
from uuid import uuid4

from prettylisavpn.client_vpn.route_quality import quality
from prettylisavpn.fleet.route_report import metrics

NOW = datetime.now(UTC)
METHOD = "wireguard_relay"


def attempt(relay, node, device, age=2, code="VPN_SETUP_TIMEOUT", success=False):
    at = (NOW - timedelta(minutes=age)).isoformat()
    return [
        METHOD,
        str(relay) if relay else None,
        str(node),
        str(device),
        at if success else None,
        at,
        code,
        True,
    ]


def test_prefer_other_route_then_other_relay_even_when_original_verified():
    relay, other, node, alt, device = [uuid4() for _ in range(5)]
    records = [attempt(relay, node, device)]
    q = quality([records, None, None], NOW, device)
    assert q.priority((METHOD, relay, alt)) < q.priority((METHOD, relay, node), True)
    records.append(attempt(relay, alt, device))
    q = quality([records, None, None], NOW, device)
    assert q.priority((METHOD, other, node)) < q.priority((METHOD, relay, uuid4()), True)
    assert not q.paths[METHOD, relay, node].block_until(NOW)
    assert not quality([records, None, None], NOW, uuid4()).priority((METHOD, relay, node))[0]
    assert not q.priority(("amneziawg_relay", relay, node))[0]


def test_distinct_devices_cooldown_and_probe_recovery():
    r, n, d = uuid4(), uuid4(), uuid4()
    rows = [attempt(r, n, d)] * 5 + [attempt(r, n, uuid4(), 4)]
    key = (METHOD, r, n)
    assert not quality([rows, None, None], NOW).paths[key].block_until(NOW)
    rows.append(attempt(r, n, uuid4(), 6))
    assert quality([rows, None, None], NOW).paths[key].block_until(NOW) == NOW + timedelta(
        minutes=9
    )
    probe = [METHOD, str(r), str(n), NOW.isoformat(), "HEALTHY"]
    assert not quality([rows, [probe], None], NOW).paths[key].block_until(NOW)
    assert not quality([rows, None, None], NOW + timedelta(minutes=10)).paths[key].block_until(NOW)
    rows.extend([attempt(r, n, d, 1, success=True)] * 2)
    assert not quality([rows, None, None], NOW).paths[key].block_until(NOW)


def test_direct_attempts_cancellations_and_recovery():
    n = uuid4()
    rows = [attempt(None, n, uuid4(), code=None) for _ in range(3)]
    key = (METHOD, None, n)
    assert not quality([rows, None, None], NOW).paths[key].block_until(NOW)
    rows = [attempt(None, n, uuid4()) for _ in range(3)]
    assert quality([rows, None, None], NOW).paths[key].block_until(NOW)
    check = dict(node=str(n), tested=True, at=NOW.isoformat(), code="SERVICE_CHECK_PASSED")
    assert not quality([rows, None, [[METHOD, [check]]]], NOW).paths[key].block_until(NOW)


def test_nearest_rank_and_no_latency_without_confirmation():
    row = metrics(list(range(1, 21)), Counter({"VPN_SETUP_TIMEOUT": 2}))
    assert (row["mean"], row["p95"], row["failed"]) == (10.5, 19, 2)
    assert metrics([], Counter())["p95"] is None


def test_route_tiebreak_uses_only_same_protocol_and_known_results():
    r, other, n = uuid4(), uuid4(), uuid4()
    q = quality([None, [[METHOD, str(r), str(n), NOW.isoformat(), "FAILED"]], None], NOW)
    assert q.priority((METHOD, r, n)) > q.priority((METHOD, other, n))
    assert q.priority(("vmess_relay", r, n)) == q.priority(("vmess_relay", other, n))
