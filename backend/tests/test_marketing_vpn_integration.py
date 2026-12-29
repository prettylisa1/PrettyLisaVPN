"""Exercise the VPN probe and marketing query together on a disposable database."""

import os
from datetime import UTC, datetime
from uuid import UUID, uuid4

import pytest
from sqlalchemy import text
from test_client_vpn_integration import connect, vpn_state  # noqa: F401
from test_fleet_integration import fleet_state  # noqa: F401

from prettylisavpn.marketing.report import Filters, report
from prettylisavpn.product_analytics.domain import day


@pytest.mark.integration
@pytest.mark.skipif(
    os.getenv("RUN_INTEGRATION_TESTS") != "1", reason="Requires disposable PostgreSQL"
)
async def test_only_verified_lease_counts_once_per_campaign(vpn_state):  # noqa: F811
    pg, service, worker, _, identity = vpn_state
    touch, install, campaign = uuid4(), uuid4(), uuid4().hex
    params = dict(
        touch=touch, install=install, campaign=campaign, user=identity.user_id, link=uuid4()
    )
    async with pg.session() as db, db.begin():
        for statement in (
            """INSERT INTO marketing_touches(id,source,campaign,tags,country,lang)
            VALUES(:touch,'google',:campaign,'{}','DE','ru')""",
            """INSERT INTO marketing_installations
            (id,platform,version,os,lang,country,existing,touch)
            VALUES(:install,'android','1.5.1','34','ru','DE',true,:touch)""",
            """INSERT INTO marketing_attributions(id,user_id,installation,demo)
            VALUES(:link,:user,:install,false)""",
        ):
            await db.execute(text(statement), params)

    async def events():
        today = day(datetime.now(UTC))
        filters = Filters(start=today, end=today, campaign=campaign)
        async with pg.session() as db:
            data = await report(db, filters, "https://test.prettylisavpn.com")
            return data["groups"][0]["events"]

    try:
        lease = UUID((await connect(service, country="DE"))["id"])
        assert await worker.tick()
        assert (await service.get("token", lease))["status"] == "READY"
        assert not (await service.get("token", lease, "probe", "2.2.2.2"))["verified"]
        assert "connected" not in await events()
        for _ in range(2):
            assert (await service.get("token", lease, "probe", "1.1.1.1"))["verified"]
        result = await events()
        assert result["connected"] == 1
        assert "reconnected" not in result
    finally:
        async with pg.session() as db, db.begin():
            await db.execute(text("DELETE FROM marketing_installations WHERE id=:install"), params)
            await db.execute(text("DELETE FROM marketing_touches WHERE id=:touch"), params)
