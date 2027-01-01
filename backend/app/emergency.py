import math
from datetime import datetime, timedelta, timezone

from sqlalchemy import exists, func
from sqlalchemy.orm import Session

from app.availability import AVAILABLE, BOOKED, UNAVAILABLE, no_conflict_clause, now_utc
from app.constants import EMERGENCY_SERVICE_CATEGORIES
from app.models import Booking, BookingStatus, ProviderProfile, User, UserRole, VerificationStatus

# How far from the customer a provider may be and still be offered.
EMERGENCY_SEARCH_RADIUS_KM = 10.0

# How recent a provider's last location report must be. The provider app
# reports every 30 seconds while it is in the foreground, but mobile OSes
# pause timers when the screen locks or the app is backgrounded, so 10
# minutes tolerates a short pocket/lock-screen gap while still hiding a
# provider whose app has really been closed.
LOCATION_MAX_AGE = timedelta(minutes=10)

# A provider who is travelling to / working a job right now cannot take a new
# one. Deliberately narrow: a job merely *accepted* for later (tomorrow, say)
# or a request still pending does not make someone unavailable.
_IN_PROGRESS_STATUSES = (BookingStatus.on_the_way, BookingStatus.arrived)


def canonical_emergency_category(value: str) -> str | None:
    """Match an emergency category ignoring case/whitespace; None if it isn't one."""
    wanted = value.strip().lower()
    for category in EMERGENCY_SERVICE_CATEGORIES:
        if category.lower() == wanted:
            return category
    return None


def distance_km(lat1: float, lon1: float, lat2: float, lon2: float) -> float:
    """Great-circle distance using the Haversine formula."""
    radius = 6371.0
    phi1, phi2 = math.radians(lat1), math.radians(lat2)
    dphi = math.radians(lat2 - lat1)
    dlambda = math.radians(lon2 - lon1)
    a = math.sin(dphi / 2) ** 2 + math.cos(phi1) * math.cos(phi2) * math.sin(dlambda / 2) ** 2
    # max() guards against a tiny floating-point overshoot above 1.0.
    return radius * 2 * math.atan2(math.sqrt(a), math.sqrt(max(0.0, 1 - a)))


def _available_profiles(db: Session, category: str):
    """Profiles that are verified, available, emergency-available, recently located and not mid-job."""
    now = datetime.now(timezone.utc)
    return db.query(ProviderProfile).filter(
        # Compared case/whitespace-insensitively so a stored value like
        # "electrical " can never silently drop a provider out of the list.
        func.lower(func.trim(ProviderProfile.service_category)) == category.lower(),
        ProviderProfile.verification_status == VerificationStatus.verified,
        ProviderProfile.availability.is_(True),
        ProviderProfile.emergency_available.is_(True),
        ProviderProfile.latitude.isnot(None),
        ProviderProfile.longitude.isnot(None),
        ProviderProfile.location_updated_at.isnot(None),
        ProviderProfile.location_updated_at >= now - LOCATION_MAX_AGE,
        # NOT EXISTS rather than NOT IN (...): NOT IN returns no rows at all
        # if the subquery ever yields a NULL, which would hide every provider.
        ~exists().where(
            Booking.provider_id == ProviderProfile.user_id,
            Booking.status.in_(_IN_PROGRESS_STATUSES),
        ),
    )


def emergency_provider_is_available(db: Session, profile: ProviderProfile, when: datetime) -> bool:
    """24/7 emergency eligibility: ignore normal schedule, but honor availability and job conflicts."""
    if not profile.availability:
        return False
    busy = (
        db.query(ProviderProfile.user_id)
        .filter(
            ProviderProfile.user_id == profile.user_id,
            ~no_conflict_clause(when),
        )
        .first()
    )
    return busy is None


def find_nearby_providers(
    db: Session,
    category: str,
    latitude: float,
    longitude: float,
    when: datetime | None = None,
    only_available: bool = False,
) -> list[tuple[ProviderProfile, float, str]]:
    """
    Eligible providers within the search radius, nearest first, as
    (profile, km, availability status at `when`) — `when` defaults to now.
    With only_available, providers who are off hours or already booked at
    that time are left out.
    """
    nearby = []
    for profile in _available_profiles(db, category).all():
        km = distance_km(latitude, longitude, profile.latitude, profile.longitude)
        if km <= EMERGENCY_SEARCH_RADIUS_KM:
            nearby.append((profile, km))

    # Emergency service is 24/7: do not apply ProviderSchedule here.
    # Keep the provider's main availability switch and prevent overlapping jobs.
    provider_ids = [profile.user_id for profile, _ in nearby]
    busy_ids = set()
    if provider_ids:
        rows = (
            db.query(ProviderProfile.user_id)
            .filter(ProviderProfile.user_id.in_(provider_ids), ~no_conflict_clause(when or now_utc()))
            .all()
        )
        busy_ids = {user_id for (user_id,) in rows}

    statuses = {}
    for profile, _ in nearby:
        if not profile.availability:
            statuses[profile.user_id] = UNAVAILABLE
        elif profile.user_id in busy_ids:
            statuses[profile.user_id] = BOOKED
        else:
            statuses[profile.user_id] = AVAILABLE

    result = [(profile, km, statuses[profile.user_id]) for profile, km in nearby]
    if only_available:
        result = [entry for entry in result if entry[2] == AVAILABLE]
    result.sort(key=lambda entry: entry[1])
    return result


def get_nearby_provider(
    db: Session, provider_id, category: str, latitude: float, longitude: float
) -> User | None:
    """
    The provider's user account if — right now — they still qualify to be
    booked for `category` at this location, else None.

    Used when a booking is created with a chosen provider: the list the
    customer picked from may be minutes old.
    """
    profile = (
        _available_profiles(db, category)
        .filter(ProviderProfile.user_id == provider_id)
        .first()
    )
    if profile is None:
        return None
    if distance_km(latitude, longitude, profile.latitude, profile.longitude) > EMERGENCY_SEARCH_RADIUS_KM:
        return None
    return db.query(User).filter(User.id == provider_id, User.role == UserRole.provider).first()