"""
One-time database setup and upgrade. Run it once for each database, and
again after an update that changes the database:

    python -m app.db_upgrade

Every step is safe to repeat.
"""

from sqlalchemy import exists, text

from app.database import Base, SessionLocal, engine
from app.earnings import backfill_earnings
from app.models import Booking, BookingHistory, BookingStatus


def upgrade_schema() -> None:
    """Add columns and indexes that create_all() does not."""
    statements = [
        "ALTER TABLE provider_profiles ADD COLUMN IF NOT EXISTS emergency_available BOOLEAN NOT NULL DEFAULT false",
        "ALTER TABLE provider_profiles ADD COLUMN IF NOT EXISTS latitude DOUBLE PRECISION",
        "ALTER TABLE provider_profiles ADD COLUMN IF NOT EXISTS longitude DOUBLE PRECISION",
        "ALTER TABLE provider_profiles ADD COLUMN IF NOT EXISTS location_updated_at TIMESTAMPTZ",
        "ALTER TABLE bookings ADD COLUMN IF NOT EXISTS extra_charges NUMERIC(10,2) NOT NULL DEFAULT 0",
        "ALTER TABLE bookings ADD COLUMN IF NOT EXISTS extra_charge_note VARCHAR(500)",
        "ALTER TABLE bookings ADD COLUMN IF NOT EXISTS payment_status VARCHAR(20) NOT NULL DEFAULT 'unpaid'",
        "ALTER TABLE bookings ADD COLUMN IF NOT EXISTS payment_transaction_uuid VARCHAR(100)",
        "ALTER TABLE bookings ADD COLUMN IF NOT EXISTS payment_reference VARCHAR(100)",
        "ALTER TABLE bookings ADD COLUMN IF NOT EXISTS payment_updated_at TIMESTAMPTZ",
        "ALTER TABLE bookings ADD COLUMN IF NOT EXISTS payment_method VARCHAR(20)",
        "UPDATE bookings SET payment_method = 'esewa' WHERE payment_status = 'paid' AND payment_method IS NULL",
        "ALTER TABLE bookings ADD COLUMN IF NOT EXISTS cancellation_reason TEXT",
        "ALTER TABLE bookings ADD COLUMN IF NOT EXISTS cancelled_by VARCHAR(20)",
        "ALTER TABLE bookings ADD COLUMN IF NOT EXISTS cancelled_at TIMESTAMPTZ",
        "CREATE UNIQUE INDEX IF NOT EXISTS uq_bookings_payment_transaction_uuid ON bookings(payment_transaction_uuid) WHERE payment_transaction_uuid IS NOT NULL",
    ]
    statements += [
        "ALTER TABLE customer_profiles ADD COLUMN IF NOT EXISTS date_of_birth DATE",
        "ALTER TABLE customer_profiles ADD COLUMN IF NOT EXISTS gender VARCHAR(10)",
    ]
    statements += [
        "ALTER TABLE users ADD COLUMN IF NOT EXISTS token_version INTEGER NOT NULL DEFAULT 0",
        "ALTER TABLE phone_otps ADD COLUMN IF NOT EXISTS purpose VARCHAR(20) NOT NULL DEFAULT 'signup'",
    ]
    # Older databases may have a payment_attempts table created by an earlier
    # version of the model. create_all() never alters existing tables, so add
    # any columns the current model expects.
    statements += [
        "ALTER TABLE payment_attempts ADD COLUMN IF NOT EXISTS amount NUMERIC(10,2) NOT NULL DEFAULT 0",
        "ALTER TABLE payment_attempts ADD COLUMN IF NOT EXISTS status VARCHAR(20) NOT NULL DEFAULT 'pending'",
        "ALTER TABLE payment_attempts ADD COLUMN IF NOT EXISTS reference VARCHAR(100)",
        "ALTER TABLE payment_attempts ADD COLUMN IF NOT EXISTS raw_response TEXT",
        "ALTER TABLE payment_attempts ADD COLUMN IF NOT EXISTS created_at TIMESTAMPTZ DEFAULT now()",
        "ALTER TABLE payment_attempts ADD COLUMN IF NOT EXISTS updated_at TIMESTAMPTZ DEFAULT now()",
        "CREATE UNIQUE INDEX IF NOT EXISTS uq_payment_attempts_transaction_uuid ON payment_attempts(transaction_uuid)",
    ]
    # One transaction each, so finished steps stay done if a later one fails.
    for statement in statements:
        with engine.begin() as connection:
            connection.execute(text(statement))


def backfill_booking_history() -> None:
    """
    Give every booking that predates the history log a "created" entry, at
    the time it really was created. Only that is known about old bookings,
    so nothing is guessed about their later status changes. Idempotent: it
    only touches bookings that have no history at all.
    """
    db = SessionLocal()
    try:
        missing = db.query(Booking).filter(~exists().where(BookingHistory.booking_id == Booking.id)).all()
        for booking in missing:
            db.add(
                BookingHistory(
                    booking_id=booking.id,
                    event="created",
                    to_status=BookingStatus.pending.value,
                    actor_role="customer",
                    actor_id=booking.customer_id,
                    created_at=booking.created_at,
                )
            )
        db.commit()
    finally:
        db.close()


def backfill_old_earnings() -> None:
    # Credit bookings paid before earnings existed. Idempotent, so it is a
    # no-op once caught up.
    db = SessionLocal()
    try:
        added = backfill_earnings(db)
        if added:
            print(f"Backfilled earnings for {added} previously paid bookings")
    finally:
        db.close()


def main() -> None:
    Base.metadata.create_all(bind=engine)
    upgrade_schema()
    backfill_booking_history()
    backfill_old_earnings()
    print("Database is up to date.")


if __name__ == "__main__":
    main()