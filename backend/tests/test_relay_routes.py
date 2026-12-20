from datetime import UTC, datetime, timedelta
from uuid import uuid4

from prettylisavpn.client_vpn.relay_routes import Rank, Routes


def test_newest_directional_result_with_recovery_and_cooldown():
    now = datetime.now(UTC)
    routes = Routes(now)
    pair = uuid4(), uuid4()
    routes.record(pair, now - timedelta(minutes=3), "HANDSHAKE_FAILED")
    routes.record(pair, now - timedelta(minutes=5), "VERIFIED")
    routes.record(pair, now, "SERVICE_HTTP_FAILED")
    routes.record(pair, now, "INTERRUPTED")
    assert routes.rank(pair) == Rank.FAILED
    assert routes.rank((pair[1], pair[0])) == Rank.UNKNOWN
    assert routes.rank((pair[0], uuid4())) == Rank.UNKNOWN
    routes.record(pair, now, "SERVICE_CHECK_PASSED")
    assert routes.rank(pair) == Rank.VERIFIED
    routes.tried.add(pair)
    assert routes.rank(pair) == Rank.RETRY


def test_expired_and_future_evidence_cannot_control_selection():
    now = datetime.now(UTC)
    routes = Routes(now)
    pair = uuid4(), uuid4()
    routes.record(pair, now - timedelta(minutes=61), "VERIFIED")
    routes.record(pair, now + timedelta(seconds=1), "EGRESS_IP_MISMATCH")
    assert routes.rank(pair) == Rank.UNKNOWN
    routes.record(pair, now - timedelta(minutes=15), "HTTPS_FAILED")
    assert routes.rank(pair) == Rank.UNKNOWN
    routes.record(pair, now, "DNS_FAILED")
    routes.tried.add(pair)
    assert routes.rank(pair) == Rank.FAILED
