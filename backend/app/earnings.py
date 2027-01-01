"""
Provider earnings.

A provider earns the fixed price of a job plus any additional charges they
added, once the customer's payment for it has been verified. Credits are
written here, inside the same database transaction that marks the booking
paid (see bookings.py), so a booking can never be paid without its earning
being recorded or the reverse. The ledger itself is ProviderEarning.
"""

from datetime import datetime, timedelta, timezone
from decimal import Decimal

from sqlalchemy import case, exists, func
from sqlalchemy.orm import Session

from app.config import settings
from app.constants import CURRENCY_SYMBOL
from app.models import Booking, ProviderEarning
from app.timeutils import NEPAL_TZ

_CENT = Decimal("0.01")


def _money(value) -> Decimal:
    return Decimal(str(value or 0)).quantize(_CENT)


def format_money(amount: Decimal) -> str:
    """Display string for an exact amount: "Rs. 1,600", or "Rs. 1,600.50" with paise."""
    text = f"{_money(amount):,.2f}"
    if text.endswith(".00"):
        text = text[:-3]
    return f"{CURRENCY_SYMBOL} {text}"


def record_earning(db: Session, booking: Booking, earned_at: datetime | None = None) -> ProviderEarning | None:
    """
    Credit the booking's provider with price + additional charges.

    Does not commit: the caller commits it together with the payment status,
    so both succeed or neither does. Safe to call more than once for the same
    booking — it never credits twice. Returns the new ledger row, or None if
    the booking was already credited or there is nothing to credit.
    """
    base = _money(booking.price)
    extra = _money(booking.extra_charges)
    amount = base + extra
    if amount <= 0:
        return None
    if db.query(ProviderEarning.id).filter(ProviderEarning.booking_id == booking.id).first() is not None:
        return None

    earning = ProviderEarning(
        provider_id=booking.provider_id,
        booking_id=booking.id,
        base_amount=base,
        extra_amount=extra,
        amount=amount,
        payment_method=booking.payment_method,
    )
    if earned_at is not None:
        earning.created_at = earned_at
    db.add(earning)
    return earning


def backfill_earnings(db: Session) -> int:
    """
    Credit bookings that were paid before earnings existed. Idempotent: only
    paid bookings with no ledger row yet are touched, so running it on every
    start does nothing once they are caught up. Returns how many it added.
    """
    missing = (
        db.query(Booking)
        .filter(
            Booking.payment_status == "paid",
            ~exists().where(ProviderEarning.booking_id == Booking.id),
        )
        .all()
    )
    added = 0
    for booking in missing:
        if record_earning(db, booking, earned_at=booking.payment_updated_at) is not None:
            added += 1
    db.commit()
    return added


def earnings_summary(db: Session, provider_id) -> dict:
    """Totals for one provider, summed by the database from the ledger."""
    online = func.coalesce(func.sum(case((ProviderEarning.payment_method == "cash", 0), else_=ProviderEarning.amount)), 0)
    cash = func.coalesce(func.sum(case((ProviderEarning.payment_method == "cash", ProviderEarning.amount), else_=0)), 0)
    total, count, online_total, cash_total = (
        db.query(func.coalesce(func.sum(ProviderEarning.amount), 0), func.count(ProviderEarning.id), online, cash)
        .filter(ProviderEarning.provider_id == provider_id)
        .one()
    )
    return {
        "total_earnings": float(_money(total)),
        "total_earnings_label": format_money(total),
        "paid_jobs_count": int(count),
        "online_earnings": float(_money(online_total)),
        "cash_earnings": float(_money(cash_total)),
    }


# ── Detailed view: commission, today / week / month, recent transactions ──

def _rate() -> Decimal:
    return Decimal(str(settings.platform_commission_percent)) / Decimal(100)


def platform_fee(amount) -> Decimal:
    """The platform's cut of one payment, rounded to the paisa (half up)."""
    return (_money(amount) * _rate()).quantize(_CENT, rounding="ROUND_HALF_UP")


def _period_starts(now: datetime | None = None) -> dict[str, datetime]:
    """Start of today / this week (Monday) / this month, in Nepal time, as UTC instants."""
    local = (now or datetime.now(timezone.utc)).astimezone(NEPAL_TZ)
    day = local.replace(hour=0, minute=0, second=0, microsecond=0)
    week = day - timedelta(days=day.weekday())
    month = day.replace(day=1)
    return {k: v.astimezone(timezone.utc) for k, v in {"today": day, "week": week, "month": month}.items()}


def earnings_details(db: Session, provider_id, limit: int = 20) -> dict:
    """
    Everything the Earnings screen shows. Sums are done by the database over
    the same ledger as earnings_summary(); the commission is computed per
    payment (rounded to the paisa) so the figures always add up row by row.
    """
    rate = _rate()
    fee_expr = func.round(ProviderEarning.amount * rate, 2)
    net_expr = ProviderEarning.amount - fee_expr
    starts = _period_starts()

    def net_since(start: datetime):
        return func.coalesce(func.sum(case((ProviderEarning.created_at >= start, net_expr), else_=0)), 0)

    total, commission, today, week, month = (
        db.query(
            func.coalesce(func.sum(ProviderEarning.amount), 0),
            func.coalesce(func.sum(fee_expr), 0),
            net_since(starts["today"]),
            net_since(starts["week"]),
            net_since(starts["month"]),
        )
        .filter(ProviderEarning.provider_id == provider_id)
        .one()
    )

    rows = (
        db.query(ProviderEarning, Booking)
        .join(Booking, Booking.id == ProviderEarning.booking_id)
        .filter(ProviderEarning.provider_id == provider_id)
        .order_by(ProviderEarning.created_at.desc())
        .limit(limit)
        .all()
    )
    recent = []
    for earning, booking in rows:
        fee = platform_fee(earning.amount)
        recent.append(
            {
                "id": earning.id,
                "service_name": booking.job_title or booking.service_category or "Service",
                "earned_at": earning.created_at,
                "amount_paid_label": format_money(earning.amount),
                "platform_fee_label": format_money(fee),
                "net_earning_label": format_money(_money(earning.amount) - fee),
                "payment_status": booking.payment_status,
                "payment_method": earning.payment_method,
            }
        )

    pct = settings.platform_commission_percent
    return {
        "total_earnings_label": format_money(total),
        "platform_commission_label": format_money(commission),
        "commission_rate_label": f"{pct.normalize():f}%",
        "today_label": format_money(today),
        "week_label": format_money(week),
        "month_label": format_money(month),
        "recent": recent,
    }