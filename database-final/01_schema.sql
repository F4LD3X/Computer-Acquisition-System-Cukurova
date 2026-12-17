-- Computer Acquisition System - final veritabanı şeması (PostgreSQL 16)
-- çalıştırma sırası: 01_schema.sql -> 02_functions_triggers.sql -> 03_sample_data.sql

SET client_encoding = 'UTF8';

-- şifre hash'i için (crypt / gen_salt)
CREATE EXTENSION IF NOT EXISTS pgcrypto;


-- kurum ve birimler

CREATE TABLE institution (
    institution_id SERIAL PRIMARY KEY,
    name VARCHAR(150) NOT NULL,
    type VARCHAR(10) NOT NULL CHECK (type IN ('PUBLIC', 'PRIVATE'))
);

CREATE TABLE department (
    department_id SERIAL PRIMARY KEY,
    institution_id INT NOT NULL REFERENCES institution(institution_id),
    name VARCHAR(100) NOT NULL,
    UNIQUE (institution_id, name)
);

-- tedarikçi firmalar (firmalar kayıt sayfasından kendileri kaydolabilir)
-- app_user'dan önce oluşturuluyor çünkü tedarikçi kullanıcısı firmaya bağlı
CREATE TABLE supplier (
    supplier_id SERIAL PRIMARY KEY,
    name VARCHAR(150) NOT NULL UNIQUE,
    tax_number VARCHAR(11) UNIQUE,
    email VARCHAR(120),
    phone VARCHAR(20),
    created_at TIMESTAMP NOT NULL DEFAULT now()
);

-- roller frontend'deki giriş ekranıyla aynı
-- SUPPLIER: tedarikçi firma kullanıcısı, birimi yok, bir firmaya bağlı
-- ADMIN: sistem yöneticisi, katalog (parça), kural ve ayarları yönetir
CREATE TABLE app_user (
    user_id SERIAL PRIMARY KEY,
    department_id INT REFERENCES department(department_id),
    supplier_id INT REFERENCES supplier(supplier_id),
    full_name VARCHAR(100) NOT NULL,
    email VARCHAR(120) NOT NULL UNIQUE,
    password_hash VARCHAR(100) NOT NULL,
    role VARCHAR(20) NOT NULL,
    is_active BOOLEAN NOT NULL DEFAULT TRUE,
    CHECK (role IN ('REQUESTER', 'PROCUREMENT', 'IT_LEAD', 'DEPT_MANAGER',
                    'FINANCE', 'GENERAL_MANAGER', 'SUPPLIER', 'ADMIN')),
    -- tedarikçi ise firması olmalı, değilse birimi olmalı
    CHECK ((role = 'SUPPLIER' AND supplier_id IS NOT NULL) OR
           (role <> 'SUPPLIER' AND supplier_id IS NULL AND department_id IS NOT NULL))
);

-- birimin yıllık bütçesi, onaylanan talepler reserved_amount'a eklenir
CREATE TABLE department_budget (
    department_id INT NOT NULL REFERENCES department(department_id),
    fiscal_year INT NOT NULL,
    total_amount NUMERIC(14,2) NOT NULL CHECK (total_amount >= 0),
    reserved_amount NUMERIC(14,2) NOT NULL DEFAULT 0 CHECK (reserved_amount >= 0),
    PRIMARY KEY (department_id, fiscal_year),
    CHECK (reserved_amount <= total_amount)
);


-- donanım kataloğu ve kurallar

-- code = frontend'deki option value (cpu_1, mb_2 ...)
-- specs = teknik özellikler, anahtar isimleri backend validator ile aynı
CREATE TABLE component (
    component_id SERIAL PRIMARY KEY,
    code VARCHAR(20) NOT NULL UNIQUE,
    category VARCHAR(15) NOT NULL,
    brand VARCHAR(50) NOT NULL,
    model VARCHAR(100) NOT NULL,
    unit_price NUMERIC(12,2) NOT NULL CHECK (unit_price >= 0),
    specs JSONB NOT NULL DEFAULT '{}',
    is_active BOOLEAN NOT NULL DEFAULT TRUE,
    CHECK (category IN ('CPU', 'MOTHERBOARD', 'RAM', 'STORAGE', 'PSU', 'GPU', 'CASE'))
);

-- operator:  '='  değerler aynı olmalı
--            'IN' kaynak değer hedefteki listede olmalı
--            '<=' kaynak değerlerin toplamı (adet ile) hedefi geçmemeli
CREATE TABLE compatibility_rule (
    rule_id SERIAL PRIMARY KEY,
    name VARCHAR(100) NOT NULL,
    source_category VARCHAR(15) NOT NULL,
    source_attr VARCHAR(50) NOT NULL,
    operator VARCHAR(2) NOT NULL CHECK (operator IN ('=', 'IN', '<=')),
    target_category VARCHAR(15) NOT NULL,
    target_attr VARCHAR(50) NOT NULL,
    severity VARCHAR(10) NOT NULL DEFAULT 'BLOCKING' CHECK (severity IN ('BLOCKING', 'WARNING')),
    error_message VARCHAR(200),
    is_active BOOLEAN NOT NULL DEFAULT TRUE
);

-- kod değiştirmeden değiştirilebilen sabitler (PSU katsayısı vb.)
CREATE TABLE system_setting (
    setting_key VARCHAR(50) PRIMARY KEY,
    setting_value NUMERIC(10,2) NOT NULL,
    description VARCHAR(200)
);


-- talepler

CREATE TABLE purchase_request (
    request_id SERIAL PRIMARY KEY,
    requester_id INT NOT NULL REFERENCES app_user(user_id),
    department_id INT NOT NULL REFERENCES department(department_id),
    title VARCHAR(150) NOT NULL,
    justification TEXT,
    status VARCHAR(12) NOT NULL DEFAULT 'DRAFT',
    total_amount NUMERIC(14,2) NOT NULL DEFAULT 0 CHECK (total_amount >= 0),
    -- satın alma talebi teklife açar, tedarikçiler son güne kadar teklif verir
    quote_open BOOLEAN NOT NULL DEFAULT FALSE,
    quote_deadline DATE,
    -- bütçe yılı: talep onaya gönderildiği yıl (onay ve bütçe ayırma bu yıla göre)
    budget_year INT,
    -- reddedilen talep düzeltilip yeniden gönderilirse yeni talep eskisini gösterir
    revision_of INT REFERENCES purchase_request(request_id),
    created_at TIMESTAMP NOT NULL DEFAULT now(),
    updated_at TIMESTAMP NOT NULL DEFAULT now(),
    CHECK (status IN ('DRAFT', 'SUBMITTED', 'QUOTED', 'IN_APPROVAL', 'APPROVED', 'REJECTED'))
);

-- bir talepte birden fazla konfigürasyon olabilir (örn. 10 ofis pc + 1 sunucu)
CREATE TABLE configuration (
    configuration_id SERIAL PRIMARY KEY,
    request_id INT NOT NULL REFERENCES purchase_request(request_id) ON DELETE CASCADE,
    name VARCHAR(100),
    quantity INT NOT NULL DEFAULT 1 CHECK (quantity > 0)
);

-- unit_price: talep anındaki fiyat (katalog fiyatı sonra değişebilir)
CREATE TABLE configuration_item (
    configuration_id INT NOT NULL REFERENCES configuration(configuration_id) ON DELETE CASCADE,
    component_id INT NOT NULL REFERENCES component(component_id),
    quantity INT NOT NULL DEFAULT 1 CHECK (quantity > 0),
    unit_price NUMERIC(12,2),
    PRIMARY KEY (configuration_id, component_id)
);


-- teklifler

CREATE TABLE quote (
    quote_id SERIAL PRIMARY KEY,
    request_id INT NOT NULL REFERENCES purchase_request(request_id),
    supplier_id INT NOT NULL REFERENCES supplier(supplier_id),
    total_price NUMERIC(14,2) NOT NULL CHECK (total_price > 0),
    valid_until DATE NOT NULL,
    delivery_days INT CHECK (delivery_days > 0),
    note VARCHAR(300),
    is_selected BOOLEAN NOT NULL DEFAULT FALSE,
    -- teklifi giren tedarikçi kullanıcısı
    created_by INT REFERENCES app_user(user_id),
    created_at TIMESTAMP NOT NULL DEFAULT now()
);

-- bir talepte sadece bir teklif seçili olabilir
CREATE UNIQUE INDEX quote_one_selected ON quote(request_id) WHERE is_selected;


-- onay akışı

-- min_amount: bu seviyenin gerektiği en düşük tutar
CREATE TABLE approval_level (
    level_id SERIAL PRIMARY KEY,
    level_order INT NOT NULL UNIQUE,
    level_name VARCHAR(50) NOT NULL,
    required_role VARCHAR(20) NOT NULL,
    min_amount NUMERIC(14,2) NOT NULL DEFAULT 0 CHECK (min_amount >= 0)
);

CREATE TABLE approval_step (
    step_id SERIAL PRIMARY KEY,
    request_id INT NOT NULL REFERENCES purchase_request(request_id),
    level_id INT NOT NULL REFERENCES approval_level(level_id),
    approver_id INT REFERENCES app_user(user_id),
    decision VARCHAR(10) NOT NULL DEFAULT 'PENDING',
    comment TEXT,
    decided_at TIMESTAMP,
    UNIQUE (request_id, level_id),
    -- RETURNED: onaycı talebi satın almaya geri gönderdi
    CHECK (decision IN ('PENDING', 'APPROVED', 'REJECTED', 'RETURNED'))
);

-- talep geçmişi (audit log): durum değişiklikleri ve diğer işlemler (teklif, onay adımı ...)
-- note boşsa ekranda durum değişikliğinden açıklama üretilir (v_request_history)
CREATE TABLE request_log (
    log_id SERIAL PRIMARY KEY,
    request_id INT NOT NULL REFERENCES purchase_request(request_id) ON DELETE CASCADE,
    old_status VARCHAR(12),
    new_status VARCHAR(12) NOT NULL,
    changed_by INT REFERENCES app_user(user_id),
    changed_at TIMESTAMP NOT NULL DEFAULT now(),
    note VARCHAR(300)
);


-- sık kullanılan sorgular için indexler
CREATE INDEX idx_component_category ON component(category);
CREATE INDEX idx_request_requester ON purchase_request(requester_id);
CREATE INDEX idx_request_status ON purchase_request(status);
CREATE INDEX idx_configuration_request ON configuration(request_id);
CREATE INDEX idx_quote_request ON quote(request_id);
CREATE INDEX idx_step_request ON approval_step(request_id);
CREATE INDEX idx_log_request ON request_log(request_id);
