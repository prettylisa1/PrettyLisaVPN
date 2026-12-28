"""Read-only Google Ads adapter. Only the reporting method is exposed."""

import csv
import hashlib
import io
import json
import os
import re
import time
from datetime import date
from decimal import Decimal
from pathlib import Path
from typing import Literal
from uuid import uuid4

import httpx
import jwt
from pydantic import BaseModel, ConfigDict, Field
from sqlalchemy import text
from sqlalchemy.ext.asyncio import AsyncSession


class Cost(BaseModel):
    model_config = ConfigDict(extra="forbid", str_strip_whitespace=True)
    day: date
    source: str = Field(pattern=r"^[a-z0-9_-]{1,48}$")
    campaign: str = Field(pattern=r"^[A-Za-z0-9_-]{1,80}$")
    name: str = Field(min_length=1, max_length=160, pattern=r"^[^\r\n\t]+$")
    impressions: int = Field(ge=0, le=10**12)
    clicks: int = Field(ge=0, le=10**12)
    cost: Decimal = Field(ge=0, le=10**9, decimal_places=6)
    currency: Literal["USD", "RUB"]
    rate: Decimal | None = Field(default=None, gt=0, le=100000, decimal_places=6)


def parse_csv(data: str) -> list[Cost]:
    rows = csv.DictReader(io.StringIO(data.lstrip("\ufeff")), strict=True)
    if not rows.fieldnames or len(set(rows.fieldnames)) != len(rows.fieldnames):
        raise ValueError("header")
    return [Cost.model_validate({k: v for k, v in row.items() if k != "rate" or v}) for row in rows]


def fingerprint(rows: list[Cost]) -> str:
    keys = {(r.day, r.source, r.campaign) for r in rows}
    if not rows or len(keys) != len(rows) or len(rows) > 5000:
        raise ValueError("duplicate or empty")
    rates: dict[date, Decimal] = {}
    for r in rows:
        if r.rate is not None and rates.setdefault(r.day, r.rate) != r.rate:
            raise ValueError("conflicting daily FX")
    return hashlib.sha256(
        json.dumps(sorted(r.model_dump_json() for r in rows)).encode()
    ).hexdigest()


async def save(session: AsyncSession, rows: list[Cost], channel: str, expected: str) -> bool:
    key = fingerprint(rows)
    if key != expected:
        raise ValueError("preview changed")
    batch = uuid4()
    created = await session.scalar(
        text("""INSERT INTO marketing_imports(id,fingerprint,channel,rows)
 VALUES (:id,:key,:channel,:size) ON CONFLICT DO NOTHING RETURNING id"""),
        dict(id=batch, key=key, channel=channel, size=len(rows)),
    )
    if not created:
        return False
    for d, rate in {r.day: r.rate for r in rows if r.rate is not None}.items():
        await session.execute(
            text("UPDATE marketing_costs SET rate=:rate WHERE day=:d"), dict(rate=rate, d=d)
        )
    values = [dict(**r.model_dump(), micros=int(r.cost * 1000000), batch=batch) for r in rows]
    await session.execute(
        text("""INSERT INTO marketing_campaigns VALUES (:source,:campaign,:name)
 ON CONFLICT(source,campaign) DO UPDATE SET name=excluded.name"""),
        values,
    )
    await session.execute(
        text("""INSERT INTO marketing_costs
 VALUES (:source,:campaign,:day,:currency,:micros,:clicks,:impressions,:rate,:batch)
 ON CONFLICT(source,campaign,day) DO UPDATE SET currency=excluded.currency,
 micros=excluded.micros,clicks=excluded.clicks,impressions=excluded.impressions,
 rate=coalesce(excluded.rate,marketing_costs.rate),import_id=excluded.import_id"""),
        values,
    )
    return True


def configured() -> bool:
    if not os.getenv("GOOGLE_ADS_CUSTOMER_ID"):
        return False
    if os.getenv("GOOGLE_ADS_SERVICE_EMAIL"):
        return bool(os.getenv("GOOGLE_ADS_PRIVATE_KEY_FILE"))
    return all(
        os.getenv("GOOGLE_ADS_" + key) for key in ("CLIENT_ID", "CLIENT_SECRET", "REFRESH_TOKEN")
    )


def google_client() -> httpx.AsyncClient:
    return httpx.AsyncClient(
        timeout=20, trust_env=False, proxy=os.getenv("GOOGLE_ADS_PROXY") or None
    )


TOKEN_URL = "https://oauth2.googleapis.com/token"


def grant() -> dict[str, str]:
    email = os.getenv("GOOGLE_ADS_SERVICE_EMAIL")
    if not email:
        return {
            "grant_type": "refresh_token",
            "client_id": os.environ["GOOGLE_ADS_CLIENT_ID"],
            "client_secret": os.environ["GOOGLE_ADS_CLIENT_SECRET"],
            "refresh_token": os.environ["GOOGLE_ADS_REFRESH_TOKEN"],
        }
    now = int(time.time())
    try:
        assertion = jwt.encode(
            {
                "iss": email,
                "scope": "https://www.googleapis.com/auth/adwords",
                "aud": TOKEN_URL,
                "iat": now,
                "exp": now + 1200,
            },
            Path(os.environ["GOOGLE_ADS_PRIVATE_KEY_FILE"]).read_bytes(),
            algorithm="RS256",
        )
    except (OSError, jwt.PyJWTError, NotImplementedError, ValueError) as exc:
        raise ValueError("service account unavailable") from exc
    return {"grant_type": "urn:ietf:params:oauth:grant-type:jwt-bearer", "assertion": assertion}


async def google(client: httpx.AsyncClient, start: date, end: date) -> list[Cost]:
    if not configured() or not 0 <= (end - start).days < 90:
        raise ValueError("configuration or dates")

    def setting(name: str) -> str:
        return os.environ["GOOGLE_ADS_" + name]

    account = setting("CUSTOMER_ID").replace("-", "")
    manager = os.getenv("GOOGLE_ADS_LOGIN_CUSTOMER_ID", "").replace("-", "")
    if not re.fullmatch(r"\d{10}", account) or (manager and not re.fullmatch(r"\d{10}", manager)):
        raise ValueError("account")
    auth = await client.post(TOKEN_URL, data=grant())
    auth.raise_for_status()
    headers = {
        "Authorization": "Bearer " + auth.json()["access_token"],
    }
    if manager:
        headers["login-customer-id"] = manager
    query = f"""SELECT customer.currency_code, customer.time_zone, campaign.id, campaign.name,
 segments.date, metrics.impressions, metrics.clicks, metrics.cost_micros
 FROM campaign WHERE segments.date BETWEEN '{start}' AND '{end}'"""
    url = f"https://googleads.googleapis.com/v26/customers/{account}/googleAds:search"
    body = {"query": query}
    out: list[Cost] = []
    for _ in range(5):
        response = await client.post(url, headers=headers, json=body)
        response.raise_for_status()
        result = response.json()
        for r in result.get("results", []):
            if r["customer"]["timeZone"] != "Europe/Moscow":
                raise ValueError("timezone")
            m = r.get("metrics", {})
            out.append(
                Cost(
                    day=date.fromisoformat(r["segments"]["date"]),
                    source="google",
                    campaign=str(r["campaign"]["id"]),
                    name=r["campaign"]["name"],
                    impressions=int(m.get("impressions", 0)),
                    clicks=int(m.get("clicks", 0)),
                    cost=Decimal(m.get("costMicros", 0)) / 1000000,
                    currency=r["customer"]["currencyCode"],
                )
            )
        if not result.get("nextPageToken"):
            return sorted(out, key=lambda x: (x.day, x.campaign))
        body["pageToken"] = result["nextPageToken"]
    raise ValueError("pagination limit")
