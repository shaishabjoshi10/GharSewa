"""Customer Edit Profile. Needs a PostgreSQL test database."""

import random
from datetime import date, timedelta

from fastapi.testclient import TestClient

from app.database import SessionLocal
from app.main import app
from app.models import User, UserRole
from app.security import create_access_token, hash_password

client = TestClient(app)


def make(role=UserRole.customer):
    db = SessionLocal()
    user = User(full_name="Old Name", phone=f"98{random.randint(10_000_000, 99_999_999)}",
                password_hash=hash_password("secret12"), role=role)
    db.add(user)
    db.commit()
    token = create_access_token(str(user.id), role.value)
    phone = user.phone
    db.close()
    return {"Authorization": f"Bearer {token}"}, phone


def save(headers, **changes):
    body = {"full_name": "New Name", "email": None, "date_of_birth": None, "gender": None, **changes}
    return client.put("/api/profile/me/personal", json=body, headers=headers)


def test_saves_and_returns_details():
    headers, phone = make()
    email = f"{phone}@example.com"
    r = save(headers, email=email.upper(), date_of_birth="2000-01-31", gender="female")
    assert r.status_code == 200, r.text
    saved = client.get("/api/profile/me", headers=headers).json()
    assert (saved["name"], saved["email"], saved["phone"]) == ("New Name", email, phone)
    assert (saved["date_of_birth"], saved["gender"]) == ("2000-01-31", "female")
    login = client.post("/api/auth/login", json={"phone": phone, "password": "secret12", "role": "customer"})
    assert login.json()["user"]["full_name"] == "New Name"

    assert save(headers).json()["email"] is None  # null clears a field


def test_validation():
    headers, _ = make()
    tomorrow_plus = (date.today() + timedelta(days=3)).isoformat()
    for bad in ({"full_name": " "}, {"full_name": "R2D2"}, {"email": "nope"},
                {"date_of_birth": tomorrow_plus}, {"date_of_birth": "1800-01-01"}, {"gender": "x"}):
        assert save(headers, **bad).status_code == 422, bad
    assert save(headers, full_name="शैशव जोशी").status_code == 200


def test_duplicate_email_and_wrong_role():
    first, phone = make()
    second, _ = make()
    email = f"{phone}@example.com"
    assert save(first, email=email).status_code == 200
    assert save(second, email=email).status_code == 409
    assert save(first, email=email).status_code == 200  # keeping your own is fine
    provider, _ = make(UserRole.provider)
    assert save(provider).status_code == 403
    assert save({}).status_code in (401, 403)
