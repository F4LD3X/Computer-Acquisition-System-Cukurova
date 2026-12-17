# Veritabanı tablolarının SQLAlchemy modelleri
# Tablolar database-final/01_schema.sql ile oluşturulur, burada create_all kullanılmaz
# (trigger ve fonksiyonlar SQL dosyalarında)

from sqlalchemy import (Column, Integer, String, Text, Boolean, Numeric, Date,
                        DateTime, ForeignKey, func)
from sqlalchemy.dialects.postgresql import JSONB
from sqlalchemy.orm import relationship

from Core.database import Base


class Institution(Base):
    __tablename__ = "institution"

    institution_id = Column(Integer, primary_key=True)
    name = Column(String(150), nullable=False)
    type = Column(String(10), nullable=False)  # PUBLIC / PRIVATE

    departments = relationship("Department", back_populates="institution")


class Department(Base):
    __tablename__ = "department"

    department_id = Column(Integer, primary_key=True)
    institution_id = Column(Integer, ForeignKey("institution.institution_id"), nullable=False)
    name = Column(String(100), nullable=False)

    institution = relationship("Institution", back_populates="departments")
    users = relationship("AppUser", back_populates="department")
    budgets = relationship("DepartmentBudget", back_populates="department")


class AppUser(Base):
    __tablename__ = "app_user"

    user_id = Column(Integer, primary_key=True)
    # tedarikçi kullanıcısının birimi yok, firması var
    department_id = Column(Integer, ForeignKey("department.department_id"))
    supplier_id = Column(Integer, ForeignKey("supplier.supplier_id"))
    full_name = Column(String(100), nullable=False)
    email = Column(String(120), nullable=False, unique=True)
    password_hash = Column(String(100), nullable=False)
    # REQUESTER, PROCUREMENT, IT_LEAD, DEPT_MANAGER, FINANCE, GENERAL_MANAGER, SUPPLIER
    role = Column(String(20), nullable=False)
    is_active = Column(Boolean, nullable=False, server_default="true")

    department = relationship("Department", back_populates="users")
    supplier = relationship("Supplier")


class DepartmentBudget(Base):
    __tablename__ = "department_budget"

    department_id = Column(Integer, ForeignKey("department.department_id"), primary_key=True)
    fiscal_year = Column(Integer, primary_key=True)
    total_amount = Column(Numeric(14, 2), nullable=False)
    reserved_amount = Column(Numeric(14, 2), nullable=False, server_default="0")

    department = relationship("Department", back_populates="budgets")


class Component(Base):
    __tablename__ = "component"

    component_id = Column(Integer, primary_key=True)
    code = Column(String(20), nullable=False, unique=True)  # frontend option value: cpu_1, mb_2 ...
    category = Column(String(15), nullable=False)  # CPU, MOTHERBOARD, RAM, STORAGE, PSU, GPU, CASE
    brand = Column(String(50), nullable=False)
    model = Column(String(100), nullable=False)
    unit_price = Column(Numeric(12, 2), nullable=False)
    specs = Column(JSONB, nullable=False, server_default="{}")
    is_active = Column(Boolean, nullable=False, server_default="true")


class CompatibilityRule(Base):
    __tablename__ = "compatibility_rule"

    rule_id = Column(Integer, primary_key=True)
    name = Column(String(100), nullable=False)
    source_category = Column(String(15), nullable=False)
    source_attr = Column(String(50), nullable=False)
    operator = Column(String(2), nullable=False)  # '=', 'IN', '<='
    target_category = Column(String(15), nullable=False)
    target_attr = Column(String(50), nullable=False)
    severity = Column(String(10), nullable=False, server_default="BLOCKING")  # BLOCKING / WARNING
    error_message = Column(String(200))
    is_active = Column(Boolean, nullable=False, server_default="true")


class SystemSetting(Base):
    __tablename__ = "system_setting"

    setting_key = Column(String(50), primary_key=True)
    setting_value = Column(Numeric(10, 2), nullable=False)
    description = Column(String(200))


class PurchaseRequest(Base):
    __tablename__ = "purchase_request"

    request_id = Column(Integer, primary_key=True)
    requester_id = Column(Integer, ForeignKey("app_user.user_id"), nullable=False)
    department_id = Column(Integer, ForeignKey("department.department_id"), nullable=False)
    title = Column(String(150), nullable=False)
    justification = Column(Text)
    # DRAFT, SUBMITTED, QUOTED, IN_APPROVAL, APPROVED, REJECTED
    status = Column(String(12), nullable=False, server_default="DRAFT")
    # trigger'lar günceller (gönderilince tahmini tutar, teklif seçilince teklif tutarı)
    total_amount = Column(Numeric(14, 2), nullable=False, server_default="0")
    # satın alma teklife açınca tedarikçiler son güne kadar teklif verebilir
    quote_open = Column(Boolean, nullable=False, server_default="false")
    quote_deadline = Column(Date)
    # onaya gönderildiği yıl, bütçe bu yıldan kontrol edilir ve ayrılır
    budget_year = Column(Integer)
    # reddedilen talebin düzeltilmiş hali ise eski talebin id'si
    revision_of = Column(Integer, ForeignKey("purchase_request.request_id"))
    created_at = Column(DateTime, nullable=False, server_default=func.now())
    updated_at = Column(DateTime, nullable=False, server_default=func.now())

    requester = relationship("AppUser")
    department = relationship("Department")
    configurations = relationship("Configuration", back_populates="request", cascade="all, delete-orphan")
    quotes = relationship("Quote", back_populates="request")
    approval_steps = relationship("ApprovalStep", back_populates="request")
    logs = relationship("RequestLog", back_populates="request")


class Configuration(Base):
    __tablename__ = "configuration"

    configuration_id = Column(Integer, primary_key=True)
    request_id = Column(Integer, ForeignKey("purchase_request.request_id", ondelete="CASCADE"), nullable=False)
    name = Column(String(100))
    quantity = Column(Integer, nullable=False, server_default="1")  # kaç adet sistem

    request = relationship("PurchaseRequest", back_populates="configurations")
    items = relationship("ConfigurationItem", back_populates="configuration", cascade="all, delete-orphan")


class ConfigurationItem(Base):
    __tablename__ = "configuration_item"

    configuration_id = Column(Integer, ForeignKey("configuration.configuration_id", ondelete="CASCADE"), primary_key=True)
    component_id = Column(Integer, ForeignKey("component.component_id"), primary_key=True)
    quantity = Column(Integer, nullable=False, server_default="1")
    unit_price = Column(Numeric(12, 2))  # boş bırakılırsa trigger katalog fiyatını yazar

    configuration = relationship("Configuration", back_populates="items")
    component = relationship("Component")


class Supplier(Base):
    __tablename__ = "supplier"

    supplier_id = Column(Integer, primary_key=True)
    name = Column(String(150), nullable=False, unique=True)
    tax_number = Column(String(11), unique=True)
    email = Column(String(120))
    phone = Column(String(20))
    created_at = Column(DateTime, nullable=False, server_default=func.now())


class Quote(Base):
    __tablename__ = "quote"

    quote_id = Column(Integer, primary_key=True)
    request_id = Column(Integer, ForeignKey("purchase_request.request_id"), nullable=False)
    supplier_id = Column(Integer, ForeignKey("supplier.supplier_id"), nullable=False)
    total_price = Column(Numeric(14, 2), nullable=False)
    valid_until = Column(Date)
    delivery_days = Column(Integer)
    note = Column(String(300))
    is_selected = Column(Boolean, nullable=False, server_default="false")
    created_by = Column(Integer, ForeignKey("app_user.user_id"))
    created_at = Column(DateTime, nullable=False, server_default=func.now())

    request = relationship("PurchaseRequest", back_populates="quotes")
    supplier = relationship("Supplier")


class ApprovalLevel(Base):
    __tablename__ = "approval_level"

    level_id = Column(Integer, primary_key=True)
    level_order = Column(Integer, nullable=False, unique=True)
    level_name = Column(String(50), nullable=False)
    required_role = Column(String(20), nullable=False)
    min_amount = Column(Numeric(14, 2), nullable=False, server_default="0")


class ApprovalStep(Base):
    __tablename__ = "approval_step"

    step_id = Column(Integer, primary_key=True)
    request_id = Column(Integer, ForeignKey("purchase_request.request_id"), nullable=False)
    level_id = Column(Integer, ForeignKey("approval_level.level_id"), nullable=False)
    approver_id = Column(Integer, ForeignKey("app_user.user_id"))
    decision = Column(String(10), nullable=False, server_default="PENDING")  # PENDING, APPROVED, REJECTED
    comment = Column(Text)
    decided_at = Column(DateTime)

    request = relationship("PurchaseRequest", back_populates="approval_steps")
    level = relationship("ApprovalLevel")
    approver = relationship("AppUser")


class RequestLog(Base):
    __tablename__ = "request_log"

    log_id = Column(Integer, primary_key=True)
    request_id = Column(Integer, ForeignKey("purchase_request.request_id", ondelete="CASCADE"), nullable=False)
    old_status = Column(String(12))
    new_status = Column(String(12), nullable=False)
    changed_by = Column(Integer, ForeignKey("app_user.user_id"))
    changed_at = Column(DateTime, nullable=False, server_default=func.now())
    note = Column(String(300))  # teklif, onay adımı gibi durum değiştirmeyen işlemler

    request = relationship("PurchaseRequest", back_populates="logs")
