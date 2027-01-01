"""Help & Support reports. Needs a PostgreSQL test database."""

import random

from fastapi.testclient import TestClient

from app.config import settings
from app.database import SessionLocal
from app.main import app
from app.models import User, UserRole
from app.security import create_access_token, hash_password

client = TestClient(app)


def user_headers():
    db = SessionLocal()
    user = User(full_name="Reporter", phone=f"98{random.randint(10_000_000, 99_999_999)}",
                password_hash=hash_password("secret12"), role=UserRole.customer)
    db.add(user)
    db.commit()
    token = create_access_token(str(user.id), "customer")
    db.close()
    return {"Authorization": f"Bearer {token}"}


def admin_headers():
    r = client.post("/api/admin/login",
                    json={"email": settings.admin_email, "password": settings.admin_password})
    return {"Authorization": f"Bearer {r.json()['access_token']}"}


def send(headers, category="payment", message="I was charged twice for one job."):
    return client.post("/api/support/reports", headers=headers,
                       json={"category": category, "message": message})


def test_report_reaches_admin_and_can_be_resolved():
    user, admin = user_headers(), admin_headers()
    report_id = send(user).json()["id"]
    url = "/api/admin/support-reports"
    listed = [r for r in client.get(url, headers=admin).json() if r["id"] == report_id]
    assert listed and listed[0]["user_name"] == "Reporter" and listed[0]["user_phone"]

    assert client.patch(f"{url}/{report_id}", headers=admin, json={"status": "resolved"}).status_code == 200
    assert report_id not in [r["id"] for r in client.get(url, headers=admin).json()]
    done = client.get(url + "?status=resolved", headers=admin).json()
    assert report_id in [r["id"] for r in done]


def test_validation_limit_and_access():
    user = user_headers()
    assert send(user, message="   short   ").status_code == 422
    assert send(user, category="nope").status_code == 422
    assert send({}).status_code in (401, 403)
    assert client.get("/api/admin/support-reports", headers=user).status_code == 401
    for _ in range(5):
        assert send(user).status_code == 201
    assert send(user).status_code == 429