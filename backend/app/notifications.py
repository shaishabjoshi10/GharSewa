"""
Notifications for important booking events.

These helpers only add rows to the caller's session; the caller commits, so a
notification is stored together with the event that caused it.

  event                    customer                   provider
  -----------------------  -------------------------  ---------------------
  booking request sent     "Booking request sent"     "New booking request"
  accepted / rejected      yes                        -
  booking cancelled        "Booking cancelled"        "Booking cancelled" / "Cancellation approved"
  reschedule requested     "Reschedule request sent"  "Reschedule requested"
  reschedule answered      approved / declined        "Booking rescheduled" (when approved)
  cancellation requested   "Cancellation requested"   "Cancellation request sent"
  cancellation declined    -                          "Cancellation declined"
  request withdrawn        (to the other party)       (to the other party)
  on the way / arrived     yes                        -
  payment successful       "Payment successful"       "Payment received"
  cash received            "Cash payment received"    "Cash payment recorded"
  booking completed        "Booking completed"        -

Customer text never names the provider (customers aren't shown who was
assigned).
"""

from datetime import datetime

from app.models import Booking, BookingStatus, Notification
from app.timeutils import to_nepal

_MONTHS = ("Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec")


def _add(db, user_id, booking, title, message):
    db.add(Notification(user_id=user_id, booking_id=booking.id, title=title, message=message))


def _job(booking: Booking) -> str:
    return booking.job_title or booking.service_category or "service"


def _when(moment: datetime) -> str:
    """A date and time as people in Nepal read it, e.g. "7 Mar, 10:30 AM"."""
    local = to_nepal(moment)
    return f"{local.day} {_MONTHS[local.month - 1]}, {local.strftime('%I:%M %p').lstrip('0')}"


def _because(reason: str | None) -> str:
    return f" Reason: {reason}" if reason else ""


def notify_booking_created(db, booking: Booking, customer_name: str) -> None:
    """Call after db.flush() so booking.id exists."""
    job = _job(booking)
    _add(db, booking.customer_id, booking, "Booking request sent",
         f"Your request for {job} has been sent.")
    _add(db, booking.provider_id, booking, "New booking request",
         f"{customer_name} requested {job}.")


def notify_status_change(db, booking: Booking, status: BookingStatus, customer_name: str) -> None:
    job = _job(booking)
    customer = booking.customer_id

    if status == BookingStatus.accepted:
        _add(db, customer, booking, "Booking accepted", f"Your {job} booking was accepted.")
    elif status == BookingStatus.rejected:
        _add(db, customer, booking, "Booking rejected", f"Your {job} request was not accepted.")
    elif status == BookingStatus.on_the_way:
        _add(db, customer, booking, "Provider on the way", f"Your provider is on the way for {job}.")
    elif status == BookingStatus.arrived:
        _add(db, customer, booking, "Provider arrived", f"Your provider has arrived for {job}.")
    elif status == BookingStatus.completed:
        _add(db, customer, booking, "Booking completed", f"Your {job} booking is completed.")


def notify_payment_successful(db, booking: Booking, customer_name: str) -> None:
    """Call once, when a payment first becomes 'paid'."""
    job = _job(booking)
    _add(db, booking.customer_id, booking, "Payment successful", f"Your payment for {job} was successful.")
    _add(db, booking.provider_id, booking, "Payment received", f"{customer_name} paid for {job}.")


def notify_cash_received(db, booking: Booking, customer_name: str) -> None:
    """Call once, when the provider confirms they were paid in cash."""
    job = _job(booking)
    _add(db, booking.customer_id, booking, "Cash payment received", f"Your cash payment for {job} was received.")
    _add(db, booking.provider_id, booking, "Cash payment recorded", f"You recorded a cash payment from {customer_name} for {job}.")


def notify_cancelled(db, booking: Booking, cancelled_by: str, reason: str | None, customer_name: str) -> None:
    """
    Call once, when a booking becomes cancelled. `cancelled_by` is "customer"
    (they cancelled it) or "provider" (they asked to, and the customer approved).
    """
    job = _job(booking)
    if cancelled_by == "customer":
        _add(db, booking.customer_id, booking, "Booking cancelled", f"You cancelled your {job} booking.")
        _add(db, booking.provider_id, booking, "Booking cancelled",
             f"{customer_name} cancelled their {job} booking.{_because(reason)}")
    else:
        _add(db, booking.customer_id, booking, "Booking cancelled",
             f"Your {job} booking was cancelled at the service professional's request.{_because(reason)}")
        _add(db, booking.provider_id, booking, "Cancellation approved",
             f"{customer_name} approved your request to cancel the {job} booking.")


def notify_reschedule_requested(db, booking: Booking, customer_name: str, proposed: datetime) -> None:
    job = _job(booking)
    _add(db, booking.customer_id, booking, "Reschedule request sent",
         f"Your request to move {job} to {_when(proposed)} was sent.")
    _add(db, booking.provider_id, booking, "Reschedule requested",
         f"{customer_name} asked to move {job} from {_when(booking.preferred_date)} to {_when(proposed)}.")


def notify_reschedule_answered(db, booking: Booking, approved: bool, note: str | None, old_date: datetime) -> None:
    """Call after booking.preferred_date has been updated (when approved)."""
    job = _job(booking)
    if approved:
        _add(db, booking.customer_id, booking, "Reschedule approved",
             f"Your {job} booking is now on {_when(booking.preferred_date)}.")
        _add(db, booking.provider_id, booking, "Booking rescheduled",
             f"{job} moved from {_when(old_date)} to {_when(booking.preferred_date)}.")
    else:
        _add(db, booking.customer_id, booking, "Reschedule declined",
             f"Your request to move {job} wasn't accepted. It stays on {_when(booking.preferred_date)}.{_because(note)}")


def notify_cancellation_requested(db, booking: Booking, reason: str, customer_name: str) -> None:
    job = _job(booking)
    _add(db, booking.customer_id, booking, "Cancellation requested",
         f"Your service professional asked to cancel your {job} booking. Reason: {reason} "
         "Open the booking to approve or decline.")
    _add(db, booking.provider_id, booking, "Cancellation request sent",
         f"You asked to cancel the {job} booking for {customer_name}. Waiting for their answer.")


def notify_cancellation_declined(db, booking: Booking, customer_name: str, note: str | None) -> None:
    job = _job(booking)
    _add(db, booking.provider_id, booking, "Cancellation declined",
         f"{customer_name} declined your request to cancel {job}. The booking stands.{_because(note)}")


def notify_request_withdrawn(db, booking: Booking, kind: str, customer_name: str) -> None:
    """The requester took their own pending request back; tell the other party."""
    job = _job(booking)
    if kind == "reschedule":
        _add(db, booking.provider_id, booking, "Reschedule request withdrawn",
             f"{customer_name} withdrew their request to move {job}. It stays on {_when(booking.preferred_date)}.")
    else:
        _add(db, booking.customer_id, booking, "Cancellation request withdrawn",
             f"Your service professional withdrew their request to cancel {job}. Your booking stands.")