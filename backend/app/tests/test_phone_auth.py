"""Phone-only login and SMS password reset. Needs a PostgreSQL test database."""

import random
import re
from datetime import timedelta

import pytest
from fastapi.testclient import TestClient

from app import otp
from app.config import settings
from app.database import SessionLocal
from app.main import app
from app.models import PhoneOtp, PhoneOtpSend, User, UserRole
from app.security import create_access_token, hash_password
from app.sms import SmsDeliveryError
from app.timeutils import utc_now

client = TestClient(app)
NOT_REGISTERED = "Phone number is not registered."


@pytest.fixture
def sent(monkeypatch):
    """Capture texts instead of sending them, and lift the send limits."""
    messages = []
    monkeypatch.setattr(otp, "send_sms", lambda phone, message: messages.append((phone, message)))
    monkeypatch.setattr(settings, "otp_resend_cooldown_seconds", 0)
    monkeypatch.setattr(settings, "otp_max_sends_per_ip_per_hour", 10_000)
    return messages


def new_phone():
    return f"98{random.randint(10_000_000, 99_999_999)}"


def make_user(phone, password="oldpass1", role=UserRole.customer, email=None):
    db = SessionLocal()
    user = User(full_name="Test Person", phone=phone, email=email,
                password_hash=hash_password(password), role=role)
    db.add(user)
    db.commit()
    db.refresh(user)
    db.close()
    return user


def login(phone, password, role="customer", field="phone"):
    return client.post("/api/auth/login", json={field: phone, "password": password, "role": role})


def forgot(phone):
    return client.post("/api/auth/password/forgot", json={"phone": phone})


def code_in(message):
    return re.search(r"\b\d{6}\b", message[1]).group()


def verify(phone, code):
    return client.post("/api/auth/password/verify-otp",
                       json={"phone": phone, "otp_code": code})


def reset(token, password):
    return client.post("/api/auth/password/reset",
                       json={"reset_token": token, "new_password": password})


def profile(token):
    return client.get("/api/profile/me", headers={"Authorization": f"Bearer {token}"})


def get_token(sent, phone):
    assert forgot(phone).status_code == 200
    return verify(phone, code_in(sent[-1])).json()["accounts"][0]["reset_token"]


def test_login_accepts_phone_spellings_but_not_email(sent):
    phone = new_phone()
    make_user("+977" + phone, email=f"{phone}@example.com")
    assert login(phone, "oldpass1").status_code == 200
    assert login("+977 " + phone, "oldpass1").status_code == 200
    assert login(phone, "oldpass1", field="identifier").status_code == 200  # old app builds
    assert login(f"{phone}@example.com", "oldpass1").status_code == 422
    assert login(phone, "wrong-password").status_code == 401
    assert login(phone, "oldpass1", role="provider").status_code == 401


def test_full_reset_changes_password_and_ends_old_sessions(sent):
    phone = new_phone()
    make_user(phone)  # stored the old way, without +977
    old_session = login(phone, "oldpass1").json()["access_token"]
    assert profile(old_session).status_code == 200

    token = get_token(sent, phone)
    assert sent[-1][0] == "+977" + phone and "password reset" in sent[-1][1]
    assert profile(token).status_code == 401  # a reset token is not a login token
    assert reset(token, "Newpass123!").status_code == 200

    assert login(phone, "oldpass1").status_code == 401
    new_session = login(phone, "Newpass123!").json()["access_token"]
    assert profile(new_session).status_code == 200
    assert profile(old_session).status_code == 401
    assert reset(token, "Another123!").status_code == 400  # single use


def test_tokens_issued_before_this_change_still_work(sent):
    user = make_user(new_phone())
    old_style = create_access_token(subject=str(user.id), role="customer")
    assert profile(old_style).status_code == 200


def test_unregistered_number_is_told_and_gets_no_text(sent):
    response = forgot(new_phone())
    assert response.status_code == 404 and response.json()["detail"] == NOT_REGISTERED
    assert not sent


def test_unregistered_lookups_are_limited(sent, monkeypatch):
    monkeypatch.setattr(settings, "otp_max_sends_per_ip_per_hour", 0)
    db = SessionLocal()
    db.query(PhoneOtpSend).delete()
    db.commit()
    db.close()
    assert forgot(new_phone()).status_code == 404  # the limit is at least 1
    assert forgot(new_phone()).status_code == 429


@pytest.mark.parametrize("role", [UserRole.customer, UserRole.provider])
def test_single_account_type_is_found(sent, role):
    phone = new_phone()
    make_user("+977" + phone, role=role)
    assert forgot(phone).status_code == 200
    accounts = verify(phone, code_in(sent[-1])).json()["accounts"]
    assert [a["role"] for a in accounts] == [role.value]


def test_both_account_types_reset_separately(sent):
    phone = new_phone()
    make_user("+977" + phone)
    make_user(phone[:5] + "-" + phone[5:], role=UserRole.provider)  # old formatting
    forgot(phone)
    accounts = verify(phone, code_in(sent[-1])).json()["accounts"]
    assert [a["role"] for a in accounts] == ["customer", "provider"]
    assert reset(accounts[0]["reset_token"], "Newpass123!").status_code == 200
    assert login(phone, "Newpass123!").status_code == 200
    assert login(phone, "Newpass123!", role="provider").status_code == 401


def test_code_is_single_use_and_limited_to_its_purpose(sent):
    phone = new_phone()
    make_user("+977" + phone)
    forgot(phone)
    code = code_in(sent[-1])
    signup = client.post("/api/auth/signup", json={
        "full_name": "Other", "phone": phone, "password": "Secret12!",
        "role": "customer", "otp_code": code})
    assert signup.status_code != 201
    assert verify(phone, code).status_code == 200
    assert verify(phone, code).status_code == 400


def test_wrong_and_expired_codes(sent):
    phone = new_phone()
    make_user("+977" + phone)
    forgot(phone)
    code = code_in(sent[-1])
    wrong = "000000" if code != "000000" else "111111"
    for _ in range(settings.otp_max_verify_attempts - 1):
        assert verify(phone, wrong).status_code == 400
    assert verify(phone, wrong).status_code == 429
    assert verify(phone, code).status_code == 429  # dead even with the right code

    forgot(phone)
    db = SessionLocal()
    db.query(PhoneOtp).filter(PhoneOtp.phone == "+977" + phone).update(
        {"expires_at": utc_now() - timedelta(seconds=1)})
    db.commit()
    db.close()
    assert "expired" in verify(phone, code_in(sent[-1])).json()["detail"]


def test_validation_expiry_cooldown_and_sms_failure(sent, monkeypatch):
    phone = new_phone()
    make_user("+977" + phone)
    token = get_token(sent, phone)
    assert reset(token, "123").status_code == 422
    assert reset(token, "Aa1!" + "x" * 69).status_code == 422
    assert reset(token + "x", "Newpass123!").status_code == 400
    assert forgot("12345").status_code == 422

    monkeypatch.setattr(settings, "password_reset_token_expiry_seconds", -1)
    assert reset(get_token(sent, phone), "Newpass123!").status_code == 400

    monkeypatch.setattr(settings, "otp_resend_cooldown_seconds", 60)
    assert forgot(phone).status_code == 429

    def fail(*_):
        raise SmsDeliveryError("down")

    other = new_phone()
    make_user("+977" + other)
    monkeypatch.setattr(otp, "send_sms", fail)
    assert forgot(other).status_code == 503