"""Daily method assessments and durable reservations for synthetic relay ports."""

from datetime import date, datetime
from typing import Any
from uuid import UUID

from sqlalchemy import Date, DateTime, Float, ForeignKey, Index, String
from sqlalchemy.dialects.postgresql import JSONB
from sqlalchemy.orm import Mapped, mapped_column

from prettylisavpn.database import Base


class MethodCheckRecord(Base):
    __tablename__ = "fleet_method_checks"
    __table_args__ = (Index("ix_method_check_due", "next_attempt_at"),)
    method: Mapped[str] = mapped_column(String(32), primary_key=True)
    day: Mapped[date] = mapped_column(Date, primary_key=True)
    scheduled_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    next_attempt_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    started_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    finished_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    claim_token: Mapped[UUID | None]
    claim_until: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    attempts: Mapped[list[dict[str, Any]]] = mapped_column(JSONB, default=list)
    score: Mapped[float | None] = mapped_column(Float)
    code: Mapped[str | None] = mapped_column(String(64))
    relay_node_id: Mapped[UUID | None] = mapped_column(ForeignKey("fleet_nodes.id"))
    relay_port: Mapped[int | None]
    reserved_until: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))


class RelayCheckRecord(Base):
    """One leased probe and the last result for an exact route."""

    __tablename__ = "fleet_relay_checks"
    relay_id: Mapped[UUID] = mapped_column(
        ForeignKey("fleet_nodes.id", ondelete="CASCADE"), primary_key=True
    )
    exit_id: Mapped[UUID] = mapped_column(
        ForeignKey("fleet_nodes.id", ondelete="CASCADE"), primary_key=True
    )
    method: Mapped[str] = mapped_column(String(32), primary_key=True)
    source_id: Mapped[UUID | None]
    claim_token: Mapped[UUID | None]
    claim_until: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    relay_port: Mapped[int | None]
    reserved_until: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    checked_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    status: Mapped[str | None] = mapped_column(String(16))
    code: Mapped[str | None] = mapped_column(String(64))
