"""Synthetic Data Manager validation. No upload mode and no access to the database."""

import re
from datetime import UTC, datetime
from uuid import uuid4

import httpx


async def validate_example(
    client: httpx.AsyncClient, token: str, customer: str, action: str
) -> None:
    if not re.fullmatch(r"[0-9]{10}", customer) or not re.fullmatch(r"[0-9]{1,20}", action):
        raise ValueError("invalid destination")
    response = await client.post(
        "https://datamanager.googleapis.com/v1/events:ingest",
        headers={"Authorization": f"Bearer {token}"},
        json={
            "validateOnly": True,
            "destinations": [
                {
                    "operatingAccount": {"accountType": "GOOGLE_ADS", "accountId": customer},
                    "productDestinationId": action,
                }
            ],
            "events": [
                {
                    "transactionId": str(uuid4()),
                    "eventTimestamp": datetime.now(UTC).isoformat(),
                    "adIdentifiers": {"gclid": "synthetic-validation-only"},
                    "conversionValue": 1.0,
                    "currency": "USD",
                }
            ],
        },
    )
    response.raise_for_status()
