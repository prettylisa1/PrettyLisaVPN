"""Record confirmation time separately from gift delivery."""

import sqlalchemy as sa
from alembic import op

revision = "0070_gift_paid_at"
down_revision = "0069_gift_orders"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.add_column("billing_gift_orders", sa.Column("paid_at", sa.DateTime(timezone=True)))


def downgrade() -> None:
    op.drop_column("billing_gift_orders", "paid_at")
