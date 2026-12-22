from datetime import UTC, datetime, timedelta
from uuid import uuid4

import pytest
from test_fleet import healthy, settings

from prettylisavpn.fleet.availability import hourly_report, outcome
from prettylisavpn.fleet.domain import server_quality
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


def test_retry_discount_and_independent_first_attempts():
    a = healthy(NOW, connection_ms=20, download_mbps=35, upload_mbps=35)
    b = a.model_copy(update={"observed_at": NOW + timedelta(minutes=3)})
    failure = a.model_copy(update={"status": "FAILED"})
    rows = [
        FleetObservationRecord(method="wireguard", data=failure.model_dump(), quality=0),
        FleetObservationRecord(method="wireguard", data=b.model_dump(), quality=90),
    ]

    def report():
        return hourly_report(rows, {"managed", "wireguard"}, NOW, 100, settings())[1][NOW]

    assert not report()["first_pass"] and report()["quality"] == 80
    rows[1].method = "managed"
    assert report()["first_pass"] and not report()["clean"] and report()["quality"] == 100
    rows[0].data = a.model_dump()
    assert report()["clean"]
    rows.pop()
    assert not report()["clean"] and report()["first_pass"]


def test_missing_speed_renormalizes_report_only():
    item = healthy(NOW, connection_ms=100)
    assert server_quality([item], 100, NOW)["quality"] == 85
    rating = server_quality([item], 100, NOW, first_pass={NOW})
    assert rating["quality"] == 100 and rating["rating_coverage"] == 85
    assert server_quality([item], 100, NOW, first_pass=set())["quality"] == 76
    measured = healthy(NOW, connection_ms=100, download_mbps=0, upload_mbps=0)
    assert server_quality([measured], 100, NOW, first_pass={NOW})["quality"] == 85
