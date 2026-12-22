"""Real PostgreSQL/Valkey web sessions are account-scoped, short-lived and revocable."""

import asyncio
import os
from unittest.mock import AsyncMock

import pytest
from redis.asyncio import Redis
from sqlalchemy import func, select
from test_subscription_access_integration import access_state as _access_state

from prettylisavpn.auth.service import BlockedUserError, InvalidOtpError
from prettylisavpn.auth.session_service import InvalidSessionError
from prettylisavpn.billing.web_sessions import BillingWebSessions, RedisWebTokens, key
from prettylisavpn.devices.model import DeviceRecord
from prettylisavpn.users.domain import UserStatus
from prettylisavpn.users.model import UserRecord

access_state = _access_state
pytestmark = [
    pytest.mark.integration,
    pytest.mark.skipif(
        os.getenv("RUN_INTEGRATION_TESTS") != "1", reason="Requires PostgreSQL/Valkey"
    ),
]


async def test_handoff_is_single_use_and_session_rechecks_blocked_account(access_state):
    _, pg, user, *_ = access_state
    async with Redis.from_url(os.environ["VALKEY_URL"], decode_responses=True) as redis:
        tokens = RedisWebTokens(redis)
        service = BillingWebSessions(pg, AsyncMock(), tokens)
        url = await service.handoff(user)
        handoff = url.split("#handoff=")[1]
        assert handoff not in key("handoff", handoff)
        results = await asyncio.gather(
            service.exchange(handoff), service.exchange(handoff), return_exceptions=True
        )
        assert sum(isinstance(value, InvalidSessionError) for value in results) == 1
        token = next(value for value in results if isinstance(value, str))
        assert await service.authenticate(token) == user
        async with pg.session() as session, session.begin():
            row = await session.get(UserRecord, user)
            row.status = UserStatus.BLOCKED
        with pytest.raises(BlockedUserError):
            await service.authenticate(token)
        await tokens.revoke(token)
        with pytest.raises(InvalidSessionError):
            await service.authenticate(token)


async def test_web_otp_does_not_register_a_vpn_device(access_state):
    _, pg, user, *_ = access_state
    async with pg.session() as session:
        email = (await session.get(UserRecord, user)).email
        before = await session.scalar(
            select(func.count()).select_from(DeviceRecord).where(DeviceRecord.user_id == user)
        )
    async with Redis.from_url(os.environ["VALKEY_URL"], decode_responses=True) as redis:
        otp = AsyncMock()
        otp.verify.return_value = False
        service = BillingWebSessions(pg, otp, RedisWebTokens(redis))
        with pytest.raises(InvalidOtpError):
            await service.login(email, "000000")
        otp.verify.return_value = True
        token = await service.login(email, "123456")
        assert await service.authenticate(token) == user
        assert 0 < await redis.ttl(key("session", token)) <= 7200
        await service.tokens.revoke(token)
    async with pg.session() as session:
        assert (
            await session.scalar(
                select(func.count()).select_from(DeviceRecord).where(DeviceRecord.user_id == user)
            )
            == before
        )


async def test_native_handoff_retains_pre_vpn_context_in_server_session(access_state):
    from prettylisavpn.billing.checkout_context import CheckoutContext

    _, pg, user, *_ = access_state
    async with Redis.from_url(os.environ["VALKEY_URL"], decode_responses=True) as redis:
        service = BillingWebSessions(pg, AsyncMock(), RedisWebTokens(redis))
        context = CheckoutContext(
            language="en", initial_country="RU", card="a" * 32 + ".1.99900.RUB"
        )
        handoff = (await service.handoff(user, context)).split("#handoff=")[1]
        token = await service.exchange(handoff)
        assert await service.context(token) == context
        await service.tokens.revoke(token)
        assert await service.context(token) is None


async def test_gift_redemption_is_atomic_and_environment_scoped(access_state):
    from prettylisavpn.billing.codes import BillingCodes, CodeInput, issue_gift
    from prettylisavpn.billing.commerce import Commerce
    from prettylisavpn.billing.operations import BillingConflictError
    from prettylisavpn.billing.service import BillingOverviewService

    _, pg, user, *_ = access_state
    async with pg.session() as s, s.begin():
        body = CodeInput(code=issue_gift(s, "test", 1200))
        other = CodeInput(code=issue_gift(s, "test", 1))
    async with Redis.from_url(os.environ["VALKEY_URL"], decode_responses=True) as redis:
        codes = BillingCodes(Commerce(pg, "test"), redis, AsyncMock())
        wrong = BillingCodes(Commerce(pg, "other"), redis, AsyncMock())
        with pytest.raises(BillingConflictError):
            await wrong.check(user, body, native=False, redeem=True)
        await codes.check(user, body, native=True, redeem=False)
        billing = BillingOverviewService(pg, AsyncMock())
        assert (await billing.overview_for_account(user)).plan == "FREE"
        left, right = await asyncio.gather(
            *(codes.check(user, body, native=n, redeem=True) for n in (False, True))
        )
        assert left == right
        overview = await billing.overview_for_account(user)
        assert overview.lifetime and overview.paid_until == left["paid_until"]
        assert not overview.auto_renew and not overview.actions
        with pytest.raises(BillingConflictError):
            await codes.check(user, other, native=False, redeem=True)


async def test_two_accounts_cannot_claim_the_same_gift(access_state):
    from datetime import UTC, datetime
    from uuid import uuid4

    from sqlalchemy import delete

    from prettylisavpn.billing.codes import BillingCodes, CodeInput, issue_gift
    from prettylisavpn.billing.commerce import Commerce
    from prettylisavpn.billing.operations import BillingConflictError
    from prettylisavpn.billing.service import BillingOverviewService
    from prettylisavpn.subscriptions.domain import Subscription
    from prettylisavpn.subscriptions.repository import SubscriptionRepository

    _, pg, user, *_ = access_state
    second = uuid4()
    async with pg.session() as s, s.begin():
        s.add(UserRecord(id=second, email=f"gift-{second}@example.test"))
        await s.flush()
        await SubscriptionRepository(s).add(Subscription.new_free(second, datetime.now(UTC)))
    try:
        async with pg.session() as s, s.begin():
            body = CodeInput(code=issue_gift(s, "test", 3))
        async with Redis.from_url(os.environ["VALKEY_URL"], decode_responses=True) as redis:
            codes = BillingCodes(Commerce(pg, "test"), redis, AsyncMock())
            results = await asyncio.gather(
                codes.check(user, body, native=True, redeem=True),
                codes.check(second, body, native=False, redeem=True),
                return_exceptions=True,
            )
            assert sum(isinstance(result, BillingConflictError) for result in results) == 1
            billing = BillingOverviewService(pg, AsyncMock())
            accounts = [await billing.overview_for_account(owner) for owner in (user, second)]
            assert sorted(account.plan for account in accounts) == ["FREE", "PREMIUM"]
            winner = next(account for account in accounts if account.plan == "PREMIUM")
            assert winner.new_contract_required and not winner.lifetime and not winner.auto_renew
    finally:
        async with pg.session() as s, s.begin():
            await s.execute(delete(UserRecord).where(UserRecord.id == second))


async def test_expired_promo_is_scoped_to_environment_and_audience(access_state):
    from datetime import UTC, datetime, timedelta
    from uuid import uuid4

    from sqlalchemy import text

    from prettylisavpn.billing.commerce import Campaign, Commerce, Preview

    _, pg, user, *_ = access_state
    env = str(uuid4())
    commerce = Commerce(pg, env)
    now = datetime.now(UTC)
    promo = Preview(code="OLD", language="ru")

    async def create(end):
        return await commerce.create(
            Campaign.model_validate(
                dict(
                    kind="promo",
                    name="expired",
                    starts=now - timedelta(days=1),
                    ends=end,
                    languages=["ru"],
                    variants=[
                        dict(name="discount", weight=100, promos=[dict(code="OLD", percent=10)])
                    ],
                )
            )
        )

    try:
        old = await create(now)
        assert not await commerce.promo_expired(user, promo)
        async with pg.session() as s, s.begin():
            await s.execute(
                text("UPDATE commerce_campaigns SET published_at=now()-interval '1h' WHERE id=:id"),
                dict(id=old),
            )
        assert await commerce.preview(user, promo) is None
        assert await commerce.promo_expired(user, promo)
        assert not await commerce.promo_expired(user, Preview(code="OLD", language="de"))
        assert not await commerce.promo_expired(user, Preview(code="BAD", language="ru"))
        assert not await Commerce(pg, env + "other").promo_expired(user, promo)
        live = await create(None)
        async with pg.session() as s, s.begin():
            await s.execute(
                text("UPDATE commerce_campaigns SET published_at=now() WHERE id=:id"), dict(id=live)
            )
        assert not await commerce.promo_expired(user, promo)
    finally:
        async with pg.session() as s, s.begin():
            await s.execute(
                text("DELETE FROM commerce_campaigns WHERE environment=:env"), dict(env=env)
            )
