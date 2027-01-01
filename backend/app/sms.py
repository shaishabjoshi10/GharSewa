"""
SMS delivery for verification codes.

Provider is chosen with SMS_PROVIDER: "sparrow" (Nepal), "twilio", or
"console" (development only — the message, code included, is written to the
server log instead of being sent).

Uses only the standard library, like the eSewa integration. Message bodies
contain the one-time code, so they are never logged except by the console
provider, and provider credentials are never logged at all.
"""

import base64
import json
import logging
from urllib.error import HTTPError, URLError
from urllib.parse import urlencode
from urllib.request import Request, urlopen

from app.config import settings

logger = logging.getLogger("uvicorn.error")


class SmsDeliveryError(Exception):
    """The SMS couldn't be handed to the provider (not configured, rejected, unreachable)."""


def send_sms(phone: str, message: str) -> None:
    """Send `message` to `phone` (E.164). Raises SmsDeliveryError on failure."""
    provider = settings.sms_provider.strip().lower()
    if provider == "console":
        _send_console(phone, message)
    elif provider == "sparrow":
        _send_sparrow(phone, message)
    elif provider == "twilio":
        _send_twilio(phone, message)
    else:
        raise SmsDeliveryError(f"Unknown SMS_PROVIDER {settings.sms_provider!r}")


def _send_console(phone: str, message: str) -> None:
    logger.warning("[SMS_PROVIDER=console - nothing was sent] to %s: %s", phone, message)


def _send_sparrow(phone: str, message: str) -> None:
    if not (settings.sparrow_token and settings.sparrow_sender_identity):
        raise SmsDeliveryError("Sparrow SMS is not configured (SPARROW_TOKEN / SPARROW_SENDER_IDENTITY)")
    if not phone.startswith("+977"):
        raise SmsDeliveryError("Sparrow SMS only delivers to Nepal (+977) numbers")

    body = urlencode(
        {
            "token": settings.sparrow_token,
            "from": settings.sparrow_sender_identity,
            "to": phone[len("+977"):],  # Sparrow takes the 10-digit national number
            "text": message,
        }
    ).encode()
    raw = _post(settings.sparrow_api_url, body, {"Content-Type": "application/x-www-form-urlencoded"})

    # Sparrow answers with JSON carrying a response_code (200 = accepted).
    try:
        code = json.loads(raw).get("response_code")
    except (ValueError, AttributeError):
        code = None
    if code is not None and str(code) != "200":
        logger.error("Sparrow SMS rejected the message (response_code=%s)", code)
        raise SmsDeliveryError("Sparrow SMS rejected the message")


def _send_twilio(phone: str, message: str) -> None:
    sid, token, sender = settings.twilio_account_sid, settings.twilio_auth_token, settings.twilio_from_number
    if not (sid and token and sender):
        raise SmsDeliveryError("Twilio is not configured (TWILIO_ACCOUNT_SID / TWILIO_AUTH_TOKEN / TWILIO_FROM_NUMBER)")

    url = f"https://api.twilio.com/2010-04-01/Accounts/{sid}/Messages.json"
    body = urlencode({"To": phone, "From": sender, "Body": message}).encode()
    auth = base64.b64encode(f"{sid}:{token}".encode()).decode()
    _post(
        url,
        body,
        {"Authorization": f"Basic {auth}", "Content-Type": "application/x-www-form-urlencoded"},
    )


def _post(url: str, body: bytes, headers: dict[str, str]) -> str:
    request = Request(url, data=body, headers=headers, method="POST")
    try:
        with urlopen(request, timeout=settings.sms_http_timeout_seconds) as response:
            return response.read().decode("utf-8", "replace")
    except HTTPError as exc:
        detail = exc.read().decode("utf-8", "replace")[:300]
        logger.error("SMS provider returned HTTP %s: %s", exc.code, detail)
        raise SmsDeliveryError(f"SMS provider returned HTTP {exc.code}") from exc
    except (URLError, TimeoutError, OSError) as exc:
        logger.error("SMS provider unreachable: %s", exc)
        raise SmsDeliveryError("SMS provider unreachable") from exc
