"""Single-use Premium gifts, partitioned by configured portal origin."""

import sqlalchemy as sa
from alembic import op

revision = "0068_gift_codes"
down_revision = "0067_relay_checks"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.create_table(
        "billing_gifts",
        sa.Column("digest", sa.String(64), primary_key=True),
        sa.Column("environment", sa.Text(), nullable=False),
        sa.Column("months", sa.Integer(), nullable=False),
        sa.Column("recipient", sa.Uuid(), sa.ForeignKey("users.id", ondelete="SET NULL")),
        sa.Column("redeemed_at", sa.DateTime(timezone=True)),
        sa.Column("paid_until", sa.DateTime(timezone=True)),
        sa.CheckConstraint("months IN (1,3,12,1200)", name="ck_gift_term"),
    )
    op.create_index("ix_gift_recipient", "billing_gifts", ["recipient"])


def downgrade() -> None:
    op.drop_table("billing_gifts")
