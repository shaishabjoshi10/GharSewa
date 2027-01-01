import uuid

from fastapi import APIRouter, Depends, HTTPException, Request, status
from jose import JWTError
from sqlalchemy import func
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session

from app.config import settings
from app.database import get_db
from app.models import CustomerProfile, ProviderProfile, User, UserRole
from app.otp import (
    ANY_ROLE,
    PASSWORD_RESET,
    check_otp,
    discard_otp,
    issue_otp,
    limit_unregistered_lookup,
    phone_lookup_values,
)
from app.schemas import (
    AuthResponse,
    LoginRequest,
    MessageResponse,
    OtpSendRequest,
    OtpSendResponse,
    PasswordResetOtpRequest,
    PasswordResetRequest,
    PasswordResetVerifyRequest,
    PasswordResetVerifyResponse,
    ResetAccount,
    SignupRequest,
)
from app.security import (
    create_access_token,
    create_password_reset_token,
    decode_password_reset_token,
    hash_password,
    verify_password,
)

router = APIRouter(prefix="/api/auth", tags=["auth"])


def _auth_response(user: User) -> AuthResponse:
    token = create_access_token(subject=str(user.id), role=user.role.value, token_version=user.token_version)
    return AuthResponse(access_token=token, user=user)


def _find_by_phone(db: Session, phone: str, role: UserRole) -> User | None:
    # Ignore spaces and punctuation in numbers saved by older signups.
    stored = func.regexp_replace(User.phone, r"[\s\-().]", "", "g")
    return db.query(User).filter(User.role == role, stored.in_(phone_lookup_values(phone))).first()


def _accounts_for(db: Session, phone: str) -> list[User]:
    """The customer and the provider account for this number, whichever exist."""
    found = (_find_by_phone(db, phone, role) for role in (UserRole.customer, UserRole.provider))
    return [user for user in found if user]


@router.post("/otp/send", response_model=OtpSendResponse)
def send_signup_otp(payload: OtpSendRequest, request: Request, db: Session = Depends(get_db)):
    """Step 1 of signup: text a one-time code to the phone number.

    Also used to resend. Cooldown, per-number and per-IP limits are enforced
    in `issue_otp`; nothing is created until step 2 (POST /signup).
    """
    if _find_by_phone(db, payload.phone, payload.role):
        raise HTTPException(
            status_code=status.HTTP_409_CONFLICT,
            detail="An account with this phone number already exists for this role.",
        )

    ip = request.client.host if request.client else None
    issued = issue_otp(db, phone=payload.phone, role=payload.role.value, ip=ip)
    return OtpSendResponse(
        message="Verification code sent.",
        expires_in_seconds=issued.expires_in_seconds,
        resend_after_seconds=issued.resend_after_seconds,
        resends_remaining=issued.resends_remaining,
    )


@router.post("/signup", response_model=AuthResponse, status_code=status.HTTP_201_CREATED)
def signup(payload: SignupRequest, db: Session = Depends(get_db)):
    """Step 2 of signup: create the account — only if the code is valid.

    The code is checked here, on the server, in the same request that creates
    the account; there is no separate "verified" flag or token a client could
    forge or reuse. A wrong, expired, used or never-requested code creates
    nothing.
    """
    phone = payload.phone  # already normalised to E.164 by the schema

    otp_id = check_otp(db, phone=phone, role=payload.role.value, code=payload.otp_code)

    if _find_by_phone(db, phone, payload.role):
        raise HTTPException(
            status_code=status.HTTP_409_CONFLICT,
            detail="An account with this phone number already exists for this role.",
        )

    user = User(
        full_name=payload.full_name.strip(),
        email=None,
        phone=phone,
        password_hash=hash_password(payload.password),
        role=payload.role,
    )
    db.add(user)

    try:
        db.flush()  # assigns user.id without committing yet
    except IntegrityError:
        db.rollback()
        raise HTTPException(
            status_code=status.HTTP_409_CONFLICT,
            detail="An account with these details already exists for this role.",
        )

    # Every signup gets a matching profile row — customer_profiles or
    # provider_profiles — created empty/minimal and filled in later via
    # the profile edit flow.
    if payload.role == UserRole.customer:
        db.add(CustomerProfile(user_id=user.id, name=user.full_name))
    else:
        # service_category is no longer collected at signup — the provider
        # sets it later via the profile edit flow (PUT /api/profile/me).
        db.add(ProviderProfile(user_id=user.id, name=user.full_name))

    # Burn the code in the same transaction as the account, so it can't be reused.
    discard_otp(db, otp_id)

    try:
        db.commit()
    except IntegrityError:
        db.rollback()
        raise HTTPException(
            status_code=status.HTTP_409_CONFLICT,
            detail="An account with these details already exists for this role.",
        )
    db.refresh(user)

    return _auth_response(user)


@router.post("/login", response_model=AuthResponse)
def login(payload: LoginRequest, db: Session = Depends(get_db)):
    # New accounts store E.164 and older ones the number as typed, so match
    # every spelling of it.
    candidates = db.query(User).filter(
        User.role == payload.role, User.phone.in_(phone_lookup_values(payload.phone))
    ).all()
    user = next((u for u in candidates if verify_password(payload.password, u.password_hash)), None)

    if not user:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Incorrect phone number or password.",
        )

    return _auth_response(user)


# ---------------------------------------------------------------------------
# Forgot password: request a code -> verify it -> set the new password
# ---------------------------------------------------------------------------

_BAD_RESET = "This password reset has expired or was already used. Please start again."


@router.post("/password/forgot", response_model=OtpSendResponse)
def forgot_password(payload: PasswordResetOtpRequest, request: Request, db: Session = Depends(get_db)):
    """Text a reset code, if the number has a customer or provider account."""
    ip = request.client.host if request.client else None
    if not _accounts_for(db, payload.phone):
        limit_unregistered_lookup(db, ip)
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="Phone number is not registered.",
        )

    issued = issue_otp(db, phone=payload.phone, role=ANY_ROLE, ip=ip, purpose=PASSWORD_RESET)
    return OtpSendResponse(
        message="Reset code sent.",
        expires_in_seconds=issued.expires_in_seconds,
        resend_after_seconds=issued.resend_after_seconds,
        resends_remaining=issued.resends_remaining,
    )


@router.post("/password/verify-otp", response_model=PasswordResetVerifyResponse)
def verify_reset_otp(payload: PasswordResetVerifyRequest, db: Session = Depends(get_db)):
    """Exchange a correct code for a short-lived reset token per account."""
    otp_id = check_otp(db, phone=payload.phone, role=ANY_ROLE, code=payload.otp_code, purpose=PASSWORD_RESET)
    # Burn the code. If a parallel request got here first, only one wins.
    used = discard_otp(db, otp_id)
    accounts = [
        ResetAccount(role=user.role, reset_token=create_password_reset_token(str(user.id), user.token_version))
        for user in _accounts_for(db, payload.phone)
    ]
    db.commit()
    if not used or not accounts:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=_BAD_RESET)

    return PasswordResetVerifyResponse(
        accounts=accounts,
        expires_in_seconds=settings.password_reset_token_expiry_seconds,
    )


@router.post("/password/reset", response_model=MessageResponse)
def reset_password(payload: PasswordResetRequest, db: Session = Depends(get_db)):
    """Set the new password and sign out every existing session."""
    try:
        claims = decode_password_reset_token(payload.reset_token)
        user_id = uuid.UUID(claims["sub"])
        version = int(claims["tv"])
    except (JWTError, KeyError, ValueError, TypeError):
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=_BAD_RESET)

    # Matching on token_version in the UPDATE makes the token single-use, even
    # for simultaneous requests.
    changed = db.query(User).filter(User.id == user_id, User.token_version == version).update(
        {User.password_hash: hash_password(payload.new_password), User.token_version: version + 1},
        synchronize_session=False,
    )
    if not changed:
        db.rollback()
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=_BAD_RESET)
    db.commit()
    return MessageResponse(message="Password changed. Please log in with your new password.")