import enum
import uuid
from datetime import datetime, timezone

from sqlalchemy import (
    Boolean,
    CheckConstraint,
    Column,
    Date,
    DateTime,
    Enum,
    Float,
    ForeignKey,
    Integer,
    Numeric,
    Index,
    String,
    Text,
    Time,
    UniqueConstraint,
    func,
    text,
)
from sqlalchemy.dialects.postgresql import UUID
from sqlalchemy.orm import relationship

from app.constants import DEFAULT_CITY
from app.database import Base


class UserRole(str, enum.Enum):
    customer = "customer"
    provider = "provider"


class VerificationStatus(str, enum.Enum):
    pending = "pending"
    verified = "verified"
    rejected = "rejected"


class BookingStatus(str, enum.Enum):
    pending = "pending"          # created by customer, awaiting provider response
    accepted = "accepted"        # provider accepted
    rejected = "rejected"        # provider declined
    on_the_way = "on_the_way"    # provider has set out for the job
    arrived = "arrived"          # provider has reached the address
    completed = "completed"      # provider marked the job done
    cancelled = "cancelled"      # cancelled by the customer, or by the provider with the customer's approval


class Admin(Base):
    """
    A staff account for the Admin Dashboard — deliberately its own table
    rather than another `User` row with a third role. Keeping it fully
    separate means the admin login and every admin-only endpoint (see
    deps.get_current_admin) can never be reached with a customer/provider
    token, and vice versa, without any extra role checks scattered through
    the existing customer/provider code — the two simply query different
    tables. The app seeds one row here at startup from the fixed
    credentials in Settings (see main._seed_default_admin); more can be
    added by hand later the same way.
    """

    __tablename__ = "admins"

    id = Column(UUID(as_uuid=True), primary_key=True, default=uuid.uuid4)
    email = Column(String(255), nullable=False, unique=True, index=True)
    password_hash = Column(String(255), nullable=False)
    created_at = Column(DateTime(timezone=True), server_default=func.now())


class User(Base):
    """
    A single person can hold both a 'customer' account and a 'provider'
    account with the same email/phone — that's why uniqueness is scoped
    to (identifier, role) rather than to the identifier alone.
    """

    __tablename__ = "users"
    __table_args__ = (
        UniqueConstraint("email", "role", name="uq_users_email_role"),
        UniqueConstraint("phone", "role", name="uq_users_phone_role"),
    )

    id = Column(UUID(as_uuid=True), primary_key=True, default=uuid.uuid4)
    full_name = Column(String(255), nullable=False)
    email = Column(String(255), nullable=True, index=True)
    phone = Column(String(20), nullable=True, index=True)
    password_hash = Column(String(255), nullable=False)
    role = Column(Enum(UserRole, name="user_role"), nullable=False, index=True)
    # Bumped on password reset; login tokens carrying an older value are rejected.
    token_version = Column(Integer, nullable=False, default=0, server_default=text("0"))
    created_at = Column(DateTime(timezone=True), server_default=func.now())


class CustomerProfile(Base):
    __tablename__ = "customer_profiles"

    id = Column(UUID(as_uuid=True), primary_key=True, default=uuid.uuid4)
    user_id = Column(
        UUID(as_uuid=True),
        ForeignKey("users.id", ondelete="CASCADE"),
        nullable=False,
        unique=True,
        index=True,
    )
    name = Column(String(255), nullable=False)
    address = Column(String(500), nullable=True)
    latitude = Column(Float, nullable=True)
    longitude = Column(Float, nullable=True)

    # Served URL path (e.g. "/uploads/profile_pictures/<file>"), not a raw
    # filesystem path — mirrors the citizenship_*_url convention below.
    profile_picture_url = Column(String(500), nullable=True)

    date_of_birth = Column(Date, nullable=True)
    gender = Column(String(10), nullable=True)  # "male", "female" or "other"

    created_at = Column(DateTime(timezone=True), server_default=func.now())
    updated_at = Column(DateTime(timezone=True), server_default=func.now(), onupdate=func.now())


class ProviderProfile(Base):
    __tablename__ = "provider_profiles"

    id = Column(UUID(as_uuid=True), primary_key=True, default=uuid.uuid4)
    user_id = Column(
        UUID(as_uuid=True),
        ForeignKey("users.id", ondelete="CASCADE"),
        nullable=False,
        unique=True,
        index=True,
    )
    name = Column(String(255), nullable=False)
    service_category = Column(String(100), nullable=True, index=True)
    experience = Column(String(50), nullable=True)  # a range label, e.g. "1-3 years"
    bio = Column(Text, nullable=True)

    # Served URL path (e.g. "/uploads/profile_pictures/<file>"), not a raw
    # filesystem path — same convention as citizenship_*_url below.
    profile_picture_url = Column(String(500), nullable=True)

    # Personal info, filled in via the "Complete your profile" flow. The
    # app currently only serves Kathmandu, so city is a fixed default
    # rather than a field the provider picks — see app.constants.DEFAULT_CITY.
    date_of_birth = Column(Date, nullable=True)
    city = Column(String(100), nullable=False, default=DEFAULT_CITY, server_default=DEFAULT_CITY)
    citizenship_number = Column(String(50), nullable=True)

    # Verification documents — store the served URL path (e.g.
    # "/uploads/citizenship/<file>"), not a raw filesystem path.
    citizenship_front_url = Column(String(500), nullable=True)
    citizenship_back_url = Column(String(500), nullable=True)

    # A contact email/phone for the profile itself — separate from the
    # login identifier on User, since that may be a phone number.
    alternative_email = Column(String(255), nullable=True)
    alternative_phone = Column(String(20), nullable=True)

    verification_status = Column(
        Enum(VerificationStatus, name="verification_status"),
        nullable=False,
        default=VerificationStatus.pending,
    )
    # The provider's master Available/Unavailable switch. While False they
    # are never assigned or offered a new booking — normal or emergency (an
    # emergency listing also needs `emergency_available` below). Bookings
    # they already hold are unaffected. Working days/hours and clashes with
    # other bookings are checked on top of this: see app/availability.py and
    # ProviderSchedule.
    availability = Column(Boolean, nullable=False, default=True)
    # Emergency service only: the provider's own on/off switch for appearing
    # being offered emergency requests. Deliberately separate from
    # `availability` so the switch never affects normal bookings. Off until
    # the provider turns it on.
    emergency_available = Column(Boolean, nullable=False, default=False, server_default="false")

    # The provider's current device location, reported by the provider app
    # while emergency_available is on (see PUT /api/profile/me/
    # emergency-availability and /me/location). Emergency requests are matched on it, and only
    # trusts it while location_updated_at is recent (app/emergency.py).
    # Profile-scoped, not booking-scoped: it is where the provider is *now*,
    # whether or not they have a job.
    latitude = Column(Float, nullable=True)
    longitude = Column(Float, nullable=True)
    location_updated_at = Column(DateTime(timezone=True), nullable=True)

    # Note: providers deliberately carry no rating of their own. Customers
    # rate the overall *service* (see `Rating` below), not the individual
    # person who happened to do the job.

    created_at = Column(DateTime(timezone=True), server_default=func.now())
    updated_at = Column(DateTime(timezone=True), server_default=func.now(), onupdate=func.now())


class ProviderSchedule(Base):
    """
    One working day of a provider's weekly schedule: they work on
    `day_of_week` between `start_time` and `end_time`. A day with no row is
    a day off.

    A provider with *no rows at all* has not set a schedule yet and is not
    restricted by working hours — this is what keeps every provider who
    existed before this feature bookable exactly as before. Once they save a
    schedule it is enforced (see app/availability.py).

    day_of_week follows Python's date.weekday(): 0 = Monday ... 6 = Sunday.
    Times are Nepal wall-clock times (the app only serves Kathmandu; see
    app/timeutils.py). provider_id points at users.id, like
    Booking.provider_id.
    """

    __tablename__ = "provider_schedules"
    __table_args__ = (
        UniqueConstraint("provider_id", "day_of_week", name="uq_provider_schedules_provider_day"),
        CheckConstraint("day_of_week >= 0 AND day_of_week <= 6", name="ck_provider_schedules_day_range"),
        CheckConstraint("end_time > start_time", name="ck_provider_schedules_end_after_start"),
    )

    id = Column(UUID(as_uuid=True), primary_key=True, default=uuid.uuid4)
    provider_id = Column(
        UUID(as_uuid=True), ForeignKey("users.id", ondelete="CASCADE"), nullable=False, index=True
    )
    day_of_week = Column(Integer, nullable=False)
    start_time = Column(Time, nullable=False)
    end_time = Column(Time, nullable=False)


class Booking(Base):
    __tablename__ = "bookings"

    id = Column(UUID(as_uuid=True), primary_key=True, default=uuid.uuid4)
    customer_id = Column(
        UUID(as_uuid=True), ForeignKey("users.id", ondelete="CASCADE"), nullable=False, index=True
    )
    provider_id = Column(
        UUID(as_uuid=True), ForeignKey("users.id", ondelete="CASCADE"), nullable=False, index=True
    )
    service_category = Column(String(100), nullable=True)
    # The specific job booked under that category (e.g. "Fan Installation"
    # under "Electrical"), plus the price it was booked at. Nullable for
    # backward compatibility with bookings made before jobs had prices, and
    # because a category with no listed jobs still books straight through.
    job_title = Column(String(150), nullable=True, index=True)
    # A *snapshot* of the catalogue price at the moment of booking, not a
    # live lookup: if the price of a job is changed in app.constants later,
    # bookings already placed keep the figure the customer actually agreed
    # to. Set server-side from the catalogue — never from the client.
    price = Column(Numeric(10, 2), nullable=True)
    # PriceType.value — "fixed" or "starting_from". Stored as a plain string
    # rather than a Postgres enum deliberately: adding a new pricing mode
    # then needs no ALTER TYPE migration on an existing database, unlike
    # booking_status (see the startup helper in main.py). The allowed values
    # are enforced by the API layer (schemas.py).
    price_type = Column(String(20), nullable=True)
    address = Column(String(500), nullable=False)
    # NOT NULL to match BookingCreateRequest, where these are required
    # (not Optional) fields — see the comment there. Without this, the DB
    # would silently accept a booking row with no coordinates if it were
    # ever inserted by anything other than the validated API path (a
    # script, a migration, a future endpoint), even though the API itself
    # never allows that.
    latitude = Column(Float, nullable=False)
    longitude = Column(Float, nullable=False)
    # NOT NULL to match BookingCreateRequest: both are now mandatory at
    # booking time (see schemas.BookingCreateRequest). NOTE: create_all()
    # only creates missing tables, it does not add columns to a table that
    # already exists — a pre-existing "bookings" table needs a manual
    # `ALTER TABLE bookings ADD COLUMN problem_description ...` migration
    # (and to backfill preferred_date) before this model matches it.
    problem_description = Column(Text, nullable=False)
    preferred_date = Column(DateTime(timezone=True), nullable=False)
    notes = Column(Text, nullable=True)
    status = Column(
        Enum(BookingStatus, name="booking_status"),
        nullable=False,
        default=BookingStatus.pending,
        index=True,
    )
    # The provider's own live position while they're actively navigating to
    # the customer (statuses 'on_the_way' / 'arrived'). All three are NULL
    # otherwise — before the provider sets out, and again once the booking
    # reaches a terminal status, at which point update_booking_status()
    # clears them so a finished job never keeps reporting a stale location.
    # Deliberately booking-scoped rather than living on ProviderProfile: a
    # provider only ever shares live location in the context of *this*
    # job, and clearing it here can't accidentally affect another booking.
    provider_latitude = Column(Float, nullable=True)
    provider_longitude = Column(Float, nullable=True)
    provider_location_updated_at = Column(DateTime(timezone=True), nullable=True)
    created_at = Column(DateTime(timezone=True), server_default=func.now())
    updated_at = Column(DateTime(timezone=True), server_default=func.now(), onupdate=func.now())

    # Payment is separate from the booking lifecycle: a booking can be
    # accepted/arrived before it is paid, and completion is blocked until
    # payment_status == "paid".
    extra_charges = Column(Numeric(10, 2), nullable=False, default=0, server_default="0")
    extra_charge_note = Column(String(500), nullable=True)
    payment_status = Column(String(20), nullable=False, default="unpaid", server_default="unpaid", index=True)
    payment_transaction_uuid = Column(String(100), nullable=True, unique=True, index=True)
    payment_reference = Column(String(100), nullable=True)
    # How a paid booking was settled: "esewa" (online) or "cash" (the provider
    # confirmed they were handed the money in person). NULL until paid.
    payment_method = Column(String(20), nullable=True)
    payment_updated_at = Column(DateTime(timezone=True), nullable=True)

    # Set when status becomes 'cancelled' (see app/booking_changes.py), and
    # NULL otherwise. cancelled_by is "customer" or "provider"; the reason is
    # whatever that person gave. The full trail is in BookingHistory.
    cancellation_reason = Column(Text, nullable=True)
    cancelled_by = Column(String(20), nullable=True)
    cancelled_at = Column(DateTime(timezone=True), nullable=True)

    # Reschedule / cancellation requests, oldest first. At most one is
    # pending at a time. Loaded together with the booking so every response
    # that returns a booking can say whether one is waiting for an answer.
    change_requests = relationship(
        "BookingChangeRequest",
        order_by="BookingChangeRequest.created_at",
        lazy="selectin",
        passive_deletes=True,
    )

    # Set only for a booking that came from an accepted emergency request.
    # Carries the assigned provider's details for the customer.
    emergency_request = relationship("EmergencyRequest", uselist=False, lazy="selectin", viewonly=True)


def _utcnow() -> datetime:
    return datetime.now(timezone.utc)


class EmergencyRequest(Base):
    """
    A customer's emergency call-out, broadcast to nearby providers. It has no
    provider until one accepts, which is why it is not a Booking yet: the
    booking is created at that moment (see app/emergency_requests.py).

    status: open -> accepted | cancelled | expired | unfilled (all declined).
    Every change of status is made while holding a lock on this row.
    """

    __tablename__ = "emergency_requests"
    __table_args__ = (
        CheckConstraint(
            "status IN ('open', 'accepted', 'cancelled', 'expired', 'unfilled')",
            name="ck_emergency_requests_status",
        ),
        # One live request per customer, even if two arrive at the same moment.
        Index(
            "uq_emergency_requests_one_open",
            "customer_id",
            unique=True,
            postgresql_where=text("status = 'open'"),
        ),
        UniqueConstraint("booking_id", name="uq_emergency_requests_booking_id"),
    )

    id = Column(UUID(as_uuid=True), primary_key=True, default=uuid.uuid4)
    customer_id = Column(
        UUID(as_uuid=True), ForeignKey("users.id", ondelete="CASCADE"), nullable=False, index=True
    )
    service_category = Column(String(100), nullable=False)
    job_title = Column(String(150), nullable=True)
    price = Column(Numeric(10, 2), nullable=True)
    price_type = Column(String(20), nullable=True)
    address = Column(String(500), nullable=False)
    latitude = Column(Float, nullable=False)
    longitude = Column(Float, nullable=False)
    problem_description = Column(Text, nullable=False)
    notes = Column(Text, nullable=True)
    status = Column(String(20), nullable=False, default="open")
    created_at = Column(DateTime(timezone=True), default=_utcnow, server_default=func.now(), nullable=False)
    expires_at = Column(DateTime(timezone=True), nullable=False)

    # Filled in on acceptance. The provider's details are copied here as they
    # were at that moment.
    booking_id = Column(UUID(as_uuid=True), ForeignKey("bookings.id", ondelete="SET NULL"), nullable=True)
    provider_id = Column(UUID(as_uuid=True), ForeignKey("users.id", ondelete="SET NULL"), nullable=True)
    provider_name = Column(String(255), nullable=True)
    provider_phone = Column(String(20), nullable=True)
    provider_experience = Column(String(50), nullable=True)
    provider_picture_url = Column(String(500), nullable=True)
    provider_distance_km = Column(Float, nullable=True)
    accepted_at = Column(DateTime(timezone=True), nullable=True)

    @property
    def assigned_provider(self) -> dict | None:
        if self.provider_name is None:
            return None
        return {
            "name": self.provider_name,
            "phone": self.provider_phone,
            "experience": self.provider_experience,
            "profile_picture_url": self.provider_picture_url,
            "distance_km": self.provider_distance_km,
        }


class EmergencyOffer(Base):
    """One provider who was told about an emergency request, and their answer."""

    __tablename__ = "emergency_offers"
    __table_args__ = (
        UniqueConstraint("request_id", "provider_id", name="uq_emergency_offers_request_provider"),
    )

    id = Column(UUID(as_uuid=True), primary_key=True, default=uuid.uuid4)
    request_id = Column(
        UUID(as_uuid=True), ForeignKey("emergency_requests.id", ondelete="CASCADE"), nullable=False, index=True
    )
    provider_id = Column(
        UUID(as_uuid=True), ForeignKey("users.id", ondelete="CASCADE"), nullable=False, index=True
    )
    distance_km = Column(Float, nullable=False)
    status = Column(String(20), nullable=False, default="pending")  # pending | accepted | rejected | closed
    responded_at = Column(DateTime(timezone=True), nullable=True)


class BookingChangeRequest(Base):
    """
    A request to change a booking that the *other* party has to answer:

      * "reschedule"    — the customer asks for a different date and time;
                          the provider approves or rejects it.
      * "cancellation"  — the provider asks to cancel; the customer approves
                          (the booking is cancelled) or declines (it stands).

    Whoever made a request can withdraw it while it is pending. Only one
    request per booking can be pending at a time (enforced by the partial
    unique index below). Plain strings rather than Postgres enums, so adding
    a kind or a status later needs no ALTER TYPE migration.
    """

    __tablename__ = "booking_change_requests"
    __table_args__ = (
        CheckConstraint("kind IN ('reschedule', 'cancellation')", name="ck_booking_change_requests_kind"),
        CheckConstraint(
            "status IN ('pending', 'approved', 'rejected', 'withdrawn')",
            name="ck_booking_change_requests_status",
        ),
        CheckConstraint(
            "kind <> 'reschedule' OR proposed_date IS NOT NULL",
            name="ck_booking_change_requests_reschedule_has_date",
        ),
        Index(
            "uq_booking_change_requests_one_pending",
            "booking_id",
            unique=True,
            postgresql_where=text("status = 'pending'"),
        ),
    )

    id = Column(UUID(as_uuid=True), primary_key=True, default=uuid.uuid4)
    booking_id = Column(
        UUID(as_uuid=True), ForeignKey("bookings.id", ondelete="CASCADE"), nullable=False, index=True
    )
    kind = Column(String(20), nullable=False)
    # "customer" or "provider" — the booking has exactly one of each, so the
    # role identifies the person.
    requested_by_role = Column(String(20), nullable=False)
    # Required for a cancellation; optional for a reschedule.
    reason = Column(Text, nullable=True)
    # Reschedule only: the time asked for, and the time the booking had when
    # the request was made (so it can still be shown after the date changes).
    proposed_date = Column(DateTime(timezone=True), nullable=True)
    original_date = Column(DateTime(timezone=True), nullable=True)
    status = Column(String(20), nullable=False, default="pending")
    # What the person answering wrote (e.g. why they rejected).
    response_note = Column(Text, nullable=True)
    created_at = Column(DateTime(timezone=True), default=_utcnow, server_default=func.now(), nullable=False)
    responded_at = Column(DateTime(timezone=True), nullable=True)


class BookingHistory(Base):
    """
    Append-only log of what happened to a booking and when: its creation,
    every status change, and every reschedule / cancellation request and
    answer. Rows are written in the same transaction as the change they
    describe (app/booking_changes.py) and never edited.

    Statuses are stored as their string values, not a Postgres enum.
    actor_role is "customer", "provider" or "system" (a change nobody made
    directly, e.g. a request closed because the booking was cancelled);
    only the role is exposed to clients, so a customer is never shown who the
    individual provider was.
    """

    __tablename__ = "booking_history"
    __table_args__ = (Index("ix_booking_history_booking_created", "booking_id", "created_at"),)

    id = Column(UUID(as_uuid=True), primary_key=True, default=uuid.uuid4)
    booking_id = Column(UUID(as_uuid=True), ForeignKey("bookings.id", ondelete="CASCADE"), nullable=False)
    # "created", "status_changed", "reschedule_requested", "reschedule_approved",
    # "reschedule_rejected", "cancellation_requested", "cancellation_approved",
    # "cancellation_declined", "request_withdrawn".
    event = Column(String(30), nullable=False)
    from_status = Column(String(20), nullable=True)
    to_status = Column(String(20), nullable=True)
    actor_role = Column(String(20), nullable=False)
    actor_id = Column(UUID(as_uuid=True), ForeignKey("users.id", ondelete="SET NULL"), nullable=True)
    # A reason or note, when the event has one.
    note = Column(Text, nullable=True)
    # Reschedule events: the time before and the time asked for / now booked.
    from_date = Column(DateTime(timezone=True), nullable=True)
    to_date = Column(DateTime(timezone=True), nullable=True)
    # Stamped in Python (microseconds) so entries made in one transaction
    # still sort in the order they happened.
    created_at = Column(DateTime(timezone=True), default=_utcnow, server_default=func.now(), nullable=False)


class PaymentAttempt(Base):
    """One eSewa transaction attempt for a booking.

    Keeping attempts separately means a failed/cancelled transaction can be
    retried without losing the previous transaction reference.
    """

    __tablename__ = "payment_attempts"
    __table_args__ = (
        UniqueConstraint("transaction_uuid", name="uq_payment_attempts_transaction_uuid"),
        Index("ix_payment_attempts_booking_id", "booking_id"),
    )

    id = Column(UUID(as_uuid=True), primary_key=True, default=uuid.uuid4)
    booking_id = Column(UUID(as_uuid=True), ForeignKey("bookings.id", ondelete="CASCADE"), nullable=False)
    transaction_uuid = Column(String(100), nullable=False)
    amount = Column(Numeric(10, 2), nullable=False)
    status = Column(String(20), nullable=False, default="pending")
    reference = Column(String(100), nullable=True)
    raw_response = Column(Text, nullable=True)
    created_at = Column(DateTime(timezone=True), server_default=func.now())
    updated_at = Column(DateTime(timezone=True), server_default=func.now(), onupdate=func.now())


class ProviderEarning(Base):
    """
    Append-only ledger of what a provider has earned: one immutable row for
    each booking whose payment was verified as paid.

    A provider's total earnings is always SUM(amount) over their rows, worked
    out by the database on request; no running total is stored, so there is
    nothing that can drift out of step with the ledger.

    Integrity is enforced by the database, not just by the code that writes:
      * UNIQUE(booking_id): a booking can be credited at most once, however
        many times its payment confirmation is received or replayed.
      * amount must equal base_amount + extra_amount and be positive.
      * RESTRICT foreign keys: a booking or provider with earnings cannot be
        deleted out from under the ledger.
    Rows are only ever inserted (see app/earnings.py); there is no API that
    updates or deletes one.
    """

    __tablename__ = "provider_earnings"
    __table_args__ = (
        UniqueConstraint("booking_id", name="uq_provider_earnings_booking_id"),
        CheckConstraint("amount > 0", name="ck_provider_earnings_amount_positive"),
        CheckConstraint("amount = base_amount + extra_amount", name="ck_provider_earnings_amount_is_sum"),
        Index("ix_provider_earnings_provider_id", "provider_id"),
    )

    id = Column(UUID(as_uuid=True), primary_key=True, default=uuid.uuid4)
    provider_id = Column(UUID(as_uuid=True), ForeignKey("users.id", ondelete="RESTRICT"), nullable=False)
    booking_id = Column(UUID(as_uuid=True), ForeignKey("bookings.id", ondelete="RESTRICT"), nullable=False)
    # The fixed price the job was booked at, the provider's additional
    # charges, and their sum (what the customer paid), as of payment time.
    base_amount = Column(Numeric(10, 2), nullable=False)
    extra_amount = Column(Numeric(10, 2), nullable=False)
    amount = Column(Numeric(10, 2), nullable=False)
    # How it was settled: "esewa" (verified online) or "cash" (confirmed by
    # the provider as handed over in person).
    payment_method = Column(String(20), nullable=True)
    created_at = Column(DateTime(timezone=True), server_default=func.now(), nullable=False)


class Rating(Base):
    """
    A customer's rating of the overall service for one completed booking.
    It is a rating of the service (e.g. "Plumbing"), not of whichever
    provider was assigned to the job. Exactly one rating per booking —
    enforced both at the DB level (unique constraint on booking_id, so it
    holds even under concurrent requests) and by the route (which also
    checks the booking is 'completed' and belongs to the requesting
    customer before allowing it).

    service_category is copied from the booking when the rating is
    created, purely so a service's overall rating can be aggregated with a
    single GROUP BY on this table alone. There is intentionally no
    provider_id here.
    """

    __tablename__ = "ratings"
    __table_args__ = (
        UniqueConstraint("booking_id", name="uq_ratings_booking_id"),
        CheckConstraint("stars >= 1 AND stars <= 5", name="ck_ratings_stars_range"),
    )

    id = Column(UUID(as_uuid=True), primary_key=True, default=uuid.uuid4)
    booking_id = Column(
        UUID(as_uuid=True), ForeignKey("bookings.id", ondelete="CASCADE"), nullable=False, index=True
    )
    customer_id = Column(
        UUID(as_uuid=True), ForeignKey("users.id", ondelete="CASCADE"), nullable=False, index=True
    )
    service_category = Column(String(100), nullable=True, index=True)
    stars = Column(Integer, nullable=False)
    comment = Column(Text, nullable=True)
    created_at = Column(DateTime(timezone=True), server_default=func.now())


class Notification(Base):
    """
    One entry in a user's notification history. Created in the same DB
    transaction as the booking event it describes (see app/notifications.py)
    and read back through /api/notifications.
    """

    __tablename__ = "notifications"

    id = Column(UUID(as_uuid=True), primary_key=True, default=uuid.uuid4)
    user_id = Column(
        UUID(as_uuid=True), ForeignKey("users.id", ondelete="CASCADE"), nullable=False, index=True
    )
    booking_id = Column(
        UUID(as_uuid=True), ForeignKey("bookings.id", ondelete="SET NULL"), nullable=True
    )
    title = Column(String(150), nullable=False)
    message = Column(Text, nullable=False)
    is_read = Column(Boolean, nullable=False, default=False, server_default="false")
    # Stamped in Python (microsecond precision) so ordering by it is reliable.
    created_at = Column(
        DateTime(timezone=True),
        default=lambda: datetime.now(timezone.utc),
        server_default=func.now(),
        nullable=False,
    )


class PhoneOtp(Base):
    """
    The current verification code for one phone number + role + purpose
    ("signup" or "password_reset").

    Only an HMAC of the code is stored (never the code itself). Requesting a
    new code replaces the row, so at most one code per number/role is valid at
    a time. The row is deleted when the code is used, so a code can never be
    used twice.
    """

    __tablename__ = "phone_otps"
    __table_args__ = (Index("ix_phone_otps_phone_role", "phone", "role"),)

    purpose = Column(String(20), nullable=False, default="signup", server_default=text("'signup'"))

    id = Column(UUID(as_uuid=True), primary_key=True, default=uuid.uuid4)
    phone = Column(String(20), nullable=False)  # E.164, e.g. +9779812345678
    role = Column(String(20), nullable=False)
    code_hash = Column(String(64), nullable=False)
    attempts = Column(Integer, nullable=False, default=0)  # guesses made so far
    expires_at = Column(DateTime(timezone=True), nullable=False)
    created_at = Column(DateTime(timezone=True), nullable=False, default=_utcnow)


class PhoneOtpSend(Base):
    """One row per SMS sent — the basis of the cooldown, resend and per-IP limits."""

    __tablename__ = "phone_otp_sends"
    __table_args__ = (
        Index("ix_phone_otp_sends_phone_created", "phone", "created_at"),
        Index("ix_phone_otp_sends_ip_created", "ip_address", "created_at"),
    )

    id = Column(UUID(as_uuid=True), primary_key=True, default=uuid.uuid4)
    phone = Column(String(20), nullable=False)
    ip_address = Column(String(45), nullable=True)
    created_at = Column(DateTime(timezone=True), nullable=False, default=_utcnow)


class ServicePrice(Base):
    """An admin-set price. A missing row means the built-in default applies."""

    __tablename__ = "service_prices"

    key = Column(String(255), primary_key=True)
    price = Column(Numeric(10, 2), nullable=False)
    updated_at = Column(DateTime(timezone=True), nullable=False, default=_utcnow, onupdate=_utcnow)

class SupportReport(Base):
    """A problem reported from Help & Support."""

    __tablename__ = "support_reports"

    id = Column(UUID(as_uuid=True), primary_key=True, default=uuid.uuid4)
    user_id = Column(
        UUID(as_uuid=True), ForeignKey("users.id", ondelete="CASCADE"), nullable=False, index=True
    )
    category = Column(String(20), nullable=False)
    message = Column(Text, nullable=False)
    status = Column(String(10), nullable=False, default="open", index=True)  # "open" or "resolved"
    created_at = Column(DateTime(timezone=True), server_default=func.now())

class EmailVerification(Base):
    """
    One verification link emailed to a user. An address counts as verified
    for that user once any of its rows has `verified_at` set, so changing to
    a different email shows as unverified without anything having to reset it.
    Kept in its own table so existing tables need no migration.
    """

    __tablename__ = "email_verifications"

    id = Column(UUID(as_uuid=True), primary_key=True, default=uuid.uuid4)
    user_id = Column(
        UUID(as_uuid=True), ForeignKey("users.id", ondelete="CASCADE"), nullable=False, index=True
    )
    email = Column(String(255), nullable=False, index=True)  # lower-cased
    # SHA-256 of the link's token; the token itself is only ever in the email.
    token_hash = Column(String(64), nullable=False, unique=True)
    ip_address = Column(String(64), nullable=True, index=True)
    created_at = Column(DateTime(timezone=True), nullable=False, index=True)
    expires_at = Column(DateTime(timezone=True), nullable=False)
    verified_at = Column(DateTime(timezone=True), nullable=True)


class ProviderWallet(Base):
    """
    A provider's prepaid balance. Only app/wallet.py changes it, always with the
    row locked and together with a WalletTransaction, so the balance equals the
    sum of that provider's transactions. It may go negative: commission on a
    finished job is owed even when the wallet can't cover it.
    """

    __tablename__ = "provider_wallets"

    provider_id = Column(UUID(as_uuid=True), ForeignKey("users.id", ondelete="RESTRICT"), primary_key=True)
    balance = Column(Numeric(12, 2), nullable=False, default=0, server_default="0")
    updated_at = Column(DateTime(timezone=True), server_default=func.now(), onupdate=func.now())


class WalletTransaction(Base):
    """
    Append-only wallet ledger. `amount` is signed (+ money in, - money out).
    `idempotency_key` is unique, so one booking, eSewa payment or admin request
    can move money only once however often it is repeated.
    """

    __tablename__ = "wallet_transactions"
    __table_args__ = (
        UniqueConstraint("idempotency_key", name="uq_wallet_transactions_idempotency_key"),
        UniqueConstraint("booking_id", "kind", name="uq_wallet_transactions_booking_kind"),
        CheckConstraint("kind IN ('topup', 'commission', 'adjustment')", name="ck_wallet_transactions_kind"),
        CheckConstraint(
            "(kind = 'topup' AND amount > 0) OR (kind = 'commission' AND amount < 0) "
            "OR (kind = 'adjustment' AND amount <> 0)",
            name="ck_wallet_transactions_sign",
        ),
        Index("ix_wallet_transactions_provider_created", "provider_id", "created_at"),
    )

    id = Column(UUID(as_uuid=True), primary_key=True, default=uuid.uuid4)
    provider_id = Column(UUID(as_uuid=True), ForeignKey("users.id", ondelete="RESTRICT"), nullable=False)
    kind = Column(String(20), nullable=False)
    amount = Column(Numeric(12, 2), nullable=False)
    balance_after = Column(Numeric(12, 2), nullable=False)
    description = Column(String(500), nullable=False)
    booking_id = Column(UUID(as_uuid=True), ForeignKey("bookings.id", ondelete="RESTRICT"), nullable=True)
    idempotency_key = Column(String(100), nullable=False)
    created_by_admin_id = Column(UUID(as_uuid=True), ForeignKey("admins.id", ondelete="SET NULL"), nullable=True)
    created_at = Column(DateTime(timezone=True), default=_utcnow, server_default=func.now(), nullable=False)


class WalletTopup(Base):
    """One eSewa top-up attempt. status: pending, completed, canceled, expired or refunded."""

    __tablename__ = "wallet_topups"

    id = Column(UUID(as_uuid=True), primary_key=True, default=uuid.uuid4)
    provider_id = Column(
        UUID(as_uuid=True), ForeignKey("users.id", ondelete="RESTRICT"), nullable=False, index=True
    )
    amount = Column(Numeric(12, 2), nullable=False)
    # The database columns keep their original names, so no migration is needed.
    transaction_uuid = Column("pidx", String(100), nullable=False, unique=True)
    status = Column(String(20), nullable=False, default="pending")
    reference_id = Column("khalti_transaction_id", String(100), nullable=True, unique=True)
    created_at = Column(DateTime(timezone=True), default=_utcnow, server_default=func.now(), nullable=False)
    completed_at = Column(DateTime(timezone=True), nullable=True)