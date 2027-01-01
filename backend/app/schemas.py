import re
import unicodedata
import unicodedata
import uuid
from decimal import Decimal
from typing import Literal
from datetime import date, datetime, time, timezone, timedelta

from pydantic import AliasChoices, BaseModel, Field, field_serializer, field_validator, model_validator

from app.timeutils import to_nepal, to_utc
from app.constants import (
    DEFAULT_CITY,
    EXPERIENCE_RANGES,
    SERVICE_CATEGORIES,
    PriceType,
    find_service_job,
)
from app.models import BookingStatus, UserRole, VerificationStatus
from app.otp import normalize_phone

# A provider must be at least this old — sanity bound for date_of_birth.
_MIN_PROVIDER_AGE_YEARS = 18

_EMAIL_RE = re.compile(r"^[\w.\-+]+@[\w\-]+\.[a-zA-Z]{2,}$")


def _clean_otp_code(v: str) -> str:
    v = re.sub(r"\s", "", v or "")
    if not re.fullmatch(r"\d{6}", v):
        raise ValueError("Enter the 6-digit code")
    return v


def _check_new_password(v: str) -> str:
    """Rules for a password being set (signup and reset)."""
    if not v.strip():
        raise ValueError("Password can't be only spaces")
    if len(v) < 8:
        raise ValueError("Password must be at least 8 characters")
    if not re.search(r"[A-Z]", v):
        raise ValueError("Password must include an uppercase letter")
    if not re.search(r"[0-9]", v):
        raise ValueError("Password must include a number")
    # Punctuation or a symbol (Unicode P or S), matching the app's checklist.
    if not any(unicodedata.category(c)[0] in "PS" for c in v):
        raise ValueError("Password must include a special character")
    if len(v.encode()) > 72:  # bcrypt ignores or rejects anything longer
        raise ValueError("Password is too long (72 bytes at most)")
    return v


class OtpSendRequest(BaseModel):
    phone: str = Field(min_length=7, max_length=32, description="Mobile number, e.g. 98XXXXXXXX or +97798XXXXXXXX")
    role: UserRole

    @field_validator("phone")
    @classmethod
    def normalize(cls, v: str) -> str:
        return normalize_phone(v)  # -> E.164, or a ValueError with a user-facing message


class OtpSendResponse(BaseModel):
    message: str
    expires_in_seconds: int
    resend_after_seconds: int
    resends_remaining: int


class SignupRequest(BaseModel):
    full_name: str = Field(min_length=2, max_length=255)
    phone: str = Field(min_length=7, max_length=32, description="The mobile number the code was sent to")
    password: str
    role: UserRole
    otp_code: str = Field(description="The 6-digit code texted to `phone`")

    @field_validator("phone")
    @classmethod
    def normalize_phone_number(cls, v: str) -> str:
        return normalize_phone(v)

    @field_validator("password")
    @classmethod
    def check_password(cls, v: str) -> str:
        return _check_new_password(v)

    @field_validator("otp_code")
    @classmethod
    def clean_code(cls, v: str) -> str:
        return _clean_otp_code(v)


class LoginRequest(BaseModel):
    """Phone number + password. `identifier` is accepted as the old name of
    `phone`, so app builds from before this change can still log in by phone."""

    phone: str = Field(validation_alias=AliasChoices("phone", "identifier"), max_length=32)
    password: str = Field(min_length=1, max_length=128)
    role: UserRole

    @field_validator("phone")
    @classmethod
    def check_phone(cls, v: str) -> str:
        # Deliberately looser than normalize_phone: accounts created before
        # OTP signup may hold numbers in other shapes.
        v = v.strip()
        if not re.fullmatch(r"\+?[\d\s\-().]+", v) or len(re.sub(r"\D", "", v)) < 7:
            raise ValueError("Enter a valid phone number")
        return v


class PasswordResetOtpRequest(BaseModel):
    """Ask for a password reset code (also used to resend). No account type:
    the number is checked against both."""

    phone: str = Field(min_length=7, max_length=32)

    @field_validator("phone")
    @classmethod
    def normalize(cls, v: str) -> str:
        return normalize_phone(v)


class PasswordResetVerifyRequest(PasswordResetOtpRequest):
    otp_code: str

    @field_validator("otp_code")
    @classmethod
    def clean_code(cls, v: str) -> str:
        return _clean_otp_code(v)


class ResetAccount(BaseModel):
    role: UserRole
    reset_token: str


class PasswordResetVerifyResponse(BaseModel):
    accounts: list[ResetAccount]  # one, or both account types
    expires_in_seconds: int


class PasswordResetRequest(BaseModel):
    reset_token: str = Field(min_length=1, max_length=2048)
    new_password: str

    @field_validator("new_password")
    @classmethod
    def check_password(cls, v: str) -> str:
        return _check_new_password(v)


class MessageResponse(BaseModel):
    message: str


class WalletSummaryOut(BaseModel):
    balance: float
    balance_label: str
    total_topup_label: str
    total_commission_label: str
    commission_rate_label: str
    min_topup: float
    max_topup: float


class WalletTransactionOut(BaseModel):
    id: uuid.UUID
    kind: str
    amount: float
    amount_label: str
    balance_after_label: str
    description: str
    booking_id: uuid.UUID | None
    created_at: datetime


class WalletTopupRequest(BaseModel):
    amount: Decimal = Field(gt=0, max_digits=10, decimal_places=2)


class WalletTopupInitOut(BaseModel):
    id: uuid.UUID
    form_url: str
    fields: dict[str, str]  # signed by the server; the app posts them to eSewa


class WalletTopupOut(BaseModel):
    id: uuid.UUID
    amount_label: str
    status: str
    reference_id: str | None
    created_at: datetime


class AdminWalletOut(BaseModel):
    provider_id: uuid.UUID
    name: str
    phone: str | None
    balance: float
    balance_label: str


class AdminWalletListOut(BaseModel):
    total_commission_label: str
    total_topup_label: str
    total_balance_label: str
    total_owed_label: str
    wallets: list[AdminWalletOut]


class AdminWalletDetailOut(BaseModel):
    name: str
    phone: str | None
    summary: WalletSummaryOut
    transactions: list[WalletTransactionOut]
    topups: list[WalletTopupOut]


class AdminWalletAdjustRequest(BaseModel):
    amount: Decimal = Field(max_digits=10, decimal_places=2)
    reason: str = Field(min_length=3, max_length=300)
    # Chosen by the app for each new adjustment, so a retry is not applied twice.
    request_id: uuid.UUID

    @field_validator("reason")
    @classmethod
    def tidy_reason(cls, v: str) -> str:
        v = v.strip()
        if len(v) < 3:
            raise ValueError("Give a reason for this adjustment")
        return v


class EmailSendRequest(BaseModel):
    email: str = Field(min_length=3, max_length=255)

    @field_validator("email")
    @classmethod
    def check_email(cls, v: str) -> str:
        v = v.strip().lower()
        if not _EMAIL_RE.match(v):
            raise ValueError("Enter a valid email address")
        return v


class EmailSendResponse(BaseModel):
    message: str
    resend_after_seconds: int


class EmailStatusResponse(BaseModel):
    email: str
    verified: bool


class UserOut(BaseModel):
    id: uuid.UUID
    full_name: str
    email: str | None
    phone: str | None
    role: UserRole
    created_at: datetime

    model_config = {"from_attributes": True}


class AuthResponse(BaseModel):
    access_token: str
    token_type: str = "bearer"
    user: UserOut


class CustomerProfileOut(BaseModel):
    id: uuid.UUID
    user_id: uuid.UUID
    name: str
    address: str | None
    latitude: float | None
    longitude: float | None
    profile_picture_url: str | None
    date_of_birth: date | None = None
    gender: str | None = None
    # These two live on the user account rather than the profile row.
    email: str | None = None
    phone: str | None = None

    model_config = {"from_attributes": True}


class CustomerPersonalDetailsRequest(BaseModel):
    """The Edit Profile form. It sends every field, so null clears one."""

    full_name: str = Field(max_length=100)
    email: str | None = Field(default=None, max_length=255)
    date_of_birth: date | None = None
    gender: Literal["male", "female", "other"] | None = None

    @field_validator("full_name")
    @classmethod
    def check_name(cls, v: str) -> str:
        v = " ".join(v.split())
        # Letters and combining marks, so names in Devanagari work too.
        if len(v) < 2 or not all(c in " .'-" or unicodedata.category(c)[0] in "LM" for c in v):
            raise ValueError("Enter a valid name (letters only, at least 2)")
        return v

    @field_validator("email")
    @classmethod
    def check_email(cls, v: str | None) -> str | None:
        v = (v or "").strip().lower()
        if v and not _EMAIL_RE.match(v):
            raise ValueError("Enter a valid email address")
        return v or None

    @field_validator("date_of_birth")
    @classmethod
    def check_date_of_birth(cls, v: date | None) -> date | None:
        # A day's leeway: Nepal is ahead of a server running on UTC.
        if v and not date(1900, 1, 1) <= v <= date.today() + timedelta(days=1):
            raise ValueError("Enter a valid date of birth")
        return v


class ProviderProfileOut(BaseModel):
    id: uuid.UUID
    user_id: uuid.UUID
    name: str
    service_category: str | None
    experience: str | None
    bio: str | None
    date_of_birth: date | None
    city: str
    citizenship_number: str | None
    citizenship_front_url: str | None
    citizenship_back_url: str | None
    alternative_email: str | None
    alternative_phone: str | None
    profile_picture_url: str | None
    verification_status: VerificationStatus
    availability: bool
    emergency_available: bool
    latitude: float | None
    longitude: float | None
    location_updated_at: datetime | None

    model_config = {"from_attributes": True}


class ProviderLocationUpdateRequest(BaseModel):
    latitude: float = Field(ge=-90, le=90)
    longitude: float = Field(ge=-180, le=180)


class EmergencyAvailabilityUpdateRequest(BaseModel):
    """Turn emergency availability on/off in a single call.

    Turning it ON must carry the device's current GPS position, so the flag
    and the location are saved together and the provider can be found by the
    emergency requests straight away. This switch affects emergency
    service only, never normal bookings.
    """

    available: bool
    latitude: float | None = Field(default=None, ge=-90, le=90)
    longitude: float | None = Field(default=None, ge=-180, le=180)

    @model_validator(mode="after")
    def location_is_a_pair(self) -> "EmergencyAvailabilityUpdateRequest":
        if (self.latitude is None) != (self.longitude is None):
            raise ValueError("Send both latitude and longitude, or neither.")
        return self


class AssignedProviderOut(BaseModel):
    """The provider who accepted an emergency request, as shown to that customer."""

    name: str
    phone: str | None = None
    experience: str | None = None
    profile_picture_url: str | None = None
    distance_km: float | None = None


class EmergencyRequestOut(BaseModel):
    id: uuid.UUID
    status: str  # open | accepted | cancelled | expired | unfilled
    service_category: str
    job_title: str | None = None
    minimum_visit_charge: float
    address: str
    problem_description: str
    notes: str | None = None
    seconds_remaining: int
    booking_id: uuid.UUID | None = None
    assigned_provider: AssignedProviderOut | None = None
    providers_notified: int | None = None  # only on the response that creates it


class IncomingEmergencyOut(BaseModel):
    id: uuid.UUID
    customer_name: str
    customer_phone: str | None = None
    notes: str | None = None
    created_at: datetime
    service_category: str
    job_title: str | None = None
    minimum_visit_charge: float
    address: str
    latitude: float | None = None
    longitude: float | None = None
    problem_description: str
    distance_km: float
    seconds_remaining: int


class ProfileUpdateRequest(BaseModel):
    """
    Single flexible update body used for both roles — fields that don't
    apply to the caller's role (e.g. service_category for a customer)
    are simply ignored server-side.
    """

    name: str | None = Field(default=None, min_length=2, max_length=255)
    address: str | None = Field(default=None, max_length=500)
    latitude: float | None = Field(default=None, ge=-90, le=90)
    longitude: float | None = Field(default=None, ge=-180, le=180)
    service_category: str | None = Field(default=None, max_length=100)
    experience: str | None = Field(default=None, max_length=50)
    bio: str | None = Field(default=None, max_length=500)
    availability: bool | None = None

    # Personal info — provider only. City is not settable here: the app
    # currently only serves DEFAULT_CITY (see app.constants), so it's
    # fixed server-side rather than accepted from the client.
    date_of_birth: date | None = None
    citizenship_number: str | None = Field(default=None, max_length=50)

    # Alternative contact details — provider only.
    alternative_email: str | None = Field(default=None, max_length=255)
    alternative_phone: str | None = Field(default=None, max_length=20)

    @field_validator("experience")
    @classmethod
    def validate_experience(cls, v: str | None) -> str | None:
        if v is None:
            return v
        if v not in EXPERIENCE_RANGES:
            raise ValueError(f"Experience must be one of: {', '.join(EXPERIENCE_RANGES)}")
        return v

    @field_validator("date_of_birth")
    @classmethod
    def validate_date_of_birth(cls, v: date | None) -> date | None:
        if v is None:
            return v
        today = datetime.now(timezone.utc).date()
        if v > today:
            raise ValueError("Date of birth cannot be in the future")
        age_years = (today - v).days // 365
        if age_years < _MIN_PROVIDER_AGE_YEARS:
            raise ValueError(f"Provider must be at least {_MIN_PROVIDER_AGE_YEARS} years old")
        return v

    @field_validator("alternative_email")
    @classmethod
    def validate_alternative_email(cls, v: str | None) -> str | None:
        if v is None:
            return v
        v = v.strip().lower()
        if not v:
            return None
        if not _EMAIL_RE.match(v):
            raise ValueError("Enter a valid email address")
        return v

    @field_validator("alternative_phone")
    @classmethod
    def validate_alternative_phone(cls, v: str | None) -> str | None:
        if v is None:
            return v
        v = v.strip()
        if not v:
            return None
        digits_only = re.sub(r"[^0-9]", "", v)
        if len(digits_only) < 7:
            raise ValueError("Enter a valid alternative phone number")
        return v


class ProfileOptionsOut(BaseModel):
    """Dropdown option lists for the provider verification form."""

    service_categories: list[str]
    experience_ranges: list[str]
    default_city: str = DEFAULT_CITY


class WorkingDayRequest(BaseModel):
    """One working day: which weekday, and from when to when (Nepal time)."""

    day_of_week: int = Field(ge=0, le=6, description="0 = Monday ... 6 = Sunday")
    start_time: time
    end_time: time

    @field_validator("start_time", "end_time")
    @classmethod
    def to_whole_minutes(cls, v: time) -> time:
        # The app picks times to the minute; dropping anything finer keeps
        # what is stored identical to what is displayed.
        return v.replace(second=0, microsecond=0, tzinfo=None)

    @model_validator(mode="after")
    def ends_after_it_starts(self) -> "WorkingDayRequest":
        if self.end_time <= self.start_time:
            raise ValueError("Each working day must end after it starts.")
        return self


class WorkingScheduleUpdateRequest(BaseModel):
    """
    The provider's whole weekly schedule, replacing the previous one. List
    only the days they work: a day that isn't listed is a day off. At least
    one day is required — to stop receiving bookings, switch to Unavailable
    instead (an empty schedule would otherwise look like "no schedule set",
    which means no restriction at all).
    """

    days: list[WorkingDayRequest] = Field(min_length=1, max_length=7)

    @model_validator(mode="after")
    def each_day_once(self) -> "WorkingScheduleUpdateRequest":
        weekdays = [day.day_of_week for day in self.days]
        if len(set(weekdays)) != len(weekdays):
            raise ValueError("Each day of the week can only be listed once.")
        return self


class WorkingDayOut(BaseModel):
    day_of_week: int
    start_time: time
    end_time: time

    model_config = {"from_attributes": True}

    @field_serializer("start_time", "end_time")
    def _as_hh_mm(self, v: time) -> str:
        return v.strftime("%H:%M")


class WorkingScheduleOut(BaseModel):
    # False until the provider saves a schedule; until then they are not
    # restricted by working hours (days is empty).
    is_configured: bool
    days: list[WorkingDayOut]
    working_hours_label: str | None = None


class SlotAvailabilityOut(BaseModel):
    """Whether a booking could be placed for a service/provider at a time."""

    available: bool
    # Customer-facing reason when it isn't available.
    message: str | None = None


def _clean_address(v: str) -> str:
    # min_length alone would let "   " (whitespace only) through.
    v = v.strip()
    if len(v) < 3:
        raise ValueError("Address is required.")
    return v


def _clean_problem(v: str) -> str:
    v = v.strip()
    if len(v) < 10:
        raise ValueError("Please describe the problem in at least 10 characters.")
    return v


class BookingCreateRequest(BaseModel):
    """
    Mandatory fields: service_category, address (+ coordinates),
    preferred_date, and problem_description. notes is the only optional
    field — see each field's validator below for what "filled with valid
    information" means for it (non-blank after stripping whitespace, not
    just non-null).

    Customers book a *service* and the server assigns a suitable provider
    itself (see bookings.py). Emergencies do not come through here; see
    EmergencyRequestCreate.
    """

    # Which service is being booked. Must be one of SERVICE_CATEGORIES —
    # it's what the server matches a provider on, and what the booking's
    # rating is later attributed to.
    service_category: str = Field(min_length=1, max_length=100)
    # Which specific job under that category is being booked (e.g. "Fan
    # Installation" under "Electrical"). Optional, because a category with
    # no jobs listed for it books straight through at category level.
    #
    # Note there is deliberately no `price` field: the client displays the
    # price but never sends it. The server looks the job's price up in the
    # catalogue itself (app.constants.SERVICE_JOBS), so a customer can't
    # book a Rs. 3,500 termite treatment for Rs. 5 by editing the request.
    job_title: str | None = Field(default=None, max_length=150)
    # No longer supported. Kept so an out-of-date app gets a clear error
    # instead of being silently assigned a different provider.
    provider_id: uuid.UUID | None = None
    address: str = Field(min_length=3, max_length=500)
    # Required, not optional: the client always sends these together with
    # the address (they come from the same map picker), so a booking with
    # an address but no coordinates means a broken/incomplete request,
    # not a legitimate one.
    latitude: float = Field(ge=-90, le=90)
    longitude: float = Field(ge=-180, le=180)
    # Required: the customer must commit to a specific date and time up
    # front rather than leaving the provider to guess. No default — a
    # missing value is a 422, not a booking with no schedule.
    preferred_date: datetime
    # Required: a booking must say what the problem actually is. min_length
    # here only rejects the empty string outright; the real "is this
    # meaningful" check (whitespace-only, too short to be useful) happens
    # in the validator below, same pattern as `address`.
    problem_description: str = Field(min_length=1, max_length=1000)
    # The only optional field — anything extra the customer wants to add
    # on top of the required problem description.
    notes: str | None = Field(default=None, max_length=1000)

    @field_validator("service_category")
    @classmethod
    def service_category_must_be_known(cls, v: str) -> str:
        v = v.strip()
        if v not in SERVICE_CATEGORIES:
            raise ValueError("Please choose a valid service.")
        return v

    _clean_address = field_validator("address")(_clean_address)

    @field_validator("preferred_date")
    @classmethod
    def normalize_preferred_date(cls, v: datetime) -> datetime:
        # The app sends the customer's Nepal time with an explicit +05:45
        # offset. A value with no offset (older app builds) is taken to be
        # Nepal time too, never the server's or database's timezone. It is
        # stored as UTC so the instant is unambiguous in PostgreSQL.
        return to_utc(v)

    _clean_problem = field_validator("problem_description")(_clean_problem)

    @field_validator("job_title")
    @classmethod
    def normalize_job_title(cls, v: str | None) -> str | None:
        if v is None:
            return None
        v = v.strip()
        return v or None

    @model_validator(mode="after")
    def job_must_belong_to_service(self) -> "BookingCreateRequest":
        # Needs both fields, hence a model validator rather than a field one.
        # Rejecting an unknown job outright (instead of quietly dropping it)
        # keeps a booking from being created with no price when the client
        # and server catalogues have drifted apart — better a clear error
        # than a silently unpriced job.
        if self.job_title is None:
            return self
        job = find_service_job(self.service_category, self.job_title)
        if job is None:
            raise ValueError(
                f"'{self.job_title}' is not a job offered under {self.service_category}."
            )
        # Store the catalogue's own spelling, so every booking of the same
        # job groups together regardless of how the client cased it.
        object.__setattr__(self, "job_title", job.name)
        return self


class ExtraChargeUpdateRequest(BaseModel):
    extra_charges: float = Field(ge=0, le=1000000)
    note: str | None = Field(default=None, max_length=500)


class EsewaVerifyRequest(BaseModel):
    data: str = Field(min_length=1)


class EsewaPaymentInitOut(BaseModel):
    booking_id: uuid.UUID
    transaction_uuid: str
    amount: float
    extra_charges: float
    total_amount: float
    form_url: str
    fields: dict[str, str]


class BookingStatusUpdateRequest(BaseModel):
    status: BookingStatus
    # Why, when the change is a cancellation (required by the server then,
    # with a readable error) or a decline (optional). Kept in the booking's
    # history and shown to the other party.
    reason: str | None = Field(default=None, max_length=500)


class BookingLocationUpdateRequest(BaseModel):
    """
    A single live-location sample the provider's device pushes while en
    route. Sent frequently (every few seconds) while the booking is
    'on_the_way' / 'arrived', so this is deliberately the smallest
    possible payload rather than the full booking.
    """

    latitude: float = Field(ge=-90, le=90)
    longitude: float = Field(ge=-180, le=180)


class CancellationRequestCreate(BaseModel):
    """A provider asking to cancel a booking; the customer decides."""

    reason: str = Field(max_length=500)


class RescheduleRequestCreate(BaseModel):
    """A customer asking for a different date and time; the provider decides."""

    proposed_date: datetime
    reason: str | None = Field(default=None, max_length=500)

    @field_validator("proposed_date")
    @classmethod
    def normalize_proposed_date(cls, v: datetime) -> datetime:
        # Same rule as preferred_date when booking: no offset means Nepal time.
        return to_utc(v)


class ChangeRequestResponse(BaseModel):
    """The other party's answer to a pending reschedule / cancellation request."""

    action: Literal["approve", "reject"]
    note: str | None = Field(default=None, max_length=500)


class ChangeRequestOut(BaseModel):
    id: uuid.UUID
    kind: str  # "reschedule" | "cancellation"
    requested_by_role: str  # "customer" | "provider"
    reason: str | None = None
    proposed_date: datetime | None = None
    original_date: datetime | None = None
    status: str  # "pending" | "approved" | "rejected" | "withdrawn"
    response_note: str | None = None
    created_at: datetime
    responded_at: datetime | None = None

    model_config = {"from_attributes": True}

    @field_serializer("proposed_date", "original_date")
    def _in_nepal_time(self, v: datetime | None) -> datetime | None:
        return to_nepal(v) if v is not None else None


class BookingHistoryOut(BaseModel):
    """One entry in a booking's history. Only the actor's role is shown, never who they are."""

    id: uuid.UUID
    event: str
    from_status: str | None = None
    to_status: str | None = None
    actor_role: str  # "customer" | "provider" | "system"
    note: str | None = None
    from_date: datetime | None = None
    to_date: datetime | None = None
    created_at: datetime

    model_config = {"from_attributes": True}

    @field_serializer("from_date", "to_date")
    def _in_nepal_time(self, v: datetime | None) -> datetime | None:
        return to_nepal(v) if v is not None else None


class BookingOut(BaseModel):
    id: uuid.UUID
    customer_id: uuid.UUID
    customer_name: str
    customer_phone: str | None
    service_category: str | None
    # The specific job booked and what it was priced at. All three are None
    # for a category-level booking, and for any booking made before service
    # pricing existed. price_label is derived, not stored — it's the
    # display string for price + price_type (e.g. "From Rs. 2,500").
    job_title: str | None = None
    price: float | None = None
    price_type: PriceType | None = None
    price_label: str | None = None
    extra_charges: float = 0
    extra_charge_note: str | None = None
    total_amount: float | None = None
    payment_status: str = "unpaid"
    payment_reference: str | None = None
    payment_method: str | None = None  # "esewa" | "cash" once paid
    address: str
    latitude: float | None
    longitude: float | None
    # Optional here (unlike on BookingCreateRequest) purely for backward
    # compatibility with any booking row that predates this field.
    problem_description: str | None
    notes: str | None
    preferred_date: datetime | None
    status: BookingStatus
    created_at: datetime
    updated_at: datetime

    # The provider's live position while navigating to the customer.
    # Present only while status is 'on_the_way' / 'arrived'; null before
    # the provider sets out and again once the job reaches a terminal
    # status (see update_booking_status / update_booking_location in
    # routers/bookings.py, which set and clear these together).
    provider_latitude: float | None = None
    provider_longitude: float | None = None
    provider_location_updated_at: datetime | None = None

    # Present only once the customer has rated this booking (a rating of
    # the overall service, not of a provider). Kept inline
    # here (rather than a separate "did I rate this?" endpoint) so the
    # booking list can show/hide the "Rate" button with no extra request.
    rating_stars: int | None = None
    rating_comment: str | None = None
    rated_at: datetime | None = None

    # Set once the booking is cancelled: why, by whom ("customer" or
    # "provider") and when.
    cancellation_reason: str | None = None
    cancelled_by: str | None = None
    cancelled_at: datetime | None = None
    # The reschedule / cancellation request waiting for an answer, if any.
    pending_request: ChangeRequestOut | None = None
    # Only for a booking that began as an emergency request. Normal bookings
    # still never reveal who was assigned.
    emergency_provider: AssignedProviderOut | None = None
    is_emergency: bool = False

    model_config = {"from_attributes": True}

    @field_serializer("preferred_date")
    def _preferred_date_in_nepal_time(self, v: datetime | None) -> datetime | None:
        # Always emit the scheduled time with an explicit Nepal (+05:45)
        # offset, whatever timezone the database session returned it in, so
        # customer and provider screens read the same date and time.
        return to_nepal(v) if v is not None else None


class RatingCreateRequest(BaseModel):
    stars: int = Field(ge=1, le=5)
    comment: str | None = Field(default=None, max_length=1000)


class ServiceRatingOut(BaseModel):
    """
    A service's overall rating: the average of every customer rating left
    on completed bookings of that service. rating is 0.0 and reviews_count
    is 0 for a service nobody has rated yet.
    """

    service_category: str
    rating: float
    reviews_count: int


class ServiceJobOut(BaseModel):
    """
    One specific, bookable job under a service category, with its price.

    price_label is what the app actually renders ("Rs. 500", or
    "From Rs. 2,500" for starting-from pricing); price and price_type are
    sent alongside it so the client can sort, filter, or format differently
    without having to parse the label back apart.
    """

    name: str
    description: str
    price: float
    price_type: PriceType
    price_label: str


class ServiceCatalogEntryOut(BaseModel):
    """A service category with its priced jobs and its overall rating."""

    service_category: str
    rating: float
    reviews_count: int
    jobs: list[ServiceJobOut]


# ---------------------------------------------------------------------------
# Admin Dashboard
# ---------------------------------------------------------------------------


class AdminLoginRequest(BaseModel):
    email: str = Field(min_length=3, max_length=255)
    password: str = Field(min_length=1, max_length=128)

    @field_validator("email")
    @classmethod
    def normalize_email(cls, v: str) -> str:
        return v.strip().lower()


class AdminOut(BaseModel):
    id: uuid.UUID
    email: str
    created_at: datetime

    model_config = {"from_attributes": True}


class AdminAuthResponse(BaseModel):
    access_token: str
    token_type: str = "bearer"
    admin: AdminOut


class AdminStatsOut(BaseModel):
    """Counts for the dashboard's top-level overview cards."""

    total_customers: int
    total_providers: int
    pending_verifications: int
    verified_providers: int
    rejected_providers: int
    total_bookings: int


class AdminCustomerOut(BaseModel):
    """One row in the admin's customer list."""

    id: uuid.UUID
    full_name: str
    email: str | None
    phone: str | None
    created_at: datetime
    address: str | None
    profile_picture_url: str | None
    total_bookings: int


class AdminProviderOut(BaseModel):
    """One row in the admin's provider list."""

    id: uuid.UUID
    full_name: str
    email: str | None
    phone: str | None
    created_at: datetime
    service_category: str | None
    experience: str | None
    city: str
    verification_status: VerificationStatus
    # True once the provider has completed the "Complete your profile"
    # verification form (personal info + both citizenship documents).
    # verification_status alone can't tell this: it starts out 'pending'
    # for every new provider, submitted or not.
    verification_form_submitted: bool
    availability: bool
    profile_picture_url: str | None
    total_bookings: int


class AdminProviderDetailOut(BaseModel):
    """
    The full profile shown on the admin's provider review page — everything
    AdminProviderOut has, plus the personal/contact details and the
    verification documents an admin needs to actually review before
    verifying or rejecting the account.
    """

    id: uuid.UUID
    full_name: str
    email: str | None
    phone: str | None
    created_at: datetime
    service_category: str | None
    experience: str | None
    bio: str | None
    date_of_birth: date | None
    city: str
    citizenship_number: str | None
    citizenship_front_url: str | None
    citizenship_back_url: str | None
    alternative_email: str | None
    alternative_phone: str | None
    profile_picture_url: str | None
    verification_status: VerificationStatus
    verification_form_submitted: bool
    availability: bool
    total_bookings: int
    completed_bookings: int


class AdminVerificationUpdateRequest(BaseModel):
    """
    Deliberately only allows 'verified' or 'rejected' — an admin *decides*
    a submitted profile one way or the other; there's no admin action that
    puts a provider back to 'pending' (that only happens naturally, when
    the provider re-uploads a document — see upload_citizenship_documents
    in routers/profile.py).
    """

    status: VerificationStatus

    @field_validator("status")
    @classmethod
    def must_be_a_decision(cls, v: VerificationStatus) -> VerificationStatus:
        if v not in (VerificationStatus.verified, VerificationStatus.rejected):
            raise ValueError("status must be 'verified' or 'rejected'")
        return v


class NotificationOut(BaseModel):
    id: uuid.UUID
    booking_id: uuid.UUID | None
    title: str
    message: str
    is_read: bool
    created_at: datetime

    model_config = {"from_attributes": True}


class UnreadCountOut(BaseModel):
    unread_count: int


class EarningsSummaryOut(BaseModel):
    """A provider's earnings, totalled by the database from the earnings ledger."""

    total_earnings: float
    # The same amount, formatted by the server (e.g. "Rs. 1,600") so the app
    # displays it without doing any money arithmetic of its own.
    total_earnings_label: str
    paid_jobs_count: int
    online_earnings: float
    cash_earnings: float

class EarningTransactionOut(BaseModel):
    """One credited job in the provider's recent-earnings list."""

    id: uuid.UUID
    service_name: str
    earned_at: datetime
    # Money is formatted by the server (e.g. "Rs. 1,600") so the app does no
    # money arithmetic of its own.
    amount_paid_label: str
    platform_fee_label: str
    net_earning_label: str
    payment_status: str
    payment_method: str | None = None

    @field_serializer("earned_at")
    def _earned_at_in_nepal_time(self, v: datetime) -> datetime:
        return to_nepal(v)


class EarningsDetailsOut(BaseModel):
    """What the provider's Earnings screen displays."""

    total_earnings_label: str
    platform_commission_label: str
    commission_rate_label: str
    # Net of platform commission, for the current Nepal-time day / week
    # (Monday start) / month.
    today_label: str
    week_label: str
    month_label: str
    recent: list[EarningTransactionOut]

class EmergencyRequestCreate(BaseModel):
    """An emergency is for "now" and has no chosen provider, so neither is sent."""

    service_category: str = Field(min_length=1, max_length=100)
    job_title: str | None = Field(default=None, max_length=150)
    address: str = Field(min_length=3, max_length=500)
    latitude: float = Field(ge=-90, le=90)
    longitude: float = Field(ge=-180, le=180)
    problem_description: str = Field(max_length=1000)
    notes: str | None = Field(default=None, max_length=1000)

    _clean_address = field_validator("address")(_clean_address)
    _clean_problem = field_validator("problem_description")(_clean_problem)

    @model_validator(mode="after")
    def job_must_belong_to_service(self) -> "EmergencyRequestCreate":
        self.job_title = (self.job_title or "").strip() or None
        if self.job_title and find_service_job(self.service_category, self.job_title) is None:
            raise ValueError(f"'{self.job_title}' is not a job offered under {self.service_category}.")
        return self


class AdminPriceUpdateRequest(BaseModel):
    service_category: str | None = None
    job_name: str | None = None
    price: int = Field(gt=0, le=1_000_000)

class SupportReportCreate(BaseModel):
    category: Literal["booking", "payment", "account", "app", "other"]
    message: str = Field(max_length=1000)

    @field_validator("message")
    @classmethod
    def check_message(cls, v: str) -> str:
        v = v.strip()
        if len(v) < 10:
            raise ValueError("Please describe the problem in at least 10 characters")
        return v


class SupportReportOut(BaseModel):
    id: uuid.UUID
    category: str
    message: str
    status: str
    created_at: datetime

    model_config = {"from_attributes": True}


class AdminSupportReportOut(SupportReportOut):
    user_name: str
    user_phone: str | None
    user_role: UserRole


class SupportReportStatusUpdate(BaseModel):
    status: Literal["open", "resolved"]