"""Emergency requests. The rules live in app/emergency_requests.py."""

import uuid
from datetime import datetime, timezone

from fastapi import APIRouter, Depends, HTTPException, status
from sqlalchemy.orm import Session

from app import emergency_requests
from app.constants import EMERGENCY_SERVICE_CATEGORIES
from app.database import get_db
from app.pricing import emergency_charge
from app.deps import get_current_user
from app.emergency import canonical_emergency_category
from app.models import Booking, BookingStatus, EmergencyRequest, User, UserRole
from app.schemas import (
    EmergencyRequestCreate,
    EmergencyRequestOut,
    IncomingEmergencyOut,
)

router = APIRouter(prefix="/api/emergency", tags=["emergency"])


def _require(user: User, role: UserRole) -> None:
    if user.role != role:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail=f"Only {role.value} accounts can do this.",
        )


def _seconds_left(request: EmergencyRequest) -> int:
    # Sent instead of relying on the phone's clock.
    return max(0, int((request.expires_at - datetime.now(timezone.utc)).total_seconds()))


def _effective_status(db: Session, request: EmergencyRequest) -> str:
    """Expose completion of the linked booking to the emergency-request UI."""
    if request.status == "accepted" and request.booking_id:
        booking = db.get(Booking, request.booking_id)
        if booking is not None and booking.status == BookingStatus.completed:
            return "completed"
    return request.status


def _out(db: Session, request: EmergencyRequest, providers_notified: int | None = None) -> EmergencyRequestOut:
    return EmergencyRequestOut(
        id=request.id,
        status=_effective_status(db, request),
        service_category=request.service_category,
        job_title=request.job_title,
        minimum_visit_charge=float(request.price or 0),
        address=request.address,
        problem_description=request.problem_description,
        notes=request.notes,
        seconds_remaining=_seconds_left(request),
        booking_id=request.booking_id,
        assigned_provider=request.assigned_provider,
        providers_notified=providers_notified,
    )


@router.get("/minimum-visit-charge")
def get_minimum_visit_charge(db: Session = Depends(get_db)):
    """Public display value for the emergency request form."""
    return {"minimum_visit_charge": float(emergency_charge(db))}


@router.post("/requests", response_model=EmergencyRequestOut, status_code=status.HTTP_201_CREATED)
def create_request(
    payload: EmergencyRequestCreate,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    _require(current_user, UserRole.customer)
    category = canonical_emergency_category(payload.service_category)
    if category is None:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail=f"Emergency service is only available for: {', '.join(EMERGENCY_SERVICE_CATEGORIES)}.",
        )
    request, notified = emergency_requests.create_request(
        db, current_user, category=category, **payload.model_dump(exclude={"service_category"})
    )
    return _out(db, request, notified)


# The fixed paths are declared before "/requests/{request_id}".
@router.get("/requests/incoming", response_model=list[IncomingEmergencyOut])
def list_incoming(current_user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    """Open requests this provider can review before accepting or rejecting."""
    _require(current_user, UserRole.provider)
    incoming = emergency_requests.incoming_for(db, current_user)
    results = []
    for request, km in incoming:
        customer = db.get(User, request.customer_id)
        results.append(IncomingEmergencyOut(
            id=request.id,
            customer_name=customer.full_name if customer else "Customer",
            customer_phone=customer.phone if customer else None,
            notes=request.notes,
            created_at=request.created_at,
            service_category=request.service_category,
            job_title=request.job_title,
            minimum_visit_charge=float(request.price or 0),
            address=request.address,
            latitude=request.latitude,
            longitude=request.longitude,
            problem_description=request.problem_description,
            distance_km=round(km, 1),
            seconds_remaining=_seconds_left(request),
        ))
    return results


@router.get("/requests/active", response_model=EmergencyRequestOut | None)
def get_active(current_user: User = Depends(get_current_user), db: Session = Depends(get_db)):
    """The customer's request still waiting for a provider, if any."""
    _require(current_user, UserRole.customer)
    emergency_requests.expire_due_requests(db, current_user.id)
    request = (
        db.query(EmergencyRequest)
        .outerjoin(Booking, EmergencyRequest.booking_id == Booking.id)
        .filter(
            EmergencyRequest.customer_id == current_user.id,
            emergency_requests.is_active_emergency(),
        )
        .order_by(EmergencyRequest.created_at.desc())
        .first()
    )
    return _out(db, request, emergency_requests.count_offered_providers(db, request.id)) if request else None


@router.get("/requests/{request_id}", response_model=EmergencyRequestOut)
def get_request(
    request_id: uuid.UUID,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    _require(current_user, UserRole.customer)
    emergency_requests.expire_due_requests(db, current_user.id)
    request = db.get(EmergencyRequest, request_id)
    if request is None or request.customer_id != current_user.id:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Emergency request not found.")
    return _out(db, request, emergency_requests.count_offered_providers(db, request.id))


@router.post("/requests/{request_id}/cancel", response_model=EmergencyRequestOut)
def cancel_request(
    request_id: uuid.UUID,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    _require(current_user, UserRole.customer)
    return _out(db, emergency_requests.cancel_request(db, request_id, current_user))


@router.post("/requests/{request_id}/accept")
def accept_request(
    request_id: uuid.UUID,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    _require(current_user, UserRole.provider)
    booking = emergency_requests.accept_request(db, request_id, current_user)
    return {"booking_id": str(booking.id)}


@router.post("/requests/{request_id}/reject", status_code=status.HTTP_204_NO_CONTENT)
def reject_request(
    request_id: uuid.UUID,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    _require(current_user, UserRole.provider)
    emergency_requests.reject_request(db, request_id, current_user)