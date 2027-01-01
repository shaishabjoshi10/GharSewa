"""Help & Support: users report problems, the admin reads and resolves them."""

import uuid
from datetime import timedelta

from fastapi import APIRouter, Depends, HTTPException, Query, status
from sqlalchemy.orm import Session

from app.database import get_db
from app.deps import get_current_admin, get_current_user
from app.models import Admin, SupportReport, User
from app.schemas import (
    AdminSupportReportOut,
    SupportReportCreate,
    SupportReportOut,
    SupportReportStatusUpdate,
)
from app.timeutils import utc_now

router = APIRouter(prefix="/api/support", tags=["support"])
admin_router = APIRouter(prefix="/api/admin/support-reports", tags=["admin"])

# Stops one account from flooding the admin's list.
MAX_REPORTS_PER_HOUR = 5


@router.post("/reports", response_model=SupportReportOut, status_code=status.HTTP_201_CREATED)
def create_report(
    payload: SupportReportCreate,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    recent = db.query(SupportReport).filter(
        SupportReport.user_id == current_user.id,
        SupportReport.created_at >= utc_now() - timedelta(hours=1),
    ).count()
    if recent >= MAX_REPORTS_PER_HOUR:
        raise HTTPException(
            status_code=status.HTTP_429_TOO_MANY_REQUESTS,
            detail="You have sent several reports recently. Please try again later.",
        )

    report = SupportReport(
        user_id=current_user.id,
        category=payload.category,
        message=payload.message,
        status="open",
        created_at=utc_now(),
    )
    db.add(report)
    db.commit()
    db.refresh(report)
    return report


def _admin_out(report: SupportReport, user: User) -> AdminSupportReportOut:
    return AdminSupportReportOut(
        id=report.id,
        category=report.category,
        message=report.message,
        status=report.status,
        created_at=report.created_at,
        user_name=user.full_name,
        user_phone=user.phone,
        user_role=user.role,
    )


@admin_router.get("", response_model=list[AdminSupportReportOut])
def list_reports(
    report_status: str = Query("open", alias="status", pattern="^(open|resolved)$"),
    current_admin: Admin = Depends(get_current_admin),
    db: Session = Depends(get_db),
):
    rows = (
        db.query(SupportReport, User)
        .join(User, User.id == SupportReport.user_id)
        .filter(SupportReport.status == report_status)
        .order_by(SupportReport.created_at.desc())
        .limit(200)
        .all()
    )
    return [_admin_out(report, user) for report, user in rows]


@admin_router.patch("/{report_id}", response_model=AdminSupportReportOut)
def update_report(
    report_id: uuid.UUID,
    payload: SupportReportStatusUpdate,
    current_admin: Admin = Depends(get_current_admin),
    db: Session = Depends(get_db),
):
    row = (
        db.query(SupportReport, User)
        .join(User, User.id == SupportReport.user_id)
        .filter(SupportReport.id == report_id)
        .first()
    )
    if not row:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Report not found.")
    report, user = row
    report.status = payload.status
    db.commit()
    return _admin_out(report, user)