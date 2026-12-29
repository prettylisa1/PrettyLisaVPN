"""SQLAlchemy metadata for the SQL-backed marketing reports and Alembic."""

from datetime import datetime

from sqlalchemy import (
    BigInteger,
    Boolean,
    CheckConstraint,
    Column,
    Date,
    DateTime,
    ForeignKey,
    ForeignKeyConstraint,
    Index,
    Integer,
    Numeric,
    Table,
    Text,
    UniqueConstraint,
    Uuid,
    func,
)
from sqlalchemy.dialects.postgresql import JSONB

from prettylisavpn.database import Base


def created() -> Column[datetime]:
    return Column("created_at", DateTime(timezone=True), nullable=False, server_default=func.now())


Table(
    "marketing_campaigns",
    Base.metadata,
    Column("source", Text, primary_key=True),
    Column("campaign", Text, primary_key=True),
    Column("name", Text, nullable=False),
)
Table(
    "marketing_imports",
    Base.metadata,
    Column("id", Uuid, primary_key=True),
    Column("fingerprint", Text, unique=True, nullable=False),
    Column("channel", Text, nullable=False),
    created(),
    Column("rows", Integer, nullable=False),
)
Table(
    "marketing_costs",
    Base.metadata,
    Column("source", Text, primary_key=True),
    Column("campaign", Text, primary_key=True),
    Column("day", Date, primary_key=True),
    Column("currency", Text, nullable=False),
    Column("micros", BigInteger, CheckConstraint("micros >= 0"), nullable=False),
    Column("clicks", BigInteger, CheckConstraint("clicks >= 0"), nullable=False),
    Column("impressions", BigInteger, CheckConstraint("impressions >= 0"), nullable=False),
    Column("rate", Numeric),
    Column("import_id", Uuid, ForeignKey("marketing_imports.id"), nullable=False),
    ForeignKeyConstraint(
        ["source", "campaign"], ["marketing_campaigns.source", "marketing_campaigns.campaign"]
    ),
)
Table(
    "marketing_touches",
    Base.metadata,
    Column("id", Uuid, primary_key=True),
    created(),
    Column("source", Text, nullable=False),
    Column("campaign", Text, nullable=False),
    Column("tags", JSONB, nullable=False),
    Column("country", Text, nullable=False),
    Column("lang", Text, nullable=False),
    Column("claim_hash", Text, unique=True),
    Column("claim_until", DateTime(timezone=True)),
    Column("click", JSONB),
    Column("claimed", Uuid),
    Index("ix_marketing_created", "created_at"),
)
Table(
    "marketing_installations",
    Base.metadata,
    Column("id", Uuid, primary_key=True),
    created(),
    Column("platform", Text, nullable=False),
    Column("version", Text, nullable=False),
    Column("os", Text, nullable=False),
    Column("lang", Text, nullable=False),
    Column("country", Text, nullable=False),
    Column("existing", Boolean, nullable=False),
    Column("touch", Uuid, ForeignKey("marketing_touches.id", ondelete="SET NULL"), unique=True),
)
Table(
    "marketing_attributions",
    Base.metadata,
    Column("id", Uuid, primary_key=True),
    Column("user_id", Uuid, ForeignKey("users.id", ondelete="CASCADE"), nullable=False),
    Column("touch", Uuid, ForeignKey("marketing_touches.id", ondelete="CASCADE"), unique=True),
    Column("installation", Uuid, ForeignKey("marketing_installations.id", ondelete="CASCADE")),
    Column("bound_at", DateTime(timezone=True), nullable=False, server_default=func.now()),
    Column("demo", Boolean, nullable=False),
    CheckConstraint("num_nonnulls(touch,installation)=1"),
    UniqueConstraint("installation", "demo"),
    Index("ix_marketing_user", "user_id"),
)
Table(
    "marketing_events",
    Base.metadata,
    Column("id", Uuid, primary_key=True),
    Column("touch", Uuid, ForeignKey("marketing_touches.id", ondelete="CASCADE"), nullable=False),
    Column("event", Text, nullable=False),
    Column("platform", Text, nullable=False),
    Column("version", Text, nullable=False),
    created(),
    Index("ix_marketing_event", "touch", "created_at"),
)
