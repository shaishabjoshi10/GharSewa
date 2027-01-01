"""
Email verification by emailed link.

  * The link carries a random token; only its SHA-256 is stored.
  * It expires after EMAIL_LINK_EXPIRY_SECONDS and works once.
  * Sending a new link retires the earlier unused ones.
  * Sends are limited per account and per recipient (cooldown + hourly cap) and
    per client IP, so the app can't be used to flood someone's inbox.
"""

import hashlib
import math
import secrets
from datetime import timedelta
from html import escape
from uuid import UUID

from fastapi import HTTPException, status
from sqlalchemy import or_
from sqlalchemy.orm import Session

from app.config import settings
from app.mailer import EmailDeliveryError, send_email
from app.models import EmailVerification, User
from app.timeutils import utc_now

_SEND_WINDOW = timedelta(hours=1)


def is_email_verified(db: Session, user_id: UUID, email: str) -> bool:
    return (
        db.query(EmailVerification.id)
        .filter(
            EmailVerification.user_id == user_id,
            EmailVerification.email == email.strip().lower(),
            EmailVerification.verified_at.isnot(None),
        )
        .first()
        is not None
    )


def masked_phone(user: User) -> str:
    return f"******{user.phone[-4:]}" if user.phone else "your account"


def _hash(token: str) -> str:
    return hashlib.sha256(token.encode()).hexdigest()


def _too_many(message: str, retry_after: float) -> HTTPException:
    return HTTPException(
        status_code=status.HTTP_429_TOO_MANY_REQUESTS,
        detail=message,
        headers={"Retry-After": str(max(1, math.ceil(retry_after)))},
    )


def _unavailable() -> HTTPException:
    return HTTPException(
        status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
        detail="We couldn't send the verification email right now. Please try again in a moment.",
    )


def send_verification_link(db: Session, user: User, email: str, ip: str | None) -> None:
    """Email a fresh link. Nothing is saved unless Gmail accepted the message."""
    base_url = settings.app_public_url.strip().rstrip("/")
    if not base_url.startswith(("http://", "https://")):
        raise _unavailable()

    now = utc_now()
    window_start = now - _SEND_WINDOW
    recent = (
        db.query(EmailVerification.created_at)
        .filter(
            or_(EmailVerification.user_id == user.id, EmailVerification.email == email),
            EmailVerification.created_at >= window_start,
        )
        .order_by(EmailVerification.created_at.desc())
        .all()
    )
    if recent:
        wait = settings.email_resend_cooldown_seconds - (now - recent[0][0]).total_seconds()
        if wait > 0:
            raise _too_many(f"Please wait {math.ceil(wait)} seconds before requesting another email.", wait)
    if len(recent) >= settings.email_max_sends_per_hour:
        retry = (recent[settings.email_max_sends_per_hour - 1][0] + _SEND_WINDOW - now).total_seconds()
        raise _too_many("Too many verification emails requested. Try again later.", retry)
    if ip and (
        db.query(EmailVerification)
        .filter(EmailVerification.ip_address == ip, EmailVerification.created_at >= window_start)
        .count()
        >= settings.email_max_sends_per_ip_per_hour
    ):
        raise _too_many("Too many requests from this network. Try again later.", _SEND_WINDOW.total_seconds())

    # Retire this account's earlier unused links.
    db.query(EmailVerification).filter(
        EmailVerification.user_id == user.id,
        EmailVerification.verified_at.is_(None),
        EmailVerification.expires_at > now,
    ).update({EmailVerification.expires_at: now}, synchronize_session=False)

    token = secrets.token_urlsafe(32)
    db.add(
        EmailVerification(
            user_id=user.id,
            email=email,
            token_hash=_hash(token),
            ip_address=ip,
            created_at=now,
            expires_at=now + timedelta(seconds=settings.email_link_expiry_seconds),
        )
    )
    db.flush()

    link = f"{base_url}/api/email/verify?token={token}"
    hours = max(1, round(settings.email_link_expiry_seconds / 3600))
    account = f"the GharSewa {user.role.value} account {masked_phone(user)}"
    text = (
        f"Verify your email for {account}:\n\n{link}\n\n"
        f"The link expires in {hours} hours. If you didn't ask for this, ignore this email."
    )
    html = (
        f"<p>Verify your email for {escape(account)}.</p>"
        f'<p><a href="{escape(link)}" style="background:#1E7145;color:#fff;padding:12px 24px;'
        'border-radius:8px;text-decoration:none;display:inline-block">Verify email</a></p>'
        f"<p>Or open this link:<br>{escape(link)}</p>"
        f"<p>The link expires in {hours} hours. If you didn't ask for this, ignore this email.</p>"
    )
    try:
        send_email(email, "Verify your GharSewa email", text, html)
    except EmailDeliveryError:
        db.rollback()
        raise _unavailable()
    db.commit()


def find_link(db: Session, token: str) -> tuple[EmailVerification | None, str]:
    """The link's row and its state: "ready", "verified" or "invalid"."""
    row = db.query(EmailVerification).filter(EmailVerification.token_hash == _hash(token)).first()
    if row is None:
        return None, "invalid"
    if row.verified_at is not None:
        return row, "verified"
    if row.expires_at <= utc_now():
        return row, "invalid"
    return row, "ready"


def confirm_link(db: Session, token: str) -> str:
    """Mark the address verified. Returns "verified" or "invalid"."""
    now = utc_now()
    # One conditional UPDATE, so simultaneous clicks can't both use the link.
    db.query(EmailVerification).filter(
        EmailVerification.token_hash == _hash(token),
        EmailVerification.verified_at.is_(None),
        EmailVerification.expires_at > now,
    ).update({EmailVerification.verified_at: now}, synchronize_session=False)
    db.commit()
    return find_link(db, token)[1]
