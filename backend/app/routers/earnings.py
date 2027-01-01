from fastapi import APIRouter, Depends, HTTPException, status
from sqlalchemy.orm import Session

from app.database import get_db
from app.deps import get_current_user
from app.earnings import earnings_details, earnings_summary
from app.models import User, UserRole
from app.schemas import EarningsDetailsOut, EarningsSummaryOut

router = APIRouter(prefix="/api/earnings", tags=["earnings"])


@router.get("/me", response_model=EarningsSummaryOut)
def get_my_earnings(
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """
    The signed-in provider's total earnings.

    Read-only by design: earnings are only ever created by a verified
    payment (see bookings.py), never by a request from the app.
    """
    if current_user.role != UserRole.provider:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Only service provider accounts have earnings.",
        )
    return earnings_summary(db, current_user.id)


@router.get("/me/details", response_model=EarningsDetailsOut)
def get_my_earnings_details(
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """Totals, platform commission, today/week/month and recent transactions."""
    if current_user.role != UserRole.provider:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Only service provider accounts have earnings.",
        )
    return earnings_details(db, current_user.id)