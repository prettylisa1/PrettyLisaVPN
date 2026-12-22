"""Report-only projection. Admission and retries still use method-specific evidence."""

from collections import defaultdict
from collections.abc import Sequence
from datetime import datetime
from typing import Any

from prettylisavpn.config import Settings
from prettylisavpn.fleet.domain import Observation, server_quality
from prettylisavpn.fleet.model import FleetObservationRecord

type Sample = tuple[FleetObservationRecord, Observation]


def outcome(states: Sequence[str], complete: bool) -> str:
    if "HEALTHY" in states:
        return "HEALTHY"
    if "DEGRADED" in states:
        return "DEGRADED"
    if complete and states and all(s == "FAILED" for s in states):
        return "FAILED"
    return "UNKNOWN"


def representative(samples: list[Sample], expected: set[str]) -> Sample:
    # A success wins even when the same engine subsequently retries and fails.
    latest = {row.method: item.status for row, item in samples}
    states = list(latest.values())
    if any(item.status == "HEALTHY" for _, item in samples):
        states.append("HEALTHY")
    status = outcome(states, expected.issubset(latest))
    candidates = [(row, item) for row, item in samples if item.status == status]
    if not candidates:
        row, item = samples[-1]
        return row, item.model_copy(update={"status": "UNKNOWN", "code": "INCOMPLETE_CHECKS"})
    return candidates[-1]


def hourly_report(
    records: list[FleetObservationRecord],
    expected: set[str],
    start: datetime,
    capacity: int,
    settings: Settings,
) -> tuple[list[Sample], dict[datetime, dict[str, Any]]]:
    groups: dict[datetime, list[Sample]] = defaultdict(list)
    for row in records:
        item = Observation.model_validate(row.data)
        if not item.cleanup_confirmed:
            item = item.model_copy(update={"status": "UNKNOWN", "code": "CLEANUP_UNCONFIRMED"})
        groups[item.observed_at.replace(minute=0, second=0, microsecond=0)].append((row, item))
    chosen: list[Sample] = []
    details: dict[datetime, dict[str, Any]] = {}
    first_pass: set[datetime] = set()
    for hour, samples in groups.items():
        row, item = representative(samples, expected)
        chosen.append((row, item))
        # Samples arrive chronologically. Managed probes rotate protocols but
        # only the engine name is persisted, so use the first per engine.
        initial: dict[str, str] = {}
        for record, observation in samples:
            initial.setdefault(record.method, observation.status)
        immediate = "HEALTHY" in initial.values()
        if immediate:
            first_pass.add(item.observed_at)
        clean = expected.issubset(initial) and all(x.status == "HEALTHY" for _, x in samples)
        details[hour] = {"first_pass": immediate, "clean": clean}
        if hour < start:
            continue
        score = None
        if item.status != "UNKNOWN" and row.quality is not None:
            score = server_quality(
                [x for _, x in chosen[-25:]],
                capacity,
                item.observed_at,
                first_pass=first_pass,
                speed_target_mbps=settings.fleet_speed_target_mbps,
                connection_target_ms=settings.fleet_connection_target_ms,
                quality_weights=settings.fleet_quality_weights,
            )["quality"]
        details[hour] = {
            **details[hour],
            "quality": score,
            "method": row.method,
            "attempts": [
                {
                    "method": r.method,
                    "status": x.status,
                    "code": x.code,
                    "observed_at": x.observed_at,
                    "quality": r.quality,
                }
                for r, x in samples
            ],
        }
    return chosen, details
