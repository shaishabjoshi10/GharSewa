import uuid
from datetime import datetime
from decimal import Decimal

from fastapi import APIRouter, Depends, HTTPException, Query, status
from pydantic import BaseModel
from sqlalchemy import String, and_, case, cast, func, or_
from sqlalchemy.orm import Session, aliased

from app import pricing
from app.config import settings
from app.constants import SERVICE_CATEGORIES, find_service_job
from app.database import get_db
from app.deps import get_current_admin
from app.earnings import _period_starts, format_money
from app.models import (
    Admin,
    Booking,
    BookingStatus,
    CustomerProfile,
    ProviderProfile,
    User,
    UserRole,
    VerificationStatus,
    WalletTransaction,
)
from app.schemas import (
    AdminAuthResponse,
    AdminCustomerOut,
    AdminLoginRequest,
    AdminOut,
    AdminPriceUpdateRequest,
    AdminProviderDetailOut,
    AdminProviderOut,
    AdminStatsOut,
    AdminVerificationUpdateRequest,
)
from app.security import create_access_token, verify_password

router = APIRouter(prefix="/api/admin", tags=["admin"])


# A provider has "submitted the verification form" once everything the
# app's Complete Profile form requires is on file: date of birth, service,
# citizenship number, BOTH citizenship document images, and the contact
# email (mirrors ProviderProfile.isComplete in the Flutter app). We can't
# use verification_status for this — it defaults to 'pending' for every new
# provider, whether or not they have submitted anything.
#
# The two helpers below express the same rule: one as a SQL condition (for
# filtering/counting), one on a loaded profile (for response fields and the
# verify/reject guard). Keep them in sync.
def _form_submitted_clause():
    return and_(
        ProviderProfile.date_of_birth.isnot(None),
        ProviderProfile.service_category.isnot(None),
        ProviderProfile.service_category != "",
        ProviderProfile.citizenship_number.isnot(None),
        ProviderProfile.citizenship_number != "",
        ProviderProfile.citizenship_front_url.isnot(None),
        ProviderProfile.citizenship_back_url.isnot(None),
        ProviderProfile.alternative_email.isnot(None),
        ProviderProfile.alternative_email != "",
    )


def _is_form_submitted(profile: ProviderProfile) -> bool:
    return bool(
        profile.date_of_birth
        and profile.service_category
        and profile.citizenship_number
        and profile.citizenship_front_url
        and profile.citizenship_back_url
        and profile.alternative_email
    )


@router.post("/login", response_model=AdminAuthResponse)
def admin_login(payload: AdminLoginRequest, db: Session = Depends(get_db)):
    admin = db.query(Admin).filter(Admin.email == payload.email).first()

    # Same "don't reveal which part was wrong" shape as the customer/
    # provider login in routers/auth.py, and the same constant-time
    # comparison via verify_password() either way — including when no
    # admin row matches, so a bad email doesn't respond measurably faster
    # than a bad password would.
    if not admin or not verify_password(payload.password, admin.password_hash):
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Incorrect admin email or password.",
        )

    token = create_access_token(subject=str(admin.id), role="admin")
    return AdminAuthResponse(access_token=token, admin=AdminOut.model_validate(admin))


@router.get("/stats", response_model=AdminStatsOut)
def get_admin_stats(
    admin: Admin = Depends(get_current_admin),
    db: Session = Depends(get_db),
):
    total_customers = db.query(func.count(User.id)).filter(User.role == UserRole.customer).scalar() or 0
    total_providers = db.query(func.count(User.id)).filter(User.role == UserRole.provider).scalar() or 0

    verification_counts = dict(
        db.query(ProviderProfile.verification_status, func.count(ProviderProfile.id))
        .group_by(ProviderProfile.verification_status)
        .all()
    )
    total_bookings = db.query(func.count(Booking.id)).scalar() or 0

    # "Pending" for the admin means a submitted form that still needs a
    # decision — a provider who never submitted has nothing to review.
    pending_review = (
        db.query(func.count(ProviderProfile.id))
        .filter(
            ProviderProfile.verification_status == VerificationStatus.pending,
            _form_submitted_clause(),
        )
        .scalar()
        or 0
    )

    return AdminStatsOut(
        total_customers=total_customers,
        total_providers=total_providers,
        pending_verifications=pending_review,
        verified_providers=verification_counts.get(VerificationStatus.verified, 0),
        rejected_providers=verification_counts.get(VerificationStatus.rejected, 0),
        total_bookings=total_bookings,
    )


@router.get("/customers", response_model=list[AdminCustomerOut])
def list_customers(
    q: str | None = Query(default=None, max_length=200, description="Search by name, email or phone"),
    admin: Admin = Depends(get_current_admin),
    db: Session = Depends(get_db),
):
    booking_count = func.count(Booking.id).label("booking_count")
    query = (
        db.query(User, CustomerProfile, booking_count)
        .join(CustomerProfile, CustomerProfile.user_id == User.id)
        .outerjoin(Booking, Booking.customer_id == User.id)
        .filter(User.role == UserRole.customer)
    )

    if q and q.strip():
        like = f"%{q.strip()}%"
        query = query.filter(
            or_(User.full_name.ilike(like), User.email.ilike(like), User.phone.ilike(like))
        )

    rows = query.group_by(User.id, CustomerProfile.id).order_by(User.created_at.desc()).all()

    return [
        AdminCustomerOut(
            id=user.id,
            full_name=user.full_name,
            email=user.email,
            phone=user.phone,
            created_at=user.created_at,
            address=profile.address,
            profile_picture_url=profile.profile_picture_url,
            total_bookings=count,
        )
        for user, profile, count in rows
    ]


@router.get("/providers", response_model=list[AdminProviderOut])
def list_providers(
    q: str | None = Query(default=None, max_length=200, description="Search by name, email, phone or service"),
    verification_status: VerificationStatus | None = Query(default=None),
    form_submitted: bool | None = Query(
        default=None,
        description="true = only providers who submitted the verification form, false = only those who haven't",
    ),
    admin: Admin = Depends(get_current_admin),
    db: Session = Depends(get_db),
):
    booking_count = func.count(Booking.id).label("booking_count")
    query = (
        db.query(User, ProviderProfile, booking_count)
        .join(ProviderProfile, ProviderProfile.user_id == User.id)
        .outerjoin(Booking, Booking.provider_id == User.id)
        .filter(User.role == UserRole.provider)
    )

    if verification_status is not None:
        query = query.filter(ProviderProfile.verification_status == verification_status)

    if form_submitted is True:
        query = query.filter(_form_submitted_clause())
    elif form_submitted is False:
        query = query.filter(~_form_submitted_clause())

    if q and q.strip():
        like = f"%{q.strip()}%"
        query = query.filter(
            or_(
                User.full_name.ilike(like),
                User.email.ilike(like),
                User.phone.ilike(like),
                ProviderProfile.service_category.ilike(like),
            )
        )

    rows = query.group_by(User.id, ProviderProfile.id).order_by(User.created_at.desc()).all()

    return [
        AdminProviderOut(
            id=user.id,
            full_name=user.full_name,
            email=user.email,
            phone=user.phone,
            created_at=user.created_at,
            service_category=profile.service_category,
            experience=profile.experience,
            city=profile.city,
            verification_status=profile.verification_status,
            verification_form_submitted=_is_form_submitted(profile),
            availability=profile.availability,
            profile_picture_url=profile.profile_picture_url,
            total_bookings=count,
        )
        for user, profile, count in rows
    ]


def _get_provider_user_and_profile(db: Session, provider_id: uuid.UUID) -> tuple[User, ProviderProfile]:
    user = db.query(User).filter(User.id == provider_id, User.role == UserRole.provider).first()
    if not user:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Provider not found.")

    profile = db.query(ProviderProfile).filter(ProviderProfile.user_id == provider_id).first()
    if not profile:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Provider profile not found.")

    return user, profile


def _to_provider_detail(db: Session, user: User, profile: ProviderProfile) -> AdminProviderDetailOut:
    total_bookings = db.query(func.count(Booking.id)).filter(Booking.provider_id == user.id).scalar() or 0
    completed_bookings = (
        db.query(func.count(Booking.id))
        .filter(Booking.provider_id == user.id, Booking.status == BookingStatus.completed)
        .scalar()
        or 0
    )

    return AdminProviderDetailOut(
        id=user.id,
        full_name=user.full_name,
        email=user.email,
        phone=user.phone,
        created_at=user.created_at,
        service_category=profile.service_category,
        experience=profile.experience,
        bio=profile.bio,
        date_of_birth=profile.date_of_birth,
        city=profile.city,
        citizenship_number=profile.citizenship_number,
        citizenship_front_url=profile.citizenship_front_url,
        citizenship_back_url=profile.citizenship_back_url,
        alternative_email=profile.alternative_email,
        alternative_phone=profile.alternative_phone,
        profile_picture_url=profile.profile_picture_url,
        verification_status=profile.verification_status,
        verification_form_submitted=_is_form_submitted(profile),
        availability=profile.availability,
        total_bookings=total_bookings,
        completed_bookings=completed_bookings,
    )


@router.get("/providers/{provider_id}", response_model=AdminProviderDetailOut)
def get_provider_detail(
    provider_id: uuid.UUID,
    admin: Admin = Depends(get_current_admin),
    db: Session = Depends(get_db),
):
    user, profile = _get_provider_user_and_profile(db, provider_id)
    return _to_provider_detail(db, user, profile)


@router.patch("/providers/{provider_id}/verification", response_model=AdminProviderDetailOut)
def update_provider_verification(
    provider_id: uuid.UUID,
    payload: AdminVerificationUpdateRequest,
    admin: Admin = Depends(get_current_admin),
    db: Session = Depends(get_db),
):
    """
    The one action this whole dashboard exists for: an admin verifying or
    rejecting a provider's submitted documents. Deliberately narrow — see
    AdminVerificationUpdateRequest for why 'pending' isn't a valid target
    here.
    """
    user, profile = _get_provider_user_and_profile(db, provider_id)

    if not _is_form_submitted(profile):
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="This provider hasn't submitted their verification form yet, so there is nothing to review.",
        )

    profile.verification_status = payload.status
    db.commit()
    db.refresh(profile)

    return _to_provider_detail(db, user, profile)


def _price_list(db: Session) -> dict:
    return {
        "emergency_minimum_visit_charge": float(pricing.emergency_charge(db)),
        "categories": [
            {
                "service_category": category,
                "jobs": [{"name": j.name, "price": j.price} for j in pricing.jobs_with_prices(db, category)],
            }
            for category in SERVICE_CATEGORIES
        ],
    }


@router.get("/prices")
def get_prices(admin: Admin = Depends(get_current_admin), db: Session = Depends(get_db)):
    return _price_list(db)


@router.put("/prices")
def update_price(
    payload: AdminPriceUpdateRequest,
    admin: Admin = Depends(get_current_admin),
    db: Session = Depends(get_db),
):
    """Updates one job's price, or the emergency charge when no job is named."""
    if payload.service_category is None and payload.job_name is None:
        key = pricing.EMERGENCY_KEY
    else:
        job = find_service_job(payload.service_category or "", payload.job_name or "")
        if job is None:
            raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Service not found.")
        key = pricing.job_key(payload.service_category, job.name)
    pricing.set_price(db, key, payload.price)
    return _price_list(db)


# ---------------------------------------------------------------------------
# Platform earnings (read-only)
#
#   * A completed job's commission is what was actually deducted from the
#     provider's wallet. Jobs completed before wallets existed were never
#     charged, so they count as 0 ("not_charged").
#   * An accepted, on-the-way or arrived job is "pending": its commission is
#     what will be deducted if it is completed.
# ---------------------------------------------------------------------------

class PlatformProviderOut(BaseModel):
    provider_id: uuid.UUID
    name: str
    total_bookings: int
    booking_amount_label: str
    commission_label: str
    net_label: str


class PlatformEarningsOut(BaseModel):
    total_earnings_label: str
    today_label: str
    month_label: str
    total_commission_label: str
    pending_label: str
    completed_count: int
    not_charged_count: int
    providers: list[PlatformProviderOut]


class PlatformTransactionOut(BaseModel):
    booking_id: uuid.UUID
    date: datetime
    customer_name: str
    provider_name: str
    amount_label: str
    commission_percent_label: str
    commission_label: str
    net_label: str
    payment_method: str | None
    payment_status: str
    state: str  # "earned", "pending" or "not_charged"


class PlatformTransactionPage(BaseModel):
    total: int
    items: list[PlatformTransactionOut]


_ACTIVE = (BookingStatus.accepted, BookingStatus.on_the_way, BookingStatus.arrived)


def _columns():
    rate = Decimal(str(settings.platform_commission_percent)) / Decimal(100)
    amount = func.coalesce(Booking.price, 0) + func.coalesce(Booking.extra_charges, 0)
    completed = Booking.status == BookingStatus.completed
    commission = case(
        (completed, func.coalesce(-WalletTransaction.amount, 0)),
        else_=func.round(amount * rate, 2),
    )
    state = case(
        (~completed, "pending"),
        (WalletTransaction.id.is_(None), "not_charged"),
        else_="earned",
    )
    # When the money was earned; for unfinished jobs, when they last changed.
    when = func.coalesce(WalletTransaction.created_at, Booking.updated_at, Booking.created_at)
    return amount, completed, commission, state, when


def _base(db: Session, *entities):
    """Every priced job that is completed or under way, with its commission row if any."""
    return (
        db.query(*entities)
        .select_from(Booking)
        .outerjoin(
            WalletTransaction,
            and_(WalletTransaction.booking_id == Booking.id, WalletTransaction.kind == "commission"),
        )
        .filter(Booking.price.isnot(None), Booking.status.in_((BookingStatus.completed, *_ACTIVE)))
    )


def _sum_if(condition, value):
    return func.coalesce(func.sum(case((condition, value), else_=0)), 0)


@router.get("/earnings", response_model=PlatformEarningsOut)
def platform_earnings(admin: Admin = Depends(get_current_admin), db: Session = Depends(get_db)):
    amount, completed, commission, state, when = _columns()
    starts = _period_starts()  # Nepal time
    earned = state == "earned"

    total, today, month, pending, done, not_charged = _base(
        db,
        _sum_if(earned, commission),
        _sum_if(and_(earned, when >= starts["today"]), commission),
        _sum_if(and_(earned, when >= starts["month"]), commission),
        _sum_if(~completed, commission),
        func.count(case((completed, 1))),
        func.count(case((state == "not_charged", 1))),
    ).one()

    per_provider = (
        _base(
            db,
            Booking.provider_id.label("provider_id"),
            func.count(Booking.id).label("jobs"),
            func.sum(amount).label("amount"),
            func.sum(commission).label("commission"),
        )
        .filter(completed)
        .group_by(Booking.provider_id)
        .subquery()
    )
    rows = (
        db.query(User, per_provider.c.jobs, per_provider.c.amount, per_provider.c.commission)
        .outerjoin(per_provider, per_provider.c.provider_id == User.id)
        .filter(User.role == UserRole.provider)
        .order_by(
            func.coalesce(per_provider.c.commission, 0).desc(),
            func.coalesce(per_provider.c.amount, 0).desc(),
            User.full_name,
        )
        .all()
    )

    return PlatformEarningsOut(
        total_earnings_label=format_money(total),
        today_label=format_money(today),
        month_label=format_money(month),
        total_commission_label=format_money(total + pending),
        pending_label=format_money(pending),
        completed_count=done,
        not_charged_count=not_charged,
        providers=[
            PlatformProviderOut(
                provider_id=user.id,
                name=user.full_name,
                total_bookings=jobs or 0,
                booking_amount_label=format_money(job_amount),
                commission_label=format_money(fee),
                net_label=format_money(Decimal(job_amount or 0) - Decimal(fee or 0)),
            )
            for user, jobs, job_amount, fee in rows
        ],
    )


@router.get("/earnings/transactions", response_model=PlatformTransactionPage)
def platform_transactions(
    state: str | None = Query(default=None, pattern="^(earned|pending|not_charged)$"),
    q: str | None = Query(default=None, max_length=100),
    limit: int = Query(default=25, ge=1, le=100),
    offset: int = Query(default=0, ge=0),
    admin: Admin = Depends(get_current_admin),
    db: Session = Depends(get_db),
):
    amount, _, commission, state_column, when = _columns()
    customer, provider = aliased(User), aliased(User)
    query = (
        _base(db, Booking, customer.full_name, provider.full_name, amount, commission, state_column, when)
        .join(customer, customer.id == Booking.customer_id)
        .join(provider, provider.id == Booking.provider_id)
    )
    if state:
        query = query.filter(state_column == state)
    if q and q.strip():
        like = f"%{q.strip().lstrip('#')}%"
        query = query.filter(
            or_(cast(Booking.id, String).ilike(like), customer.full_name.ilike(like), provider.full_name.ilike(like))
        )
    total = query.count()
    rows = query.order_by(when.desc(), Booking.id).offset(offset).limit(limit).all()

    items = []
    for booking, customer_name, provider_name, job_amount, fee, row_state, date in rows:
        # The rate this job was really charged, even if the setting changed since.
        percent = (Decimal(fee) * 100 / Decimal(job_amount)).quantize(Decimal("0.1")) if job_amount else Decimal(0)
        items.append(
            PlatformTransactionOut(
                booking_id=booking.id,
                date=date,
                customer_name=customer_name,
                provider_name=provider_name,
                amount_label=format_money(job_amount),
                commission_percent_label=f"{percent:f}".removesuffix(".0") + "%",
                commission_label=format_money(fee),
                net_label=format_money(Decimal(job_amount) - Decimal(fee)),
                payment_method=booking.payment_method,
                payment_status=booking.payment_status,
                state=row_state,
            )
        )
    return PlatformTransactionPage(total=total, items=items)