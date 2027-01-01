"""Integration tests for the emergency workflow. Needs a PostgreSQL (see DATABASE_URL)."""
import threading
import uuid
from datetime import datetime, timedelta, timezone

import pytest
from fastapi.testclient import TestClient

from app.database import SessionLocal
from app.main import app
from app.models import (
    Booking, BookingStatus, EmergencyOffer, EmergencyRequest, Notification, ProviderProfile,
    User, UserRole, VerificationStatus, CustomerProfile,
)
from app.security import create_access_token, hash_password

client = TestClient(app)
LAT, LON = 27.7172, 85.3240


@pytest.fixture(autouse=True)
def clean_db():
    from sqlalchemy import text
    from app.database import engine
    with engine.begin() as c:
        c.execute(text("TRUNCATE users, bookings, emergency_requests, emergency_offers, notifications CASCADE"))
    yield


def _user(db, role, name, phone):
    u = User(full_name=name, phone=phone, password_hash=hash_password("x"), role=role)
    db.add(u); db.flush()
    return u


def _provider(db, name, category="Plumbing", dlat=0.0, **over):
    u = _user(db, UserRole.provider, name, "98" + uuid.uuid4().hex[:8].replace("a", "1")[:8])
    fields = dict(
        user_id=u.id, name=name, service_category=category, experience="3-5 years",
        verification_status=VerificationStatus.verified, availability=True,
        emergency_available=True, latitude=LAT + dlat, longitude=LON,
        location_updated_at=datetime.now(timezone.utc),
    )
    fields.update(over)
    db.add(ProviderProfile(**fields)); db.commit()
    return u


def _customer(db, name="Cust"):
    u = _user(db, UserRole.customer, name, "97" + uuid.uuid4().hex[:8].replace("a", "2")[:8])
    db.add(CustomerProfile(user_id=u.id, name=name)); db.commit()
    return u


def _h(user):
    return {"Authorization": "Bearer " + create_access_token(str(user.id), user.role.value)
            if _takes_role() else "Bearer " + create_access_token(str(user.id))}


def _takes_role():
    import inspect
    from app.security import create_access_token as c
    return len(inspect.signature(c).parameters) > 1


BODY = dict(service_category="Plumbing", job_title=None, address="Thamel, Kathmandu",
            latitude=LAT, longitude=LON, problem_description="Pipe burst in the kitchen")


@pytest.fixture
def world():
    db = SessionLocal()
    cust = _customer(db)
    near = [_provider(db, f"Near{i}") for i in range(3)]
    yield db, cust, near
    db.close()


def test_full_flow(world):
    db, cust, near = world
    far = _provider(db, "Far", dlat=0.5)                       # ~55 km away
    elec = _provider(db, "Elec", category="Electrical")        # wrong trade
    off = _provider(db, "Off", emergency_available=False)      # switched off
    stale = _provider(db, "Stale", location_updated_at=datetime.now(timezone.utc) - timedelta(hours=1))

    r = client.post("/api/emergency/requests", json=BODY, headers=_h(cust))
    assert r.status_code == 201, r.text
    req = r.json()
    assert req["status"] == "open" and req["providers_notified"] == 3 and req["assigned_provider"] is None
    # No booking yet, and the normal booking path was not used.
    assert db.query(Booking).filter(Booking.customer_id == cust.id).count() == 0

    # 1. only eligible providers are notified
    for p in near:
        titles = [n.title for n in db.query(Notification).filter(Notification.user_id == p.id)]
        assert "Emergency request available" in titles
        inc = client.get("/api/emergency/requests/incoming", headers=_h(p)).json()
        assert [i["id"] for i in inc] == [req["id"]]
        assert "customer_name" not in inc[0] and "latitude" not in inc[0]
    for p in (far, elec, off, stale):
        assert client.get("/api/emergency/requests/incoming", headers=_h(p)).json() == []
        assert client.post(f"/api/emergency/requests/{req['id']}/accept", headers=_h(p)).status_code == 404

    # 2. reject
    assert client.post(f"/api/emergency/requests/{req['id']}/reject", headers=_h(near[0])).status_code == 204
    assert client.get("/api/emergency/requests/incoming", headers=_h(near[0])).json() == []
    assert client.post(f"/api/emergency/requests/{req['id']}/accept", headers=_h(near[0])).status_code == 409

    # 3. accept -> assigned
    a = client.post(f"/api/emergency/requests/{req['id']}/accept", headers=_h(near[1]))
    assert a.status_code == 200, a.text
    booking_id = a.json()["booking_id"]
    # 5. nobody else can take it
    assert client.post(f"/api/emergency/requests/{req['id']}/accept", headers=_h(near[2])).status_code == 409
    assert client.post(f"/api/emergency/requests/{req['id']}/reject", headers=_h(near[2])).status_code == 409
    assert client.get("/api/emergency/requests/incoming", headers=_h(near[2])).json() == []
    # retry by the winner is idempotent
    assert client.post(f"/api/emergency/requests/{req['id']}/accept", headers=_h(near[1])).json()["booking_id"] == booking_id

    # 4. customer sees provider
    got = client.get(f"/api/emergency/requests/{req['id']}", headers=_h(cust)).json()
    assert got["status"] == "accepted" and got["assigned_provider"]["name"] == "Near1"
    assert got["assigned_provider"]["phone"] and got["booking_id"] == booking_id
    b = client.get(f"/api/bookings/{booking_id}", headers=_h(cust)).json()
    assert b["status"] == "accepted" and b["emergency_provider"]["name"] == "Near1"
    assert [n.title for n in db.query(Notification).filter(Notification.user_id == cust.id)].count("Provider assigned") == 1
    # provider continues through the normal flow
    s = client.patch(f"/api/bookings/{booking_id}/status", json={"status": "on_the_way"}, headers=_h(near[1]))
    assert s.status_code == 200, s.text
    assert db.query(Booking).filter(Booking.customer_id == cust.id).count() == 1


def test_concurrent_accepts_only_one_wins():
    db = SessionLocal()
    cust = _customer(db)
    provs = [_provider(db, f"Race{i}") for i in range(8)]
    req = client.post("/api/emergency/requests", json=BODY, headers=_h(cust)).json()
    barrier = threading.Barrier(len(provs))
    codes = []

    def go(p):
        c = TestClient(app)
        barrier.wait()
        codes.append(c.post(f"/api/emergency/requests/{req['id']}/accept", headers=_h(p)).status_code)

    ts = [threading.Thread(target=go, args=(p,)) for p in provs]
    [t.start() for t in ts]; [t.join() for t in ts]
    assert sorted(codes) == [200] + [409] * 7, codes
    db.expire_all()
    assert db.query(Booking).filter(Booking.customer_id == cust.id).count() == 1
    assert db.query(EmergencyOffer).filter_by(request_id=req["id"], status="accepted").count() == 1
    db.close()


def test_provider_cannot_win_two_requests_at_once():
    db = SessionLocal()
    c1, c2 = _customer(db, "A"), _customer(db, "B")
    p = _provider(db, "Solo")
    r1 = client.post("/api/emergency/requests", json=BODY, headers=_h(c1)).json()
    r2 = client.post("/api/emergency/requests", json=BODY, headers=_h(c2)).json()
    assert client.post(f"/api/emergency/requests/{r1['id']}/accept", headers=_h(p)).status_code == 200
    # now booked around "now", so the second must be refused
    assert client.post(f"/api/emergency/requests/{r2['id']}/accept", headers=_h(p)).status_code == 409
    assert client.get("/api/emergency/requests/incoming", headers=_h(p)).json() == []
    db.close()



def test_customer_cannot_send_second_emergency_until_provider_completes_booking(world):
    db, cust, near = world
    first = client.post("/api/emergency/requests", json=BODY, headers=_h(cust))
    assert first.status_code == 201, first.text
    request_id = first.json()["id"]

    accepted = client.post(f"/api/emergency/requests/{request_id}/accept", headers=_h(near[0]))
    assert accepted.status_code == 200, accepted.text
    booking_id = accepted.json()["booking_id"]

    # An accepted emergency is still active even though it is no longer open.
    active = client.get("/api/emergency/requests/active", headers=_h(cust))
    assert active.status_code == 200 and active.json()["status"] == "accepted"
    second = client.post("/api/emergency/requests", json=BODY, headers=_h(cust))
    assert second.status_code == 409
    assert "active emergency booking" in second.json()["detail"].lower()

    # Only the provider's completed booking status releases the customer.
    booking = db.get(Booking, uuid.UUID(booking_id))
    booking.status = BookingStatus.completed
    db.commit()

    active = client.get("/api/emergency/requests/active", headers=_h(cust))
    assert active.status_code == 200 and active.json() is None
    old_request = client.get(f"/api/emergency/requests/{request_id}", headers=_h(cust))
    assert old_request.status_code == 200 and old_request.json()["status"] == "completed"

    second = client.post("/api/emergency/requests", json=BODY, headers=_h(cust))
    assert second.status_code == 201, second.text

@pytest.mark.parametrize("state,expected", [
    (BookingStatus.accepted, 409), (BookingStatus.on_the_way, 409), (BookingStatus.arrived, 409),
    (BookingStatus.cancelled, 201), (BookingStatus.rejected, 201), (BookingStatus.completed, 201),
])
def test_booking_status_controls_new_emergency(world, state, expected):
    db, cust, near = world
    req = client.post("/api/emergency/requests", json=BODY, headers=_h(cust)).json()
    accepted = client.post(f"/api/emergency/requests/{req['id']}/accept", headers=_h(near[0])).json()
    db.get(Booking, uuid.UUID(accepted["booking_id"])).status = state
    db.commit()
    assert client.post("/api/emergency/requests", json=BODY, headers=_h(cust)).status_code == expected


def test_incoming_request_includes_customer_location(world):
    _, cust, near = world
    client.post("/api/emergency/requests", json=BODY, headers=_h(cust))
    item = client.get("/api/emergency/requests/incoming", headers=_h(near[0])).json()[0]
    assert (item["address"], item["latitude"], item["longitude"]) == (BODY["address"], LAT, LON)


def test_duplicate_open_request_rejected(world):
    db, cust, _ = world
    assert client.post("/api/emergency/requests", json=BODY, headers=_h(cust)).status_code == 201
    assert client.post("/api/emergency/requests", json=BODY, headers=_h(cust)).status_code == 409


def test_all_reject_marks_unfilled_and_notifies(world):
    db, cust, near = world
    req = client.post("/api/emergency/requests", json=BODY, headers=_h(cust)).json()
    for p in near:
        assert client.post(f"/api/emergency/requests/{req['id']}/reject", headers=_h(p)).status_code == 204
    assert client.get(f"/api/emergency/requests/{req['id']}", headers=_h(cust)).json()["status"] == "unfilled"
    assert client.post("/api/emergency/requests", json=BODY, headers=_h(cust)).status_code == 201  # can retry


def test_cancel_and_expiry(world):
    db, cust, near = world
    req = client.post("/api/emergency/requests", json=BODY, headers=_h(cust)).json()
    assert client.post(f"/api/emergency/requests/{req['id']}/cancel", headers=_h(cust)).json()["status"] == "cancelled"
    assert client.post(f"/api/emergency/requests/{req['id']}/accept", headers=_h(near[0])).status_code == 409

    req2 = client.post("/api/emergency/requests", json=BODY, headers=_h(cust)).json()
    db.query(EmergencyRequest).filter_by(id=req2["id"]).update(
        {"expires_at": datetime.now(timezone.utc) - timedelta(seconds=1)})
    db.commit()
    assert client.get("/api/emergency/requests/incoming", headers=_h(near[0])).json() == []
    assert client.post(f"/api/emergency/requests/{req2['id']}/accept", headers=_h(near[0])).status_code == 409
    assert client.get(f"/api/emergency/requests/{req2['id']}", headers=_h(cust)).json()["status"] == "expired"
    assert client.get("/api/emergency/requests/active", headers=_h(cust)).json() is None


def test_cannot_cancel_after_accept(world):
    db, cust, near = world
    req = client.post("/api/emergency/requests", json=BODY, headers=_h(cust)).json()
    client.post(f"/api/emergency/requests/{req['id']}/accept", headers=_h(near[0]))
    assert client.post(f"/api/emergency/requests/{req['id']}/cancel", headers=_h(cust)).status_code == 409


def test_roles_and_validation(world):
    db, cust, near = world
    assert client.post("/api/emergency/requests", json=BODY, headers=_h(near[0])).status_code == 403
    assert client.get("/api/emergency/requests/incoming", headers=_h(cust)).status_code == 403
    assert client.post("/api/emergency/requests", json={**BODY, "service_category": "Cleaning"}, headers=_h(cust)).status_code == 400
    assert client.post("/api/emergency/requests", json={**BODY, "problem_description": "short"}, headers=_h(cust)).status_code == 422
    # someone else's request
    other = _customer(db, "Other")
    req = client.post("/api/emergency/requests", json=BODY, headers=_h(cust)).json()
    assert client.get(f"/api/emergency/requests/{req['id']}", headers=_h(other)).status_code == 404
    assert client.post(f"/api/emergency/requests/{req['id']}/cancel", headers=_h(other)).status_code == 404


def test_no_providers_nearby(world):
    db, cust, near = world
    far_cust = _customer(db)
    assert client.post("/api/emergency/requests", json={**BODY, "latitude": 28.5}, headers=_h(far_cust)).status_code == 404


def test_old_flow_is_closed(world):
    db, cust, near = world
    r = client.post("/api/bookings", headers=_h(cust), json=dict(
        service_category="Plumbing", provider_id=str(near[0].id), address="Thamel", latitude=LAT, longitude=LON,
        preferred_date=(datetime.now(timezone.utc) + timedelta(days=1)).isoformat(), problem_description="Leaking tap here"))
    assert r.status_code == 400


def test_provider_toggle_off_then_on_refreshes_customer_request_offers(world):
    """A provider coming back online is added to still-open nearby requests."""
    db, cust, already_online = world
    returning = _provider(db, "Returning", emergency_available=False)

    created = client.post("/api/emergency/requests", json=BODY, headers=_h(cust))
    assert created.status_code == 201, created.text
    request_id = created.json()["id"]
    assert created.json()["providers_notified"] == len(already_online)
    assert client.get("/api/emergency/requests/incoming", headers=_h(returning)).json() == []

    # OFF -> ON updates the backend flag and location, then adds the provider
    # to open nearby customer requests without needing a second customer POST.
    off = client.put(
        "/api/profile/me/emergency-availability",
        json={"available": False},
        headers=_h(returning),
    )
    assert off.status_code == 200, off.text
    assert off.json()["emergency_available"] is False
    assert client.get("/api/emergency/requests/incoming", headers=_h(returning)).json() == []
    assert client.get("/api/emergency/requests/active", headers=_h(cust)).json()["providers_notified"] == len(already_online)

    on = client.put(
        "/api/profile/me/emergency-availability",
        json={"available": True, "latitude": LAT, "longitude": LON},
        headers=_h(returning),
    )
    assert on.status_code == 200, on.text
    assert on.json()["emergency_available"] is True
    assert client.get("/api/emergency/requests/incoming", headers=_h(returning)).json()[0]["id"] == request_id

    # Customer's existing request poll reflects the updated offered-provider count.
    active = client.get("/api/emergency/requests/active", headers=_h(cust))
    assert active.status_code == 200, active.text
    assert active.json()["providers_notified"] == len(already_online) + 1

    # A full ON -> OFF -> ON cycle closes and then reactivates the same offer
    # without duplicates or a new customer request.
    off_again = client.put(
        "/api/profile/me/emergency-availability",
        json={"available": False},
        headers=_h(returning),
    )
    assert off_again.status_code == 200, off_again.text
    assert client.get("/api/emergency/requests/incoming", headers=_h(returning)).json() == []
    assert client.get("/api/emergency/requests/active", headers=_h(cust)).json()["providers_notified"] == len(already_online)

    on_again = client.put(
        "/api/profile/me/emergency-availability",
        json={"available": True, "latitude": LAT, "longitude": LON},
        headers=_h(returning),
    )
    assert on_again.status_code == 200, on_again.text
    assert len(client.get("/api/emergency/requests/incoming", headers=_h(returning)).json()) == 1
    assert client.get("/api/emergency/requests/active", headers=_h(cust)).json()["providers_notified"] == len(already_online) + 1

def test_only_admin_can_change_prices_and_apps_see_them(world):
    from app.models import Admin, ServicePrice
    db, cust, near = world
    db.query(ServicePrice).delete(); db.commit()
    body = {"price": 750}
    assert client.put("/api/admin/prices", json=body, headers=_h(cust)).status_code == 401
    assert client.put("/api/admin/prices", json=body, headers=_h(near[0])).status_code == 401
    admin = db.query(Admin).first()
    auth = {"Authorization": "Bearer " + create_access_token(str(admin.id), "admin")}
    assert client.get("/api/admin/prices", headers=auth).status_code == 200
    assert client.put("/api/admin/prices", json=body, headers=auth).status_code == 200
    assert client.get("/api/admin/prices", headers=auth).json()["emergency_minimum_visit_charge"] == 750.0
    assert client.get("/api/emergency/minimum-visit-charge").json() == {"minimum_visit_charge": 750.0}
    job = {"service_category": "Electrical", "job_name": "Fan Installation", "price": 900}
    assert client.put("/api/admin/prices", json=job, headers=auth).status_code == 200
    catalog = client.get("/api/services/catalog", headers=_h(cust)).json()
    assert catalog[0]["jobs"][0]["price"] == 900
    db.query(ServicePrice).delete(); db.commit()