"""Synthetic fixtures only. No vendor calls or actual payments."""

import os
from datetime import UTC, date, datetime, timedelta
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import AsyncMock, patch
from uuid import uuid4

import httpx
import pytest
from fastapi import FastAPI
from pydantic import SecretStr
from sqlalchemy import text

from prettylisavpn.account_messages.campaign_domain import campaign_token
from prettylisavpn.config import Settings
from prettylisavpn.connections import Postgres
from prettylisavpn.marketing import ads
from prettylisavpn.marketing.report import Filters, aggregate, choose, facts
from prettylisavpn.marketing.router import router
from prettylisavpn.product_analytics.domain import day

CSV = "day,source,campaign,name,impressions,clicks,cost,currency,rate\n"
NOW = datetime(2026, 12, 1, 8, tzinfo=UTC)
F = Filters(start=NOW.date(), end=NOW.date())


def test_attribution_and_cohort():
    t = dict(id="a", created_at=NOW, source="google", campaign="11", country="AZ", lang="ru")
    b = dict(t, id="b", source="telegram", created_at=NOW + timedelta(hours=1))
    direct = dict(b, source="direct", created_at=NOW + timedelta(hours=2))
    at = NOW + timedelta(hours=3)
    assert choose([direct, b, t], at, F) == t
    assert choose([b, t, direct], at, F.model_copy(update={"model": "last"})) == b
    assert not choose([t], at + timedelta(days=30), F)
    assert not choose([b], NOW, F)
    r = dict(user_id="u", at=at, plan="DEMO", event="demo")
    vpn = dict(r, event="connected", at=at + timedelta(days=1))
    sale = dict(r, event="purchase", amount=500, currency="RUB", plan="PREMIUM")
    data = dict(
        touches=[t],
        web=[],
        users=[r],
        links=[
            dict(
                user_id="u",
                touch="a",
                demo=True,
                installation="i",
                installed=NOW,
                platform="android",
            )
        ],
        installs=[dict(id="i", touch="a", created_at=NOW, existing=False)],
        vpn=[vpn, vpn],
        payments=[sale],
        gifts=[dict(sale, event="gift", delivered_at=at, redeemed_at=at, recipient="friend")],
    )
    rows = facts(data, F)
    cost = dict(
        source="google",
        campaign="11",
        day=NOW.date(),
        clicks=2,
        impressions=10,
        micros=10000,
        currency="USD",
        name="RU",
        rate=100,
    )
    g = aggregate(rows, [cost], F, date(2026, 12, 10))["groups"][0]
    assert g["retention"] == {"1": [1, 1], "3": [0, 1], "7": [0, 1]}
    assert g["events"]["gift"] == g["events"]["redeemed"] == 1
    assert g["revenue"] == 0.1 and g["spend"] == 0.01
    assert aggregate(rows, [], F, NOW.date())["groups"][0]["missing"]
    assert "subject" not in g and "connected" not in g["events"]


async def test_google_paging_and_csv(monkeypatch):
    monkeypatch.delenv("GOOGLE_ADS_SERVICE_EMAIL", raising=False)
    for k in ("CLIENT_ID", "CLIENT_SECRET", "REFRESH_TOKEN", "CUSTOMER_ID"):
        monkeypatch.setenv("GOOGLE_ADS_" + k, "1234567890")

    def handle(req: httpx.Request):
        if req.url.host == "oauth2.googleapis.com":
            return httpx.Response(200, json={"access_token": "test"})
        assert req.url.path.endswith("googleAds:search") and "developer-token" not in req.headers
        page = b"pageToken" in req.content
        return httpx.Response(
            200,
            json={
                "nextPageToken": None if page else "next",
                "results": [
                    {
                        "customer": {"currencyCode": "USD", "timeZone": "Europe/Moscow"},
                        "campaign": {"id": "2" if page else "1", "name": "A"},
                        "segments": {"date": "2026-12-01"},
                        **({} if page else {"metrics": {"costMicros": "123456", "clicks": "1"}}),
                    }
                ],
            },
        )

    async with httpx.AsyncClient(transport=httpx.MockTransport(handle)) as client:
        rows = await ads.google(client, F.start, F.end)
    assert len(rows) == 2 and str(rows[0].cost) == "0.123456"
    assert rows[1].cost == rows[1].clicks == rows[1].impressions == 0
    assert ads.fingerprint(rows) == ads.fingerprint(rows[::-1])
    with pytest.raises(ValueError):
        ads.fingerprint(rows + rows)
    with pytest.raises(ValueError):
        ads.parse_csv(CSV + "2026-12-01,google,1,A,5,1,-1,USD,")


@pytest.mark.integration
@pytest.mark.skipif(os.getenv("MARKET_TEST_DB") != "local", reason="disposable local database only")
async def test_isolated_flow():
    from test_auth_sessions_integration import create_user

    settings = Settings()
    assert "@127.0.0.1:" in settings.postgres_url.get_secret_value()
    app = FastAPI()
    db = Postgres(settings)
    app.state.marketing_db = db
    app.state.fleet_settings = SimpleNamespace(
        fleet_enabled=True,
        fleet_admin_token=SecretStr("operator"),
        fleet_monitor_token=SecretStr("monitor"),
    )
    origin = "https://test.prettylisavpn.com"
    app.state.public_website_origin = origin
    app.state.message_campaigns = object()
    app.state.product_analytics = object()
    app.include_router(router)
    web = "/api/web/billing/marketing/"
    headers = {"Origin": origin, "X-PrettyLisa-Web": "1"}
    admin = {
        "Authorization": "Bearer " + campaign_token("operator"),
        "X-PrettyLisaVPN-Action": "campaigns",
    }
    monitor = {"Authorization": "Bearer monitor"}
    touch = str(uuid4())
    campaign = uuid4().hex
    now = day(datetime.now(UTC)).isoformat()
    try:
        async with httpx.AsyncClient(transport=httpx.ASGITransport(app=app), base_url=origin) as c:
            v = dict(id=touch, source="google", campaign=campaign, lang="ru")
            assert (await c.post(web + "visit", json=v)).status_code == 403
            for _ in range(2):
                assert (await c.post(web + "visit", headers=headers, json=v)).status_code == 200
            ev = dict(id=str(uuid4()), touch=touch, event="download", platform="android")
            for _ in range(2):
                assert (await c.post(web + "event", headers=headers, json=ev)).status_code == 200
            code = (await c.post(web + "claim", json={"id": touch}, headers=headers)).json()["code"]
            install = dict(
                id=str(uuid4()), os=34, version="1.5.0", claim=code, existing=False, lang="ru"
            )
            assert (await c.post("/marketing/installation", json=install)).status_code == 200
            u = await create_user(db, uuid4().hex + "@example.org")
            app.state.authenticated_sessions = SimpleNamespace(
                authenticate=AsyncMock(return_value=SimpleNamespace(user_id=u.id, is_demo=False))
            )
            app.state.billing_web_sessions = SimpleNamespace(
                authenticate=AsyncMock(return_value=u.id)
            )
            assert (
                await c.post(web + "bind", headers=headers, json={"id": touch})
            ).status_code == 200
            assert (
                await c.post("/marketing/installation", json=install, headers=monitor)
            ).status_code == 200
            assert (
                await c.post("/marketing/installation", json={**install, "id": str(uuid4())})
            ).status_code == 200
            path = "/admin/marketing/imports"
            data = dict(channel="csv", data=CSV + f"{now},google,{campaign},RU,25,5,1.25,USD,85")
            assert (await c.post(path, headers=monitor, json=data)).status_code == 401
            preview = await c.post(path, headers=admin, json=data)
            assert preview.status_code == 200, preview.text
            data["confirm"] = preview.json()["fingerprint"]
            for saved in [True, False]:
                res = await c.post(path, headers=admin, json=data)
                assert res.json()["saved"] == saved, res.text
            async with db.session() as session, session.begin():
                await session.execute(
                    text("""INSERT INTO billing_operations
    (id,user_id,request_id,fingerprint,command,quote,provider_name,status,next_attempt_at,
    attempts,created_at,completed_at) VALUES (:id,:uid,:rid,'test',:cmd,:quote,
    'cardlink','SUCCEEDED',now(),0,now(),now())"""),
                    dict(
                        id=uuid4(),
                        rid=uuid4(),
                        uid=u.id,
                        cmd='{"action":"SUBSCRIBE","currency":"USD"}',
                        quote='{"amount_minor":500}',
                    ),
                )
            report = await c.get(
                "/admin/marketing/overview",
                headers=monitor,
                params={"start": now, "end": now, "campaign": campaign},
            )
            assert report.status_code == 200, report.text
            total = report.json()["groups"][0]
            assert total["events"] == dict(
                visit=1, download=1, install=1, registration=1, purchase=1
            ), total
            assert total["spend"] == 1.25 and total["revenue"] == 5
            assert touch not in report.text and str(u.id) not in report.text
            params = {"start": now, "end": now, "campaign": campaign, "sandbox": "true"}
            endpoint = "/admin/marketing/overview"
            assert (await c.get(endpoint, headers=monitor, params=params)).status_code == 403
            app.state.marketing_lab = True
            async with db.session() as session, session.begin():
                for action in ["SUBSCRIBE", "RENEW"]:
                    await session.execute(
                        text("""INSERT INTO billing_operations
    (id,user_id,request_id,fingerprint,command,quote,provider_name,status,next_attempt_at,
    attempts,created_at,completed_at) VALUES (:id,:uid,:rid,'test',:cmd,:quote,
    'development-sandbox-v1','SUCCEEDED',now(),0,now(),now())"""),
                        dict(
                            id=uuid4(),
                            rid=uuid4(),
                            uid=u.id,
                            cmd='{"action":"' + action + '","currency":"USD"}',
                            quote='{"amount_minor":300}',
                        ),
                    )
            sample = (await c.get(endpoint, headers=monitor, params=params)).json()
            assert sample["sandbox"] and sample["lab"]
            bucket = sample["groups"][0]
            assert bucket["events"]["purchase"] == bucket["events"]["renewal"] == 1
            assert bucket["revenue"] == 6 and bucket["spend"] is None
            params["sandbox"] = "false"
            live = (await c.get(endpoint, headers=monitor, params=params)).json()
            assert live["groups"][0]["revenue"] == 5
    finally:
        await db.close()


async def test_validation_only():
    import json

    from prettylisavpn.marketing.validation import validate_example

    def handle(req: httpx.Request):
        assert req.url.host == "datamanager.googleapis.com"
        payload = json.loads(req.content)
        assert payload["validateOnly"] is True
        assert payload["events"][0]["adIdentifiers"] == {"gclid": "synthetic-validation-only"}
        return httpx.Response(200, json={})

    async with httpx.AsyncClient(transport=httpx.MockTransport(handle)) as client:
        await validate_example(client, "fake", "1234567890", "123")


def test_unlinked_install_and_payment_do_not_acquire_future_clicks():
    late = dict(id="t", created_at=NOW + timedelta(days=1), source="google", campaign="123")
    data = dict(
        touches=[late],
        web=[],
        users=[],
        links=[dict(user_id="x", touch="t", installed=None, demo=False, installation=None)],
        installs=[dict(id="i", existing=True, touch=None, created_at=NOW)],
        vpn=[],
        gifts=[],
        payments=[dict(user_id="x", at=NOW, event="purchase", amount=100, currency="USD")],
    )
    out = facts(data, F)
    assert out[1]["event"] == "existing" and out[2]["source"] == "unknown"


def test_purchase_and_gift_cohort():
    base = dict(at=NOW, plan="FREE", user_id="buyer")
    events = dict(
        touches=[],
        web=[],
        installs=[],
        links=[],
        users=[dict(base, event="registration")],
        vpn=[],
        payments=[
            dict(base, event="purchase", amount=100, currency="USD"),
            dict(base, event="renewal", amount=100, currency="USD"),
            dict(
                user_id="friend",
                at=NOW + timedelta(days=1),
                event="purchase",
                amount=300,
                currency="USD",
            ),
        ],
        gifts=[
            dict(
                base,
                event="gift",
                amount=500,
                currency="USD",
                recipient="friend",
                delivered_at=NOW,
                redeemed_at=NOW,
            )
        ],
    )
    total = aggregate(facts(events, F), [], F, date(2027, 4, 1))["groups"][0]
    assert total["events"]["recipient_paid"] == 1
    assert total["revenue"] == 7 and total["giftRevenue"] == 5
    assert total["ltv"]["90"] == [2, 1]


def test_marketing_requires_isolated_test():
    from prettylisavpn.main import create_app

    settings = Settings(
        public_website_origin="https://test.prettylisavpn.com",
        environment="test",
        marketing_isolated=True,
    )
    for override, expected in [
        ({}, True),
        ({"marketing_isolated": False}, False),
        ({"shared_control_plane": True}, False),
        ({"environment": "production"}, False),
        (
            {
                "environment": "production",
                "marketing_isolated": False,
                "marketing_production": True,
                "public_website_origin": "https://prettylisavpn.com",
            },
            True,
        ),
        (
            {
                "environment": "production",
                "marketing_isolated": False,
                "marketing_production": True,
            },
            False,
        ),
        ({"marketing_production": True}, False),
        ({"public_website_origin": "https://prettylisavpn.com"}, False),
    ]:
        app = create_app(settings.model_copy(update=override))
        assert ("/admin/marketing/overview" in app.openapi()["paths"]) is expected


def test_service_identity(monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> None:
    monkeypatch.setenv("GOOGLE_ADS_SERVICE_EMAIL", "reader@example.test")
    monkeypatch.setenv("GOOGLE_ADS_CUSTOMER_ID", "1234567890")
    key = tmp_path / "fixture"
    monkeypatch.setenv("GOOGLE_ADS_PRIVATE_KEY_FILE", str(key))
    assert ads.configured()
    with pytest.raises(ValueError):
        ads.grant()
    key.write_bytes(b"fixture")
    with patch.object(ads.jwt, "encode", return_value="signed") as encode:
        assert ads.grant() == {
            "grant_type": "urn:ietf:params:oauth:grant-type:jwt-bearer",
            "assertion": "signed",
        }
        claims = encode.call_args.args[0]
        assert claims["aud"] == ads.TOKEN_URL and claims["exp"] - claims["iat"] == 1200
        assert encode.call_args.kwargs == {"algorithm": "RS256"}


def test_person_not_device_and_reinstall():
    t = dict(id="t", created_at=NOW, source="lab", campaign="usb")
    installs = [
        dict(id=i, touch="t" if i == "i" else None, created_at=NOW, existing=i == "x")
        for i in ("i", "x")
    ]
    links = [
        dict(user_id=u, demo=u == "d", installation=i, touch="t", installed=NOW, platform="android")
        for u, i in [("d", "i"), ("r", "i"), ("r", "x")]
    ]
    users = [
        dict(user_id=u, at=NOW, event="demo" if u == "d" else "registration") for u in ("d", "r")
    ]
    valid = dict(
        touches=[t],
        installs=installs,
        links=links,
        users=users,
        web=[],
        vpn=[],
        payments=[],
        gifts=[],
    )
    total = aggregate(facts(valid, F), [], F, date(2027, 4, 1))["groups"][0]
    assert total["users"] == 1 and total["retention"]["1"][1] == 1
    assert total["events"]["install"] == 1 and total["events"]["existing"] == 1
    links[2]["user_id"] = "other"
    users.append(dict(user_id="other", at=NOW, event="registration"))
    assert aggregate(facts(valid, F), [], F, date(2027, 4, 1))["groups"][0]["users"] == 2
