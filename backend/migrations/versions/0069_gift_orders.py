"""One-time gift payments and durable PDF delivery."""

import sqlalchemy as sa
from alembic import op

revision = "0069_gift_orders"
down_revision = "0068_gift_codes"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.create_table(
        "billing_gift_orders",
        sa.Column("id", sa.Uuid(), primary_key=True),
        sa.Column("environment", sa.Text(), nullable=False),
        sa.Column("buyer", sa.Uuid(), sa.ForeignKey("users.id", ondelete="SET NULL")),
        sa.Column("request_id", sa.Uuid(), nullable=False),
        sa.Column("recipient", sa.String(320)),
        sa.Column("months", sa.Integer(), nullable=False),
        sa.Column("amount_minor", sa.Integer(), nullable=False),
        sa.Column("state", sa.Text(), nullable=False),
        sa.Column("provider_id", sa.Uuid(), unique=True),
        sa.Column("redirect", sa.Text()),
        sa.Column("digest", sa.String(64), sa.ForeignKey("billing_gifts.digest"), unique=True),
        sa.Column("nonce", sa.Uuid()),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("next_attempt", sa.DateTime(timezone=True)),
        sa.Column("delivered_at", sa.DateTime(timezone=True)),
        sa.Column("attempts", sa.Integer(), nullable=False),
        sa.UniqueConstraint("environment", "buyer", "request_id"),
        sa.CheckConstraint("months IN (1,3,12,1200) AND amount_minor > 0"),
    )
    op.create_index("ix_gift_due", "billing_gift_orders", ["environment", "next_attempt"])


def downgrade() -> None:
    op.drop_table("billing_gift_orders")
