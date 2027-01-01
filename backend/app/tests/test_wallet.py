"""Wallet, eSewa top-ups and commission. Needs a PostgreSQL test database."""

import base64
import json
import random
import threading
import uuid
from datetime import datetime, timezone
from decimal import Decimal

import pytest
from fastapi.testclient import TestClient

from app.database import SessionLocal
from app.main import app
from app.models import Admin, Booking, BookingStatus, CustomerProfile, ProviderProfile, User, UserRole, VerificationStatus, WalletTransaction
from app.payments import PaymentGatewayError
from app.routers import wallet as wallet_router
from app.security import create_access_token, hash_password
from app.wallet import deduct_commission

client = TestClient(app)


def make(role):
    db = SessionLocal()
    user = User(full_name=f"Wallet {role.value}", phone=f"98{random.randint(10_000_000, 99_999_999)}",
                password_hash=hash_password("secret12"), role=role)
    db.add(user)
    db.flush()
    profile = ProviderProfile if role == UserRole.provider else CustomerProfile
    db.add(profile(user_id=user.id, name=user.full_name))
    db.commit()
    user_id = user.id
    db.close()
    return user_id, {"Authorization": f"Bearer {create_access_token(str(user_id), role.value)}"}


def admin_headers():
    db = SessionLocal()
    admin_id = db.query(Admin).first().id
    db.close()
    return {"Authorization": f"Bearer {create_access_token(str(admin_id), 'admin')}"}


def arrived_booking(provider_id, price="1500", extra="100"):
    customer_id, _ = make(UserRole.customer)
    db = SessionLocal()
    booking = Booking(customer_id=customer_id, provider_id=provider_id, service_category="Plumbing",
                      address="Thamel", latitude=27.7, longitude=85.3, problem_description="Leak",
                      preferred_date=datetime.now(timezone.utc), status=BookingStatus.arrived,
                      price=Decimal(price), extra_charges=Decimal(extra),
                      payment_status="paid", payment_method="cash")
    db.add(booking)
    db.commit()
    booking_id = booking.id
    db.close()
    return booking_id


@pytest.fixture
def gateway(monkeypatch):
    """A stand-in for eSewa's status API, reporting whatever `status` says."""
    state = {"status": "COMPLETE", "total": None}

    def status_check(transaction_uuid, total_amount):
        return {"transaction_uuid": transaction_uuid, "status": state["status"],
                "total_amount": state["total"] or float(total_amount),
                "ref_id": "REF" + transaction_uuid[-12:] if state["status"] == "COMPLETE" else None}

    monkeypatch.setattr(wallet_router, "status_check", status_check)
    return state


def balance(headers):
    return client.get("/api/wallet/me", headers=headers).json()["balance"]


def test_completion_charges_ten_percent_once(gateway):
    provider_id, headers = make(UserRole.provider)
    booking_id = arrived_booking(provider_id)
    url = f"/api/bookings/{booking_id}/status"
    assert client.patch(url, json={"status": "completed"}, headers=headers).status_code == 200
    assert balance(headers) == -160.0  # 10% of 1600, allowed to go negative
    assert client.patch(url, json={"status": "completed"}, headers=headers).status_code == 400

    db = SessionLocal()
    deduct_commission(db, db.get(Booking, booking_id))  # replayed
    db.commit()
    assert db.query(WalletTransaction).filter(WalletTransaction.booking_id == booking_id).count() == 1
    db.close()
    assert balance(headers) == -160.0


def test_concurrent_deductions_apply_once():
    provider_id, headers = make(UserRole.provider)
    booking_id = arrived_booking(provider_id, "1000", "0")
    errors = []

    def run():
        db = SessionLocal()
        try:
            deduct_commission(db, db.get(Booking, booking_id))
            db.commit()
        except Exception as exc:
            errors.append(exc)
        finally:
            db.close()

    threads = [threading.Thread(target=run) for _ in range(8)]
    [t.start() for t in threads]
    [t.join() for t in threads]
    assert not errors and balance(headers) == -100.0


def test_topup_is_credited_only_when_completed_and_only_once(gateway):
    _, headers = make(UserRole.provider)
    started = client.post("/api/wallet/me/topups", json={"amount": "500"}, headers=headers)
    assert started.status_code == 201
    verify = f"/api/wallet/me/topups/{started.json()['id']}/verify"

    gateway["status"] = "PENDING"
    assert client.post(verify, headers=headers).json()["status"] == "pending"
    gateway["status"], gateway["total"] = "COMPLETE", 100
    assert client.post(verify, headers=headers).status_code == 409  # wrong amount
    assert balance(headers) == 0

    gateway["total"] = None
    for _ in range(3):
        assert client.post(verify, headers=headers).json()["status"] == "completed"
    fields = started.json()["fields"]
    assert fields["signature"] and fields["total_amount"] == "500.00"
    data = base64.b64encode(json.dumps({"transaction_uuid": fields["transaction_uuid"]}).encode()).decode()
    assert "topped up" in client.get("/api/wallet/esewa/success", params={"data": data}).text
    assert balance(headers) == 500.0
    assert len(client.get("/api/wallet/me/topups", headers=headers).json()) == 1
    assert len(client.get("/api/wallet/me/transactions", headers=headers).json()) == 1


def test_cancelled_payment_and_access_rules(gateway):
    _, headers = make(UserRole.provider)
    _, other = make(UserRole.provider)
    _, customer = make(UserRole.customer)
    started = client.post("/api/wallet/me/topups", json={"amount": "200"}, headers=headers).json()
    verify = f"/api/wallet/me/topups/{started['id']}/verify"
    assert client.post(verify, headers=other).status_code == 404
    assert client.get("/api/wallet/me", headers=customer).status_code == 403
    assert client.get("/api/admin/wallets", headers=headers).status_code in (401, 403)
    assert client.post("/api/wallet/me/topups", json={"amount": "5"}, headers=headers).status_code == 400
    gateway["status"] = "CANCELED"
    assert client.post(verify, headers=headers).json()["status"] == "canceled"
    assert balance(headers) == 0


def test_esewa_unreachable_credits_nothing(monkeypatch):
    def down(*_):
        raise PaymentGatewayError("down")

    monkeypatch.setattr(wallet_router, "status_check", down)
    _, headers = make(UserRole.provider)
    started = client.post("/api/wallet/me/topups", json={"amount": "100"}, headers=headers).json()
    assert client.post(f"/api/wallet/me/topups/{started['id']}/verify", headers=headers).status_code == 502
    assert balance(headers) == 0


def test_admin_view_and_adjustment():
    provider_id, headers = make(UserRole.provider)
    admin = admin_headers()
    body = {"amount": "250", "reason": "Cash received at office", "request_id": str(uuid.uuid4())}
    url = f"/api/admin/wallets/{provider_id}/adjust"
    assert client.post(url, json=body, headers=admin).status_code == 200
    assert client.post(url, json=body, headers=admin).status_code == 200  # retried
    assert client.post(url, json={**body, "amount": "900"}, headers=admin).status_code == 409
    assert balance(headers) == 250.0
    listing = client.get("/api/admin/wallets", headers=admin).json()
    assert any(w["provider_id"] == str(provider_id) and w["balance"] == 250.0 for w in listing["wallets"])
    detail = client.get(f"/api/admin/wallets/{provider_id}", headers=admin).json()
    assert [t["kind"] for t in detail["transactions"]] == ["adjustment"]


def test_emergency_job_is_charged_on_completion():
    provider_id, provider = make(UserRole.provider)
    _, customer = make(UserRole.customer)
    lat, lon = 26.4525, 87.2718  # away from providers other tests create
    db = SessionLocal()
    db.query(ProviderProfile).filter(ProviderProfile.user_id == provider_id).update({
        "service_category": "Plumbing", "verification_status": VerificationStatus.verified,
        "availability": True, "emergency_available": True, "latitude": lat, "longitude": lon,
        "location_updated_at": datetime.now(timezone.utc),
    })
    db.commit()
    db.close()

    request = client.post("/api/emergency/requests", headers=customer, json={
        "service_category": "Plumbing", "job_title": None, "address": "Biratnagar",
        "latitude": lat, "longitude": lon, "problem_description": "Pipe burst in the kitchen",
    })
    assert request.status_code == 201, request.text
    accepted = client.post(f"/api/emergency/requests/{request.json()['id']}/accept", headers=provider)
    assert accepted.status_code == 200, accepted.text

    db = SessionLocal()
    booking = db.query(Booking).filter(Booking.provider_id == provider_id).one()
    booking_id, price = booking.id, booking.price
    db.close()
    url = f"/api/bookings/{booking_id}"
    for step in ("on_the_way", "arrived"):
        current = client.get("/api/bookings/me", headers=provider).json()
        if next(b for b in current if b["id"] == str(booking_id))["status"] in ("accepted", "on_the_way"):
            client.patch(f"{url}/status", json={"status": step}, headers=provider)
    assert client.patch(f"{url}/charges", json={"extra_charges": 300}, headers=provider).status_code == 200
    assert balance(provider) == 0  # nothing is taken before completion
    assert client.post(f"{url}/payment/cash/received", headers=provider).status_code == 200
    done = client.patch(f"{url}/status", json={"status": "completed"}, headers=provider)
    assert done.status_code == 200, done.text

    rows = client.get("/api/wallet/me/transactions", headers=provider).json()
    assert len(rows) == 1 and "emergency request" in rows[0]["description"]
    assert rows[0]["amount"] == -float((price + 300) / 10)