"""Isolated marketing evidence. No identifiers from VPN traffic."""

from alembic import op

revision = "0071_marketing"
down_revision = "0070_gift_paid_at"
branch_labels = None
depends_on = None

DDL = [
    """CREATE TABLE marketing_campaigns (
 source text NOT NULL, campaign text NOT NULL, name text NOT NULL,
 PRIMARY KEY(source,campaign))""",
    """CREATE TABLE marketing_imports (
 id uuid PRIMARY KEY, fingerprint text UNIQUE NOT NULL, channel text NOT NULL,
 created_at timestamptz NOT NULL DEFAULT now(), rows integer NOT NULL)""",
    """CREATE TABLE marketing_costs (
 source text NOT NULL, campaign text NOT NULL, day date NOT NULL,
 currency text NOT NULL, micros bigint NOT NULL CHECK (micros>=0),
 clicks bigint NOT NULL CHECK(clicks>=0), impressions bigint NOT NULL CHECK(impressions>=0),
 rate numeric, import_id uuid NOT NULL REFERENCES marketing_imports(id),
 PRIMARY KEY(source,campaign,day),
 FOREIGN KEY(source,campaign) REFERENCES marketing_campaigns(source,campaign))""",
    """CREATE TABLE marketing_touches (
 id uuid PRIMARY KEY, created_at timestamptz NOT NULL DEFAULT now(),
 source text NOT NULL, campaign text NOT NULL, tags jsonb NOT NULL,
 country text NOT NULL, lang text NOT NULL, claim_hash text UNIQUE,
 claim_until timestamptz, click jsonb, claimed uuid)""",
    """CREATE TABLE marketing_installations (
 id uuid PRIMARY KEY, created_at timestamptz NOT NULL DEFAULT now(),
 platform text NOT NULL, version text NOT NULL, os text NOT NULL,
 lang text NOT NULL, country text NOT NULL, existing boolean NOT NULL,
 touch uuid UNIQUE REFERENCES marketing_touches(id) ON DELETE SET NULL)""",
    """CREATE TABLE marketing_attributions (
 id uuid PRIMARY KEY, user_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
 touch uuid REFERENCES marketing_touches(id) ON DELETE CASCADE,
 installation uuid REFERENCES marketing_installations(id) ON DELETE CASCADE,
 bound_at timestamptz NOT NULL DEFAULT now(), demo boolean NOT NULL,
 CHECK(num_nonnulls(touch,installation)=1), UNIQUE(touch), UNIQUE(installation,demo))""",
    """CREATE TABLE marketing_events (
 id uuid PRIMARY KEY, touch uuid NOT NULL REFERENCES marketing_touches(id) ON DELETE CASCADE,
 event text NOT NULL, platform text NOT NULL, version text NOT NULL,
 created_at timestamptz NOT NULL DEFAULT now())""",
    "CREATE INDEX ix_marketing_user ON marketing_attributions(user_id)",
    "CREATE INDEX ix_marketing_created ON marketing_touches(created_at)",
    "CREATE INDEX ix_marketing_event ON marketing_events(touch,created_at)",
]


def upgrade() -> None:
    for statement in DDL:
        op.execute(statement)


def downgrade() -> None:
    for table in (
        "events",
        "attributions",
        "installations",
        "touches",
        "costs",
        "imports",
        "campaigns",
    ):
        op.drop_table("marketing_" + table)
