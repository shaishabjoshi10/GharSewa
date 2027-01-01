"""Email verification links. Needs a PostgreSQL test database."""

import random
import re
import smtplib
from datetime import timedelta

import pytest
from fastapi.testclient import TestClient

from app import email_verification, mailer
from app.config import settings
from app.database import SessionLocal
from app.main import app
from app.models import EmailVerification, ProviderProfile, User, UserRole
from app.security import create_access_token, hash_password
from app.timeutils import utc_now

client = TestClient(app)


@pytest.fixture
def sent(monkeypatch):
    messages = []
    monkeypatch.setattr(email_verification, "send_email", lambda to, subject, text, html: messages.append((to, text)))
    monkeypatch.setattr(settings, "app_public_url", "http://testserver")
    monkeypatch.setattr(settings, "email_resend_cooldown_seconds", 0)
    monkeypatch.setattr(settings, "email_max_sends_per_ip_per_hour", 10_000)
    return messages


def make(role=UserRole.customer):
    db = SessionLocal()
    user = User(full_name="Test Person", phone=f"98{random.randint(10_000_000, 99_999_999)}",
                password_hash=hash_password("secret12"), role=role)
    db.add(user)
    db.commit()
    if role == UserRole.provider:
        db.add(ProviderProfile(user_id=user.id, name=user.full_name))
        db.commit()
    headers = {"Authorization": f"Bearer {create_access_token(str(user.id), role.value)}"}
    email = f"{user.phone}@example.com"
    db.close()
    return headers, email


def send(headers, email):
    return client.post("/api/email/send", json={"email": email}, headers=headers)


def verified(headers, email):
    return client.get("/api/email/status", params={"email": email}, headers=headers).json()["verified"]


def token_in(message):
    return re.search(r"token=([\w-]+)", message[1]).group(1)


def save_customer(headers, email):
    return client.put("/api/profile/me/personal", headers=headers,
                      json={"full_name": "Test Person", "email": email})


def save_provider(headers, **body):
    return client.put("/api/profile/me", headers=headers, json=body)


def test_customer_verifies_saved_email_and_changing_it_unverifies(sent):
    headers, email = make()
    assert send(headers, email).status_code == 400  # not saved yet
    assert save_customer(headers, email).status_code == 200
    assert send(headers, email.upper()).status_code == 200
    token = token_in(sent[-1])

    page = client.get("/api/email/verify", params={"token": token})
    assert page.status_code == 200 and email in page.text
    assert not verified(headers, email)  # opening the link alone changes nothing
    assert client.post("/api/email/verify", data={"token": token}).status_code == 200
    assert verified(headers, email)
    assert send(headers, email).status_code == 409

    assert save_customer(headers, "other@example.com").status_code == 200
    assert not verified(headers, "other@example.com")


def test_provider_must_verify_before_saving_email(sent):
    headers, email = make(UserRole.provider)
    blocked = save_provider(headers, alternative_email=email, bio="Ten years of plumbing")
    assert blocked.status_code == 403
    assert client.get("/api/profile/me", headers=headers).json()["bio"] is None

    assert send(headers, email).status_code == 200
    client.post("/api/email/verify", data={"token": token_in(sent[-1])})
    assert save_provider(headers, alternative_email=email.upper()).status_code == 200
    assert save_provider(headers, alternative_email="new@example.com").status_code == 403
    assert save_provider(headers, availability=False).status_code == 200


def test_existing_provider_can_still_edit_profile(sent):
    headers, email = make(UserRole.provider)
    db = SessionLocal()
    user_id = client.get("/api/profile/me", headers=headers).json()["user_id"]
    db.query(ProviderProfile).filter(ProviderProfile.user_id == user_id).update({"alternative_email": email})
    db.commit()
    db.close()
    assert save_provider(headers, alternative_email=email, bio="Updated bio text").status_code == 200


def test_resend_replaces_link_and_links_expire_and_are_private(sent):
    headers, email = make(UserRole.provider)
    send(headers, email)
    first = token_in(sent[-1])
    send(headers, email)
    second = token_in(sent[-1])
    assert client.post("/api/email/verify", data={"token": first}).status_code == 400

    db = SessionLocal()
    db.query(EmailVerification).filter(EmailVerification.email == email).update(
        {"expires_at": utc_now() - timedelta(seconds=1)})
    db.commit()
    db.close()
    assert client.post("/api/email/verify", data={"token": second}).status_code == 400
    assert not verified(headers, email)

    send(headers, email)
    client.post("/api/email/verify", data={"token": token_in(sent[-1])})
    other, _ = make(UserRole.provider)
    assert not verified(other, email)  # verification belongs to one account


def test_limits_failures_and_auth(sent, monkeypatch):
    headers, email = make(UserRole.provider)
    assert client.post("/api/email/send", json={"email": email}).status_code in (401, 403)
    assert send(headers, "nope").status_code == 422

    def refuse(*_a, **_k):
        raise smtplib.SMTPAuthenticationError(535, b"bad")

    monkeypatch.setattr(email_verification, "send_email", mailer.send_email)
    monkeypatch.setattr(settings, "email_provider", "gmail")
    monkeypatch.setattr(settings, "smtp_username", "x@gmail.com")
    monkeypatch.setattr(settings, "smtp_password", "abcd efgh")
    monkeypatch.setattr(smtplib, "SMTP", refuse)
    assert send(headers, email).status_code == 503

    monkeypatch.setattr(email_verification, "send_email", lambda *a: None)
    monkeypatch.setattr(settings, "email_resend_cooldown_seconds", 60)
    assert send(headers, email).status_code == 200  # the failed try didn't count
    assert send(headers, email).status_code == 429
    monkeypatch.setattr(settings, "email_resend_cooldown_seconds", 0)
    monkeypatch.setattr(settings, "email_max_sends_per_hour", 1)
    assert send(headers, email).status_code == 429
