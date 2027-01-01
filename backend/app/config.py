from decimal import Decimal

from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    database_url: str
    jwt_secret: str
    jwt_algorithm: str = "HS256"
    jwt_expires_minutes: int = 10080  # 7 days
    allowed_origins: str = "*"

    # Local disk storage for provider verification documents (citizenship
    # photos). For a production deployment, swap this for cloud storage
    # (S3-compatible) and store URLs instead of local paths.
    upload_dir: str = "uploads"
    max_upload_mb: int = 5

    # eSewa ePay v2. Keep the secret only on the FastAPI server.
    esewa_environment: str = "uat"
    esewa_product_code: str = "EPAYTEST"
    esewa_secret_key: str = "8gBm/:&EnhH.1/q("
    # Must be a public HTTPS URL in UAT/production so eSewa can redirect
    # back to the merchant. For local development use a tunnel such as ngrok.
    esewa_public_base_url: str = "https://crayon-critter-dentist.ngrok-free.dev"
    esewa_signed_field_names: str = "total_amount,transaction_uuid,product_code"

    # The one Admin Dashboard account the app ships with — seeded into the
    # `admins` table at startup (see main._seed_default_admin) rather than
    # compared against directly, so the password is hashed at rest like
    # every other password in this app. Overridable via env vars
    # (ADMIN_EMAIL / ADMIN_PASSWORD) for a real deployment; these defaults
    # exist so the dashboard works out of the box.
    admin_email: str = "gharsewaadmin@gmail.com"
    admin_password: str = "gharsewanepal"

    # Share of each paid job the platform keeps, in percent (env:
    # PLATFORM_COMMISSION_PERCENT). Applied when earnings are *displayed*; the
    # ledger itself still stores the full amount the customer paid.
    platform_commission_percent: Decimal = Decimal("10")

    # ---- Provider wallet (top-ups use the eSewa settings above) -------------
    wallet_min_topup: Decimal = Decimal("10")
    wallet_max_topup: Decimal = Decimal("100000")

    # Fixed emergency call-out minimum; override with EMERGENCY_MINIMUM_VISIT_CHARGE.
    emergency_minimum_visit_charge: Decimal = Decimal("500.00")

    # ---- Phone (OTP) verification at signup ---------------------------------
    # How verification codes are delivered: "sparrow" (Nepal), "twilio", or
    # "console". "console" only LOGS the code on the server — fine for local
    # development, never for production. Set SMS_PROVIDER plus the matching
    # credentials below (all overridable via env vars / .env).
    sms_provider: str = "console"
    sms_http_timeout_seconds: int = 10

    # Sparrow SMS (https://docs.sparrowsms.com). The documented endpoint is
    # plain http; point SPARROW_API_URL at an https URL if your account has one.
    sparrow_api_url: str = "http://api.sparrowsms.com/v2/sms/"
    sparrow_token: str = ""
    sparrow_sender_identity: str = ""  # the approved "from" identity

    # Twilio — Messages API.
    twilio_account_sid: str = ""
    twilio_auth_token: str = ""
    twilio_from_number: str = ""  # E.164 number or alphanumeric sender id

    otp_expiry_seconds: int = 300  # a code stops working after 5 minutes
    otp_resend_cooldown_seconds: int = 60  # minimum gap between two SMS to a number
    # Per phone number, per rolling hour: the first send plus 3 resends.
    otp_max_sends_per_hour: int = 4
    # Per client IP, per rolling hour — limits SMS-pumping across many numbers.
    # Behind a reverse proxy run uvicorn with --proxy-headers so this sees the
    # real client address rather than the proxy's.
    otp_max_sends_per_ip_per_hour: int = 30
    otp_max_verify_attempts: int = 5  # wrong guesses allowed per code
    # How long, after the code is verified, the new password can be set.
    password_reset_token_expiry_seconds: int = 600
    # Calling codes SMS may be sent to. Nepal-only by default (the app is
    # Nepal-only, and restricting destinations is the main defence against
    # international SMS-fraud). Set OTP_ALLOWED_COUNTRY_CODES="" to allow any.
    otp_allowed_country_codes: str = "977"
    # Key that protects stored codes (HMAC). Falls back to JWT_SECRET.
    otp_secret: str = ""

    # ---- Email verification (Gmail SMTP) ------------------------------------
    # "gmail" sends real mail. "console" only LOGS the message (link included)
    # on the server - for local development, never for production.
    email_provider: str = "gmail"
    smtp_host: str = "smtp.gmail.com"
    smtp_port: int = 587  # 587 = STARTTLS, 465 = SSL
    smtp_username: str = ""  # the full Gmail address
    smtp_password: str = ""  # a Google "App Password", not the account password
    smtp_from_name: str = "GharSewa"
    smtp_timeout_seconds: int = 15
    # Address of this API as reachable from the user's phone or computer. Links
    # in emails are built from it (never from the request's Host header, which
    # the caller controls).
    app_public_url: str = ""
    email_link_expiry_seconds: int = 86400  # 24 hours
    email_resend_cooldown_seconds: int = 60
    email_max_sends_per_hour: int = 5  # per account, and per recipient address
    email_max_sends_per_ip_per_hour: int = 30

    model_config = SettingsConfigDict(env_file=".env", extra="ignore")

    @property
    def otp_hmac_key(self) -> str:
        return self.otp_secret or self.jwt_secret

    @property
    def otp_country_codes(self) -> list[str]:
        return [c.strip().lstrip("+") for c in self.otp_allowed_country_codes.split(",") if c.strip()]

    @property
    def esewa_form_url(self) -> str:
        if self.esewa_environment.lower() in {"live", "production"}:
            return "https://epay.esewa.com.np/api/epay/main/v2/form"
        return "https://rc-epay.esewa.com.np/api/epay/main/v2/form"

    @property
    def esewa_status_urls(self) -> list[str]:
        """Status-check endpoints to try, in order.

        eSewa's docs have listed several hosts for the test environment over
        time, so try each until one answers.
        """
        if self.esewa_environment.lower() in {"live", "production"}:
            return [
                "https://epay.esewa.com.np/api/epay/transaction/status/",
                "https://esewa.com.np/api/epay/transaction/status/",
            ]
        return [
            "https://rc.esewa.com.np/api/epay/transaction/status/",
            "https://rc-epay.esewa.com.np/api/epay/transaction/status/",
            "https://uat.esewa.com.np/api/epay/transaction/status/",
        ]

    @property
    def cors_origins(self) -> list[str]:
        if self.allowed_origins.strip() == "*":
            return ["*"]
        return [o.strip() for o in self.allowed_origins.split(",") if o.strip()]


settings = Settings()