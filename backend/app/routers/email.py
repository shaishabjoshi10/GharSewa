from html import escape

from fastapi import APIRouter, Depends, Form, HTTPException, Query, Request, status
from fastapi.responses import HTMLResponse
from sqlalchemy.orm import Session

from app.config import settings
from app.database import get_db
from app.deps import get_current_user
from app.email_verification import (
    confirm_link,
    find_link,
    is_email_verified,
    masked_phone,
    send_verification_link,
)
from app.models import User, UserRole
from app.schemas import EmailSendRequest, EmailSendResponse, EmailStatusResponse

router = APIRouter(prefix="/api/email", tags=["email verification"])


@router.post("/send", response_model=EmailSendResponse)
def send_link(
    payload: EmailSendRequest,
    request: Request,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """Send (or resend) a verification link.

    Customers verify the email saved on their account (Edit Profile).
    Providers verify the one they are typing into the registration form,
    before the form can be saved.
    """
    if current_user.role == UserRole.customer and payload.email != (current_user.email or "").lower():
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Save this email to your profile before verifying it.",
        )
    if is_email_verified(db, current_user.id, payload.email):
        raise HTTPException(status_code=status.HTTP_409_CONFLICT, detail="This email is already verified.")

    ip = request.client.host if request.client else None
    send_verification_link(db, current_user, payload.email, ip)
    return EmailSendResponse(
        message="Verification email sent.",
        resend_after_seconds=settings.email_resend_cooldown_seconds,
    )


@router.get("/status", response_model=EmailStatusResponse)
def email_status(
    email: str = Query(min_length=3, max_length=255),
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    email = email.strip().lower()
    return EmailStatusResponse(email=email, verified=is_email_verified(db, current_user.id, email))


# ---------------------------------------------------------------------------
# The pages behind the emailed link (opened in a browser, no login)
# ---------------------------------------------------------------------------

def _page(title: str, body: str, code: int = 200) -> HTMLResponse:
    return HTMLResponse(
        f"""<!doctype html><html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1"><title>{title}</title></head>
<body style="font-family:sans-serif;max-width:420px;margin:48px auto;padding:0 24px;text-align:center;color:#1B2B34">
<h2 style="color:#1E7145">{title}</h2>{body}</body></html>""",
        status_code=code,
        headers={"Cache-Control": "no-store", "Referrer-Policy": "no-referrer"},
    )


def _result(state: str) -> HTMLResponse:
    if state == "verified":
        return _page("Email verified", "<p>You can close this page and return to the GharSewa app.</p>")
    return _page(
        "Link not valid",
        "<p>This link has expired or was replaced by a newer one. Open the app and send a new email.</p>",
        400,
    )


@router.get("/verify", response_class=HTMLResponse)
def show_confirmation(token: str = Query(max_length=200), db: Session = Depends(get_db)):
    """Only shows a button: mail scanners open links, and must not verify by doing so."""
    row, state = find_link(db, token)
    if state != "ready":
        return _result(state)
    user = db.query(User).filter(User.id == row.user_id).first()
    return _page(
        "Verify your email",
        f"<p>Confirm <b>{escape(row.email)}</b> for the GharSewa {user.role.value} account "
        f"{escape(masked_phone(user))}.</p>"
        f'<form method="post" action="verify"><input type="hidden" name="token" value="{escape(token)}">'
        '<button style="background:#1E7145;color:#fff;border:0;border-radius:8px;padding:14px 28px;'
        'font-size:16px">Verify email</button></form>',
    )


@router.post("/verify", response_class=HTMLResponse)
def confirm(token: str = Form(max_length=200), db: Session = Depends(get_db)):
    return _result(confirm_link(db, token))
