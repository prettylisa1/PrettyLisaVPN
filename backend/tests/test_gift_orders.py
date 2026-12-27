import re
from unittest.mock import AsyncMock
from uuid import uuid4

import pytest

from prettylisavpn.billing.codes import BillingCodes, CodeInput, present_digest
from prettylisavpn.billing.gift_orders import PRICES, TEST_ORIGIN, GiftOrders, Purchase, present
from prettylisavpn.billing.gift_pdf import certificate
from prettylisavpn.billing.model import GiftOrder
from prettylisavpn.billing.operations import BillingConflictError
from prettylisavpn.billing.platega_api import PlategaPayment, description_for


@pytest.mark.parametrize("months", PRICES)
def test_printable_short_code(months):
    code = present(b"fixture", uuid4(), uuid4())
    assert re.fullmatch("present-[A-Z2-9]{3}-[A-Z2-9]{3}", code)
    assert CodeInput(code=code.lower()).code == code.upper()
    assert present_digest(b"k", code) != present_digest(b"other", code)
    assert certificate(code, months, TEST_ORIGIN).startswith(b"%PDF-")


@pytest.mark.asyncio
async def test_short_code_throttle():
    redis = AsyncMock()
    redis.incr.side_effect = [1, 7]
    codes = BillingCodes(AsyncMock(), redis, AsyncMock(), b"k")
    with pytest.raises(BillingConflictError) as error:
        await codes.check(uuid4(), CodeInput(code="present-XYZ-ABC"), redeem=False, native=True)
    assert error.value.code == "CODE_RATE_LIMIT"


@pytest.mark.asyncio
async def test_invalid_price():
    api = AsyncMock()
    svc = GiftOrders(AsyncMock(), AsyncMock(), api, AsyncMock(), b"k", TEST_ORIGIN)
    with pytest.raises(BillingConflictError):
        await svc.start(
            uuid4(),
            Purchase(
                request_id=uuid4(),
                recipient="gift@example.com",
                months=1200,
                amount_minor=39900,
                context={"language": "ru"},
            ),
        )
    api.create_payment.assert_not_called()


@pytest.mark.asyncio
@pytest.mark.parametrize(
    ("state", "amount", "expected"),
    [
        ("CONFIRMED", 39900, "PAID"),
        ("CONFIRMED", 100, "REVIEW"),
        ("CANCELED", 39900, "CANCELED"),
        ("PENDING", 39900, "PENDING"),
        ("DISPUTED", 39900, "REVIEW"),
    ],
)
async def test_issue_only_with_matching_confirmation(state, amount, expected):
    api, mail, s = AsyncMock(), AsyncMock(), AsyncMock()
    svc = GiftOrders(AsyncMock(), AsyncMock(), api, mail, b"k", TEST_ORIGIN)
    row = GiftOrder(id=uuid4(), provider_id=uuid4(), amount_minor=39900, state="PENDING")
    api.payment.return_value = PlategaPayment(
        id=row.provider_id,
        status=state,
        currency="RUB",
        amount_minor=amount,
        payload=str(row.id),
        description=description_for(row.id),
        payment_method=2,
    )
    await svc.reconcile(s, row)
    assert row.state == expected
    if expected == "PAID":
        assert row.paid_at is not None and row.digest
        s.scalar.assert_awaited_once()
    else:
        assert row.paid_at is None and row.digest is None
        s.scalar.assert_not_called()
    mail.send.assert_not_called()


def test_reject_unknown_gift_origin():
    with pytest.raises(ValueError):
        GiftOrders(
            AsyncMock(), AsyncMock(), AsyncMock(), AsyncMock(), b"k", "https://other.invalid"
        )
