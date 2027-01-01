"""
Cancelling and rescheduling bookings, and the history of what happened to them.

What each person can do, by booking status:

  status        customer                        provider
  ------------  ------------------------------  ----------------------------------
  pending       cancel (reason)                 decline (existing status change)
                ask for a different time
  accepted      cancel (reason)                 ask to cancel (reason)
                ask for a different time
  on_the_way    -                               - (can't cancel once on the way)
  arrived       -                               - (can't cancel once on the way)
  completed /   -                               -
  rejected /
  cancelled

  * A customer's cancellation takes effect at once.
  * A provider can only *ask* to cancel; the customer approves (the booking is
    cancelled) or declines (it stands).
  * A customer can only *ask* for a different time; the provider approves
    (the booking moves) or rejects (it stays). The new time has to be one the
    provider can really take: inside their working hours, and not clashing
    with another booking (app/availability.py).
  * Nothing is cancelled once payment has been taken or started: there is no
    refund flow, and the provider's earning is recorded when payment is
    verified, so the customer has to contact support instead.
  * Only one request can be pending per booking. While one is, the booking
    can't move forward (accept, set out, arrive, complete) — the request has
    to be answered or withdrawn first. Cancelling or declining the booking
    closes it.

Every status change and every request event is written to BookingHistory in
the same transaction, and the other party is notified (app/notifications.py).
Nothing here commits: the caller does, so a change, its history and its
notifications stand or fall together. Callers must hold a row lock on the
booking (SELECT ... FOR UPDATE) so two changes can't interleave.
"""

import uuid
from datetime import datetime

from fastapi import HTTPException, status
from sqlalchemy.orm import Session

from app import notifications
from app.availability import AVAILABLE, availability_statuses, booking_hours_error, unavailable_message
from app.models import (
    Booking,
    BookingChangeRequest,
    BookingHistory,
    BookingStatus,
    ProviderProfile,
    User,
    UserRole,
)
from app.timeutils import utc_now

CUSTOMER = "customer"
PROVIDER = "provider"
SYSTEM = "system"

RESCHEDULE = "reschedule"
CANCELLATION = "cancellation"

PENDING = "pending"
APPROVED = "approved"
REJECTED = "rejected"
WITHDRAWN = "withdrawn"

# Statuses in which each thing is allowed (see the table above).
CUSTOMER_CAN_CANCEL = (BookingStatus.pending, BookingStatus.accepted)
# A provider can only ask to cancel while the job is merely accepted. Once they
# have set out ("I'm on my way") or arrived, the option is gone.
PROVIDER_CAN_REQUEST_CANCELLATION = (BookingStatus.accepted,)
CAN_RESCHEDULE = (BookingStatus.pending, BookingStatus.accepted)

# Moving a booking on while a request is waiting is blocked for these.
_PROGRESS_STATUSES = (
    BookingStatus.accepted,
    BookingStatus.on_the_way,
    BookingStatus.arrived,
    BookingStatus.completed,
)

# payment_status values that mean money has been, or is being, taken.
_PAYMENT_BLOCKS_CANCELLATION = ("paid", "pending")

# Said when a booking has already ended, whatever was being attempted.
_ALREADY_ENDED = {
    BookingStatus.completed: "This booking is already completed.",
    BookingStatus.cancelled: "This booking is already cancelled.",
    BookingStatus.rejected: "This request was declined.",
}
_ON_THE_WAY_CANT_CANCEL = (
    "Your service professional is already on the way, so this booking can't be cancelled in the app. "
    "Please contact them or support."
)
_PROVIDER_CANT_CANCEL_ON_THE_WAY = (
    "You can't cancel a booking once you have set out for it. Please complete the job or contact support."
)
_ON_THE_WAY_CANT_RESCHEDULE = "Your service professional is already on the way, so the time can't be changed now."


def _fail(code: int, detail: str) -> HTTPException:
    return HTTPException(status_code=code, detail=detail)


def role_in(booking: Booking, user: User) -> str | None:
    """"customer" / "provider" if `user` is that side of this booking, else None."""
    if user.role == UserRole.customer and booking.customer_id == user.id:
        return CUSTOMER
    if user.role == UserRole.provider and booking.provider_id == user.id:
        return PROVIDER
    return None


def clean_reason(text: str | None, *, required: bool, ask: str = "Please give a reason.") -> str | None:
    """Trim a reason; when one is required, refuse a missing or near-empty one (under 3 characters)."""
    text = (text or "").strip()
    if required and len(text) < 3:
        raise _fail(status.HTTP_400_BAD_REQUEST, ask)
    return text or None


# ───────────────────────────── History ──────────────────────────────────────


def record_history(
    db: Session,
    booking: Booking,
    event: str,
    actor_role: str,
    actor: User | None = None,
    *,
    from_status: BookingStatus | None = None,
    to_status: BookingStatus | None = None,
    note: str | None = None,
    from_date: datetime | None = None,
    to_date: datetime | None = None,
) -> None:
    """Append one entry to the booking's history. Needs booking.id (flush first if new)."""
    db.add(
        BookingHistory(
            booking_id=booking.id,
            event=event,
            from_status=from_status.value if from_status else None,
            to_status=to_status.value if to_status else None,
            actor_role=actor_role,
            actor_id=actor.id if actor else None,
            note=note,
            from_date=from_date,
            to_date=to_date,
        )
    )


def get_history(db: Session, booking_id: uuid.UUID) -> list[BookingHistory]:
    """Oldest first."""
    return (
        db.query(BookingHistory)
        .filter(BookingHistory.booking_id == booking_id)
        .order_by(BookingHistory.created_at, BookingHistory.id)
        .all()
    )


# ───────────────────────────── Requests: lookup / guards ────────────────────


def open_request(db: Session, booking: Booking) -> BookingChangeRequest | None:
    """The booking's pending request, if any (read from the database, not a cached copy)."""
    db.flush()  # this session doesn't autoflush; make our own pending changes visible to the query
    return (
        db.query(BookingChangeRequest)
        .filter(BookingChangeRequest.booking_id == booking.id, BookingChangeRequest.status == PENDING)
        .first()
    )


def ensure_can_progress(db: Session, booking: Booking, new_status: BookingStatus, actor_role: str) -> None:
    """409 if a pending request has to be dealt with before the booking moves on to `new_status`."""
    if new_status not in _PROGRESS_STATUSES:
        return
    pending = open_request(db, booking)
    if pending is None:
        return
    if pending.kind == RESCHEDULE:
        detail = "The customer has asked to change the time of this booking. Please approve or reject that request first."
    elif actor_role == PROVIDER:
        detail = "You have asked to cancel this booking. Withdraw that request before continuing with it."
    else:
        detail = "A cancellation request is waiting for an answer."
    raise _fail(status.HTTP_409_CONFLICT, detail)


def close_pending_requests(db: Session, booking: Booking, note: str) -> None:
    """Close a request left pending when the booking itself ended (cancelled / declined)."""
    pending = open_request(db, booking)
    if pending is None:
        return
    pending.status = WITHDRAWN
    pending.response_note = note
    pending.responded_at = utc_now()
    record_history(db, booking, "request_withdrawn", SYSTEM, note=note)
    db.flush()


def _ensure_unpaid(booking: Booking) -> None:
    if booking.payment_status in _PAYMENT_BLOCKS_CANCELLATION:
        detail = (
            "This booking has already been paid for, so it can't be cancelled in the app. Please contact support."
            if booking.payment_status == "paid"
            else "A payment for this booking is in progress. Finish or cancel it first, then try again."
        )
        raise _fail(status.HTTP_409_CONFLICT, detail)


def _ensure_no_open_request(db: Session, booking: Booking) -> None:
    if open_request(db, booking) is not None:
        raise _fail(
            status.HTTP_409_CONFLICT,
            "There is already a request waiting for an answer on this booking.",
        )


# ───────────────────────────── Cancelling ───────────────────────────────────


def cancel_booking(db: Session, booking: Booking, *, by: str, actor: User, reason: str | None) -> None:
    """
    Cancel the booking.

    by == "customer": the customer cancelling their own booking (rules above).
    by == "provider": the customer approving the provider's cancellation
    request; `actor` is the customer who approved it and `reason` is the
    provider's. The request itself is marked approved by the caller.
    """
    if by == CUSTOMER:
        if booking.status not in CUSTOMER_CAN_CANCEL:
            raise _fail(
                status.HTTP_400_BAD_REQUEST,
                _ALREADY_ENDED.get(booking.status, _ON_THE_WAY_CANT_CANCEL),
            )
        reason = clean_reason(reason, required=True, ask="Please tell us why you are cancelling.")
    elif booking.status not in PROVIDER_CAN_REQUEST_CANCELLATION:
        raise _fail(status.HTTP_409_CONFLICT, "This booking can no longer be cancelled.")
    _ensure_unpaid(booking)

    previous = booking.status
    now = utc_now()
    close_pending_requests(db, booking, "The booking was cancelled.")

    booking.status = BookingStatus.cancelled
    booking.cancellation_reason = reason
    booking.cancelled_by = by
    booking.cancelled_at = now
    # A cancelled job must not keep reporting a live location.
    booking.provider_latitude = None
    booking.provider_longitude = None
    booking.provider_location_updated_at = None

    record_history(
        db, booking, "status_changed", by, actor if by == CUSTOMER else None,
        from_status=previous, to_status=BookingStatus.cancelled, note=reason,
    )
    customer = db.query(User).filter(User.id == booking.customer_id).first()
    notifications.notify_cancelled(db, booking, by, reason, customer.full_name)


# ───────────────────────────── Requesting ───────────────────────────────────


def request_cancellation(db: Session, booking: Booking, provider: User, reason: str | None) -> BookingChangeRequest:
    """The provider asks to cancel; the customer decides."""
    if role_in(booking, provider) != PROVIDER:
        raise _fail(status.HTTP_403_FORBIDDEN, "Only the assigned provider can ask to cancel this booking.")
    if booking.status == BookingStatus.pending:
        raise _fail(
            status.HTTP_400_BAD_REQUEST,
            "You haven't accepted this request yet. Decline it instead of asking to cancel.",
        )
    if booking.status not in PROVIDER_CAN_REQUEST_CANCELLATION:
        if booking.status in (BookingStatus.on_the_way, BookingStatus.arrived):
            raise _fail(status.HTTP_400_BAD_REQUEST, _PROVIDER_CANT_CANCEL_ON_THE_WAY)
        raise _fail(
            status.HTTP_400_BAD_REQUEST,
            _ALREADY_ENDED.get(booking.status, "This booking can't be cancelled."),
        )
    reason = clean_reason(reason, required=True, ask="Please tell the customer why you need to cancel.")
    _ensure_unpaid(booking)
    _ensure_no_open_request(db, booking)

    request = BookingChangeRequest(
        booking_id=booking.id, kind=CANCELLATION, requested_by_role=PROVIDER, reason=reason, status=PENDING
    )
    db.add(request)
    record_history(db, booking, "cancellation_requested", PROVIDER, provider, note=reason)
    customer = db.query(User).filter(User.id == booking.customer_id).first()
    notifications.notify_cancellation_requested(db, booking, reason, customer.full_name)
    db.flush()
    return request


def request_reschedule(
    db: Session, booking: Booking, customer: User, proposed: datetime, reason: str | None
) -> BookingChangeRequest:
    """The customer asks for a different date and time; the provider decides."""
    if role_in(booking, customer) != CUSTOMER:
        raise _fail(status.HTTP_403_FORBIDDEN, "Only the customer who made this booking can reschedule it.")
    if booking.status not in CAN_RESCHEDULE:
        raise _fail(
            status.HTTP_400_BAD_REQUEST,
            _ALREADY_ENDED.get(booking.status, _ON_THE_WAY_CANT_RESCHEDULE),
        )
    reason = clean_reason(reason, required=False)
    if proposed <= utc_now():
        raise _fail(status.HTTP_400_BAD_REQUEST, "Please choose a time in the future.")
    if proposed == booking.preferred_date:
        raise _fail(status.HTTP_400_BAD_REQUEST, "That is already the time this booking is scheduled for.")
    hours_error = booking_hours_error(proposed)
    if hours_error:
        raise _fail(status.HTTP_400_BAD_REQUEST, hours_error)
    _ensure_no_open_request(db, booking)
    _ensure_provider_free_at(db, booking, proposed)

    request = BookingChangeRequest(
        booking_id=booking.id,
        kind=RESCHEDULE,
        requested_by_role=CUSTOMER,
        reason=reason,
        proposed_date=proposed,
        original_date=booking.preferred_date,
        status=PENDING,
    )
    db.add(request)
    record_history(
        db, booking, "reschedule_requested", CUSTOMER, customer,
        note=reason, from_date=booking.preferred_date, to_date=proposed,
    )
    notifications.notify_reschedule_requested(db, booking, customer.full_name, proposed)
    db.flush()
    return request


def _ensure_provider_free_at(db: Session, booking: Booking, when: datetime) -> None:
    """
    409 unless the booking's provider could take this booking at `when`:
    inside their working hours and not clashing with another booking. This
    booking itself is left out (it can't clash with itself), and so is the
    Available/Unavailable switch, which only governs *new* bookings.
    The provider's profile row is locked so two moves into one slot are
    handled one after the other.
    """
    profile = (
        db.query(ProviderProfile)
        .filter(ProviderProfile.user_id == booking.provider_id)
        .with_for_update()
        .populate_existing()
        .first()
    )
    if profile is None:
        raise _fail(status.HTTP_409_CONFLICT, "This provider is no longer available.")
    slot = availability_statuses(db, [profile], when, exclude_booking_id=booking.id, ignore_switch=True)
    if slot[profile.user_id] != AVAILABLE:
        raise _fail(status.HTTP_409_CONFLICT, unavailable_message(slot[profile.user_id]))


# ───────────────────────────── Answering / withdrawing ──────────────────────


def respond_to_request(
    db: Session,
    booking: Booking,
    request: BookingChangeRequest,
    actor: User,
    *,
    approve: bool,
    note: str | None,
) -> None:
    """The party who did *not* make the request approves or rejects it."""
    role = role_in(booking, actor)
    if role is None:
        raise _fail(status.HTTP_403_FORBIDDEN, "You don't have permission to answer this request.")
    if request.status != PENDING:
        raise _fail(status.HTTP_409_CONFLICT, "This request has already been answered or withdrawn.")
    if role == request.requested_by_role:
        raise _fail(status.HTTP_403_FORBIDDEN, "You can't answer your own request. You can withdraw it instead.")
    note = clean_reason(note, required=False)

    if request.kind == RESCHEDULE:
        _answer_reschedule(db, booking, request, actor, approve, note)
    else:
        _answer_cancellation(db, booking, request, actor, approve, note)


def _answer_reschedule(
    db: Session, booking: Booking, request: BookingChangeRequest, provider: User, approve: bool, note: str | None
) -> None:
    old_date = booking.preferred_date
    if approve:
        if booking.status not in CAN_RESCHEDULE:
            raise _fail(status.HTTP_409_CONFLICT, "This booking can no longer be rescheduled.")
        if request.proposed_date <= utc_now():
            raise _fail(
                status.HTTP_409_CONFLICT,
                "The time the customer asked for has already passed. Please reject this request.",
            )
        # The provider's hours or other bookings may have changed since it was asked.
        _ensure_provider_free_at(db, booking, request.proposed_date)
        booking.preferred_date = request.proposed_date

    request.status = APPROVED if approve else REJECTED
    request.response_note = note
    request.responded_at = utc_now()
    record_history(
        db, booking, "reschedule_approved" if approve else "reschedule_rejected", PROVIDER, provider,
        note=note, from_date=old_date, to_date=request.proposed_date if approve else old_date,
    )
    notifications.notify_reschedule_answered(db, booking, approve, note, old_date)
    db.flush()


def _answer_cancellation(
    db: Session, booking: Booking, request: BookingChangeRequest, customer: User, approve: bool, note: str | None
) -> None:
    request.status = APPROVED if approve else REJECTED
    request.response_note = note
    request.responded_at = utc_now()
    record_history(
        db, booking, "cancellation_approved" if approve else "cancellation_declined", CUSTOMER, customer, note=note
    )
    if approve:
        cancel_booking(db, booking, by=PROVIDER, actor=customer, reason=request.reason)
    else:
        notifications.notify_cancellation_declined(db, booking, customer.full_name, note)
    db.flush()


def withdraw_request(db: Session, booking: Booking, request: BookingChangeRequest, actor: User) -> None:
    """Whoever made a pending request takes it back."""
    role = role_in(booking, actor)
    if role is None or role != request.requested_by_role:
        raise _fail(status.HTTP_403_FORBIDDEN, "Only the person who made this request can withdraw it.")
    if request.status != PENDING:
        raise _fail(status.HTTP_409_CONFLICT, "This request has already been answered or withdrawn.")

    request.status = WITHDRAWN
    request.responded_at = utc_now()
    record_history(db, booking, "request_withdrawn", role, actor)
    customer = db.query(User).filter(User.id == booking.customer_id).first()
    notifications.notify_request_withdrawn(db, booking, request.kind, customer.full_name)
    db.flush()