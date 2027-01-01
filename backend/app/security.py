import hashlib
import hmac
from datetime import datetime, timedelta, timezone

from jose import jwt
from passlib.context import CryptContext

from app.config import settings

pwd_context = CryptContext(schemes=["bcrypt"], deprecated="auto")


def hash_password(plain_password: str) -> str:
    return pwd_context.hash(plain_password)


def verify_password(plain_password: str, password_hash: str) -> bool:
    return pwd_context.verify(plain_password, password_hash)


def create_access_token(subject: str, role: str, token_version: int = 0) -> str:
    expire = datetime.now(timezone.utc) + timedelta(minutes=settings.jwt_expires_minutes)
    payload = {"sub": subject, "role": role, "tv": token_version, "exp": expire}
    return jwt.encode(payload, settings.jwt_secret, algorithm=settings.jwt_algorithm)


def decode_access_token(token: str) -> dict:
    return jwt.decode(token, settings.jwt_secret, algorithms=[settings.jwt_algorithm])


def _reset_key() -> str:
    # A separate signing key, so a reset token can never pass as a login token.
    return hmac.new(settings.jwt_secret.encode(), b"password-reset", hashlib.sha256).hexdigest()


def create_password_reset_token(subject: str, token_version: int) -> str:
    expire = datetime.now(timezone.utc) + timedelta(seconds=settings.password_reset_token_expiry_seconds)
    payload = {"sub": subject, "tv": token_version, "exp": expire}
    return jwt.encode(payload, _reset_key(), algorithm=settings.jwt_algorithm)


def decode_password_reset_token(token: str) -> dict:
    return jwt.decode(token, _reset_key(), algorithms=[settings.jwt_algorithm])