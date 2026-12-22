"""Gifts never change the payment contract or consume time on preview."""

from datetime import UTC, datetime
from types import SimpleNamespace
from unittest.mock import AsyncMock, Mock
from uuid import uuid4

import pytest

from prettylisavpn.billing.codes import BillingCodes, CodeInput, deadline, issue_gift
from prettylisavpn.billing.operations import BillingConflictError
from prettylisavpn.subscriptions.domain import SubscriptionPlan, SubscriptionStatus
from prettylisavpn.subscriptions.model import SubscriptionRecord

NOW = datetime(2028, 2, 29, tzinfo=UTC)


@pytest.mark.parametrize(
    ("months", "year", "month", "day"),
    [(1, 2028, 3, 29), (3, 2028, 5, 29), (12, 2029, 2, 28), (1200, 2128, 2, 29)],
)
def test_calendar_gift(months, year, month, day):
    sub = SubscriptionRecord(plan=SubscriptionPlan.FREE)
    assert deadline(sub, NOW, months) == datetime(year, month, day, tzinfo=UTC)
    sub.plan = SubscriptionPlan.PREMIUM
    sub.status = SubscriptionStatus.CANCELED
    sub.current_period_end = datetime(2028, 3, 31, tzinfo=UTC)
    assert deadline(sub, NOW, 1) == datetime(2028, 4, 30, tzinfo=UTC)
    sub.status = SubscriptionStatus.EXPIRED
    assert deadline(sub, NOW, 1) == datetime(2028, 3, 29, tzinfo=UTC)


@pytest.mark.parametrize(
    ("plan", "renew"), [("DEMO", False), ("PLATINUM", False), ("PREMIUM", True)]
)
def test_no_overwrite(plan, renew):
    with pytest.raises(BillingConflictError):
        deadline(SubscriptionRecord(plan=SubscriptionPlan(plan), auto_renew=renew), NOW, 1)


def test_issuer_only_keeps_digest():
    session = Mock()
    code = issue_gift(session, "test", 3)
    assert code.startswith("PLV-") and code not in repr(CodeInput(code=code))
    row = session.add.call_args.args[0]
    assert len(row.digest) == 64 and code not in str(vars(row))
    with pytest.raises(ValueError):
        issue_gift(session, "test", 4)


@pytest.mark.asyncio
async def test_manual_promo_and_limit():
    redis = AsyncMock()
    redis.incr.side_effect = [1, 2, 21]
    web = AsyncMock()
    web.handoff.return_value = "portal"
    codes = BillingCodes(
        SimpleNamespace(preview=AsyncMock(return_value={"packages": [{}]})), redis, web
    )
    user = uuid4()
    body = CodeInput(code="SAVE")
    assert (await codes.check(user, body, native=True, redeem=False))["url"] == "portal"
    assert web.handoff.await_args.args[1].promo == "SAVE"
    assert (await codes.check(user, body, native=False, redeem=False))["kind"] == "promo"
    with pytest.raises(BillingConflictError):
        await codes.check(user, body, native=True, redeem=False)


@pytest.mark.asyncio
async def test_expired_code_is_distinct_from_an_invalid_gift():
    commerce = AsyncMock()
    commerce.preview.return_value = None
    commerce.promo_expired.return_value = True
    redis = AsyncMock()
    redis.incr.return_value = 2
    service = BillingCodes(commerce, redis, AsyncMock())
    with pytest.raises(BillingConflictError) as error:
        await service.check(uuid4(), CodeInput(code="OLD"), native=False, redeem=False)
    assert error.value.code == "PROMO_EXPIRED"
