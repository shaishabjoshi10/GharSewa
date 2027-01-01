"""
Email delivery over Gmail SMTP (standard library only).

EMAIL_PROVIDER is "gmail" or "console" (development only: the message, link
included, is written to the server log instead of being sent). Credentials and,
outside console mode, message bodies are never logged.
"""

import logging
import smtplib
import ssl
from email.message import EmailMessage
from email.utils import formataddr

from app.config import settings

logger = logging.getLogger("uvicorn.error")


class EmailDeliveryError(Exception):
    """The email couldn't be handed to Gmail (not configured, rejected, unreachable)."""


def send_email(to: str, subject: str, text: str, html: str) -> None:
    provider = settings.email_provider.strip().lower()
    if provider == "console":
        logger.warning("[EMAIL_PROVIDER=console - nothing was sent] to %s: %s\n%s", to, subject, text)
        return
    if provider != "gmail":
        raise EmailDeliveryError(f"Unknown EMAIL_PROVIDER {settings.email_provider!r}")

    username = settings.smtp_username.strip()
    # Google displays App Passwords in groups of four; the spaces aren't part of it.
    password = settings.smtp_password.replace(" ", "")
    if not (username and password):
        logger.error("Gmail SMTP is not configured (SMTP_USERNAME / SMTP_PASSWORD)")
        raise EmailDeliveryError("Gmail SMTP is not configured")

    message = EmailMessage()
    message["From"] = formataddr((settings.smtp_from_name, username))
    message["To"] = to
    message["Subject"] = subject
    message.set_content(text)
    message.add_alternative(html, subtype="html")

    context = ssl.create_default_context()
    try:
        if settings.smtp_port == 465:
            with smtplib.SMTP_SSL(
                settings.smtp_host, settings.smtp_port, timeout=settings.smtp_timeout_seconds, context=context
            ) as server:
                server.login(username, password)
                server.send_message(message)
        else:
            with smtplib.SMTP(
                settings.smtp_host, settings.smtp_port, timeout=settings.smtp_timeout_seconds
            ) as server:
                server.starttls(context=context)
                server.login(username, password)
                server.send_message(message)
    except (smtplib.SMTPException, OSError) as exc:
        logger.error("Gmail SMTP delivery failed: %s", exc)
        raise EmailDeliveryError("Email delivery failed") from exc
