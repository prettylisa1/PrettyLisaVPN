"""One-time SBP orders, independent of the buyer's subscription."""

import asyncio
import hmac
import logging
from datetime import UTC, datetime, timedelta
from uuid import UUID, uuid4

from pydantic import EmailStr, Field
from redis.asyncio import Redis
from sqlalchemy import select
from sqlalchemy.dialects.postgresql import insert
from sqlalchemy.ext.asyncio import AsyncSession

from prettylisavpn.billing.checkout_context import CheckoutContext
from prettylisavpn.billing.codes import present_digest
from prettylisavpn.billing.domain import StrictModel
from prettylisavpn.billing.gift_pdf import certificate
from prettylisavpn.billing.model import GiftOrder, GiftRecord
from prettylisavpn.billing.operations import BillingConflictError, BillingOperationNotFoundError
from prettylisavpn.billing.operations_domain import safe_redirect
from prettylisavpn.billing.platega_api import (
    PlategaCreateRejected,
    PlategaPort,
    PlategaUnavailable,
    description_for,
)
from prettylisavpn.connections import Postgres
from prettylisavpn.emailing.domain import (
    EmailDeliveryError,
    EmailProvider,
    EmailRecipientRejectedError,
    OutboundEmail,
)
from prettylisavpn.users.model import UserRecord

TEST_ORIGIN = "https://test.prettylisavpn.com"
PRICES = {1: 39900, 3: 99900, 12: 349900, 1200: 749900}
logger = logging.getLogger(__name__)


class Purchase(StrictModel):
    request_id: UUID
    months: int = Field(strict=True)
    amount_minor: int = Field(strict=True)
    recipient: EmailStr = Field(max_length=320, repr=False)
    context: CheckoutContext


class Status(StrictModel):
    order_id: UUID
    state: str
    months: int
    amount_minor: int
    redirect: str | None = Field(default=None, repr=False)


def status(row: GiftOrder) -> Status:
    return Status(
        order_id=row.id,
        state=row.state,
        months=row.months,
        amount_minor=row.amount_minor,
        redirect=row.redirect if row.state == "PENDING" else None,
    )


def present(key: bytes, order: UUID, nonce: UUID) -> str:
    alphabet = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"
    data = hmac.digest(key, b"gift-issue:" + order.bytes + nonce.bytes, "sha256")
    token = "".join(alphabet[n & 31] for n in data[:6])
    return f"present-{token[:3]}-{token[3:]}"


def finish(row: GiftOrder, state: str) -> None:
    row.state = state
    row.next_attempt = row.redirect = None
    if state != "REVIEW":
        row.recipient = row.nonce = None


class GiftOrders:
    def __init__(
        self,
        pg: Postgres,
        redis: Redis,
        api: PlategaPort,
        mail: EmailProvider,
        key: bytes,
        origin: str,
    ):
        if origin not in (TEST_ORIGIN, "https://prettylisavpn.com"):
            raise ValueError("Invalid gift website origin")
        self.origin = origin
        self.pg, self.redis, self.api, self.mail, self.key = pg, redis, api, mail, key

    async def get(self, buyer: UUID, order: UUID) -> Status:
        async with self.pg.session() as s:
            row = await s.get(GiftOrder, order)
            if not row or row.buyer != buyer or row.environment != self.origin:
                raise BillingOperationNotFoundError
            return status(row)

    async def start(self, buyer: UUID, body: Purchase) -> Status:
        if not body.context.platega_available or PRICES.get(body.months) != body.amount_minor:
            raise BillingConflictError("GIFT_OFFER_UNAVAILABLE")
        now = datetime.now(UTC)
        bucket = f"billing:gift-orders:{self.origin}:{buyer}:{int(now.timestamp()) // 3600}"
        count = await self.redis.incr(bucket)
        if count == 1:
            await self.redis.expire(bucket, 7200)
        elif count > 20:
            raise BillingConflictError("CODE_RATE_LIMIT")
        order = uuid4()
        # Commit admission before the only POST. Unknown outcomes use read-only recovery.
        async with self.pg.session() as s, s.begin():
            email = await s.scalar(select(UserRecord.email).where(UserRecord.id == buyer))
            if not email:
                raise BillingOperationNotFoundError
            admitted = await s.scalar(
                insert(GiftOrder)
                .values(
                    id=order,
                    environment=self.origin,
                    buyer=buyer,
                    request_id=body.request_id,
                    recipient=body.recipient,
                    months=body.months,
                    amount_minor=body.amount_minor,
                    state="PENDING",
                    created_at=now,
                    next_attempt=now + timedelta(seconds=45),
                    attempts=0,
                )
                .on_conflict_do_nothing()
                .returning(GiftOrder.id)
            )
            if not admitted:
                existing = await s.scalar(
                    select(GiftOrder).where(
                        GiftOrder.buyer == buyer,
                        GiftOrder.environment == self.origin,
                        GiftOrder.request_id == body.request_id,
                    )
                )
                if (
                    not existing
                    or existing.months != body.months
                    or existing.recipient not in (body.recipient, None)
                ):
                    raise BillingConflictError("GIFT_ORDER_CONFLICT")
                return status(existing)
        try:
            created = await self.api.create_payment(
                order, buyer, body.amount_minor, email, website_origin=self.origin, gift=True
            )
        except PlategaCreateRejected:
            created = None
        except PlategaUnavailable:
            return await self.get(buyer, order)
        async with self.pg.session() as s, s.begin():
            row = await s.get(GiftOrder, order, with_for_update=True)
            assert row
            if row.state == "PENDING":
                if not created:
                    finish(row, "REVIEW" if row.provider_id else "CANCELED")
                elif row.provider_id not in (None, created.id):
                    finish(row, "REVIEW")
                else:
                    row.provider_id = created.id
                    row.redirect = safe_redirect(created.redirect, None)
                    row.next_attempt = datetime.now(UTC)
            return status(row)

    async def reconcile(self, s: AsyncSession, row: GiftOrder) -> None:
        if not row.provider_id:
            matches = await self.api.recover_payments(row.id, row.created_at)
            if len(matches) > 1:
                finish(row, "REVIEW")
            if len(matches) != 1:
                return
            row.provider_id = matches[0].id
        receipt = await self.api.payment(row.provider_id)
        if (
            receipt.id != row.provider_id
            or receipt.amount_minor != row.amount_minor
            or receipt.currency != "RUB"
            or receipt.description != description_for(row.id)
            or receipt.payload != str(row.id)
            or receipt.payment_method not in ("SBPQR", 2)
        ):
            finish(row, "REVIEW")
        elif receipt.status == "CANCELED":
            finish(row, "CANCELED")
        elif receipt.status == "CONFIRMED":
            for _ in range(10):
                nonce = uuid4()
                digest = present_digest(self.key, present(self.key, row.id, nonce))
                if await s.scalar(
                    insert(GiftRecord)
                    .values(digest=digest, environment=row.environment, months=row.months)
                    .on_conflict_do_nothing()
                    .returning(GiftRecord.digest)
                ):
                    row.digest, row.nonce, row.state = digest, nonce, "PAID"
                    row.paid_at = datetime.now(UTC)
                    row.redirect = None
                    row.attempts = 0
                    row.next_attempt = datetime.now(UTC)
                    return
            finish(row, "REVIEW")
        elif receipt.status != "PENDING":
            finish(row, "REVIEW")

    async def deliver(self, row: GiftOrder) -> None:
        assert row.nonce and row.recipient
        code = present(self.key, row.id, row.nonce)
        if present_digest(self.key, code) != row.digest:
            finish(row, "REVIEW")
            return
        pdf = await asyncio.to_thread(certificate, code, row.months, row.environment)
        message = (
            "Ваш подарочный сертификат PrettyLisaVPN и инструкция по активации в PDF во вложении."
        )
        await self.mail.send(
            OutboundEmail(
                recipient=row.recipient,
                subject="Подарочный сертификат PrettyLisaVPN",
                text_body=message,
                html_body=f"<p>{message}</p>",
                certificate_pdf=pdf,
                certificate_id=row.id,
            )
        )
        row.delivered_at = datetime.now(UTC)
        finish(row, "SENT")

    async def step(self) -> bool:
        async with self.pg.session() as s, s.begin():
            now = datetime.now(UTC)
            row = await s.scalar(
                select(GiftOrder)
                .where(
                    GiftOrder.environment == self.origin,
                    GiftOrder.state.in_(("PENDING", "PAID")),
                    GiftOrder.next_attempt <= now,
                )
                .order_by(GiftOrder.next_attempt)
                .limit(1)
                .with_for_update(skip_locked=True)
            )
            if not row:
                return False
            row.attempts += 1
            delay = (
                min(3600, 30 * 2 ** min(7, row.attempts - 1))
                if row.state == "PAID"
                else (10 if row.attempts < 30 else 60 if row.attempts < 90 else 3600)
            )
            row.next_attempt = now + timedelta(seconds=delay)
            try:
                async with asyncio.timeout(45):
                    if row.state == "PAID":
                        await self.deliver(row)
                    else:
                        await self.reconcile(s, row)
            except EmailRecipientRejectedError:
                finish(row, "REVIEW")
            except (TimeoutError, EmailDeliveryError, PlategaUnavailable):
                logger.warning("gift_order_retry", extra={"order_id": str(row.id)})
            except Exception:
                # A renderer failure must not starve other paid deliveries.
                if row.state != "PAID":
                    raise
                logger.error("gift_delivery_failed", extra={"order_id": str(row.id)})
            if row.state == "PENDING" and now - row.created_at > timedelta(days=2):
                finish(row, "REVIEW")
            return True

    async def run(self, stop: asyncio.Event) -> None:
        while not stop.is_set():
            try:
                if await self.step():
                    continue
            except Exception:
                logger.error("gift_worker_failed")
            try:
                await asyncio.wait_for(stop.wait(), timeout=3)
            except TimeoutError:
                pass
