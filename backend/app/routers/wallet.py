import logging
import uuid
from decimal import Decimal
from html import escape

from fastapi import APIRouter, Depends, HTTPException, Query, status
from fastapi.responses import HTMLResponse
from sqlalchemy import func, or_
from sqlalchemy.orm import Session

from app.config import settings
from app.database import get_db
from app.deps import get_current_admin, get_current_user
from app.earnings import format_money
from app.models import Admin, ProviderWallet, User, UserRole, WalletTopup, WalletTransaction
from app.payments import PaymentGatewayError, decode_response, money as esewa_money, sign_fields, status_check
from app.schemas import (
    AdminWalletAdjustRequest,
    AdminWalletDetailOut,
    AdminWalletListOut,
    AdminWalletOut,
    WalletSummaryOut,
    WalletTopupInitOut,
    WalletTopupOut,
    WalletTopupRequest,
    WalletTransactionOut,
)
from app.wallet import PaymentMismatch, apply_status, money, post_transaction, signed_label

logger = logging.getLogger("uvicorn.error")

router = APIRouter(prefix="/api/wallet", tags=["wallet"])
admin_router = APIRouter(prefix="/api/admin/wallets", tags=["admin wallets"])


def _provider(current_user: User = Depends(get_current_user)) -> User:
    if current_user.role != UserRole.provider:
        raise HTTPException(status_code=403, detail="Only service providers have a wallet.")
    return current_user


def _transaction_out(t: WalletTransaction) -> WalletTransactionOut:
    return WalletTransactionOut(
        id=t.id,
        kind=t.kind,
        amount=float(t.amount),
        amount_label=signed_label(t.amount),
        balance_after_label=signed_label(t.balance_after),
        description=t.description,
        booking_id=t.booking_id,
        created_at=t.created_at,
    )


def _topup_out(t: WalletTopup) -> WalletTopupOut:
    return WalletTopupOut(
        id=t.id,
        amount_label=format_money(t.amount),
        status=t.status,
        reference_id=t.reference_id,
        created_at=t.created_at,
    )


def _totals(db: Session, provider_id: uuid.UUID | None = None) -> dict[str, Decimal]:
    query = db.query(WalletTransaction.kind, func.sum(WalletTransaction.amount))
    if provider_id is not None:
        query = query.filter(WalletTransaction.provider_id == provider_id)
    return {kind: money(total) for kind, total in query.group_by(WalletTransaction.kind).all()}


def _summary(db: Session, provider_id: uuid.UUID) -> WalletSummaryOut:
    wallet = db.query(ProviderWallet).filter(ProviderWallet.provider_id == provider_id).first()
    balance = money(wallet.balance if wallet else 0)
    totals = _totals(db, provider_id)
    return WalletSummaryOut(
        balance=float(balance),
        balance_label=signed_label(balance),
        total_topup_label=format_money(totals.get("topup", 0)),
        total_commission_label=format_money(-totals.get("commission", Decimal(0))),
        commission_rate_label=f"{settings.platform_commission_percent.normalize():f}%",
        min_topup=float(settings.wallet_min_topup),
        max_topup=float(settings.wallet_max_topup),
    )


def _transactions(db: Session, provider_id, kind: str | None, limit: int, offset: int):
    query = db.query(WalletTransaction).filter(WalletTransaction.provider_id == provider_id)
    if kind:
        query = query.filter(WalletTransaction.kind == kind)
    rows = query.order_by(WalletTransaction.created_at.desc(), WalletTransaction.id).offset(offset).limit(limit)
    return [_transaction_out(t) for t in rows]


def _topups(db: Session, provider_id, limit: int):
    rows = (
        db.query(WalletTopup)
        .filter(WalletTopup.provider_id == provider_id)
        .order_by(WalletTopup.created_at.desc())
        .limit(limit)
    )
    return [_topup_out(t) for t in rows]


def _check_with_esewa(db: Session, topup: WalletTopup) -> WalletTopup:
    """Ask eSewa (before any row is locked), then record the answer."""
    if topup.status == "completed":
        return topup
    topup_id, transaction_uuid, amount = topup.id, topup.transaction_uuid, topup.amount
    try:
        return apply_status(db, topup_id, status_check(transaction_uuid, amount))
    except PaymentGatewayError:
        logger.exception("eSewa status check failed for %s", transaction_uuid)
        raise HTTPException(status_code=502, detail="Could not confirm with eSewa yet. Please check again shortly.")
    except PaymentMismatch as exc:
        raise HTTPException(status_code=409, detail=str(exc))


# ---------------------------------------------------------------------------
# Provider
# ---------------------------------------------------------------------------

@router.get("/me", response_model=WalletSummaryOut)
def my_wallet(user: User = Depends(_provider), db: Session = Depends(get_db)):
    return _summary(db, user.id)


@router.get("/me/transactions", response_model=list[WalletTransactionOut])
def my_transactions(
    kind: str | None = Query(default=None, pattern="^(topup|commission|adjustment)$"),
    limit: int = Query(default=50, ge=1, le=200),
    offset: int = Query(default=0, ge=0),
    user: User = Depends(_provider),
    db: Session = Depends(get_db),
):
    return _transactions(db, user.id, kind, limit, offset)


@router.get("/me/topups", response_model=list[WalletTopupOut])
def my_topups(
    limit: int = Query(default=50, ge=1, le=200),
    user: User = Depends(_provider),
    db: Session = Depends(get_db),
):
    return _topups(db, user.id, limit)


@router.post("/me/topups", response_model=WalletTopupInitOut, status_code=status.HTTP_201_CREATED)
def start_topup(payload: WalletTopupRequest, user: User = Depends(_provider), db: Session = Depends(get_db)):
    amount = money(payload.amount)
    if not money(settings.wallet_min_topup) <= amount <= money(settings.wallet_max_topup):
        raise HTTPException(
            status_code=400,
            detail=f"Enter an amount from {format_money(settings.wallet_min_topup)} "
            f"to {format_money(settings.wallet_max_topup)}.",
        )
    base_url = settings.esewa_public_base_url.rstrip("/")
    topup_id = uuid.uuid4()
    transaction_uuid = f"WT-{topup_id.hex}"
    total = esewa_money(amount)
    fields = {
        "amount": total,
        "tax_amount": "0",
        "total_amount": total,
        "product_service_charge": "0",
        "product_delivery_charge": "0",
        "product_code": settings.esewa_product_code,
        "transaction_uuid": transaction_uuid,
        "success_url": f"{base_url}/api/wallet/esewa/success",
        "failure_url": f"{base_url}/api/wallet/esewa/failure",
        "signed_field_names": settings.esewa_signed_field_names,
    }
    fields["signature"] = sign_fields(fields)

    db.add(WalletTopup(id=topup_id, provider_id=user.id, amount=amount, transaction_uuid=transaction_uuid))
    db.commit()
    return WalletTopupInitOut(id=topup_id, form_url=settings.esewa_form_url, fields=fields)


@router.post("/me/topups/{topup_id}/verify", response_model=WalletTopupOut)
def verify_topup(topup_id: uuid.UUID, user: User = Depends(_provider), db: Session = Depends(get_db)):
    topup = db.query(WalletTopup).filter(WalletTopup.id == topup_id, WalletTopup.provider_id == user.id).first()
    if not topup:
        raise HTTPException(status_code=404, detail="Top-up not found.")
    return _topup_out(_check_with_esewa(db, topup))


def _callback_page(message: str) -> HTMLResponse:
    return HTMLResponse(
        "<!doctype html><html><body style='font-family:sans-serif;padding:32px'>"
        f"<h2>GharSewa wallet</h2><p>{escape(message)}</p></body></html>"
    )


@router.get("/esewa/success", response_class=HTMLResponse, include_in_schema=False)
def esewa_success(data: str | None = Query(default=None, max_length=4000), db: Session = Depends(get_db)):
    """Fallback if the app was closed. The data only says which top-up to ask eSewa about."""
    message = "Return to GharSewa and check your wallet."
    try:
        transaction_uuid = str(decode_response(data or "").get("transaction_uuid", ""))
        topup = db.query(WalletTopup).filter(WalletTopup.transaction_uuid == transaction_uuid).first()
        if topup and _check_with_esewa(db, topup).status == "completed":
            message = "Your wallet has been topped up. You can return to GharSewa."
    except (ValueError, HTTPException):
        pass
    return _callback_page(message)


@router.get("/esewa/failure", response_class=HTMLResponse, include_in_schema=False)
def esewa_failure():
    return _callback_page("The payment was not completed. You can return to GharSewa.")


# ---------------------------------------------------------------------------
# Admin
# ---------------------------------------------------------------------------

def _get_provider(db: Session, provider_id: uuid.UUID) -> User:
    user = db.query(User).filter(User.id == provider_id, User.role == UserRole.provider).first()
    if not user:
        raise HTTPException(status_code=404, detail="Provider not found.")
    return user


def _admin_row(user: User, balance) -> AdminWalletOut:
    return AdminWalletOut(
        provider_id=user.id,
        name=user.full_name,
        phone=user.phone,
        balance=float(money(balance)),
        balance_label=signed_label(balance),
    )


@admin_router.get("", response_model=AdminWalletListOut)
def list_wallets(
    q: str | None = Query(default=None, max_length=200),
    admin: Admin = Depends(get_current_admin),
    db: Session = Depends(get_db),
):
    """Company-wide totals, and every provider's balance (those owing most first)."""
    balance = func.coalesce(ProviderWallet.balance, 0)
    query = (
        db.query(User, balance)
        .outerjoin(ProviderWallet, ProviderWallet.provider_id == User.id)
        .filter(User.role == UserRole.provider)
    )
    if q and q.strip():
        like = f"%{q.strip()}%"
        query = query.filter(or_(User.full_name.ilike(like), User.phone.ilike(like)))
    totals = _totals(db)
    held, owed = db.query(
        func.coalesce(func.sum(func.greatest(ProviderWallet.balance, 0)), 0),
        func.coalesce(func.sum(func.least(ProviderWallet.balance, 0)), 0),
    ).one()
    return AdminWalletListOut(
        total_commission_label=format_money(-totals.get("commission", Decimal(0))),
        total_topup_label=format_money(totals.get("topup", 0)),
        total_balance_label=format_money(held),
        total_owed_label=format_money(-owed),
        wallets=[_admin_row(user, amount) for user, amount in query.order_by(balance, User.full_name)],
    )


def _detail(db: Session, user: User) -> AdminWalletDetailOut:
    return AdminWalletDetailOut(
        name=user.full_name,
        phone=user.phone,
        summary=_summary(db, user.id),
        transactions=_transactions(db, user.id, None, 200, 0),
        topups=_topups(db, user.id, 100),
    )


@admin_router.get("/{provider_id}", response_model=AdminWalletDetailOut)
def wallet_detail(provider_id: uuid.UUID, admin: Admin = Depends(get_current_admin), db: Session = Depends(get_db)):
    return _detail(db, _get_provider(db, provider_id))


@admin_router.post("/{provider_id}/adjust", response_model=AdminWalletDetailOut)
def adjust_wallet(
    provider_id: uuid.UUID,
    payload: AdminWalletAdjustRequest,
    admin: Admin = Depends(get_current_admin),
    db: Session = Depends(get_db),
):
    """Manual credit (positive) or debit (negative), recorded with its reason and admin."""
    user = _get_provider(db, provider_id)
    amount = money(payload.amount)
    if amount == 0:
        raise HTTPException(status_code=400, detail="The amount cannot be zero.")
    transaction, created = post_transaction(
        db,
        provider_id=user.id,
        kind="adjustment",
        amount=amount,
        idempotency_key=f"adjust:{payload.request_id}",
        description=f"Admin adjustment: {payload.reason}",
        admin_id=admin.id,
    )
    if not created and (transaction.provider_id != user.id or money(transaction.amount) != amount):
        db.rollback()
        raise HTTPException(status_code=409, detail="This request was already used for a different adjustment.")
    db.commit()
    return _detail(db, user)


@admin_router.post("/topups/{topup_id}/verify", response_model=WalletTopupOut)
def admin_verify_topup(topup_id: uuid.UUID, admin: Admin = Depends(get_current_admin), db: Session = Depends(get_db)):
    topup = db.query(WalletTopup).filter(WalletTopup.id == topup_id).first()
    if not topup:
        raise HTTPException(status_code=404, detail="Top-up not found.")
    return _topup_out(_check_with_esewa(db, topup))