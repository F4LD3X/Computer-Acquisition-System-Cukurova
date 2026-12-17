# Veritabanı erişim katmanı (repository)
# Kontrollerin çoğu veritabanındaki trigger'larda yapılıyor (uyumluluk, onay sırası, rol, bütçe).
# Trigger hata verirse burada ValueError'a çevrilir, router'da 400 olarak dönülebilir.

from datetime import date
from typing import Any, Dict, List, Optional, Union

from sqlalchemy import text
from sqlalchemy.exc import DBAPIError
from sqlalchemy.orm import Session

from Entities.models import (AppUser, ApprovalLevel, ApprovalStep, Component, Configuration,
                             ConfigurationItem, PurchaseRequest, Quote, RequestLog, Supplier)


def _db_error(db: Session, e: DBAPIError) -> ValueError:
    # trigger'daki RAISE EXCEPTION mesajının ilk satırı
    db.rollback()
    return ValueError(str(e.orig).split("\n")[0])


def _set_user(db: Session, user_id: Optional[int]):
    # request_log'da işlemi yapan kişi görünsün diye (sadece bu transaction için)
    if user_id:
        db.execute(text("SELECT set_config('app.user_id', :u, true)"), {"u": str(user_id)})


def _parts_to_dict(parts: Union[Dict[str, int], List[str]]) -> Dict[str, int]:
    # ["cpu_1", "mb_1"] veya {"cpu_1": 1, "ram_1": 2} kabul edilir
    if isinstance(parts, dict):
        return {code: int(qty) for code, qty in parts.items() if code}
    return {code: 1 for code in parts if code}


class ComponentRepository:
    def __init__(self, db: Session):
        self.db = db

    def get_all(self, category: Optional[str] = None) -> List[Component]:
        q = self.db.query(Component).filter(Component.is_active == True)
        if category:
            q = q.filter(Component.category == category.upper())
        return q.order_by(Component.category, Component.code).all()

    def get_by_code(self, code: str) -> Optional[Component]:
        return self.db.query(Component).filter(Component.code == code).first()

    def get_by_codes(self, codes: List[str]) -> Dict[str, Component]:
        rows = self.db.query(Component).filter(Component.code.in_(codes)).all()
        return {c.code: c for c in rows}

    @staticmethod
    def to_dict(c: Component) -> Dict[str, Any]:
        return {
            "code": c.code,
            "category": c.category,
            "name": f"{c.brand} {c.model}",
            "price": float(c.unit_price),
            "specs": c.specs,
        }

    @staticmethod
    def to_validator_dict(c: Component, quantity: int = 1) -> Dict[str, Any]:
        # Business/validators/compatibility_validator.py'nin beklediği format
        specs = dict(c.specs or {})
        d = {
            "type": c.category,
            "name": f"{c.brand} {c.model}",
            "price": float(c.unit_price),
            "quantity": quantity,
        }
        d.update(specs)
        # validator anakartta virgüllü string bekliyor: "NVME,SATA"
        if "storage_interfaces" in specs:
            d["storage_interface"] = ",".join(specs["storage_interfaces"])
        # validator PSU gücünü de tdp_watt alanından okuyor
        if c.category == "PSU":
            d["tdp_watt"] = specs.get("wattage", 0)
        d.setdefault("tdp_watt", 0)
        return d

    def check_codes(self, parts: Union[Dict[str, int], List[str]]) -> Dict[str, Any]:
        # kaydetmeden kural kontrolü (veritabanındaki check_parts fonksiyonu)
        parts = _parts_to_dict(parts)
        found = self.get_by_codes(list(parts.keys()))
        unknown = [code for code in parts if code not in found]
        if unknown:
            raise ValueError(f"Invalid component code: {', '.join(unknown)}")

        ids = [found[code].component_id for code in parts]
        qtys = list(parts.values())
        rows = self.db.execute(
            text("SELECT rule_name, severity, message FROM check_parts(:ids, :qtys)"),
            {"ids": ids, "qtys": qtys},
        ).mappings().all()

        errors = [r["message"] for r in rows if r["severity"] == "BLOCKING"]
        warnings = [r["message"] for r in rows if r["severity"] == "WARNING"]
        # rules: frontend hangi satırın hatalı olduğunu kural adından buluyor
        return {"is_valid": len(errors) == 0, "errors": errors, "warnings": warnings,
                "rules": [dict(r) for r in rows]}


class UserRepository:
    def __init__(self, db: Session):
        self.db = db

    def get_by_id(self, user_id: int) -> Optional[AppUser]:
        return self.db.get(AppUser, user_id)

    def get_by_email(self, email: str) -> Optional[AppUser]:
        return self.db.query(AppUser).filter(AppUser.email == email).first()

    def login(self, email: str, password: str) -> Optional[AppUser]:
        # şifre veritabanında bcrypt (pgcrypto) ile tutuluyor
        row = self.db.execute(
            text("SELECT user_id FROM app_user WHERE email = :e AND is_active "
                 "AND password_hash = crypt(:p, password_hash)"),
            {"e": email, "p": password},
        ).first()
        return self.get_by_id(row[0]) if row else None


class RequestRepository:
    def __init__(self, db: Session):
        self.db = db

    def get_by_id(self, request_id: int) -> Optional[PurchaseRequest]:
        return self.db.get(PurchaseRequest, request_id)

    def create_request(self, requester_id: int, title: str, parts: Union[Dict[str, int], List[str]],
                       quantity: int = 1, justification: Optional[str] = None,
                       send_to_approval: bool = True) -> PurchaseRequest:
        # talep + konfigürasyon + parçalar tek seferde kaydedilir
        # DRAFT -> SUBMITTED olurken veritabanı uyumluluk kontrolü yapar ve tutarı hesaplar
        user = self.db.get(AppUser, requester_id)
        if not user:
            raise ValueError(f"User {requester_id} not found")

        parts = _parts_to_dict(parts)
        found = ComponentRepository(self.db).get_by_codes(list(parts.keys()))
        unknown = [code for code in parts if code not in found]
        if unknown:
            raise ValueError(f"Invalid component code: {', '.join(unknown)}")

        try:
            _set_user(self.db, requester_id)
            req = PurchaseRequest(requester_id=requester_id, department_id=user.department_id,
                                  title=title, justification=justification)
            cfg = Configuration(name=title, quantity=quantity)
            for code, qty in parts.items():
                cfg.items.append(ConfigurationItem(component_id=found[code].component_id, quantity=qty))
            req.configurations.append(cfg)
            self.db.add(req)
            self.db.flush()

            req.status = "SUBMITTED"
            self.db.flush()

            if send_to_approval:
                req.status = "IN_APPROVAL"
                self.db.flush()

            self.db.commit()
        except DBAPIError as e:
            raise _db_error(self.db, e)

        self.db.refresh(req)
        return req

    def change_status(self, request_id: int, status: str, user_id: Optional[int] = None) -> PurchaseRequest:
        # örn. SUBMITTED / QUOTED -> IN_APPROVAL (kurallara trigger bakar)
        req = self.get_by_id(request_id)
        if not req:
            raise ValueError(f"Request {request_id} not found")
        try:
            _set_user(self.db, user_id)
            req.status = status
            self.db.commit()
        except DBAPIError as e:
            raise _db_error(self.db, e)
        self.db.refresh(req)
        return req

    def send_to_approval(self, request_id: int, user_id: Optional[int] = None) -> PurchaseRequest:
        return self.change_status(request_id, "IN_APPROVAL", user_id)

    def check_request(self, request_id: int) -> List[Dict[str, Any]]:
        rows = self.db.execute(
            text("SELECT c.configuration_id, e.rule_name, e.severity, e.message "
                 "FROM configuration c, check_configuration(c.configuration_id) e "
                 "WHERE c.request_id = :r"),
            {"r": request_id},
        ).mappings().all()
        return [dict(r) for r in rows]

    def list_summary(self, status: Optional[str] = None, requester_id: Optional[int] = None) -> List[Dict[str, Any]]:
        sql = "SELECT s.* FROM v_request_summary s JOIN purchase_request r USING (request_id) WHERE 1 = 1"
        params = {}
        if status:
            sql += " AND s.status = :status"
            params["status"] = status
        if requester_id:
            sql += " AND r.requester_id = :uid"
            params["uid"] = requester_id
        sql += " ORDER BY s.request_id DESC"
        rows = self.db.execute(text(sql), params).mappings().all()
        result = []
        for r in rows:
            d = dict(r)
            d["total_amount"] = float(d["total_amount"])
            result.append(d)
        return result

    def get_for_dashboard(self) -> List[Dict[str, Any]]:
        # frontend dashboard.html'deki obje formatı
        result = []
        for s in self.list_summary():
            req = self.get_by_id(s["request_id"])
            result.append({
                "id": s["request_no"],
                "request_id": s["request_id"],
                "title": s["title"],
                "requester": s["requester"],
                "summary": self._summary_text(req),
                "totalAmount": s["total_amount"],
                "status": s["status"],
                "currentStage": s["current_stage"],
                "quotes": [
                    {"quote_id": q.quote_id, "supplier": q.supplier.name,
                     "price": float(q.total_price), "selected": q.is_selected}
                    for q in sorted(req.quotes, key=lambda q: q.quote_id)
                ],
            })
        return result

    @staticmethod
    def _summary_text(req: PurchaseRequest) -> str:
        # örn. "10x (AMD Ryzen 7 7800X3D + NVIDIA RTX 4080 Super 16GB)"
        texts = []
        for cfg in req.configurations:
            names = [f"{i.component.brand} {i.component.model}" for i in cfg.items
                     if i.component.category in ("CPU", "GPU") and i.component.code != "gpu_0"]
            texts.append(f"{cfg.quantity}x ({' + '.join(names)})")
        return ", ".join(texts)

    def get_log(self, request_id: int) -> List[RequestLog]:
        return (self.db.query(RequestLog).filter(RequestLog.request_id == request_id)
                .order_by(RequestLog.log_id).all())


class QuoteRepository:
    def __init__(self, db: Session):
        self.db = db

    def list_for_request(self, request_id: int) -> List[Quote]:
        return (self.db.query(Quote).filter(Quote.request_id == request_id)
                .order_by(Quote.total_price).all())

    def add_quote(self, request_id: int, supplier_name: str, price: float,
                  valid_until: Optional[date] = None, select: bool = False,
                  user_id: Optional[int] = None) -> Quote:
        # tedarikçi yoksa eklenir (frontend'de firma adı yazılıyor)
        try:
            _set_user(self.db, user_id)
            supplier = self.db.query(Supplier).filter(Supplier.name == supplier_name).first()
            if not supplier:
                supplier = Supplier(name=supplier_name)
                self.db.add(supplier)
                self.db.flush()
            quote = Quote(request_id=request_id, supplier_id=supplier.supplier_id,
                          total_price=price, valid_until=valid_until, is_selected=select)
            self.db.add(quote)
            self.db.commit()
        except DBAPIError as e:
            raise _db_error(self.db, e)
        self.db.refresh(quote)
        return quote

    def select_quote(self, quote_id: int, user_id: Optional[int] = None) -> Quote:
        # seçilince trigger diğer teklifleri kaldırır ve talep tutarını günceller
        quote = self.db.get(Quote, quote_id)
        if not quote:
            raise ValueError(f"Quote {quote_id} not found")
        try:
            _set_user(self.db, user_id)
            quote.is_selected = True
            self.db.commit()
        except DBAPIError as e:
            raise _db_error(self.db, e)
        self.db.refresh(quote)
        return quote


class ApprovalRepository:
    def __init__(self, db: Session):
        self.db = db

    def get_levels(self) -> List[Dict[str, Any]]:
        levels = self.db.query(ApprovalLevel).order_by(ApprovalLevel.level_order).all()
        return [{"level_order": l.level_order, "level_name": l.level_name,
                 "required_role": l.required_role, "min_amount": float(l.min_amount)} for l in levels]

    def preview_steps(self, total_amount: float) -> List[Dict[str, Any]]:
        # ApprovalService.generate_approval_steps ile aynı format, eşikler veritabanından
        if total_amount <= 0:
            raise ValueError("Total budget must be greater than zero to initiate approval workflow.")
        levels = [l for l in self.get_levels() if l["min_amount"] <= total_amount]
        return [{
            "step_order": i,
            "required_role": l["required_role"].lower(),
            "status": "pending" if i == 1 else "waiting",
            "approver_id": None,
            "comment": None,
            "decided_at": None,
        } for i, l in enumerate(levels, start=1)]

    def get_steps(self, request_id: int) -> List[Dict[str, Any]]:
        # ApprovalService formatında: step_order, required_role, status (pending/waiting/approved/rejected) ...
        rows = self.db.execute(
            text("SELECT step_id, step_order, level_name, required_role, status, approver_id, "
                 "approver_name, comment, decided_at FROM v_approval_steps "
                 "WHERE request_id = :r ORDER BY step_order"),
            {"r": request_id},
        ).mappings().all()
        steps = []
        for r in rows:
            d = dict(r)
            d["required_role"] = d["required_role"].lower()
            steps.append(d)
        return steps

    def decide(self, request_id: int, approver_id: int, approved: bool,
               comment: Optional[str] = None) -> Dict[str, Any]:
        # sıradaki (pending) adıma karar yazar; rol, sıra ve bütçe kontrolünü trigger yapar
        step = (self.db.query(ApprovalStep)
                .join(ApprovalLevel, ApprovalLevel.level_id == ApprovalStep.level_id)
                .filter(ApprovalStep.request_id == request_id, ApprovalStep.decision == "PENDING")
                .order_by(ApprovalLevel.level_order)
                .first())
        if not step:
            raise ValueError("Workflow Error: There is no active approval step pending for this request.")

        step_order = step.level.level_order
        try:
            step.approver_id = approver_id
            step.comment = comment
            step.decision = "APPROVED" if approved else "REJECTED"
            self.db.commit()
        except DBAPIError as e:
            raise _db_error(self.db, e)

        req = self.db.get(PurchaseRequest, request_id)
        self.db.refresh(req)
        steps = self.get_steps(request_id)

        if req.status == "REJECTED":
            message = f"Request rejected at Step {step_order}."
        elif req.status == "APPROVED":
            message = "Final approval granted. Acquisition request is fully approved."
        else:
            nxt = next(s for s in steps if s["status"] == "pending")
            message = (f"Step {step_order} approved. Request forwarded to Step "
                       f"{nxt['step_order']} ({nxt['required_role']}).")
        return {"request_status": req.status, "steps": steps, "message": message}

    def pending_for_user(self, user_id: int) -> List[Dict[str, Any]]:
        # onay kutusu: kullanıcının rolünün sırada olduğu talepler
        # birim müdürü sadece kendi biriminin taleplerini görür
        rows = self.db.execute(
            text("SELECT s.* FROM v_request_summary s JOIN app_user u ON u.user_id = :uid "
                 "WHERE s.status = 'IN_APPROVAL' AND s.waiting_role = u.role "
                 "AND (u.role <> 'DEPT_MANAGER' OR s.department_id = u.department_id) "
                 "ORDER BY s.request_id"),
            {"uid": user_id},
        ).mappings().all()
        result = []
        for r in rows:
            d = dict(r)
            d["total_amount"] = float(d["total_amount"])
            result.append(d)
        return result
