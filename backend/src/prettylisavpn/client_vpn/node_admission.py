"""Isolate repeated target control failures from new customer reservations."""

from datetime import datetime

from sqlalchemy import ColumnElement, or_, select

from prettylisavpn.fleet.method_check_model import RelayCheckRecord
from prettylisavpn.fleet.model import FleetNodeRecord, FleetObservationRecord, FleetOperationRecord

FAILURE_THRESHOLD = 3
CONTROL_ERRORS = ("NODE_COMMAND_FAILED", "NODE_COMMAND_TIMEOUT")


def can_admit(now: datetime) -> ColumnElement[bool]:
    """Provision new access only if no unrecovered failure streak is recorded."""
    obs, op, relay = FleetObservationRecord, FleetOperationRecord, RelayCheckRecord
    # A FAILED control operation names its own target. Never quarantine a
    # target because its observer (a different node) could not run a probe.
    threshold = (
        select(obs.observed_at)
        .join(op, op.id == obs.operation_id)
        .where(
            obs.node_id == FleetNodeRecord.id,
            obs.observed_at <= now,
            obs.data["mode"].astext == "CONTROL",
            obs.data["code"].astext.in_(CONTROL_ERRORS),
            op.kind == "CHECK",
            op.status == "FAILED",
            op.result["code"].astext == obs.data["code"].astext,
        )
        .order_by(obs.observed_at.desc())
        .offset(FAILURE_THRESHOLD - 1)
        .limit(1)
        .correlate(FleetNodeRecord)
        .scalar_subquery()
    )
    verified_exit = (
        select(obs.id)
        .where(
            obs.node_id == FleetNodeRecord.id,
            obs.observed_at > threshold,
            obs.observed_at <= now,
            obs.source_id.is_not(None),
            obs.data["status"].astext == "HEALTHY",
            obs.data["mode"].astext == "SYNTHETIC",
            obs.data["cleanup_confirmed"].astext == "true",
        )
        .correlate(FleetNodeRecord)
        .exists()
    )
    # A HEALTHY persisted route requires verified traffic and confirmed
    # cleanup on both hops. Acting as a probe source is not such evidence.
    verified_hop = (
        select(relay.relay_id)
        .where(
            or_(relay.relay_id == FleetNodeRecord.id, relay.exit_id == FleetNodeRecord.id),
            relay.checked_at > threshold,
            relay.checked_at <= now,
            relay.status == "HEALTHY",
        )
        .correlate(FleetNodeRecord)
        .exists()
    )
    return or_(threshold.is_(None), verified_exit, verified_hop)
