# Veritabanı erişim katmanı (repository)
# Kontrollerin çoğu veritabanındaki trigger'larda yapılıyor (uyumluluk, onay sırası, rol, bütçe).
# Trigger hata verirse burada ValueError'a çevrilir, router'da 400 olarak dönülebilir.

from datetime import date
from typing import Any, Dict, List, Optional, Union

from sqlalchemy import text
from sqlalchemy.exc import DBAPIError
from sqlalchemy.orm import Session

from Entities.models import (AppUser, ApprovalLevel, ApprovalStep, CompatibilityRule, Component,
                             Configuration, ConfigurationItem, PurchaseRequest, Quote, RequestLog,
                             Supplier, SystemSetting)


def _db_error(db: Session, e: DBAPIError) -> ValueError:
    # trigger'daki RAISE EXCEPTION mesajının ilk satırı
    db.rollback()
    return ValueError(str(e.orig).split("\n")[0])


def _set_user(db: Session, user_id: Optional[int]):
    # request_log'da işlemi yapan kişi görünsün diye (sadece bu transaction için)
    if user_id:
        db.execute(text("SELECT set_config('app.user_id', :u, true)"), {"u": str(user_id)})


def _check_role(db: Session, user_id: Optional[int], role: str, message: str) -> AppUser:
    # teklif işlemlerinde rol kontrolü (veritabanındaki trigger'lar da aynı kontrolü yapıyor)
    user = db.get(AppUser, user_id) if user_id else None
    if not user or user.role != role:
        raise ValueError(message)
    return user


def _parts_to_dict(parts: Union[Dict[str, int], List[str]]) -> Dict[str, int]:
    # ["cpu_1", "mb_1"] veya {"cpu_1": 1, "ram_1": 2} kabul edilir
    if isinstance(parts, dict):
        return {code: int(qty) for code, qty in parts.items() if code}
    return {code: 1 for code in parts if code}


class ComponentRepository:
    def __init__(self, db: Session):
        self.db = db

    def get_all(self, category: Optional[str] = None, include_inactive: bool = False) -> List[Component]:
        q = self.db.query(Component)
        if not include_inactive:
            q = q.filter(Component.is_active == True)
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
            "brand": c.brand,
            "model": c.model,
            # "Dahili Dahili Grafik Birimi" gibi tekrar olmasın
            "name": c.model if c.model.startswith(c.brand) else f"{c.brand} {c.model}",
            "price": float(c.unit_price),
            "specs": c.specs,
            "active": c.is_active,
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
            text("SELECT user_id FROM app_user WHERE lower(email) = lower(:e) AND is_active "
                 "AND password_hash = crypt(:p, password_hash)"),
            {"e": email.strip(), "p": password},
        ).first()
        return self.get_by_id(row[0]) if row else None

    def register_supplier(self, company: str, tax_number: str, contact_name: str,
                          email: str, phone: Optional[str], password: str) -> AppUser:
        # firma kayıt sayfası: kontrolleri veritabanındaki register_supplier fonksiyonu yapıyor
        # sayfa sadece kullanıcı adını gönderirse uzantı eklenir (hesaplar hep @tedarikci.com)
        email = email.strip().lower()
        if "@" not in email:
            email += "@tedarikci.com"
        try:
            user_id = self.db.execute(
                text("SELECT register_supplier(:c, :t, :n, :e, :ph, :p)"),
                {"c": company, "t": tax_number, "n": contact_name, "e": email,
                 "ph": phone, "p": password},
            ).scalar()
            self.db.commit()
        except DBAPIError as e:
            raise _db_error(self.db, e)
        return self.get_by_id(user_id)


class RequestRepository:
    def __init__(self, db: Session):
        self.db = db

    def get_by_id(self, request_id: int) -> Optional[PurchaseRequest]:
        return self.db.get(PurchaseRequest, request_id)

    def create_request(self, requester_id: int, title: str, parts: Union[Dict[str, int], List[str]],
                       quantity: int = 1, justification: Optional[str] = None,
                       revision_of: Optional[int] = None) -> PurchaseRequest:
        # talep + konfigürasyon + parçalar tek seferde kaydedilir
        # DRAFT -> SUBMITTED olurken veritabanı uyumluluk kontrolü yapar ve tutarı hesaplar
        # talep SUBMITTED olarak kalır: satın alma teklife açar, teklif seçer ve sonra onaya gönderir
        user = self.db.get(AppUser, requester_id)
        if not user:
            raise ValueError(f"User {requester_id} not found")
        if user.role != "REQUESTER":
            # yönetici kendi talebini onaylayamayacağı için talep kilitlenirdi
            raise ValueError("Only users with the REQUESTER role can create purchase requests")

        parts = _parts_to_dict(parts)
        found = ComponentRepository(self.db).get_by_codes(list(parts.keys()))
        unknown = [code for code in parts if code not in found]
        if unknown:
            raise ValueError(f"Invalid component code: {', '.join(unknown)}")

        try:
            _set_user(self.db, requester_id)
            # revision_of: reddedilen talebin düzeltilmiş hali (kontrolü trigger yapar)
            req = PurchaseRequest(requester_id=requester_id, department_id=user.department_id,
                                  title=title, justification=justification, revision_of=revision_of)
            cfg = Configuration(name=title, quantity=quantity)
            for code, qty in parts.items():
                cfg.items.append(ConfigurationItem(component_id=found[code].component_id, quantity=qty))
            req.configurations.append(cfg)
            self.db.add(req)
            self.db.flush()

            req.status = "SUBMITTED"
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
        # teklifi seçilmiş (QUOTED) talebi satın alma onaya gönderir, onay seviyeleri seçilen teklif tutarına göre oluşur
        _check_role(self.db, user_id, "PROCUREMENT", "Only procurement staff can send a request to approval")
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
                "quoteOpen": s["quote_open"],
                "quoteExpired": s["quote_expired"],
                "quoteDeadline": s["quote_deadline"],
                "returnNote": s["return_note"],
                # katalog tahmini ve seçilen teklif ayrı gösterilir, fark çoksa uyarı
                "estimatedAmount": float(s["estimated_amount"]),
                "quoteAmount": float(s["quote_amount"]) if s["quote_amount"] is not None else None,
                "quoteDiff": float(s["quote_diff_pct"]) if s["quote_diff_pct"] is not None else None,
                "priceWarning": s["price_warning"],
                "diffLimit": float(s["diff_limit_pct"]) if s["diff_limit_pct"] is not None else 20.0,
                # reddedilen talebi talep eden düzeltip yeniden gönderebilir
                "requesterId": req.requester_id,
                "rejectNote": s["reject_note"],
                "revisionOf": s["revision_of"],
                "revisedAs": s["revised_as"],
                "quotes": [QuoteRepository.to_dict(q)
                           for q in sorted(req.quotes, key=lambda q: q.total_price)],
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

    def get_history(self, request_id: int) -> List[Dict[str, Any]]:
        # talep geçmişi ekranı: kim, ne zaman, ne yaptı (v_request_history)
        rows = self.db.execute(
            text("SELECT changed_at, user_name, user_role, company, action FROM v_request_history "
                 "WHERE request_id = :r ORDER BY log_id"),
            {"r": request_id},
        ).mappings().all()
        return [dict(r) for r in rows]

    # kategori -> sihirbazdaki alan adı (WizardPayload)
    FIELDS = {"CPU": "cpu", "MOTHERBOARD": "motherboard", "RAM": "ram", "GPU": "gpu",
              "STORAGE": "storage", "CASE": "case", "PSU": "psu"}

    def get_parts(self, request_id: int) -> Dict[str, Any]:
        # reddedilen talebi düzeltmek için sihirbazı eski parçalarla doldurur
        req = self.get_by_id(request_id)
        if not req:
            raise ValueError(f"Request {request_id} not found")
        cfg = req.configurations[0]
        parts = {self.FIELDS[i.component.category]: i.component.code for i in cfg.items}
        note = self.db.execute(
            text("SELECT reject_note FROM v_request_summary WHERE request_id = :r"), {"r": request_id}
        ).scalar()
        return {"request_id": req.request_id, "title": req.title, "quantity": cfg.quantity,
                "status": req.status, "requester_id": req.requester_id, "reject_note": note, "parts": parts}

    def get_budgets(self, user_id: int) -> List[Dict[str, Any]]:
        # bu yılın birim bütçeleri; talep eden ve birim müdürü sadece kendi birimini görür
        user = self.db.get(AppUser, user_id)
        if not user or user.role == "SUPPLIER":
            raise ValueError("Budget information is only for staff users")
        sql = ("SELECT department_id, department, fiscal_year, total_amount, reserved_amount, "
               "pending_amount, available_amount FROM v_department_budget "
               "WHERE fiscal_year = EXTRACT(YEAR FROM CURRENT_DATE)")
        params = {}
        if user.role in ("REQUESTER", "DEPT_MANAGER"):
            sql += " AND department_id = :d"
            params["d"] = user.department_id
        rows = self.db.execute(text(sql + " ORDER BY department_id"), params).mappings().all()
        result = []
        for r in rows:
            d = dict(r)
            for k in ("total_amount", "reserved_amount", "pending_amount", "available_amount"):
                d[k] = float(d[k])
            result.append(d)
        return result

    def get_log(self, request_id: int) -> List[RequestLog]:
        return (self.db.query(RequestLog).filter(RequestLog.request_id == request_id)
                .order_by(RequestLog.log_id).all())


class QuoteRepository:
    # akış: satın alma talebi teklife açar -> tedarikçiler portaldan teklif verir -> satın alma birini seçer
    def __init__(self, db: Session):
        self.db = db

    @staticmethod
    def to_dict(q: Quote) -> Dict[str, Any]:
        return {"quote_id": q.quote_id, "supplier": q.supplier.name, "price": float(q.total_price),
                "valid_until": q.valid_until, "delivery_days": q.delivery_days, "note": q.note,
                "selected": q.is_selected,
                # süresi dolan teklif seçilemez (veritabanı da kontrol ediyor)
                "expired": q.valid_until is not None and q.valid_until < date.today()}

    def list_for_request(self, request_id: int) -> List[Quote]:
        return (self.db.query(Quote).filter(Quote.request_id == request_id)
                .order_by(Quote.total_price).all())

    def open_for_quotes(self, request_id: int, user_id: int, deadline: date) -> PurchaseRequest:
        _check_role(self.db, user_id, "PROCUREMENT", "Only procurement staff can open a request for quotes")
        req = self.db.get(PurchaseRequest, request_id)
        if not req:
            raise ValueError(f"Request {request_id} not found")
        try:
            _set_user(self.db, user_id)
            req.quote_open = True
            req.quote_deadline = deadline
            self.db.commit()
        except DBAPIError as e:
            raise _db_error(self.db, e)
        self.db.refresh(req)
        return req

    def close_quotes(self, request_id: int, user_id: int) -> PurchaseRequest:
        _check_role(self.db, user_id, "PROCUREMENT", "Only procurement staff can close a request for quotes")
        req = self.db.get(PurchaseRequest, request_id)
        if not req:
            raise ValueError(f"Request {request_id} not found")
        try:
            _set_user(self.db, user_id)
            req.quote_open = False
            self.db.commit()
        except DBAPIError as e:
            raise _db_error(self.db, e)
        self.db.refresh(req)
        return req

    def supplier_requests(self, user_id: int) -> Dict[str, Any]:
        # tedarikçi portalı: teklife açık talepler + firmanın kendi teklifleri
        # diğer firmaların teklifleri ve talebin tahmini tutarı gösterilmez
        user = _check_role(self.db, user_id, "SUPPLIER", "Only supplier accounts can use the supplier portal")
        mine = {q.request_id: q for q in self.db.query(Quote).filter(Quote.supplier_id == user.supplier_id)}

        open_list = []
        rows = self.db.execute(text("SELECT * FROM v_open_rfq ORDER BY quote_deadline, request_id")).mappings().all()
        for r in rows:
            d = dict(r)
            q = mine.get(d["request_id"])
            d["my_quote"] = self.to_dict(q) if q else None
            open_list.append(d)

        # daha önce teklif verilen ve artık teklife kapalı olan talepler (sonuç: seçildi / seçilmedi)
        open_ids = [d["request_id"] for d in open_list]
        history = []
        for q in sorted(mine.values(), key=lambda q: q.quote_id, reverse=True):
            if q.request_id in open_ids:
                continue
            others_selected = any(o.is_selected for o in q.request.quotes if o.quote_id != q.quote_id)
            history.append({
                "request_no": f"REQ-{q.request_id}",
                "title": q.request.title,
                "price": float(q.total_price),
                "result": "SELECTED" if q.is_selected else ("NOT_SELECTED" if others_selected else "WAITING"),
            })
        return {"company": user.supplier.name, "contact": user.full_name,
                "open_requests": open_list, "my_quotes": history}

    def submit_quote(self, request_id: int, user_id: int, price: float,
                     valid_until: Optional[date] = None, delivery_days: Optional[int] = None,
                     note: Optional[str] = None) -> Quote:
        # firma bu talebe daha önce teklif verdiyse aynı teklif güncellenir (son güne kadar)
        user = _check_role(self.db, user_id, "SUPPLIER", "Only supplier accounts can send quotes")
        quote = (self.db.query(Quote)
                 .filter(Quote.request_id == request_id, Quote.supplier_id == user.supplier_id).first())
        try:
            _set_user(self.db, user_id)
            if quote:
                quote.total_price = price
                quote.valid_until = valid_until
                quote.delivery_days = delivery_days
                quote.note = note
            else:
                quote = Quote(request_id=request_id, supplier_id=user.supplier_id, total_price=price,
                              valid_until=valid_until, delivery_days=delivery_days, note=note)
                self.db.add(quote)
            self.db.commit()
        except DBAPIError as e:
            raise _db_error(self.db, e)
        self.db.refresh(quote)
        return quote

    def select_quote(self, quote_id: int, user_id: Optional[int] = None) -> Quote:
        # seçilince trigger diğer teklifleri kaldırır, talep tutarını günceller ve teklif toplamayı kapatır
        quote = self.db.get(Quote, quote_id)
        if not quote:
            raise ValueError(f"Quote {quote_id} not found")
        _check_role(self.db, user_id, "PROCUREMENT", "Only procurement staff can select quotes")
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
        return self._write_decision(request_id, approver_id, "APPROVED" if approved else "REJECTED", comment)

    def send_back(self, request_id: int, approver_id: int, comment: Optional[str]) -> Dict[str, Any]:
        # sıradaki onaycı talebi satın almaya geri gönderir (örn. daha uygun teklif var)
        # talep QUOTED olur, önceki onaylar talep tekrar onaya gönderilince sıfırlanır
        if not comment or not comment.strip():
            raise ValueError("Please write a reason when sending the request back")
        return self._write_decision(request_id, approver_id, "RETURNED", comment.strip())

    def _write_decision(self, request_id: int, approver_id: int, decision: str,
                        comment: Optional[str]) -> Dict[str, Any]:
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
            step.decision = decision
            self.db.commit()
        except DBAPIError as e:
            raise _db_error(self.db, e)

        req = self.db.get(PurchaseRequest, request_id)
        self.db.refresh(req)
        steps = self.get_steps(request_id)

        if decision == "RETURNED":
            message = (f"Request sent back to procurement at Step {step_order}. "
                       "Procurement can select another quote and send it to approval again.")
        elif req.status == "REJECTED":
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


class AdminRepository:
    # yönetim sayfası: parça kataloğu, uyumluluk kuralları ve ayarlar
    # sadece ADMIN rolü (veritabanındaki trg_admin_only trigger'ı da aynı kontrolü yapıyor)
    CATEGORIES = ["CPU", "MOTHERBOARD", "RAM", "GPU", "STORAGE", "CASE", "PSU"]
    PREFIX = {"CPU": "cpu", "MOTHERBOARD": "mb", "RAM": "ram", "GPU": "gpu",
              "STORAGE": "st", "CASE": "case", "PSU": "psu"}

    def __init__(self, db: Session):
        self.db = db

    def _admin(self, user_id: Optional[int]):
        _check_role(self.db, user_id, "ADMIN", "Only the system administrator can do this")
        _set_user(self.db, user_id)

    def _save(self):
        try:
            self.db.commit()
        except DBAPIError as e:
            raise _db_error(self.db, e)

    # parçalar
    def add_component(self, user_id: int, category: str, brand: str, model: str,
                      price: float, specs: Dict[str, Any]) -> Component:
        category = category.upper()
        if category not in self.CATEGORIES:
            raise ValueError(f"Unknown category: {category}")
        if not brand.strip() or not model.strip():
            raise ValueError("Brand and model are required")
        self._admin(user_id)
        # yeni kod: kategorinin ön eki + sıradaki numara (örn. cpu_5)
        prefix = self.PREFIX[category]
        codes = [c.code for c in self.db.query(Component).filter(Component.category == category).all()]
        numbers = [int(c.split("_")[1]) for c in codes if c.startswith(prefix + "_") and c.split("_")[1].isdigit()]
        code = f"{prefix}_{max(numbers, default=0) + 1}"
        comp = Component(code=code, category=category, brand=brand.strip(), model=model.strip(),
                         unit_price=price, specs=specs or {})
        self.db.add(comp)
        self._save()
        self.db.refresh(comp)
        return comp

    def update_component(self, user_id: int, code: str, data: Dict[str, Any]) -> Component:
        comp = ComponentRepository(self.db).get_by_code(code)
        if not comp:
            raise ValueError(f"Component {code} not found")
        self._admin(user_id)
        for field, column in (("brand", "brand"), ("model", "model"), ("price", "unit_price"),
                              ("specs", "specs"), ("active", "is_active")):
            if data.get(field) is not None:
                setattr(comp, column, data[field])
        self._save()
        self.db.refresh(comp)
        return comp

    # kurallar
    @staticmethod
    def rule_dict(r: CompatibilityRule) -> Dict[str, Any]:
        return {"rule_id": r.rule_id, "name": r.name, "source_category": r.source_category,
                "source_attr": r.source_attr, "operator": r.operator, "target_category": r.target_category,
                "target_attr": r.target_attr, "severity": r.severity, "message": r.error_message,
                "active": r.is_active}

    def list_rules(self) -> List[Dict[str, Any]]:
        rules = self.db.query(CompatibilityRule).order_by(CompatibilityRule.rule_id).all()
        return [self.rule_dict(r) for r in rules]

    def add_rule(self, user_id: int, data: Dict[str, Any]) -> CompatibilityRule:
        for cat in (data["source_category"], data["target_category"]):
            if cat.upper() not in self.CATEGORIES:
                raise ValueError(f"Unknown category: {cat}")
        if data["operator"] not in ("=", "IN", "<="):
            raise ValueError("Operator must be =, IN or <=")
        if data["severity"] not in ("BLOCKING", "WARNING"):
            raise ValueError("Severity must be BLOCKING or WARNING")
        self._admin(user_id)
        rule = CompatibilityRule(name=data["name"].strip(), source_category=data["source_category"].upper(),
                                 source_attr=data["source_attr"].strip(), operator=data["operator"],
                                 target_category=data["target_category"].upper(),
                                 target_attr=data["target_attr"].strip(), severity=data["severity"],
                                 error_message=data.get("message"))
        self.db.add(rule)
        self._save()
        self.db.refresh(rule)
        return rule

    def update_rule(self, user_id: int, rule_id: int, data: Dict[str, Any]) -> CompatibilityRule:
        rule = self.db.get(CompatibilityRule, rule_id)
        if not rule:
            raise ValueError(f"Rule {rule_id} not found")
        if data.get("severity") not in (None, "BLOCKING", "WARNING"):
            raise ValueError("Severity must be BLOCKING or WARNING")
        self._admin(user_id)
        if data.get("severity"):
            rule.severity = data["severity"]
        if data.get("active") is not None:
            rule.is_active = data["active"]
        if data.get("message"):
            rule.error_message = data["message"]
        self._save()
        self.db.refresh(rule)
        return rule

    # ayarlar (PSU katsayısı, teklif farkı uyarısı ...)
    def list_settings(self) -> List[Dict[str, Any]]:
        rows = self.db.query(SystemSetting).order_by(SystemSetting.setting_key).all()
        return [{"key": r.setting_key, "value": float(r.setting_value), "description": r.description} for r in rows]

    def update_setting(self, user_id: int, key: str, value: float) -> Dict[str, Any]:
        row = self.db.get(SystemSetting, key)
        if not row:
            raise ValueError(f"Setting {key} not found")
        if value < 0:
            raise ValueError("Value cannot be negative")
        self._admin(user_id)
        row.setting_value = value
        self._save()
        return {"key": key, "value": value}
