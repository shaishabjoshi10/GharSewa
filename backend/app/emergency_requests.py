import uuid
from datetime import timedelta

from fastapi import HTTPException, status
from sqlalchemy.exc import IntegrityError
from sqlalchemy import select
from sqlalchemy.orm import Session

from app import booking_changes
from app.emergency import distance_km, emergency_provider_is_available, find_nearby_providers, get_nearby_provider
from app.pricing import emergency_charge
from app.models import (
    Booking,
    BookingStatus,
    EmergencyOffer,
    EmergencyRequest,
    Notification,
    ProviderProfile,
    User,
)
from app.timeutils import utc_now
from app.wallet_limit import provider_can_accept_bookings, require_provider_wallet_eligible

# How long providers have to accept before the request lapses.
REQUEST_TTL = timedelta(minutes=10)

OPEN = "open"
_TAKEN = "Another provider has already accepted this emergency request."
_CLOSED = {
    "accepted": _TAKEN,
    "cancelled": "The customer cancelled this emergency request.",
    "expired": "This emergency request has expired.",
    "unfilled": "This emergency request is closed.",
}


def _fail(code: int, detail: str) -> HTTPException:
    return HTTPException(status_code=code, detail=detail)


def _notify(db: Session, user_id, title: str, message: str, booking_id=None) -> None:
    db.add(Notification(user_id=user_id, booking_id=booking_id, title=title, message=message))


def _job(request: EmergencyRequest) -> str:
    return request.job_title or request.service_category


def _close_pending_offers(db: Session, request: EmergencyRequest) -> None:
    db.query(EmergencyOffer).filter(
        EmergencyOffer.request_id == request.id, EmergencyOffer.status == "pending"
    ).update({"status": "closed"}, synchronize_session=False)


def _lock(db: Session, request_id: uuid.UUID) -> EmergencyRequest | None:
    return (
        db.query(EmergencyRequest)
        .filter(EmergencyRequest.id == request_id)
        .with_for_update()
        .populate_existing()
        .first()
    )


def _expire_if_due(db: Session, request: EmergencyRequest) -> None:
    """Call with the row locked. The caller commits."""
    if request.status != OPEN or request.expires_at > utc_now():
        return
    request.status = "expired"
    _close_pending_offers(db, request)
    _notify(db, request.customer_id, "No provider responded",
            f"Nobody accepted your emergency {_job(request)} request in time. You can send it again.")


def expire_due_requests(db: Session, customer_id: uuid.UUID | None = None) -> None:
    """Lapse overdue requests. Run before reading, as there is no background scheduler."""
    query = db.query(EmergencyRequest.id).filter(
        EmergencyRequest.status == OPEN, EmergencyRequest.expires_at <= utc_now()
    )
    if customer_id is not None:
        query = query.filter(EmergencyRequest.customer_id == customer_id)
    for (request_id,) in query.all():
        _expire_if_due(db, _lock(db, request_id))
        db.commit()


def is_active_emergency():
    """SQL condition for a request that still blocks a new one.

    Needs an outer join from EmergencyRequest to its Booking. Open requests are
    active. Accepted ones stay active until the booking has ended: completed by
    the provider, or cancelled / rejected (it can then never be completed).
    """
    ended = (BookingStatus.completed, BookingStatus.cancelled, BookingStatus.rejected)
    return (EmergencyRequest.status == OPEN) | (
        (EmergencyRequest.status == "accepted")
        & (Booking.id.is_(None) | Booking.status.not_in(ended))
    )


def create_request(db: Session, customer: User, *, category: str, job_title: str | None,
                   address: str, latitude: float, longitude: float,
                   problem_description: str, notes: str | None) -> tuple[EmergencyRequest, int]:
    now = utc_now()
    expire_due_requests(db, customer.id)
    # Serialize requests from the same customer. This protects the active-
    # emergency check even when two devices submit at nearly the same time.
    db.query(User.id).filter(User.id == customer.id).with_for_update().first()
    already = _fail(
        status.HTTP_409_CONFLICT,
        "You already have an active emergency booking. You can send another emergency request after your provider marks the current booking as completed.",
    )
    active_request = (
        db.query(EmergencyRequest.id)
        .outerjoin(Booking, EmergencyRequest.booking_id == Booking.id)
        .filter(
            EmergencyRequest.customer_id == customer.id,
            is_active_emergency(),
        )
        .first()
    )
    if active_request:
        raise already

    providers = find_nearby_providers(db, category, latitude, longitude, only_available=True)
    providers = [item for item in providers if provider_can_accept_bookings(db, item[0].user_id)]
    if not providers:
        raise _fail(status.HTTP_404_NOT_FOUND,
                    f"No {category} provider is available near you right now. Please try again shortly.")

    job_name = (job_title or "").strip() or None
    minimum_visit_charge = emergency_charge(db)
    request = EmergencyRequest(
        customer_id=customer.id,
        service_category=category,
        job_title=job_name,
        price=minimum_visit_charge,
        price_type="fixed",
        address=address,
        latitude=latitude,
        longitude=longitude,
        problem_description=problem_description,
        notes=notes,
        status=OPEN,
        created_at=now,
        expires_at=now + REQUEST_TTL,
    )
    db.add(request)
    try:
        db.flush()
    except IntegrityError:
        db.rollback()
        raise already

    for profile, km, _ in providers:
        db.add(EmergencyOffer(request_id=request.id, provider_id=profile.user_id, distance_km=km))
        _notify(db, profile.user_id, "Emergency request available",
                f"Emergency {_job(request)}, {km:.1f} km away. Open the app to accept or reject.")
    _notify(db, customer.id, "Emergency request sent",
            f"Your {_job(request)} request was sent to nearby providers.")
    db.commit()
    return request, len(providers)


def add_provider_to_open_requests(db: Session, profile: ProviderProfile) -> int:
    """Offer still-open nearby requests to a provider who has just gone online.

    Offers are snapshots, so without this refresh a provider who switches ON
    after a customer submits a request would remain invisible until the
    customer submits another request. Existing offers (including rejections)
    are never duplicated or re-opened.
    """
    if (not profile.emergency_available or profile.latitude is None or profile.longitude is None
            or not provider_can_accept_bookings(db, profile.user_id)):
        return 0

    now = utc_now()
    requests = (
        db.query(EmergencyRequest)
        .filter(
            EmergencyRequest.status == OPEN,
            EmergencyRequest.expires_at > now,
            EmergencyRequest.service_category.ilike(profile.service_category.strip()),
        )
        .with_for_update()
        .all()
    )
    added = 0
    for request in requests:
        if not emergency_provider_is_available(db, profile, now):
            break
        km = distance_km(request.latitude, request.longitude, profile.latitude, profile.longitude)
        # Keep the same radius as the normal emergency matching flow.
        from app.emergency import EMERGENCY_SEARCH_RADIUS_KM
        if km > EMERGENCY_SEARCH_RADIUS_KM:
            continue
        existing = db.query(EmergencyOffer).filter(
            EmergencyOffer.request_id == request.id,
            EmergencyOffer.provider_id == profile.user_id,
        ).first()
        if existing is not None:
            # Re-activate only an offer that was closed when this provider
            # switched OFF. Never undo an explicit rejection or acceptance.
            if existing.status != "closed":
                continue
            existing.status = "pending"
            existing.distance_km = km
        else:
            db.add(EmergencyOffer(request_id=request.id, provider_id=profile.user_id, distance_km=km))
        _notify(db, profile.user_id, "Emergency request available",
                f"Emergency {_job(request)}, {km:.1f} km away. Open the app to accept or reject.")
        added += 1
    if added:
        db.commit()
    return added


def close_provider_open_offers(db: Session, provider_id: uuid.UUID) -> int:
    """Hide this provider's pending offers while they are switched OFF."""
    # A subquery, not a join: SQLAlchemy refuses update() on a joined query.
    changed = db.query(EmergencyOffer).filter(
        EmergencyOffer.provider_id == provider_id,
        EmergencyOffer.status == "pending",
        EmergencyOffer.request_id.in_(
            select(EmergencyRequest.id).where(EmergencyRequest.status == OPEN)
        ),
    ).update({"status": "closed"}, synchronize_session=False)
    if changed:
        db.commit()
    return changed


def count_offered_providers(db: Session, request_id: uuid.UUID) -> int:
    """Current number of providers offered an emergency request."""
    return db.query(EmergencyOffer.id).filter(
        EmergencyOffer.request_id == request_id,
        EmergencyOffer.status.in_(("pending", "accepted")),
    ).count()


def _offer_for(db: Session, request_id: uuid.UUID, provider: User) -> EmergencyOffer:
    offer = (
        db.query(EmergencyOffer)
        .filter(EmergencyOffer.request_id == request_id, EmergencyOffer.provider_id == provider.id)
        .populate_existing()
        .first()
    )
    if offer is None:
        raise _fail(status.HTTP_404_NOT_FOUND, "Emergency request not found.")
    return offer


def _lock_open_request(db: Session, request_id: uuid.UUID, provider: User):
    """The locked, still-open request and this provider's offer on it, or an HTTP error."""
    _offer_for(db, request_id, provider)  # 404 for anyone who was not offered it
    request = _lock(db, request_id)
    offer = _offer_for(db, request_id, provider)  # re-read now that we hold the lock
    _expire_if_due(db, request)
    if request.status != OPEN:
        detail = _CLOSED[request.status]
        db.commit()  # keeps an expiry made just now, and releases the lock
        raise _fail(status.HTTP_409_CONFLICT, detail)
    return request, offer


def provider_can_take(db: Session, provider_id: uuid.UUID, request: EmergencyRequest) -> bool:
    """Still verified, switched on, nearby and free right now."""
    if get_nearby_provider(db, provider_id, request.service_category, request.latitude, request.longitude) is None:
        return False
    if not provider_can_accept_bookings(db, provider_id):
        return False
    profile = db.query(ProviderProfile).filter(ProviderProfile.user_id == provider_id).first()
    return profile is not None and emergency_provider_is_available(db, profile, utc_now())


def accept_request(db: Session, request_id: uuid.UUID, provider: User) -> Booking:
    offer = _offer_for(db, request_id, provider)
    # A retry after a lost response: they already won, so say so again.
    if offer.status == "accepted":
        request = db.get(EmergencyRequest, request_id)
        booking = db.get(Booking, request.booking_id) if request.booking_id else None
        if booking is not None:
            return booking

    request, offer = _lock_open_request(db, request_id, provider)
    if offer.status != "pending":
        raise _fail(status.HTTP_409_CONFLICT, "You already rejected this request.")

    # Lock the provider too, so they cannot win two requests (or take a normal
    # booking for the same time) in parallel.
    profile = (
        db.query(ProviderProfile)
        .filter(ProviderProfile.user_id == provider.id)
        .with_for_update()
        .populate_existing()
        .first()
    )
    if profile is None or not provider_can_take(db, provider.id, request):
        db.rollback()
        raise _fail(status.HTTP_409_CONFLICT,
                    "You can't take this request now. Check that you are available, nearby and free.")

    require_provider_wallet_eligible(db, provider.id)
    now = utc_now()
    booking = Booking(
        customer_id=request.customer_id,
        provider_id=provider.id,
        service_category=request.service_category,
        job_title=request.job_title,
        price=request.price,
        price_type=request.price_type,
        address=request.address,
        latitude=request.latitude,
        longitude=request.longitude,
        problem_description=request.problem_description,
        notes=request.notes,
        preferred_date=now,
        status=BookingStatus.accepted,
    )
    db.add(booking)
    db.flush()

    customer = db.get(User, request.customer_id)
    booking_changes.record_history(
        db, booking, "created", booking_changes.CUSTOMER, customer, to_status=BookingStatus.pending)
    booking_changes.record_history(
        db, booking, "status_changed", booking_changes.PROVIDER, provider,
        from_status=BookingStatus.pending, to_status=BookingStatus.accepted)

    request.status = "accepted"
    request.booking_id = booking.id
    request.provider_id = provider.id
    request.provider_name = profile.name
    request.provider_phone = provider.phone or profile.alternative_phone
    request.provider_experience = profile.experience
    request.provider_picture_url = profile.profile_picture_url
    request.provider_distance_km = round(offer.distance_km, 1)
    request.accepted_at = now
    offer.status = "accepted"
    offer.responded_at = now
    db.flush()
    _close_pending_offers(db, request)

    phone = f" Phone: {request.provider_phone}." if request.provider_phone else ""
    _notify(db, request.customer_id, "Provider assigned",
            f"{profile.name} accepted your emergency {_job(request)} request.{phone}", booking.id)
    _notify(db, provider.id, "Emergency accepted",
            f"You are assigned to {customer.full_name} for {_job(request)}.", booking.id)
    db.commit()
    db.refresh(booking)
    return booking


def reject_request(db: Session, request_id: uuid.UUID, provider: User) -> None:
    request, offer = _lock_open_request(db, request_id, provider)
    if offer.status == "pending":
        offer.status = "rejected"
        offer.responded_at = utc_now()
        db.flush()
        waiting = db.query(EmergencyOffer.id).filter(
            EmergencyOffer.request_id == request.id, EmergencyOffer.status == "pending"
        ).first()
        if waiting is None:
            request.status = "unfilled"
            _notify(db, request.customer_id, "No provider available",
                    f"Nearby providers could not take your emergency {_job(request)} request. You can try again.")
    db.commit()


def cancel_request(db: Session, request_id: uuid.UUID, customer: User) -> EmergencyRequest:
    request = _lock(db, request_id)
    if request is None or request.customer_id != customer.id:
        raise _fail(status.HTTP_404_NOT_FOUND, "Emergency request not found.")
    _expire_if_due(db, request)
    if request.status == "accepted":
        db.commit()
        raise _fail(status.HTTP_409_CONFLICT,
                    "A provider has already accepted. Open the booking if you need to cancel it.")
    if request.status == OPEN:
        request.status = "cancelled"
        _close_pending_offers(db, request)
    db.commit()
    return request


def incoming_for(db: Session, provider: User) -> list[tuple[EmergencyRequest, float]]:
    """Requests this provider can accept right now, oldest first."""
    expire_due_requests(db)
    rows = (
        db.query(EmergencyRequest, EmergencyOffer.distance_km)
        .join(EmergencyOffer, EmergencyOffer.request_id == EmergencyRequest.id)
        .filter(
            EmergencyOffer.provider_id == provider.id,
            EmergencyOffer.status == "pending",
            EmergencyRequest.status == OPEN,
        )
        .order_by(EmergencyRequest.created_at)
        .all()
    )
    return [(request, km) for request, km in rows if provider_can_take(db, provider.id, request)]