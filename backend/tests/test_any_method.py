from datetime import UTC, datetime, timedelta
from uuid import uuid4

import pytest
from test_fleet import healthy, settings

from prettylisavpn.fleet.availability import hourly_report, outcome
from prettylisavpn.fleet.method_check_model import RelayCheckRecord
from prettylisavpn.fleet.model import FleetObservationRecord
from prettylisavpn.fleet.relay_checks import Matrix

NOW = datetime(2026, 12, 21, 14, tzinfo=UTC)


@pytest.mark.parametrize(
    ("states", "complete", "expected"),
    [
        (["FAILED", "HEALTHY"], True, "HEALTHY"),
        (["HEALTHY", "UNKNOWN"], False, "HEALTHY"),
        (["FAILED", "UNKNOWN"], True, "UNKNOWN"),
        (["FAILED"], False, "UNKNOWN"),
        (["FAILED", "FAILED"], True, "FAILED"),
        (["FAILED", "DEGRADED"], True, "DEGRADED"),
        ([], True, "UNKNOWN"),
    ],
)
def test_any_success(states, complete, expected):
    assert outcome(states, complete) == expected


def test_relay_aggregates_pairs_independently():
    relay = uuid4()
    keys = [
        (relay, target, method) for target in [uuid4() for _ in range(5)] for method in ["a", "b"]
    ]
    rows = {
        k: RelayCheckRecord(checked_at=NOW, status=s, claim_until=NOW + timedelta(seconds=30))
        for k, s in zip(
            keys[:8],
            ["HEALTHY", "FAILED", "FAILED", "FAILED", "FAILED", "UNKNOWN", "FAILED", "HEALTHY"],
            strict=True,
        )
    }
    rows[keys[7]].checked_at = NOW - timedelta(minutes=61)
    matrix = Matrix({}, set(), keys, rows)
    assert matrix.route_summary(NOW) == dict(
        total=5, healthy=1, failed=1, unknown=2, pending=1, running=4
    )
    assert matrix.summary(NOW)["total"] == 10


def test_success_keeps_score_and_source_despite_later_failed_retries():
    success = healthy(NOW, connection_ms=100, download_mbps=40, upload_mbps=40)
    failure = success.model_copy(
        update={"status": "FAILED", "observed_at": NOW + timedelta(minutes=1)}
    )
    rows = [
        FleetObservationRecord(method="managed", data=success.model_dump(), quality=70),
        FleetObservationRecord(method="wireguard", data=failure.model_dump(), quality=0),
    ]
    chosen, details = hourly_report(rows, {"managed", "wireguard"}, NOW, 100, settings())
    assert chosen == [(rows[0], success)]
    assert details[NOW]["quality"] == 100
    assert [a["quality"] for a in details[NOW]["attempts"]] == [70, 0]
    rows[0].data.update(status="FAILED", cleanup_confirmed=False)
    chosen, details = hourly_report(rows, {"managed", "wireguard"}, NOW, 100, settings())
    assert chosen[0][1].status == "UNKNOWN"
    assert details[NOW]["quality"] is None
