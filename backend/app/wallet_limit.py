from decimal import Decimal

from fastapi import HTTPException, status
from sqlalchemy.orm import Session

from app.models import ProviderWallet

PROVIDER_WALLET_NEGATIVE_LIMIT = Decimal("-500.00")


def provider_wallet_balance(db: Session, provider_id, *, lock: bool = False) -> Decimal:
    query = db.query(ProviderWallet).filter(ProviderWallet.provider_id == provider_id)
    if lock:
        query = query.with_for_update()
    wallet = query.first()
    return Decimal(str(wallet.balance if wallet else 0)).quantize(Decimal("0.01"))


def provider_can_accept_bookings(db: Session, provider_id) -> bool:
    return provider_wallet_balance(db, provider_id) > PROVIDER_WALLET_NEGATIVE_LIMIT


def require_provider_wallet_eligible(db: Session, provider_id) -> None:
    # Serialize acceptance against commission deductions and wallet top-ups.
    balance = provider_wallet_balance(db, provider_id, lock=True)
    if balance <= PROVIDER_WALLET_NEGATIVE_LIMIT:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail=("Your wallet balance has reached the Rs. -500 limit. "
                    "Recharge your wallet until your balance is above Rs. -500 to accept new bookings."),
        )
