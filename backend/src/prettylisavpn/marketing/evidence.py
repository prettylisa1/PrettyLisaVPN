"""Server evidence with separate sandbox and commercial payment histories."""

from datetime import datetime
from typing import Any

from sqlalchemy import text
from sqlalchemy.ext.asyncio import AsyncSession

# Classify over the entire account lifetime before applying the requested period.
PAYMENTS = """
WITH paid AS (
 SELECT b.user_id,b.completed_at AS at,b.id,(b.quote->>'amount_minor')::bigint AS amount,
 b.command->>'currency' AS currency
 FROM billing_operations b
 WHERE b.status='SUCCEEDED' AND (
 (:sandbox AND b.provider_name='development-sandbox-v1')
 OR (NOT :sandbox AND b.provider_name IN ('cardlink','platega','platega_one_time')))
 AND b.command->>'action' IN ('SUBSCRIBE','RENEW')
 AND (b.quote->>'amount_minor')::bigint>0 AND b.completed_at IS NOT NULL
 UNION ALL
 SELECT a.user_id,c.applied_at,c.id,c.amount_minor,c.currency
 FROM billing_platega_charges c JOIN billing_platega_agreements a ON c.agreement_id=a.operation_id
 JOIN billing_operations b ON b.id=a.operation_id
 WHERE NOT :sandbox AND b.provider_name='platega' AND c.applied_at IS NOT NULL
 AND c.id<>a.first_payment_id
), ranked AS (
 SELECT *,row_number() OVER(PARTITION BY user_id ORDER BY at,id) AS n FROM paid
)
SELECT user_id, at, amount, currency, CASE WHEN n=1 THEN 'purchase' ELSE 'renewal' END AS event,
 'PREMIUM' AS plan FROM ranked WHERE at >= :start AND at < :stop
"""

VPN = """
WITH verified AS (
 SELECT user_id,verified_at AS at, coalesce(plan_snapshot,'UNKNOWN') AS plan,
 row_number() OVER(PARTITION BY user_id ORDER BY verified_at,id) AS n
 FROM client_wireguard_leases WHERE verified_at IS NOT NULL AND verified_at<:stop
)
SELECT user_id,at,plan,CASE WHEN n=1 THEN 'connected' ELSE 'reconnected' END AS event
FROM verified WHERE at>=:start
"""

LINKS = """
SELECT a.user_id, a.demo, a.bound_at, a.installation, coalesce(a.touch,i.touch) AS touch,
 i.created_at AS installed,i.platform,i.version,i.lang,i.country
 FROM marketing_attributions a LEFT JOIN marketing_installations i ON i.id=a.installation
 WHERE a.bound_at < :stop AND a.bound_at>=:since
"""

GIFTS = """
SELECT o.buyer AS user_id,o.paid_at AS at,o.amount_minor AS amount,'RUB' AS currency,
 o.delivered_at,g.redeemed_at,g.recipient,'gift' AS event,'PREMIUM' AS plan
 FROM billing_gift_orders o JOIN billing_gifts g ON g.digest=o.digest
 WHERE o.environment=:origin AND o.paid_at>=:start AND o.paid_at<:stop
"""


async def fetch(
    db: AsyncSession,
    start: datetime,
    stop: datetime,
    since: datetime,
    origin: str,
    *,
    sandbox: bool = False,
) -> dict[str, list[dict[str, Any]]]:
    queries = {
        "touches": "SELECT id,created_at,source,campaign,lang,country,"
        "click IS NOT NULL AS eligible "
        "FROM marketing_touches WHERE created_at>=:since AND created_at<:stop",
        "web": "SELECT * FROM marketing_events WHERE created_at>=:start AND created_at<:stop",
        "installs": "SELECT * FROM marketing_installations "
        "WHERE created_at>=:since AND created_at<:stop",
        "links": LINKS,
        "users": """SELECT u.id AS user_id,u.created_at AS at,
 CASE WHEN d.user_id IS NULL THEN 'registration' ELSE 'demo' END AS event,
 CASE WHEN d.user_id IS NULL THEN 'FREE' ELSE 'DEMO' END AS plan
 FROM users u LEFT JOIN demo_devices d ON d.user_id=u.id
 WHERE u.created_at>=:start AND u.created_at<:stop""",
        "vpn": VPN,
        "payments": PAYMENTS,
        "gifts": "SELECT 1 WHERE FALSE" if sandbox else GIFTS,
    }
    result = {}
    for key, sql in queries.items():
        records = await db.execute(
            text(sql), dict(start=start, stop=stop, since=since, origin=origin, sandbox=sandbox)
        )
        result[key] = [dict(row) for row in records.mappings()]
    return result
