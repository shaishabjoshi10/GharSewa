import os
from datetime import datetime, timezone
import uuid as uuid_module

from fastapi import APIRouter, Depends, File, HTTPException, UploadFile, status
from sqlalchemy import func
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session

from app.availability import format_working_hours, get_schedule
from app.config import settings
from app.constants import DEFAULT_CITY, EMERGENCY_SERVICE_CATEGORIES, EXPERIENCE_RANGES, SERVICE_CATEGORIES
from app.database import get_db
from app.deps import get_current_user
from app.email_verification import is_email_verified
from app.models import CustomerProfile, ProviderProfile, ProviderSchedule, User, UserRole, VerificationStatus
from app.schemas import (
    CustomerPersonalDetailsRequest,
    CustomerProfileOut,
    ProfileOptionsOut,
    ProfileUpdateRequest,
    EmergencyAvailabilityUpdateRequest,
    ProviderLocationUpdateRequest,
    ProviderProfileOut,
    WorkingDayOut,
    WorkingScheduleOut,
    WorkingScheduleUpdateRequest,
)

router = APIRouter(prefix="/api/profile", tags=["profile"])

# Accepted formats: JPG, JPEG, PNG. "image/jpg" is not an official MIME type,
# but some browsers/clients send it for .jpg files, so it's accepted too.
_ALLOWED_IMAGE_CONTENT_TYPES = {"image/jpeg", "image/jpg", "image/png"}
_ALLOWED_IMAGE_EXTENSIONS = {".jpg", ".jpeg", ".png"}
_UPLOAD_ERROR_DETAIL = "Allowed formats: JPG, JPEG, PNG. Maximum size: 5 MB per file."


def _save_uploaded_image(
    user_id: uuid_module.UUID,
    subdir: str,
    tag: str,
    upload: UploadFile,
) -> str:
    """
    Shared validate-and-save logic for any user-uploaded image (citizenship
    documents, profile pictures, ...). Saves under
    ``{settings.upload_dir}/{subdir}/`` and returns the served URL path.
    """
    ext = os.path.splitext(upload.filename or "")[1].lower()
    content_type = (upload.content_type or "").lower()

    # Some clients (older browsers, some HTTP libraries) either mislabel the
    # multipart Content-Type (e.g. "image/jpg" instead of "image/jpeg") or
    # don't set one at all (falling back to "application/octet-stream").
    # That was causing legitimate .jpg uploads to be rejected outright, so a
    # valid file extension is also accepted as proof of format even when the
    # content type doesn't match.
    if content_type not in _ALLOWED_IMAGE_CONTENT_TYPES and ext not in _ALLOWED_IMAGE_EXTENSIONS:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=_UPLOAD_ERROR_DETAIL)

    contents = upload.file.read()
    max_bytes = settings.max_upload_mb * 1024 * 1024
    if len(contents) > max_bytes:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=_UPLOAD_ERROR_DETAIL)
    if len(contents) == 0:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="The uploaded file is empty.")

    ext = ext or ".jpg"
    filename = f"{user_id}_{tag}_{uuid_module.uuid4().hex[:8]}{ext}"
    directory = os.path.join(settings.upload_dir, subdir)
    os.makedirs(directory, exist_ok=True)
    with open(os.path.join(directory, filename), "wb") as f:
        f.write(contents)

    return f"/uploads/{subdir}/{filename}"


def _save_citizenship_image(user_id: uuid_module.UUID, side: str, upload: UploadFile) -> str:
    return _save_uploaded_image(user_id, "citizenship", side, upload)


def _save_profile_picture(user_id: uuid_module.UUID, upload: UploadFile) -> str:
    return _save_uploaded_image(user_id, "profile_pictures", "avatar", upload)


def _delete_local_upload(url_path: str) -> None:
    relative = url_path.removeprefix("/uploads/")
    full_path = os.path.join(settings.upload_dir, relative)
    try:
        os.remove(full_path)
    except OSError:
        pass  # already gone, or never existed on this disk — safe to ignore


def _customer_out(profile: CustomerProfile, user: User) -> CustomerProfileOut:
    out = CustomerProfileOut.model_validate(profile)
    out.email = user.email
    out.phone = user.phone
    return out


@router.get("/form-options", response_model=ProfileOptionsOut)
def get_profile_form_options():
    """Dropdown option lists for the provider verification form."""
    return ProfileOptionsOut(
        service_categories=SERVICE_CATEGORIES,
        experience_ranges=EXPERIENCE_RANGES,
        default_city=DEFAULT_CITY,
    )


@router.get("/me")
def get_my_profile(
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    if current_user.role == UserRole.customer:
        profile = db.query(CustomerProfile).filter(CustomerProfile.user_id == current_user.id).first()
        if not profile:
            # Handles accounts created before profile auto-creation existed.
            profile = CustomerProfile(user_id=current_user.id, name=current_user.full_name)
            db.add(profile)
            db.commit()
            db.refresh(profile)
        return _customer_out(profile, current_user)

    profile = db.query(ProviderProfile).filter(ProviderProfile.user_id == current_user.id).first()
    if not profile:
        # Handles accounts created before profile auto-creation existed.
        profile = ProviderProfile(user_id=current_user.id, name=current_user.full_name)
        db.add(profile)
        db.commit()
        db.refresh(profile)
    return ProviderProfileOut.model_validate(profile)


@router.put("/me")
def update_my_profile(
    payload: ProfileUpdateRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    if current_user.role == UserRole.customer:
        profile = db.query(CustomerProfile).filter(CustomerProfile.user_id == current_user.id).first()
        if not profile:
            raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Profile not found")

        if payload.name is not None:
            profile.name = payload.name
            current_user.full_name = payload.name  # bookings show this one
        if payload.address is not None:
            profile.address = payload.address
        if payload.latitude is not None:
            profile.latitude = payload.latitude
        if payload.longitude is not None:
            profile.longitude = payload.longitude

        db.commit()
        db.refresh(profile)
        return _customer_out(profile, current_user)

    profile = db.query(ProviderProfile).filter(ProviderProfile.user_id == current_user.id).first()
    if not profile:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Profile not found")

    # A provider's registration email must be verified before it can be saved.
    # An email already on file is left alone, so providers who registered
    # before verification existed can still edit the rest of their profile.
    new_email = payload.alternative_email
    if (
        new_email
        and new_email != (profile.alternative_email or "").strip().lower()
        and not is_email_verified(db, current_user.id, new_email)
    ):
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Verify your email address before submitting your profile.",
        )

    if payload.name is not None:
        profile.name = payload.name
    if payload.service_category is not None:
        profile.service_category = payload.service_category
    if payload.experience is not None:
        profile.experience = payload.experience
    if payload.bio is not None:
        profile.bio = payload.bio
    if payload.availability is not None:
        profile.availability = payload.availability
    if payload.date_of_birth is not None:
        profile.date_of_birth = payload.date_of_birth
    if payload.citizenship_number is not None:
        profile.citizenship_number = payload.citizenship_number
    if payload.alternative_email is not None:
        profile.alternative_email = payload.alternative_email
    if payload.alternative_phone is not None:
        profile.alternative_phone = payload.alternative_phone

    db.commit()
    db.refresh(profile)
    return ProviderProfileOut.model_validate(profile)


@router.put("/me/personal", response_model=CustomerProfileOut)
def update_personal_details(
    payload: CustomerPersonalDetailsRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """Saves the customer's Edit Profile form. The phone number is the login
    name and can't be changed here."""
    if current_user.role != UserRole.customer:
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail="Only customers can use this.")

    email_taken = HTTPException(
        status_code=status.HTTP_409_CONFLICT,
        detail="That email address is already used by another account.",
    )
    if payload.email and db.query(User.id).filter(
        func.lower(User.email) == payload.email, User.role == current_user.role, User.id != current_user.id
    ).first():
        raise email_taken

    profile = db.query(CustomerProfile).filter(CustomerProfile.user_id == current_user.id).first()
    if not profile:
        profile = CustomerProfile(user_id=current_user.id, name=current_user.full_name)
        db.add(profile)

    profile.name = current_user.full_name = payload.full_name
    current_user.email = payload.email
    profile.date_of_birth = payload.date_of_birth
    profile.gender = payload.gender
    try:
        db.commit()
    except IntegrityError:  # someone took the email between the check and here
        db.rollback()
        raise email_taken
    db.refresh(profile)
    return _customer_out(profile, current_user)


@router.put("/me/emergency-availability", response_model=ProviderProfileOut)
def update_emergency_availability(
    payload: EmergencyAvailabilityUpdateRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """Switch emergency availability on or off.

    ON saves the provider's current GPS position in the same transaction, so
    they are offered emergency requests right away. OFF takes them
    out of it right away. This never changes `availability`, so normal
    bookings are unaffected either way.
    """
    if current_user.role != UserRole.provider:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Only service provider accounts can change emergency availability.",
        )

    profile = db.query(ProviderProfile).filter(ProviderProfile.user_id == current_user.id).with_for_update().first()
    if not profile:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Profile not found")
    if profile.service_category not in EMERGENCY_SERVICE_CATEGORIES:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail=f"Emergency service is only available for: {', '.join(EMERGENCY_SERVICE_CATEGORIES)}.",
        )

    if payload.available:
        if profile.verification_status != VerificationStatus.verified:
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail="Your profile must be verified by an admin before you can go available for emergencies.",
            )
        if payload.latitude is None or payload.longitude is None:
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail="Your current location is required to go available.",
            )
        profile.latitude = payload.latitude
        profile.longitude = payload.longitude
        profile.location_updated_at = datetime.now(timezone.utc)
        profile.emergency_available = True
    else:
        profile.emergency_available = False
        # The app stops reporting location while off; don't leave a stale
        # position looking current on the record.
        profile.location_updated_at = None

    db.commit()
    db.refresh(profile)

    # Offers are normally created when a customer submits an emergency
    # request. If a provider comes online while requests are already waiting,
    # add them to those nearby requests immediately (without requiring a new
    # customer request or an app restart).
    from app.emergency_requests import add_provider_to_open_requests, close_provider_open_offers
    if payload.available:
        add_provider_to_open_requests(db, profile)
    else:
        close_provider_open_offers(db, profile.user_id)
    db.refresh(profile)

    return ProviderProfileOut.model_validate(profile)


@router.put("/me/location", response_model=ProviderProfileOut)
def update_provider_location(
    payload: ProviderLocationUpdateRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """Store the provider's latest device location for the nearby-provider search.

    Only recorded while emergency availability is on: an unavailable
    provider's position is never kept, so a report that arrives just after
    they switch off is simply dropped.
    """
    if current_user.role != UserRole.provider:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Only service provider accounts can update provider location.",
        )

    profile = db.query(ProviderProfile).filter(ProviderProfile.user_id == current_user.id).first()
    if not profile:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Profile not found")

    if profile.emergency_available:
        profile.latitude = payload.latitude
        profile.longitude = payload.longitude
        profile.location_updated_at = datetime.now(timezone.utc)
        db.commit()
        db.refresh(profile)
    return ProviderProfileOut.model_validate(profile)


def _schedule_out(rows: list[ProviderSchedule]) -> WorkingScheduleOut:
    return WorkingScheduleOut(
        is_configured=bool(rows),
        days=[WorkingDayOut.model_validate(row) for row in rows],
        working_hours_label=format_working_hours(rows),
    )


@router.get("/me/schedule", response_model=WorkingScheduleOut)
def get_my_schedule(
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """The provider's working days and hours (is_configured is false until they save one)."""
    if current_user.role != UserRole.provider:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Only service provider accounts have a working schedule.",
        )
    return _schedule_out(get_schedule(db, current_user.id))


@router.put("/me/schedule", response_model=WorkingScheduleOut)
def update_my_schedule(
    payload: WorkingScheduleUpdateRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """
    Replace the provider's working schedule. From now on new bookings are only
    accepted for times inside it. Bookings they already hold are not touched,
    and the Available/Unavailable switch (PUT /api/profile/me) is separate.
    """
    if current_user.role != UserRole.provider:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Only service provider accounts have a working schedule.",
        )

    # Locking the profile row makes two saves arriving together run one after
    # the other, instead of both inserting the same days and hitting the
    # one-row-per-day constraint.
    profile = db.query(ProviderProfile).filter(ProviderProfile.user_id == current_user.id).with_for_update().first()
    if not profile:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Profile not found")

    db.query(ProviderSchedule).filter(ProviderSchedule.provider_id == current_user.id).delete(
        synchronize_session=False
    )
    db.add_all(
        ProviderSchedule(
            provider_id=current_user.id,
            day_of_week=day.day_of_week,
            start_time=day.start_time,
            end_time=day.end_time,
        )
        for day in payload.days
    )
    db.commit()
    return _schedule_out(get_schedule(db, current_user.id))


@router.post("/me/documents/citizenship", response_model=ProviderProfileOut)
def upload_citizenship_documents(
    front: UploadFile | None = File(default=None),
    back: UploadFile | None = File(default=None),
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    if current_user.role != UserRole.provider:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Only service provider accounts can upload verification documents.",
        )
    if front is None and back is None:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Upload at least one of the front or back image.",
        )

    profile = db.query(ProviderProfile).filter(ProviderProfile.user_id == current_user.id).first()
    if not profile:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Profile not found")

    if front is not None:
        new_front_url = _save_citizenship_image(current_user.id, "front", front)
        if profile.citizenship_front_url:
            _delete_local_upload(profile.citizenship_front_url)
        profile.citizenship_front_url = new_front_url

    if back is not None:
        new_back_url = _save_citizenship_image(current_user.id, "back", back)
        if profile.citizenship_back_url:
            _delete_local_upload(profile.citizenship_back_url)
        profile.citizenship_back_url = new_back_url

    # Re-uploading resets verification — an admin needs to review the new documents.
    profile.verification_status = VerificationStatus.pending

    db.commit()
    db.refresh(profile)
    return ProviderProfileOut.model_validate(profile)


def _get_own_profile(current_user: User, db: Session) -> CustomerProfile | ProviderProfile:
    model = CustomerProfile if current_user.role == UserRole.customer else ProviderProfile
    profile = db.query(model).filter(model.user_id == current_user.id).first()
    if not profile:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Profile not found")
    return profile


@router.post("/me/picture")
def upload_profile_picture(
    file: UploadFile = File(...),
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """
    Uploads/replaces the caller's own profile picture. Works for both
    customer and provider accounts — which table is updated depends on
    the caller's role, same pattern as GET/PUT /api/profile/me.
    """
    profile = _get_own_profile(current_user, db)

    new_url = _save_profile_picture(current_user.id, file)
    if profile.profile_picture_url:
        _delete_local_upload(profile.profile_picture_url)
    profile.profile_picture_url = new_url

    db.commit()
    db.refresh(profile)

    if current_user.role == UserRole.customer:
        return _customer_out(profile, current_user)
    return ProviderProfileOut.model_validate(profile)


@router.delete("/me/picture")
def delete_profile_picture(
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """Removes the caller's profile picture, reverting to the placeholder icon."""
    profile = _get_own_profile(current_user, db)

    if profile.profile_picture_url:
        _delete_local_upload(profile.profile_picture_url)
        profile.profile_picture_url = None
        db.commit()
        db.refresh(profile)

    if current_user.role == UserRole.customer:
        return _customer_out(profile, current_user)
    return ProviderProfileOut.model_validate(profile)