# Veritabanına bağlı endpoint'ler (örnek / öneri)
# api/routers.py'deki MOCK_CATALOG ve SAVED_REQUESTS yerine kullanılabilir.
# main.py'ye eklemek için:
#     from api.routers_db import router as db_router
#     app.include_router(db_router)
# Not: routers.py'deki mock POST/GET /api/requests silinmeli, yoksa aynı adres iki kere tanımlı olur.

from datetime import date
from typing import Any, Dict, Optional

from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel, Field
from sqlalchemy.orm import Session

from Core.database import get_db
from DataAccess.repositories import (AdminRepository, ApprovalRepository, ComponentRepository,
                                     QuoteRepository, RequestRepository, UserRepository)

router = APIRouter(prefix="/api", tags=["Database"])


class LoginPayload(BaseModel):
    email: str
    password: str


# firma kayıt sayfası (tedarikçi portalı)
class SupplierRegisterPayload(BaseModel):
    company: str = Field(..., example="Bilgi Bilisim Ltd.")
    tax_number: str = Field(..., example="1234567890")
    contact_name: str = Field(..., example="Ali Veli")
    email: str = Field(..., example="bilgibilisim@tedarikci.com")
    phone: Optional[str] = Field(None, example="0322 000 00 00")
    password: str = Field(..., min_length=6, example="123456")


# configurator.html'deki select'lerin value değerleri (cpu_1, mb_2 ...)
class WizardPayload(BaseModel):
    requester_id: Optional[int] = Field(None, example=1)
    title: Optional[str] = Field(None, example="Computer Engineering Lab - 5 Workstations")
    quantity: int = Field(1, ge=1, le=100)
    cpu: str = Field(..., example="cpu_1")
    motherboard: str = Field(..., example="mb_1")
    ram: str = Field(..., example="ram_1")
    gpu: Optional[str] = Field(None, example="gpu_1")
    storage: Optional[str] = Field(None, example="st_1")
    case: Optional[str] = Field(None, example="case_1")
    psu: str = Field(..., example="psu_2")
    # reddedilen talebin düzeltilmiş hali ise eski talebin id'si
    revision_of: Optional[int] = Field(None, example=4)

    def codes(self):
        return [c for c in [self.cpu, self.motherboard, self.ram, self.gpu,
                            self.storage, self.case, self.psu] if c]


# tedarikçi teklifi: firma adı kullanıcının hesabından alınır
class QuotePayload(BaseModel):
    user_id: int = Field(..., example=11)   # sadece SUPPLIER rolü teklif verebilir
    price: float = Field(..., gt=0, example=219500)
    valid_until: date = Field(..., example="2027-01-31")   # geçerlilik tarihi zorunlu
    delivery_days: Optional[int] = Field(None, gt=0, example=7)
    note: Optional[str] = Field(None, max_length=300)


# satın alma talebi teklife açar
class OpenQuotesPayload(BaseModel):
    user_id: int = Field(..., example=4)
    deadline: date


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
            "department_id": user.department_id,
            "company": user.supplier.name if user.supplier else None}


@router.post("/suppliers/register", summary="Supplier self-registration (account can log in right away)")
def register_supplier(payload: SupplierRegisterPayload, db: Session = Depends(get_db)):
    try:
        user = UserRepository(db).register_supplier(payload.company, payload.tax_number, payload.contact_name,
                                                    payload.email, payload.phone, payload.password)
    except ValueError as e:
        raise HTTPException(status_code=400, detail=str(e))
    return {"user_id": user.user_id, "company": user.supplier.name, "email": user.email}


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


@router.post("/requests", summary="Create request (saved to database, waits for supplier quotes)")
def create_request(payload: WizardPayload, db: Session = Depends(get_db)):
    if not payload.requester_id or not payload.title:
        raise HTTPException(status_code=400, detail="requester_id and title are required")
    try:
        req = RequestRepository(db).create_request(payload.requester_id, payload.title,
                                                   payload.codes(), quantity=payload.quantity,
                                                   revision_of=payload.revision_of)
    except ValueError as e:
        raise HTTPException(status_code=400, detail=str(e))
    return {
        "status": "success",
        "message": "Request created. Procurement will collect supplier quotes and then send it to approval.",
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


@router.get("/requests/{request_id}/history", summary="History of a request: who did what and when")
def request_history(request_id: int, db: Session = Depends(get_db)):
    return RequestRepository(db).get_history(request_id)


@router.get("/requests/{request_id}/parts", summary="Parts of a request (to revise a rejected request)")
def request_parts(request_id: int, db: Session = Depends(get_db)):
    try:
        return RequestRepository(db).get_parts(request_id)
    except ValueError as e:
        raise HTTPException(status_code=404, detail=str(e))


@router.get("/budgets", summary="Department budgets of this year (approved, waiting in approval, available)")
def budgets(user_id: int, db: Session = Depends(get_db)):
    try:
        return RequestRepository(db).get_budgets(user_id)
    except ValueError as e:
        raise HTTPException(status_code=400, detail=str(e))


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


class SendBackPayload(BaseModel):
    approver_id: int = Field(..., example=6)
    comment: str = Field(..., example="The quote of Incehesap is cheaper, please select it")


@router.post("/requests/{request_id}/send-back", summary="Active approver sends the request back to procurement")
def send_back(request_id: int, payload: SendBackPayload, db: Session = Depends(get_db)):
    try:
        return ApprovalRepository(db).send_back(request_id, payload.approver_id, payload.comment)
    except ValueError as e:
        raise HTTPException(status_code=400, detail=str(e))


@router.get("/requests/{request_id}/quotes", summary="Supplier quotes of a request")
def list_quotes(request_id: int, db: Session = Depends(get_db)):
    return [QuoteRepository.to_dict(q) for q in QuoteRepository(db).list_for_request(request_id)]


@router.post("/requests/{request_id}/quotes/open", summary="Open a request for supplier quotes (procurement only)")
def open_for_quotes(request_id: int, payload: OpenQuotesPayload, db: Session = Depends(get_db)):
    try:
        req = QuoteRepository(db).open_for_quotes(request_id, payload.user_id, payload.deadline)
    except ValueError as e:
        raise HTTPException(status_code=400, detail=str(e))
    return {"request_id": req.request_id, "quote_open": req.quote_open, "quote_deadline": req.quote_deadline}


@router.post("/requests/{request_id}/quotes/close", summary="Stop collecting quotes (procurement only)")
def close_quotes(request_id: int, user_id: int, db: Session = Depends(get_db)):
    try:
        req = QuoteRepository(db).close_quotes(request_id, user_id)
    except ValueError as e:
        raise HTTPException(status_code=400, detail=str(e))
    return {"request_id": req.request_id, "quote_open": req.quote_open}


@router.get("/supplier/{user_id}/requests", summary="Supplier portal: open requests and own quotes only")
def supplier_requests(user_id: int, db: Session = Depends(get_db)):
    try:
        return QuoteRepository(db).supplier_requests(user_id)
    except ValueError as e:
        raise HTTPException(status_code=400, detail=str(e))


@router.post("/requests/{request_id}/quotes", summary="Send or update a quote (supplier only)")
def submit_quote(request_id: int, payload: QuotePayload, db: Session = Depends(get_db)):
    try:
        q = QuoteRepository(db).submit_quote(request_id, payload.user_id, payload.price,
                                             payload.valid_until, payload.delivery_days, payload.note)
    except ValueError as e:
        raise HTTPException(status_code=400, detail=str(e))
    return {"quote_id": q.quote_id, "price": float(q.total_price)}


@router.post("/quotes/{quote_id}/select", summary="Select a quote (procurement only, request amount becomes the quote price)")
def select_quote(quote_id: int, user_id: int, db: Session = Depends(get_db)):
    try:
        q = QuoteRepository(db).select_quote(quote_id, user_id)
    except ValueError as e:
        raise HTTPException(status_code=400, detail=str(e))
    return {"quote_id": q.quote_id, "request_id": q.request_id, "selected": q.is_selected}


@router.post("/requests/{request_id}/send-to-approval",
             summary="Send a request with a selected quote to approval (procurement only)")
def send_to_approval(request_id: int, user_id: int, db: Session = Depends(get_db)):
    try:
        req = RequestRepository(db).send_to_approval(request_id, user_id)
    except ValueError as e:
        raise HTTPException(status_code=400, detail=str(e))
    return {"request_id": req.request_id, "status": req.status, "total_amount": float(req.total_amount),
            "approval_steps": ApprovalRepository(db).get_steps(req.request_id)}


@router.get("/approvals/inbox/{user_id}", summary="Requests waiting for this user's approval")
def approval_inbox(user_id: int, db: Session = Depends(get_db)):
    return ApprovalRepository(db).pending_for_user(user_id)


# yönetim sayfası (sadece ADMIN): parça kataloğu, uyumluluk kuralları, ayarlar

class ComponentPayload(BaseModel):
    user_id: int = Field(..., example=13)
    category: Optional[str] = Field(None, example="CPU")
    brand: Optional[str] = Field(None, example="AMD")
    model: Optional[str] = Field(None, example="Ryzen 5 7600")
    price: Optional[float] = Field(None, ge=0, example=7400)
    specs: Optional[Dict[str, Any]] = Field(None, example={"socket_type": "AM5", "memory_type": "DDR5", "tdp_watt": 65})
    active: Optional[bool] = None


class RulePayload(BaseModel):
    user_id: int = Field(..., example=13)
    name: Optional[str] = Field(None, example="GPU length")
    source_category: Optional[str] = Field(None, example="GPU")
    source_attr: Optional[str] = Field(None, example="length_mm")
    operator: Optional[str] = Field(None, example="<=")
    target_category: Optional[str] = Field(None, example="CASE")
    target_attr: Optional[str] = Field(None, example="max_gpu_length_mm")
    severity: Optional[str] = Field(None, example="BLOCKING")
    message: Optional[str] = Field(None, example="The graphics card is too long for the case.")
    active: Optional[bool] = None


class SettingPayload(BaseModel):
    user_id: int = Field(..., example=13)
    value: float = Field(..., example=1.25)


@router.get("/admin/components", summary="All components including inactive ones")
def admin_components(db: Session = Depends(get_db)):
    repo = ComponentRepository(db)
    return [repo.to_dict(c) for c in repo.get_all(include_inactive=True)]


@router.post("/admin/components", summary="Add a component to the catalogue (admin only)")
def add_component(payload: ComponentPayload, db: Session = Depends(get_db)):
    if not payload.category or not payload.brand or not payload.model or payload.price is None:
        raise HTTPException(status_code=400, detail="category, brand, model and price are required")
    try:
        comp = AdminRepository(db).add_component(payload.user_id, payload.category, payload.brand,
                                                 payload.model, payload.price, payload.specs or {})
    except ValueError as e:
        raise HTTPException(status_code=400, detail=str(e))
    return ComponentRepository.to_dict(comp)


@router.put("/admin/components/{code}", summary="Change price, specs or active state of a component (admin only)")
def update_component(code: str, payload: ComponentPayload, db: Session = Depends(get_db)):
    try:
        comp = AdminRepository(db).update_component(payload.user_id, code, payload.model_dump())
    except ValueError as e:
        raise HTTPException(status_code=400, detail=str(e))
    return ComponentRepository.to_dict(comp)


@router.get("/admin/rules", summary="Compatibility rules")
def admin_rules(db: Session = Depends(get_db)):
    return AdminRepository(db).list_rules()


@router.post("/admin/rules", summary="Add a compatibility rule (admin only)")
def add_rule(payload: RulePayload, db: Session = Depends(get_db)):
    data = payload.model_dump()
    missing = [f for f in ("name", "source_category", "source_attr", "operator",
                           "target_category", "target_attr", "severity") if not data.get(f)]
    if missing:
        raise HTTPException(status_code=400, detail="Missing fields: " + ", ".join(missing))
    try:
        rule = AdminRepository(db).add_rule(payload.user_id, data)
    except ValueError as e:
        raise HTTPException(status_code=400, detail=str(e))
    return AdminRepository.rule_dict(rule)


@router.put("/admin/rules/{rule_id}", summary="Turn a rule on / off or change its severity (admin only)")
def update_rule(rule_id: int, payload: RulePayload, db: Session = Depends(get_db)):
    try:
        rule = AdminRepository(db).update_rule(payload.user_id, rule_id, payload.model_dump())
    except ValueError as e:
        raise HTTPException(status_code=400, detail=str(e))
    return AdminRepository.rule_dict(rule)


@router.get("/admin/settings", summary="System settings (PSU factor, quote difference limit ...)")
def admin_settings(db: Session = Depends(get_db)):
    return AdminRepository(db).list_settings()


@router.put("/admin/settings/{key}", summary="Change a system setting (admin only)")
def update_setting(key: str, payload: SettingPayload, db: Session = Depends(get_db)):
    try:
        return AdminRepository(db).update_setting(payload.user_id, key, payload.value)
    except ValueError as e:
        raise HTTPException(status_code=400, detail=str(e))
