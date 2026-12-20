"""Shared automatic relay route checks."""

import sqlalchemy as sa
from alembic import op

revision = "0067_relay_checks"
down_revision = "0066_device_preferences"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.create_table(
        "fleet_relay_checks",
        sa.Column(
            "relay_id",
            sa.Uuid(),
            sa.ForeignKey("fleet_nodes.id", ondelete="CASCADE"),
            primary_key=True,
        ),
        sa.Column(
            "exit_id",
            sa.Uuid(),
            sa.ForeignKey("fleet_nodes.id", ondelete="CASCADE"),
            primary_key=True,
        ),
        sa.Column("method", sa.String(32), primary_key=True),
        sa.Column("source_id", sa.Uuid()),
        sa.Column("claim_token", sa.Uuid()),
        sa.Column("claim_until", sa.DateTime(timezone=True)),
        sa.Column("relay_port", sa.Integer()),
        sa.Column("reserved_until", sa.DateTime(timezone=True)),
        sa.Column("checked_at", sa.DateTime(timezone=True)),
        sa.Column("status", sa.String(16)),
        sa.Column("code", sa.String(64)),
    )


def downgrade() -> None:
    op.drop_table("fleet_relay_checks")
