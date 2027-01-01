import logging
import os

from fastapi import FastAPI, Request
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import JSONResponse
from fastapi.staticfiles import StaticFiles

from app.config import settings
from app.database import Base, SessionLocal, engine
from app.models import Admin
from app.routers import admin, auth, bookings, earnings, email, emergency, notifications, profile, providers, services, support, wallet
from app.security import hash_password


logger = logging.getLogger("uvicorn.error")

Base.metadata.create_all(bind=engine)


def _seed_default_admin() -> None:
    db = SessionLocal()

    try:
        email = settings.admin_email.strip().lower()

        existing = db.query(Admin).filter(Admin.email == email).first()

        if existing:
            return

        db.add(
            Admin(
                email=email,
                password_hash=hash_password(settings.admin_password),
            )
        )

        db.commit()

    finally:
        db.close()


_seed_default_admin()


app = FastAPI(title="GharSewa API")


app.add_middleware(
    CORSMiddleware,
    allow_origins=settings.cors_origins,
    allow_credentials=True,
    allow_methods=["*"],
    allow_headers=["*"],
)


os.makedirs(settings.upload_dir, exist_ok=True)

app.mount(
    "/uploads",
    StaticFiles(directory=settings.upload_dir),
    name="uploads",
)


@app.exception_handler(Exception)
async def unhandled_exception_handler(
    request: Request,
    exc: Exception,
):
    logger.exception(
        "Unhandled error on %s %s",
        request.method,
        request.url.path,
    )

    return JSONResponse(
        status_code=500,
        content={
            "detail": "Something went wrong on the server. Please try again."
        },
    )


app.include_router(auth.router)
app.include_router(profile.router)
app.include_router(email.router)
app.include_router(providers.router)
app.include_router(emergency.router)
app.include_router(earnings.router)
app.include_router(services.router)
app.include_router(bookings.router)
app.include_router(notifications.router)
app.include_router(admin.router)
app.include_router(support.router)
app.include_router(support.admin_router)
app.include_router(wallet.router)
app.include_router(wallet.admin_router)


@app.get("/health")
def health():
    return {"status": "ok"}