"""
Provider wallet: eSewa top-ups in, company commission out.

Every change of balance goes through `post_transaction`, which locks the wallet
row, so concurrent requests are applied one at a time and a repeated
idempotency key is recognised instead of applied again.
"""

import logging
from datetime import timedelta
from decimal import Decimal, InvalidOperation
from uuid import UUID

from sqlalchemy.dialects.postgresql import insert
from sqlalchemy.orm import Session

from app.config import settings
from app.earnings import format_money, platform_fee
from app.models import Booking, ProviderWallet, WalletTopup, WalletTransaction
from app.timeutils import utc_now

logger = logging.getLogger("uvicorn.error")

_CENT = Decimal("0.01")

# eSewa status -> ours. Anything not listed (PENDING, AMBIGUOUS) stays "pending".
_TOPUP_STATUSES = {
    "CANCELED": "canceled",
    "FULL_REFUND": "refunded",
    "PARTIAL_REFUND": "refunded",
}
# eSewa says NOT_FOUND until a payment is made; after this long, give up on it.
_ABANDONED_AFTER = timedelta(minutes=30)


class PaymentMismatch(Exception):
    """eSewa's answer doesn't match the top-up it is supposed to be for."""


def money(value) -> Decimal:
    return Decimal(str(value or 0)).quantize(_CENT)


def signed_label(amount) -> str:
    amount = money(amount)
    return f"- {format_money(-amount)}" if amount < 0 else format_money(amount)


def _locked_wallet(db: Session, provider_id: UUID) -> ProviderWallet:
    db.execute(insert(ProviderWallet).values(provider_id=provider_id, balance=0).on_conflict_do_nothing())
    return (
        db.query(ProviderWallet)
        .filter(ProviderWallet.provider_id == provider_id)
        .with_for_update()
        .populate_existing()
        .one()
    )


def post_transaction(
    db: Session,
    *,
    provider_id: UUID,
    kind: str,
    amount: Decimal,
    idempotency_key: str,
    description: str,
    booking_id: UUID | None = None,
    admin_id: UUID | None = None,
) -> tuple[WalletTransaction, bool]:
    """
    Apply a signed amount once. Returns (transaction, created). Does not commit:
    the caller commits it together with whatever caused it.
    """
    wallet = _locked_wallet(db, provider_id)
    existing = db.query(WalletTransaction).filter(WalletTransaction.idempotency_key == idempotency_key).first()
    if existing is not None:
        return existing, False

    wallet.balance = money(wallet.balance) + money(amount)
    transaction = WalletTransaction(
        provider_id=provider_id,
        kind=kind,
        amount=money(amount),
        balance_after=wallet.balance,
        description=description[:500],
        booking_id=booking_id,
        idempotency_key=idempotency_key,
        created_by_admin_id=admin_id,
    )
    db.add(transaction)
    db.flush()
    return transaction, True


def deduct_commission(db: Session, booking: Booking) -> WalletTransaction | None:
    """
    Charge the company's share of a completed job (normal or emergency) to the
    provider's wallet. Call in the transaction that marks it completed.
    """
    total = money(booking.price) + money(booking.extra_charges)
    fee = platform_fee(total)
    if fee <= 0:
        return None
    rate = f"{settings.platform_commission_percent.normalize():f}%"
    kind = "emergency request" if booking.emergency_request is not None else "booking"
    name = booking.job_title or booking.service_category or "Service"
    transaction, _ = post_transaction(
        db,
        provider_id=booking.provider_id,
        kind="commission",
        amount=-fee,
        idempotency_key=f"commission:{booking.id}",
        description=f"{rate} commission on {kind}: {name} ({format_money(total)})",
        booking_id=booking.id,
    )
    return transaction


def apply_status(db: Session, topup_id: UUID, result: dict) -> WalletTopup:
    """
    Record what eSewa's status check said about a top-up and, if it is COMPLETE,
    credit the wallet. Safe to call any number of times. Commits.
    """
    topup = db.query(WalletTopup).filter(WalletTopup.id == topup_id).with_for_update().populate_existing().one()
    if topup.status == "completed":
        db.commit()
        return topup

    esewa_status = str(result.get("status", "")).upper()
    if esewa_status == "COMPLETE":
        reference = result.get("ref_id")
        try:
            paid = money(str(result.get("total_amount")).replace(",", ""))
        except InvalidOperation:
            paid = None
        if (
            result.get("transaction_uuid") != topup.transaction_uuid
            or paid != money(topup.amount)
            or not reference
        ):
            logger.error("eSewa mismatch for top-up %s: %s", topup.id, result)
            db.rollback()
            raise PaymentMismatch("eSewa's record doesn't match this top-up. Please contact support.")
        post_transaction(
            db,
            provider_id=topup.provider_id,
            kind="topup",
            amount=topup.amount,
            idempotency_key=f"topup:{topup.transaction_uuid}",
            description=f"eSewa top-up (reference {reference})",
        )
        topup.status = "completed"
        topup.reference_id = str(reference)
        topup.completed_at = utc_now()
    elif esewa_status == "NOT_FOUND" and utc_now() - topup.created_at > _ABANDONED_AFTER:
        topup.status = "expired"
    else:
        topup.status = _TOPUP_STATUSES.get(esewa_status, "pending")
    db.commit()
    return topup