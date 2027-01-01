from fastapi import APIRouter

from app.constants import SERVICE_CATEGORIES

router = APIRouter(prefix="/api/providers", tags=["providers"])


# The category list feeds the provider signup dropdown.
@router.get("/categories", response_model=list[str])
def list_service_categories():
    return SERVICE_CATEGORIES