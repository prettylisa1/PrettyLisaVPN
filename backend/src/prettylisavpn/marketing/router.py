"""Opt-in collection and private reports."""

import csv
import hashlib
import json
from datetime import date
from typing import Annotated, Any, Literal
from uuid import UUID, uuid4

import httpx
from fastapi import APIRouter, Depends, HTTPException, Request
from pydantic import BaseModel, ConfigDict, Field
from sqlalchemy import text
from sqlalchemy.ext.asyncio import AsyncSession

from prettylisavpn.account_messages.campaign_router import CampaignRoute, operator
from prettylisavpn.auth.router import bearer_token
from prettylisavpn.billing.operations_domain import BillingCommand, BillingOperation
from prettylisavpn.billing.router import BillingRoute
from prettylisavpn.billing.web_routes import WebRoute, identity
from prettylisavpn.marketing import ads
from prettylisavpn.marketing.report import Filters, report
from prettylisavpn.product_analytics.geo import request_country
from prettylisavpn.product_analytics.router import reader

router = APIRouter()


async def limit(request: Request) -> None:
    # No address persisted. A short counter per client and a global cap on writes.
    cache = getattr(request.app.state, "valkey", None)
    if cache is None:
        return
    client = request.client.host if request.client else "unknown"
    prefix = "marketing:limit:"
    key = prefix + hashlib.sha256(client.encode()).hexdigest()
    try:
        pipe = cache.client.pipeline()
        for bucket in (key, prefix + "all"):
            pipe.incr(bucket)
            pipe.expire(bucket, 60, nx=True)
        individual, _, total, _ = await pipe.execute()
    except Exception:
        raise HTTPException(503) from None
    if individual > 120 or total > 5000:
        raise HTTPException(429)


web = APIRouter(
    prefix="/api/web/billing/marketing", route_class=WebRoute, dependencies=[Depends(limit)]
)
native = APIRouter(prefix="/marketing", route_class=BillingRoute, dependencies=[Depends(limit)])
admin = APIRouter(prefix="/admin/marketing", route_class=CampaignRoute)
Label = Annotated[str, Field(pattern=r"^[A-Za-z0-9_-]{1,80}$")]


class Input(BaseModel):
    model_config = ConfigDict(extra="forbid", hide_input_in_errors=True)
    id: UUID


class Visit(Input):
    source: str = Field(pattern=r"^[a-z0-9_-]{1,48}$")
    campaign: Label
    medium: Label | None = None
    content: Label | None = None
    term: Label | None = None
    group: Label | None = None
    lang: Label
    click_kind: Literal["gclid", "gbraid", "wbraid"] | None = None
    click_id: str | None = Field(None, pattern=r"^[A-Za-z0-9_.~-]{1,256}$", repr=False)
    consent: bool = False


class Event(Input):
    touch: UUID
    event: Literal[
        "download", "file_request", "checkout", "gift_view", "gift_term", "gift_checkout"
    ]
    platform: Label = "web"
    version: str = Field("unknown", pattern=r"^[a-zA-Z0-9_.-]{1,40}$")


class Install(Input):
    version: str = Field(pattern=r"^\d{1,4}\.\d{1,4}\.\d{1,4}$")
    os: int = Field(ge=1, le=200)
    lang: Label
    existing: bool
    claim: UUID | None = None


async def bind(
    db: AsyncSession,
    user: UUID,
    *,
    touch: UUID | None = None,
    installation: UUID | None = None,
    demo: bool = False,
) -> None:
    await db.execute(
        text("""INSERT INTO marketing_attributions
 (id,user_id,touch,installation,demo) VALUES (:id,:user,:touch,:installation,:demo)
 ON CONFLICT DO NOTHING"""),
        dict(id=uuid4(), user=user, touch=touch, installation=installation, demo=demo),
    )


@web.post("/sandbox")
async def sandbox_checkout(
    command: BillingCommand, request: Request, user_id: Annotated[UUID, Depends(identity)]
) -> BillingOperation:
    if not getattr(request.app.state, "marketing_checkout", False) or command.action not in (
        "SUBSCRIBE",
        "RENEW",
    ):
        raise HTTPException(403, "sandbox_unavailable")
    operation: BillingOperation = await request.app.state.billing_operations.start_for_account(
        user_id, command
    )
    return operation


@web.get("/status")
async def status() -> dict[str, bool]:
    return {"enabled": True}


@web.post("/visit")
async def visit(body: Visit, request: Request) -> dict[str, bool]:
    click = None
    if body.consent and body.source == "google" and body.click_id and body.click_kind:
        click = json.dumps({body.click_kind: body.click_id})
    async with request.app.state.marketing_db.session() as db, db.begin():
        await db.execute(
            text("""INSERT INTO marketing_touches
  (id,source,campaign,tags,country,lang,click) VALUES
  (:id,:source,:campaign,:tags,:country,:lang,:click) ON CONFLICT DO NOTHING"""),
            dict(
                id=body.id,
                source=body.source,
                campaign=body.campaign,
                lang=body.lang,
                tags=body.model_dump_json(include={"medium", "content", "term", "group"}),
                country=request_country.get() or "ZZ",
                click=click,
            ),
        )
    return {"ok": True}


@web.post("/event")
async def event(body: Event, request: Request) -> dict[str, bool]:
    async with request.app.state.marketing_db.session() as db, db.begin():
        await db.execute(
            text("""INSERT INTO marketing_events(id,touch,event,platform,version)
  SELECT :id,id,:event,:platform,:version FROM marketing_touches
  WHERE id=:touch ON CONFLICT DO NOTHING"""),
            body.model_dump(),
        )
    return {"ok": True}


@web.post("/claim")
async def issue(body: Input, request: Request) -> dict[str, UUID]:
    code = uuid4()
    async with request.app.state.marketing_db.session() as db, db.begin():
        found = await db.scalar(
            text("""UPDATE marketing_touches SET claim_hash=:digest,
  claim_until=now()+interval '30 minutes' WHERE id=:id AND claimed IS NULL
  AND created_at>now()-interval '30 days' RETURNING id"""),
            dict(id=body.id, digest=hashlib.sha256(str(code).encode()).hexdigest()),
        )
        if not found:
            raise HTTPException(409)
    return {"code": code}


@web.post("/bind")
async def account(body: Input, request: Request) -> dict[str, bool]:
    user = await identity(request)
    async with request.app.state.marketing_db.session() as db, db.begin():
        if await db.scalar(text("SELECT id FROM marketing_touches WHERE id=:id"), dict(id=body.id)):
            await bind(db, user, touch=body.id)
    return {"ok": True}


@native.post("/installation")
async def installation(
    body: Install, request: Request, token: Annotated[str | None, Depends(bearer_token)]
) -> dict[str, bool]:
    actor = await request.app.state.authenticated_sessions.authenticate(token) if token else None
    async with request.app.state.marketing_db.session() as db, db.begin():
        await db.execute(
            text("""INSERT INTO marketing_installations
  (id,platform,version,os,lang,country,existing)
  VALUES (:id,'android',:version,:os,:lang,:country,:existing) ON CONFLICT DO NOTHING"""),
            dict(
                id=body.id,
                version=body.version,
                os=str(body.os),
                lang=body.lang,
                country=request_country.get() or "ZZ",
                existing=body.existing,
            ),
        )
        current = await db.scalar(
            text("""SELECT touch FROM marketing_installations
  WHERE id=:id FOR UPDATE"""),
            dict(id=body.id),
        )
        touch = None
        if body.claim and not current:
            touch = await db.scalar(
                text("""UPDATE marketing_touches SET claimed=:id,
   claim_hash=NULL WHERE claim_hash=:digest AND claim_until>now()
   AND claimed IS NULL RETURNING id"""),
                dict(id=body.id, digest=hashlib.sha256(str(body.claim).encode()).hexdigest()),
            )
            if touch:
                await db.execute(
                    text("UPDATE marketing_installations SET touch=:touch WHERE id=:id"),
                    dict(id=body.id, touch=touch),
                )
        if actor:
            await bind(db, actor.user_id, installation=body.id, demo=actor.is_demo)
    return {"ok": True, "attributed": bool(current or (body.claim and touch))}


class Import(BaseModel):
    channel: Literal["csv", "google"]
    data: str = Field("", max_length=750000)
    start: date | None = None
    end: date | None = None
    confirm: str | None = Field(None, pattern=r"^[0-9a-f]{64}$")


@admin.post("/imports", dependencies=[Depends(operator)])
async def imports(body: Import, request: Request) -> dict[str, Any]:
    try:
        if body.channel == "csv":
            rows = ads.parse_csv(body.data)
        else:
            if not body.start or not body.end:
                raise ValueError
            async with ads.google_client() as client:
                rows = await ads.google(client, body.start, body.end)
        key = ads.fingerprint(rows)
        saved = False
        if body.confirm:
            async with request.app.state.marketing_db.session() as db, db.begin():
                saved = await ads.save(db, rows, body.channel, body.confirm)
        return dict(rows=len(rows), preview=rows[:20], fingerprint=key, saved=saved)
    except httpx.HTTPError:
        raise HTTPException(502, "google_ads_unavailable") from None
    except (KeyError, ValueError, ArithmeticError, csv.Error, TypeError):
        raise HTTPException(422, "invalid_import_or_changed_preview") from None


@admin.get("/overview", dependencies=[Depends(reader)])
async def overview(request: Request, filters: Annotated[Filters, Depends()]) -> dict[str, Any]:
    lab = getattr(request.app.state, "marketing_lab", False)
    if filters.sandbox and not lab:
        raise HTTPException(403, "sandbox_unavailable")
    async with request.app.state.marketing_db.session() as db, db.begin():
        await db.execute(text("SET TRANSACTION ISOLATION LEVEL REPEATABLE READ, READ ONLY"))
        result = await report(db, filters, request.app.state.public_website_origin)
        return dict(result, lab=lab, sandbox=filters.sandbox)


router.include_router(web)
router.include_router(native)
router.include_router(admin)
