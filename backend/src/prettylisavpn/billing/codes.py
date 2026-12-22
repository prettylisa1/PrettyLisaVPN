"""Account-bound preview and atomic redemption of prepaid Premium periods."""

import hashlib
import hmac
import re
import secrets
from datetime import UTC, datetime
from typing import Any
from uuid import UUID

from pydantic import Field, field_validator
from redis.asyncio import Redis
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from prettylisavpn.billing.checkout_context import CheckoutContext
from prettylisavpn.billing.commerce import Commerce, Preview
from prettylisavpn.billing.domain import StrictModel
from prettylisavpn.billing.model import BillingOperationRecord, GiftRecord
from prettylisavpn.billing.operations import BillingConflictError
from prettylisavpn.billing.operations_domain import next_month
from prettylisavpn.billing.renewal_lock import lock_renewal_delivery
from prettylisavpn.billing.web_sessions import BillingWebSessions
from prettylisavpn.subscriptions.domain import SubscriptionPlan, SubscriptionStatus
from prettylisavpn.subscriptions.model import SubscriptionRecord


class CodeInput(StrictModel):
    source: str = Field(default="", pattern=r"^[a-zA-Z0-9_-]{0,64}$")
    code: str = Field(pattern=r"^[A-Z0-9_-]{3,32}$", repr=False)
    language: str = Field(
        default="und", pattern=r"^[a-z]{2,3}(?:-[A-Za-z0-9]{2,8})*$", max_length=35
    )

    @field_validator("code", mode="before")
    @classmethod
    def normalize(cls, value: Any) -> Any:
        return value.strip().upper() if isinstance(value, str) and value.isascii() else value


def present_digest(key: bytes, code: str) -> str:
    return hmac.digest(key, b"gift-lookup:" + code.upper().encode("ascii"), "sha256").hex()


def fingerprint(code: str) -> str:
    return hashlib.sha256(code.encode("ascii")).hexdigest()


def issue_gift(session: AsyncSession, environment: str, months: int) -> str:
    """Trusted issuer only. Return the secret once, never persist the plaintext."""
    if months not in (1, 3, 12, 1200):
        raise ValueError("Invalid gift term")
    code = "PLV-" + "-".join(secrets.token_hex(3).upper() for _ in range(4))
    session.add(GiftRecord(digest=fingerprint(code), environment=environment, months=months))
    return code


def deadline(sub: SubscriptionRecord, now: datetime, months: int) -> datetime:
    if sub.plan not in (SubscriptionPlan.FREE, SubscriptionPlan.PREMIUM):
        raise BillingConflictError("GIFT_INELIGIBLE")
    if sub.auto_renew:
        raise BillingConflictError("GIFT_CANCEL_RENEWAL")
    start = now
    if (
        sub.plan == SubscriptionPlan.PREMIUM
        and sub.status != SubscriptionStatus.EXPIRED
        and sub.current_period_end
        and sub.current_period_end > now
    ):
        start = sub.current_period_end
    return next_month(start, months)


class BillingCodes:
    def __init__(
        self,
        commerce: Commerce,
        redis: Redis,
        web: BillingWebSessions,
        gift_key: bytes | None = None,
    ):
        self.gift_key = gift_key
        self.commerce = commerce
        self.redis = redis
        self.web = web

    async def check(
        self, user: UUID, body: CodeInput, *, redeem: bool, native: bool
    ) -> dict[str, Any]:
        key = f"billing:codes:{user}:{int(datetime.now(UTC).timestamp()) // 60}"
        count = await self.redis.incr(key)
        if count == 1:
            await self.redis.expire(key, 120)
        if count > 20:
            raise BillingConflictError("CODE_RATE_LIMIT")
        short = body.code.startswith("PRESENT-")
        digest = fingerprint(body.code)
        if short:
            if not self.gift_key or not re.fullmatch(r"PRESENT-[A-Z2-9]{3}-[A-Z2-9]{3}", body.code):
                raise BillingConflictError("CODE_UNAVAILABLE")
            minute = int(datetime.now(UTC).timestamp()) // 60
            for scope, limit in ((str(user), 6), ("global", 120)):
                bucket = f"billing:present:{scope}:{minute}"
                n = await self.redis.incr(bucket)
                if n == 1:
                    await self.redis.expire(bucket, 120)
                if n > limit:
                    raise BillingConflictError("CODE_RATE_LIMIT")
            digest = present_digest(self.gift_key, body.code)
        if (
            not short
            and not redeem
            and not re.fullmatch(r"PLV-(?:[0-9A-F]{6}-){3}[0-9A-F]{6}", body.code)
        ):
            context = CheckoutContext(language=body.language, promo=body.code)
            preview = Preview(
                code=body.code,
                language=body.language,
                source=body.source if not native else "",
                currency="RUB" if context.platega_available else "USD",
            )
            offer = await self.commerce.preview(user, preview)
            if offer:
                return (
                    {"kind": "promo", "url": await self.web.handoff(user, context)}
                    if native
                    else {"kind": "promo", "offer": offer}
                )
            if await self.commerce.promo_expired(user, preview):
                raise BillingConflictError("PROMO_EXPIRED")
        async with self.commerce.pg.session() as s, s.begin():
            if redeem:
                await lock_renewal_delivery(s, user)
            sub = await s.scalar(
                select(SubscriptionRecord)
                .where(SubscriptionRecord.user_id == user)
                .with_for_update()
            )
            gift = await s.get(GiftRecord, digest, with_for_update=True)
            if not gift or gift.environment != self.commerce.env or not sub:
                raise BillingConflictError("CODE_UNAVAILABLE")
            if gift.redeemed_at:
                if gift.recipient == user and redeem:
                    return {"kind": "gift", "months": gift.months, "paid_until": gift.paid_until}
                raise BillingConflictError("CODE_UNAVAILABLE")
            if await s.scalar(
                select(BillingOperationRecord.id).where(
                    BillingOperationRecord.user_id == user,
                    BillingOperationRecord.status == "PENDING",
                )
            ):
                raise BillingConflictError("GIFT_PAYMENT_PENDING")
            now = datetime.now(UTC)
            if await s.scalar(
                select(GiftRecord.digest).where(
                    GiftRecord.recipient == user,
                    GiftRecord.months == 1200,
                    GiftRecord.paid_until > now,
                )
            ):
                raise BillingConflictError("GIFT_INELIGIBLE")
            end = deadline(sub, now, gift.months)
            if redeem:
                if (
                    sub.plan != SubscriptionPlan.PREMIUM
                    or not sub.current_period_end
                    or sub.current_period_end <= now
                    or sub.status == SubscriptionStatus.EXPIRED
                ):
                    sub.current_period_start = now
                sub.plan = SubscriptionPlan.PREMIUM
                sub.status = SubscriptionStatus.ACTIVE
                sub.current_period_end = end
                sub.updated_at = now
                gift.recipient = user
                gift.redeemed_at = now
                gift.paid_until = end
            return {"kind": "gift", "months": gift.months, "paid_until": end}
