"""Current prices: admin changes stored in the database, else the built-in defaults."""
from decimal import Decimal

from sqlalchemy.orm import Session

from app.config import settings
from app.constants import ServiceJob, find_service_job, jobs_for_category
from app.models import ServicePrice

EMERGENCY_KEY = "emergency_minimum_visit_charge"


def job_key(category: str, job_name: str) -> str:
    return f"job|{category}|{job_name}"


def jobs_with_prices(db: Session, category: str) -> list[ServiceJob]:
    saved = {row.key: row.price for row in db.query(ServicePrice).all()}
    return [
        job._replace(price=int(saved.get(job_key(category, job.name), job.price)))
        for job in jobs_for_category(category)
    ]


def find_priced_job(db: Session, category: str, job_name: str) -> ServiceJob | None:
    job = find_service_job(category, job_name)
    if job is None:
        return None
    row = db.get(ServicePrice, job_key(category, job.name))
    return job._replace(price=int(row.price)) if row else job


def emergency_charge(db: Session) -> Decimal:
    row = db.get(ServicePrice, EMERGENCY_KEY)
    value = row.price if row else settings.emergency_minimum_visit_charge
    return Decimal(value).quantize(Decimal("0.01"))


def set_price(db: Session, key: str, price: int) -> None:
    db.merge(ServicePrice(key=key, price=price))
    db.commit()
