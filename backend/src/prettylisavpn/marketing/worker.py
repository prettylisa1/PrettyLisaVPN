"""Maintenance for isolated Test only. No Google requests unless explicitly enabled."""

import asyncio
import logging
import os
from datetime import datetime, timedelta

import httpx
from sqlalchemy import text

from prettylisavpn.connections import Postgres
from prettylisavpn.marketing import ads
from prettylisavpn.product_analytics.domain import MOSCOW

log = logging.getLogger(__name__)


async def cycle(pg: Postgres) -> None:
    async with pg.session() as db, db.begin():
        for statement in (
            "UPDATE marketing_touches SET click=NULL WHERE click IS NOT NULL "
            "AND created_at<now()-interval '30 days'",
            "UPDATE marketing_touches SET claim_hash=NULL "
            "WHERE claim_until<now() AND claim_hash IS NOT NULL",
            "DELETE FROM marketing_touches WHERE created_at<now()-interval '180 days'",
            "DELETE FROM marketing_installations WHERE created_at<now()-interval '180 days'",
        ):
            await db.execute(text(statement))
    if not ads.configured() or os.getenv("GOOGLE_ADS_SYNC") != "1":
        return
    today = datetime.now(MOSCOW).date()
    async with httpx.AsyncClient(timeout=20, trust_env=False) as client:
        rows = await ads.google(client, today - timedelta(days=7), today - timedelta(days=1))
    if rows:
        async with pg.session() as db, db.begin():
            await ads.save(db, rows, "google", ads.fingerprint(rows))


async def run(pg: Postgres, stop: asyncio.Event) -> None:
    while not stop.is_set():
        try:
            await asyncio.wait_for(cycle(pg), 60)
        except Exception:
            log.warning("marketing_maintenance_failed")
        try:
            await asyncio.wait_for(stop.wait(), 3600)
        except TimeoutError:
            pass
