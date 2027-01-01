"""
Provider availability: can this provider take a booking at this time?

Before anything about a provider: a booking can only be made for a time
inside the service's booking hours (BOOKING_HOURS_START to BOOKING_HOURS_END,
Nepal time) — see booking_hours_error. A time outside them is refused for
everyone, so it is never reported as "available".

Then a provider can be booked for a requested time only if ALL of these hold:

  1. their Available/Unavailable switch is on (ProviderProfile.availability),
  2. the time falls inside their working days and hours — when they have set
     any (ProviderSchedule). A provider who has not set a schedule is not
     restricted by hours, which is how it behaved before this feature, and
  3. none of their open bookings overlaps it (a booking occupies
     BOOKING_DURATION from its start).

This is the single place those rules live. The same two SQL conditions are
used to choose who a booking is assigned to (routers/bookings.py), to list
and filter providers for customers (app/emergency.py), and to label a
provider as available / off hours / booked, so what a customer is shown and
what the server finally allows can't drift apart.
"""

import uuid
from datetime import datetime, time, timezone

from sqlalchemy import exists, or_
from sqlalchemy.orm import Session

from app.constants import BOOKING_DURATION, BOOKING_HOURS_END, BOOKING_HOURS_START
from app.models import Booking, BookingStatus, ProviderProfile, ProviderSchedule
from app.timeutils import to_nepal

# A booking blocks its time slot until it reaches a terminal status
# (completed / rejected / cancelled). A *pending* request blocks it too: it
# is assigned to this provider and nobody else can pick it up, so letting a
# second customer into the same slot would leave one of the two jobs
# impossible to do. If the provider declines, the slot is free again.
OPEN_BOOKING_STATUSES = (
    BookingStatus.pending,
    BookingStatus.accepted,
    BookingStatus.on_the_way,
    BookingStatus.arrived,
)

# Why a provider can't take a booking at a given time.
AVAILABLE = "available"
UNAVAILABLE = "unavailable"  # their Available/Unavailable switch is off
OFF_HOURS = "off_hours"  # outside their working days/hours
BOOKED = "booked"  # overlaps one of their open bookings

# What a customer is told when a specific provider can't be booked.
_UNAVAILABLE_MESSAGES = {
    UNAVAILABLE: "This provider is currently unavailable.",
    OFF_HOURS: "This provider doesn't work at the time you chose. Please pick a time within their working hours.",
    BOOKED: "This provider is already booked around that time. Please choose a different time.",
}

# day_of_week is Python's weekday() (0 = Monday ... 6 = Sunday). For display
# the week starts on Sunday, as it does in Nepal, so that a Sunday-to-Friday
# schedule reads as one range ("Sun–Fri").
_DISPLAY_DAY_ORDER = (6, 0, 1, 2, 3, 4, 5)
_DAY_ABBREVIATIONS = {0: "Mon", 1: "Tue", 2: "Wed", 3: "Thu", 4: "Fri", 5: "Sat", 6: "Sun"}


def booking_hours_error(when: datetime) -> str | None:
    """
    A customer-facing message if `when` is outside the hours bookings can be
    made for, otherwise None. `when` is a timezone-aware instant; the hours
    are read in Nepal time, to the minute.
    """
    local = to_nepal(when).time().replace(second=0, microsecond=0)
    if BOOKING_HOURS_START <= local <= BOOKING_HOURS_END:
        return None
    return (
        f"Bookings can only be made between {_format_time(BOOKING_HOURS_START)} and "
        f"{_format_time(BOOKING_HOURS_END)}. Please choose a time within these hours."
    )


def unavailable_message(status: str) -> str:
    """Customer-facing reason for a status other than AVAILABLE."""
    return _UNAVAILABLE_MESSAGES.get(status, "This provider can't be booked at that time.")


def now_utc() -> datetime:
    return datetime.now(timezone.utc)


def within_schedule_clause(when: datetime):
    """
    SQL condition on ProviderProfile: `when` is inside the provider's working
    hours, or they have no schedule at all. `when` is a timezone-aware
    instant; the schedule is read in Nepal time.
    """
    local = to_nepal(when)
    has_schedule = exists().where(ProviderSchedule.provider_id == ProviderProfile.user_id)
    works_then = exists().where(
        ProviderSchedule.provider_id == ProviderProfile.user_id,
        ProviderSchedule.day_of_week == local.weekday(),
        ProviderSchedule.start_time <= local.time(),
        ProviderSchedule.end_time > local.time(),
    )
    return or_(~has_schedule, works_then)


def no_conflict_clause(when: datetime, exclude_booking_id: uuid.UUID | None = None):
    """
    SQL condition on ProviderProfile: no open booking of theirs overlaps a
    new job starting at `when`. Two jobs overlap when their start times are
    less than BOOKING_DURATION apart, so back-to-back jobs are fine.
    `exclude_booking_id` leaves one booking out — the one being moved to
    `when`, which can't clash with itself.
    """
    conditions = [
        Booking.provider_id == ProviderProfile.user_id,
        Booking.status.in_(OPEN_BOOKING_STATUSES),
        Booking.preferred_date > when - BOOKING_DURATION,
        Booking.preferred_date < when + BOOKING_DURATION,
    ]
    if exclude_booking_id is not None:
        conditions.append(Booking.id != exclude_booking_id)
    return ~exists().where(*conditions)


def availability_statuses(
    db: Session,
    profiles: list[ProviderProfile],
    when: datetime,
    *,
    exclude_booking_id: uuid.UUID | None = None,
    ignore_switch: bool = False,
) -> dict[uuid.UUID, str]:
    """
    AVAILABLE / UNAVAILABLE / OFF_HOURS / BOOKED for each profile at `when`,
    keyed by user id. Two queries however many profiles there are.

    Moving a booking someone already holds to a new time passes
    `exclude_booking_id` (it can't clash with itself) and `ignore_switch`
    (the Available/Unavailable switch is about taking *new* bookings, and
    never affects ones a provider already has).
    """
    ids = [profile.user_id for profile in profiles]
    if not ids:
        return {}

    def matching(clause) -> set[uuid.UUID]:
        rows = db.query(ProviderProfile.user_id).filter(ProviderProfile.user_id.in_(ids), clause).all()
        return {user_id for (user_id,) in rows}

    in_hours = matching(within_schedule_clause(when))
    free = matching(no_conflict_clause(when, exclude_booking_id))

    statuses = {}
    for profile in profiles:
        if not profile.availability and not ignore_switch:
            statuses[profile.user_id] = UNAVAILABLE
        elif profile.user_id not in in_hours:
            statuses[profile.user_id] = OFF_HOURS
        elif profile.user_id not in free:
            statuses[profile.user_id] = BOOKED
        else:
            statuses[profile.user_id] = AVAILABLE
    return statuses


def get_schedule(db: Session, provider_id: uuid.UUID) -> list[ProviderSchedule]:
    """A provider's working days, in display order (Sunday first)."""
    rows = db.query(ProviderSchedule).filter(ProviderSchedule.provider_id == provider_id).all()
    return sorted(rows, key=lambda row: _DISPLAY_DAY_ORDER.index(row.day_of_week))


def _format_time(value: time) -> str:
    return value.strftime("%I:%M %p").lstrip("0")


def format_working_hours(rows: list[ProviderSchedule]) -> str | None:
    """
    Compact label for a schedule, e.g. "Sun–Fri 8:00 AM – 5:00 PM", or
    "Sun–Thu 9:00 AM – 5:00 PM, Fri 9:00 AM – 1:00 PM" when hours differ.
    None when no schedule has been set. Formatted here, like money, so the
    app only displays it.
    """
    if not rows:
        return None
    hours_by_day = {row.day_of_week: (row.start_time, row.end_time) for row in rows}

    # Runs of consecutive days that share the same hours: [first, last, hours]
    # as positions in the display order. A day off ends a run.
    runs: list[list] = []
    for position, day in enumerate(_DISPLAY_DAY_ORDER):
        hours = hours_by_day.get(day)
        if hours is None:
            continue
        if runs and runs[-1][1] == position - 1 and runs[-1][2] == hours:
            runs[-1][1] = position
        else:
            runs.append([position, position, hours])

    parts = []
    for first, last, (start, end) in runs:
        first_day = _DAY_ABBREVIATIONS[_DISPLAY_DAY_ORDER[first]]
        last_day = _DAY_ABBREVIATIONS[_DISPLAY_DAY_ORDER[last]]
        days = first_day if first == last else f"{first_day}–{last_day}"
        parts.append(f"{days} {_format_time(start)} – {_format_time(end)}")
    return ", ".join(parts)