# Veritabanına bağlı endpoint'ler (örnek / öneri)
# api/routers.py'deki MOCK_CATALOG ve SAVED_REQUESTS yerine kullanılabilir.
# main.py'ye eklemek için:
#     from api.routers_db import router as db_router
#     app.include_router(db_router)
# Not: routers.py'deki mock POST/GET /api/requests silinmeli, yoksa aynı adres iki kere tanımlı olur.

from datetime import date
from typing import Optional

from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel, Field
from sqlalchemy.orm import Session

from Core.database import get_db
from DataAccess.repositories import (ApprovalRepository, ComponentRepository, QuoteRepository,
                                     RequestRepository, UserRepository)

router = APIRouter(prefix="/api", tags=["Database"])


class LoginPayload(BaseModel):
    email: str
    password: str


# configurator.html'deki select'lerin value değerleri (cpu_1, mb_2 ...)
class WizardPayload(BaseModel):
    requester_id: Optional[int] = Field(None, example=1)
    title: Optional[str] = Field(None, example="Bilgisayar Mühendisliği Lab - 5 Adet İş İstasyonu")
    quantity: int = Field(1, ge=1, le=100)
    cpu: str = Field(..., example="cpu_1")
    motherboard: str = Field(..., example="mb_1")
    ram: str = Field(..., example="ram_1")
    gpu: Optional[str] = Field(None, example="gpu_1")
    storage: Optional[str] = Field(None, example="st_1")
    case: Optional[str] = Field(None, example="case_1")
    psu: str = Field(..., example="psu_2")

    def codes(self):
        return [c for c in [self.cpu, self.motherboard, self.ram, self.gpu,
                            self.storage, self.case, self.psu] if c]


class QuotePayload(BaseModel):
    supplier: str = Field(..., example="Vatan Kurumsal")
    price: float = Field(..., gt=0, example=285000)
    valid_until: Optional[date] = None
    select: bool = False
    user_id: Optional[int] = Field(None, example=4)


class DecisionPayload(BaseModel):
    approver_id: int = Field(..., example=5)
    approved: bool = True
    comment: Optional[str] = None


@router.post("/login", summary="Login with e-mail and password")
def login(payload: LoginPayload, db: Session = Depends(get_db)):
    user = UserRepository(db).login(payload.email, payload.password)
    if not user:
        raise HTTPException(status_code=401, detail="Invalid e-mail or password")
    return {"user_id": user.user_id, "full_name": user.full_name, "role": user.role,
            "department_id": user.department_id}


@router.get("/components", summary="Hardware catalogue from the database")
def list_components(category: Optional[str] = None, db: Session = Depends(get_db)):
    repo = ComponentRepository(db)
    return [repo.to_dict(c) for c in repo.get_all(category)]


@router.post("/requests/check", summary="Check compatibility rules without saving")
def check_rules(payload: WizardPayload, db: Session = Depends(get_db)):
    try:
        return ComponentRepository(db).check_codes(payload.codes())
    except ValueError as e:
        raise HTTPException(status_code=400, detail=str(e))


@router.post("/requests", summary="Create request (saved to database and sent to approval)")
def create_request(payload: WizardPayload, db: Session = Depends(get_db)):
    if not payload.requester_id or not payload.title:
        raise HTTPException(status_code=400, detail="requester_id and title are required")
    try:
        req = RequestRepository(db).create_request(payload.requester_id, payload.title,
                                                   payload.codes(), quantity=payload.quantity)
    except ValueError as e:
        raise HTTPException(status_code=400, detail=str(e))
    return {
        "status": "success",
        "message": "Request created and routed for budget approval.",
        "data": {
            "request_id": req.request_id,
            "status": req.status,
            "total_amount": float(req.total_amount),
            "approval_steps": ApprovalRepository(db).get_steps(req.request_id),
        },
    }


@router.get("/requests", summary="All requests (dashboard format)")
def list_requests(db: Session = Depends(get_db)):
    return RequestRepository(db).get_for_dashboard()


@router.get("/requests/{request_id}/steps", summary="Approval steps of a request")
def get_steps(request_id: int, db: Session = Depends(get_db)):
    return ApprovalRepository(db).get_steps(request_id)


@router.post("/requests/{request_id}/decision", summary="Approve or reject the active step")
def decide(request_id: int, payload: DecisionPayload, db: Session = Depends(get_db)):
    try:
        return ApprovalRepository(db).decide(request_id, payload.approver_id,
                                             payload.approved, payload.comment)
    except ValueError as e:
        raise HTTPException(status_code=400, detail=str(e))


@router.get("/requests/{request_id}/quotes", summary="Supplier quotes of a request")
def list_quotes(request_id: int, db: Session = Depends(get_db)):
    return [{"quote_id": q.quote_id, "supplier": q.supplier.name, "price": float(q.total_price),
             "valid_until": q.valid_until, "selected": q.is_selected}
            for q in QuoteRepository(db).list_for_request(request_id)]


@router.post("/requests/{request_id}/quotes", summary="Add a supplier quote")
def add_quote(request_id: int, payload: QuotePayload, db: Session = Depends(get_db)):
    try:
        q = QuoteRepository(db).add_quote(request_id, payload.supplier, payload.price,
                                          payload.valid_until, payload.select, payload.user_id)
    except ValueError as e:
        raise HTTPException(status_code=400, detail=str(e))
    return {"quote_id": q.quote_id, "selected": q.is_selected}


@router.post("/quotes/{quote_id}/select", summary="Select a quote (request amount becomes the quote price)")
def select_quote(quote_id: int, user_id: Optional[int] = None, db: Session = Depends(get_db)):
    try:
        q = QuoteRepository(db).select_quote(quote_id, user_id)
    except ValueError as e:
        raise HTTPException(status_code=400, detail=str(e))
    return {"quote_id": q.quote_id, "request_id": q.request_id, "selected": q.is_selected}


@router.get("/approvals/inbox/{user_id}", summary="Requests waiting for this user's approval")
def approval_inbox(user_id: int, db: Session = Depends(get_db)):
    return ApprovalRepository(db).pending_for_user(user_id)
