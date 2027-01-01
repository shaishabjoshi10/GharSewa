"""
Phone-number OTP verification for signup and password reset.

The rules, in one place:
  * A code is 6 digits from `secrets` and is texted to the number. Only an
    HMAC of it is stored (keyed with a server secret and bound to the number,
    role and code id), so a leaked table can't be used to recover codes.
  * It expires after OTP_EXPIRY_SECONDS and works once: the row is deleted in
    the same transaction that creates the account (signup), or as soon as
    it is verified (password reset). A code only works for the purpose it
    was sent for.
  * Sending is limited per number (cooldown + a cap per rolling hour = the
    resend limit) and per client IP (so one source can't pump SMS to many
    numbers).
  * Guessing is limited per code: each guess burns one attempt *before* it is
    compared (atomically, so parallel requests can't squeeze in extra tries).
    Once the attempts are gone the code is dead and a new one must be sent,
    which the send limits above bound.
"""

import hashlib
import hmac
import math
import re
import secrets
import uuid
from dataclasses import dataclass
from datetime import timedelta

from fastapi import HTTPException, status
from sqlalchemy import update
from sqlalchemy.orm import Session

from app.config import settings
from app.models import PhoneOtp, PhoneOtpSend
from app.sms import SmsDeliveryError, send_sms
from app.timeutils import utc_now

OTP_LENGTH = 6
SIGNUP = "signup"
PASSWORD_RESET = "password_reset"
# A reset code proves who owns the number, so it isn't tied to one account type.
ANY_ROLE = "any"
# Stands in for the number when logging a lookup that sent nothing.
_NO_PHONE = "-"
_SEND_WINDOW = timedelta(hours=1)
_BAD_PHONE = "Enter a valid mobile number, e.g. 98XXXXXXXX"


# ---------------------------------------------------------------------------
# Phone numbers
# ---------------------------------------------------------------------------

def normalize_phone(raw: str) -> str:
    """Return the number in E.164 (e.g. +9779812345678) or raise ValueError.

    Accepts the usual Nepal spellings — 98XXXXXXXX, 977 98XXXXXXXX,
    +977-98XXXXXXXX, 00977… — and, if the deployment allows other countries,
    any valid +<country><number>.
    """
    s = re.sub(r"[\s\-().]", "", raw or "")
    if s.startswith("00"):
        s = "+" + s[2:]
    if not s.startswith("+"):
        if re.fullmatch(r"9\d{9}", s):  # local Nepal mobile
            s = "+977" + s
        elif re.fullmatch(r"977\d{10}", s):
            s = "+" + s
        else:
            raise ValueError(_BAD_PHONE)
    if not re.fullmatch(r"\+[1-9]\d{7,14}", s):
        raise ValueError(_BAD_PHONE)

    allowed = settings.otp_country_codes
    if allowed and not any(s[1:].startswith(code) for code in allowed):
        raise ValueError("Only Nepal (+977) mobile numbers are supported right now.")
    if s.startswith("+977") and not re.fullmatch(r"\+9779\d{9}", s):
        raise ValueError(_BAD_PHONE)
    return s


def phone_lookup_values(raw: str) -> list[str]:
    """Every way the same number might be stored, for finding an account.

    Accounts created before OTP signup stored the number as typed (e.g.
    "9812345678"); new ones store E.164. Login and duplicate checks match on
    all of these so both kinds keep working and a number can't be registered
    twice under different spellings.
    """
    values = [raw.strip().lower()]
    try:
        e164 = normalize_phone(raw)
    except ValueError:
        return values
    digits = e164[1:]
    values += [e164, digits]
    if e164.startswith("+977"):
        values.append(digits[3:])
    return list(dict.fromkeys(values))


# ---------------------------------------------------------------------------
# Codes
# ---------------------------------------------------------------------------

def _hash_code(otp_id: uuid.UUID, phone: str, role: str, purpose: str, code: str) -> str:
    message = f"{otp_id}:{phone}:{role}:{purpose}:{code}".encode()
    return hmac.new(settings.otp_hmac_key.encode(), message, hashlib.sha256).hexdigest()


def _too_many(message: str, retry_after_seconds: float) -> HTTPException:
    retry_after = max(1, math.ceil(retry_after_seconds))
    return HTTPException(
        status_code=status.HTTP_429_TOO_MANY_REQUESTS,
        detail=message,
        headers={"Retry-After": str(retry_after)},
    )


def _human_wait(seconds: float) -> str:
    seconds = max(1, math.ceil(seconds))
    return f"{seconds} seconds" if seconds < 90 else f"{math.ceil(seconds / 60)} minutes"


@dataclass
class OtpIssued:
    expires_in_seconds: int
    resend_after_seconds: int
    resends_remaining: int


def issue_otp(
    db: Session, *, phone: str, role: str, ip: str | None,
    purpose: str = SIGNUP,
) -> OtpIssued:
    """Enforce the send limits, create a fresh code and text it.

    Nothing is saved unless the SMS was actually handed to the provider, so a
    delivery failure doesn't use up the person's resends.
    """
    now = utc_now()
    window_start = now - _SEND_WINDOW
    max_sends = max(1, settings.otp_max_sends_per_hour)

    # Housekeeping: the send log only needs to reach back one hour.
    db.query(PhoneOtpSend).filter(PhoneOtpSend.created_at < now - timedelta(days=1)).delete(
        synchronize_session=False
    )

    # This number: newest first, at most `max_sends` rows is all we need.
    recent = [
        row[0]
        for row in db.query(PhoneOtpSend.created_at)
        .filter(PhoneOtpSend.phone == phone, PhoneOtpSend.created_at >= window_start)
        .order_by(PhoneOtpSend.created_at.desc())
        .limit(max_sends)
        .all()
    ]
    if recent:
        wait = settings.otp_resend_cooldown_seconds - (now - recent[0]).total_seconds()
        if wait > 0:
            raise _too_many(f"Please wait {_human_wait(wait)} before requesting another code.", wait)
    if len(recent) >= max_sends:
        # A slot frees up when the oldest counted send leaves the window.
        retry = (recent[max_sends - 1] + _SEND_WINDOW - now).total_seconds()
        raise _too_many(
            f"Too many codes requested for this number. Try again in {_human_wait(retry)}.", retry
        )

    # This client address.
    if ip:
        ip_max = max(1, settings.otp_max_sends_per_ip_per_hour)
        ip_recent = [
            row[0]
            for row in db.query(PhoneOtpSend.created_at)
            .filter(PhoneOtpSend.ip_address == ip, PhoneOtpSend.created_at >= window_start)
            .order_by(PhoneOtpSend.created_at.desc())
            .limit(ip_max)
            .all()
        ]
        if len(ip_recent) >= ip_max:
            retry = (ip_recent[ip_max - 1] + _SEND_WINDOW - now).total_seconds()
            raise _too_many(
                f"Too many verification requests from this network. Try again in {_human_wait(retry)}.",
                retry,
            )

    code = f"{secrets.randbelow(10 ** OTP_LENGTH):0{OTP_LENGTH}d}"
    otp_id = uuid.uuid4()

    # One live code per number+role+purpose: the new one replaces any earlier one.
    db.query(PhoneOtp).filter(
        PhoneOtp.phone == phone, PhoneOtp.role == role, PhoneOtp.purpose == purpose
    ).delete(synchronize_session=False)
    db.add(
        PhoneOtp(
            id=otp_id,
            phone=phone,
            role=role,
            purpose=purpose,
            code_hash=_hash_code(otp_id, phone, role, purpose, code),
            attempts=0,
            expires_at=now + timedelta(seconds=settings.otp_expiry_seconds),
            created_at=now,
        )
    )
    db.add(PhoneOtpSend(phone=phone, ip_address=ip, created_at=now))
    db.flush()

    minutes = math.ceil(settings.otp_expiry_seconds / 60)
    kind = "password reset" if purpose == PASSWORD_RESET else "verification"
    try:
        send_sms(
            phone,
            f"{code} is your GharSewa {kind} code. It expires in {minutes} minutes. "
            "Never share this code with anyone.",
        )
    except SmsDeliveryError:
        db.rollback()
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="We couldn't send the verification SMS right now. Please try again in a moment.",
        )
    db.commit()

    return OtpIssued(
        expires_in_seconds=settings.otp_expiry_seconds,
        resend_after_seconds=settings.otp_resend_cooldown_seconds,
        resends_remaining=max(0, max_sends - (len(recent) + 1)),
    )


def limit_unregistered_lookup(db: Session, ip: str | None) -> None:
    """Count a "not registered" answer against the client's hourly send limit,
    so the message can't be used to test numbers in bulk."""
    if not ip:
        return
    now = utc_now()
    used = db.query(PhoneOtpSend).filter(
        PhoneOtpSend.ip_address == ip, PhoneOtpSend.created_at >= now - _SEND_WINDOW
    ).count()
    if used >= max(1, settings.otp_max_sends_per_ip_per_hour):
        raise _too_many("Too many requests from this network. Try again later.", _SEND_WINDOW.total_seconds())
    db.add(PhoneOtpSend(phone=_NO_PHONE, ip_address=ip, created_at=now))
    db.commit()


def check_otp(db: Session, *, phone: str, role: str, code: str, purpose: str = SIGNUP) -> uuid.UUID:
    """Validate a code for this number+role+purpose. Returns the OTP row id on success.

    The caller must delete that row (see `discard_otp`) in the same
    transaction that creates the account, which makes the code single-use.
    Failed guesses are committed here, so they count even though the request
    as a whole fails.
    """
    otp = (
        db.query(PhoneOtp)
        .filter(PhoneOtp.phone == phone, PhoneOtp.role == role, PhoneOtp.purpose == purpose)
        .order_by(PhoneOtp.created_at.desc())
        .first()
    )
    if otp is None:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Request a verification code for this number first.",
        )

    otp_id, code_hash, attempts_so_far = otp.id, otp.code_hash, otp.attempts
    if otp.expires_at <= utc_now():
        db.delete(otp)
        db.commit()
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="This code has expired. Request a new one.",
        )
    if attempts_so_far >= settings.otp_max_verify_attempts:
        raise HTTPException(
            status_code=status.HTTP_429_TOO_MANY_REQUESTS,
            detail="Too many incorrect attempts. Request a new code.",
        )

    # Spend an attempt first, atomically, then compare — so concurrent
    # requests can't each get a "free" guess.
    attempts = db.execute(
        update(PhoneOtp)
        .where(PhoneOtp.id == otp_id, PhoneOtp.attempts < settings.otp_max_verify_attempts)
        .values(attempts=PhoneOtp.attempts + 1)
        .returning(PhoneOtp.attempts)
        .execution_options(synchronize_session=False)
    ).scalar_one_or_none()
    db.commit()
    if attempts is None:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="This code is no longer valid. Request a new one.",
        )

    if not hmac.compare_digest(_hash_code(otp_id, phone, role, purpose, code), code_hash):
        left = settings.otp_max_verify_attempts - attempts
        if left <= 0:
            raise HTTPException(
                status_code=status.HTTP_429_TOO_MANY_REQUESTS,
                detail="Too many incorrect attempts. Request a new code.",
            )
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail=f"Incorrect code. {left} {'attempt' if left == 1 else 'attempts'} left.",
        )
    return otp_id


def discard_otp(db: Session, otp_id: uuid.UUID) -> int:
    """Delete a used code and return how many rows went (0 = already used).

    Does not commit — do it in the caller's transaction.
    """
    return db.query(PhoneOtp).filter(PhoneOtp.id == otp_id).delete(synchronize_session=False)