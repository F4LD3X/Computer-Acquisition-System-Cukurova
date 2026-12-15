-- fonksiyonlar, triggerlar ve viewlar
-- 01_schema.sql'den sonra çalıştırılır

SET client_encoding = 'UTF8';


-- 1) UYUMLULUK KONTROLÜ

-- seçilen parçaları kurallara göre kontrol eder, ihlal edilen her kural için bir satır döner
-- p_ids: component_id listesi, p_qty: aynı sırada adetler
-- (kaydetmeden kontrol için, örn. sihirbazdaki "Kuralları Denetle" butonu)
CREATE OR REPLACE FUNCTION check_parts(p_ids INT[], p_qty INT[])
RETURNS TABLE (rule_name VARCHAR, severity VARCHAR, message TEXT) AS $$
    WITH parts AS (
        SELECT c.category, c.model, c.specs, u.qty
        FROM unnest(p_ids, p_qty) AS u(id, qty)
        JOIN component c ON c.component_id = u.id
    )
    -- '=' ve 'IN' kuralları: her kaynak-hedef parça çifti için
    SELECT r.name, r.severity,
           r.error_message || ' (' || (s.specs ->> r.source_attr) || ' / ' || (t.specs ->> r.target_attr) || ')'
    FROM compatibility_rule r
    JOIN parts s ON s.category = r.source_category
    JOIN parts t ON t.category = r.target_category
    WHERE r.is_active
      AND r.operator IN ('=', 'IN')
      AND s.specs ? r.source_attr
      AND t.specs ? r.target_attr
      AND NOT (CASE WHEN r.operator = '=' THEN (s.specs ->> r.source_attr) = (t.specs ->> r.target_attr)
                    ELSE (t.specs -> r.target_attr) ? (s.specs ->> r.source_attr) END)

    UNION ALL

    -- '<=' kuralları: toplam (değer x adet) hedefi geçmemeli (RAM kapasitesi, M.2 slot ...)
    SELECT r.name, r.severity,
           r.error_message || ' (' || SUM((s.specs ->> r.source_attr)::numeric * s.qty) || ' > ' || (t.specs ->> r.target_attr) || ')'
    FROM compatibility_rule r
    JOIN parts t ON t.category = r.target_category
    JOIN parts s ON s.category = r.source_category
    WHERE r.is_active
      AND r.operator = '<='
      AND t.specs ? r.target_attr
    GROUP BY r.rule_id, r.name, r.severity, r.error_message, r.target_attr, t.model, t.specs
    HAVING SUM((s.specs ->> r.source_attr)::numeric * s.qty) > (t.specs ->> r.target_attr)::numeric

    UNION ALL

    -- güç kuralı: PSU >= katsayı * (CPU + GPU + depolama TDP + sabit watt)
    SELECT 'PSU power'::VARCHAR, 'BLOCKING'::VARCHAR,
           'The PSU wattage is not enough (' || x.psu || ' W < ' || x.need || ' W)'
    FROM (
        SELECT SUM((specs ->> 'wattage')::numeric * qty) FILTER (WHERE category = 'PSU') AS psu,
               ceil((SELECT setting_value FROM system_setting WHERE setting_key = 'psu_safety_factor')
                    * (COALESCE(SUM((specs ->> 'tdp_watt')::numeric * qty) FILTER (WHERE category IN ('CPU', 'GPU', 'STORAGE')), 0)
                       + (SELECT setting_value FROM system_setting WHERE setting_key = 'psu_base_watt'))) AS need
        FROM parts
    ) x
    WHERE x.psu IS NOT NULL AND x.psu < x.need;
$$ LANGUAGE sql STABLE;


-- kayıtlı bir konfigürasyonu kontrol eder
CREATE OR REPLACE FUNCTION check_configuration(p_config INT)
RETURNS TABLE (rule_name VARCHAR, severity VARCHAR, message TEXT) AS $$
    SELECT * FROM check_parts(
        ARRAY(SELECT component_id FROM configuration_item WHERE configuration_id = p_config ORDER BY component_id),
        ARRAY(SELECT quantity FROM configuration_item WHERE configuration_id = p_config ORDER BY component_id)
    );
$$ LANGUAGE sql STABLE;


-- talebin katalog fiyatına göre tahmini tutarı
CREATE OR REPLACE FUNCTION calc_request_total(p_request INT) RETURNS NUMERIC AS $$
    SELECT COALESCE(SUM(c.quantity * i.quantity * i.unit_price), 0)
    FROM configuration c
    JOIN configuration_item i ON i.configuration_id = c.configuration_id
    WHERE c.request_id = p_request;
$$ LANGUAGE sql STABLE;


-- parça eklenirken fiyat verilmediyse katalog fiyatını al
CREATE OR REPLACE FUNCTION trg_item_price() RETURNS TRIGGER AS $$
BEGIN
    IF NEW.unit_price IS NULL THEN
        SELECT unit_price INTO NEW.unit_price FROM component WHERE component_id = NEW.component_id;
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER item_price
BEFORE INSERT ON configuration_item
FOR EACH ROW EXECUTE FUNCTION trg_item_price();


-- 2) TALEP DURUMU

-- durum geçişlerini kontrol eder
-- DRAFT -> SUBMITTED olurken uyumluluk kontrolü yapılır ve tutar hesaplanır
CREATE OR REPLACE FUNCTION trg_request_status() RETURNS TRIGGER AS $$
DECLARE
    v_errors TEXT;
BEGIN
    NEW.updated_at := now();

    IF NEW.status = OLD.status THEN
        RETURN NEW;
    END IF;

    -- kapanmış talep tekrar açılamaz
    IF OLD.status IN ('APPROVED', 'REJECTED') THEN
        RAISE EXCEPTION 'Request % is already % and cannot be changed', OLD.request_id, OLD.status;
    END IF;

    IF OLD.status = 'DRAFT' THEN
        IF NEW.status <> 'SUBMITTED' THEN
            RAISE EXCEPTION 'A DRAFT request must be SUBMITTED first';
        END IF;

        IF NOT EXISTS (SELECT 1 FROM configuration c JOIN configuration_item i ON i.configuration_id = c.configuration_id
                       WHERE c.request_id = NEW.request_id) THEN
            RAISE EXCEPTION 'Request % has no components', NEW.request_id;
        END IF;

        -- engelleyici (BLOCKING) hata varsa gönderilemez, uyarılar (WARNING) engellemez
        SELECT string_agg(e.rule_name, ', ') INTO v_errors
        FROM configuration c, check_configuration(c.configuration_id) e
        WHERE c.request_id = NEW.request_id AND e.severity = 'BLOCKING';

        IF v_errors IS NOT NULL THEN
            RAISE EXCEPTION 'Compatibility check failed: %', v_errors;
        END IF;

        NEW.total_amount := calc_request_total(NEW.request_id);
    END IF;

    IF NEW.status = 'IN_APPROVAL' AND OLD.status NOT IN ('SUBMITTED', 'QUOTED') THEN
        RAISE EXCEPTION 'Only SUBMITTED or QUOTED requests can be sent to approval';
    END IF;

    IF NEW.status IN ('APPROVED', 'REJECTED') AND OLD.status <> 'IN_APPROVAL' THEN
        RAISE EXCEPTION 'Request must be IN_APPROVAL before it is approved or rejected';
    END IF;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER request_status
BEFORE UPDATE ON purchase_request
FOR EACH ROW EXECUTE FUNCTION trg_request_status();


-- onaya gönderilince seviyeleri oluşturur
-- onay sırasında tutar artarsa (pahalı teklif seçilirse) eksik seviyeleri ekler
CREATE OR REPLACE FUNCTION trg_request_approval_steps() RETURNS TRIGGER AS $$
DECLARE
    v_left NUMERIC;
BEGIN
    IF NEW.status <> 'IN_APPROVAL' THEN
        RETURN NEW;
    END IF;
    IF OLD.status = 'IN_APPROVAL' AND NEW.total_amount <= OLD.total_amount THEN
        RETURN NEW;
    END IF;

    -- birim bütçesi yetiyor mu (bütçe tanımlı değilse kontrol yapılmaz)
    SELECT total_amount - reserved_amount INTO v_left
    FROM department_budget
    WHERE department_id = NEW.department_id
      AND fiscal_year = EXTRACT(YEAR FROM NEW.created_at);

    IF v_left IS NOT NULL AND v_left < NEW.total_amount THEN
        RAISE EXCEPTION 'Department budget is not enough (left: %, request: %)', v_left, NEW.total_amount;
    END IF;

    INSERT INTO approval_step (request_id, level_id)
    SELECT NEW.request_id, level_id
    FROM approval_level
    WHERE min_amount <= NEW.total_amount
    ON CONFLICT (request_id, level_id) DO NOTHING;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER request_approval_steps
AFTER UPDATE OF status, total_amount ON purchase_request
FOR EACH ROW EXECUTE FUNCTION trg_request_approval_steps();


-- durum değişikliklerini request_log'a yazar
-- backend isterse "SET LOCAL app.user_id = '5'" ile değiştiren kişiyi verebilir
CREATE OR REPLACE FUNCTION trg_request_log() RETURNS TRIGGER AS $$
DECLARE
    v_user INT;
BEGIN
    v_user := NULLIF(current_setting('app.user_id', true), '')::INT;

    -- oluşturma ve gönderme işlemini talep eden yapar
    IF v_user IS NULL AND (TG_OP = 'INSERT' OR NEW.status = 'SUBMITTED') THEN
        v_user := NEW.requester_id;
    END IF;

    IF TG_OP = 'INSERT' THEN
        INSERT INTO request_log (request_id, old_status, new_status, changed_by)
        VALUES (NEW.request_id, NULL, NEW.status, v_user);
    ELSIF NEW.status <> OLD.status THEN
        INSERT INTO request_log (request_id, old_status, new_status, changed_by)
        VALUES (NEW.request_id, OLD.status, NEW.status, v_user);
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER request_log_status
AFTER INSERT OR UPDATE OF status ON purchase_request
FOR EACH ROW EXECUTE FUNCTION trg_request_log();


-- 3) TEKLİFLER

-- teklif sadece SUBMITTED / QUOTED / IN_APPROVAL taleplere girilebilir
-- teklif seçilince diğerlerinin seçimi kalkar ve talebin tutarı teklif tutarı olur
CREATE OR REPLACE FUNCTION trg_quote_check() RETURNS TRIGGER AS $$
DECLARE
    v_status VARCHAR;
BEGIN
    SELECT status INTO v_status FROM purchase_request WHERE request_id = NEW.request_id;

    IF v_status NOT IN ('SUBMITTED', 'QUOTED', 'IN_APPROVAL') THEN
        RAISE EXCEPTION 'Quotes cannot be added or selected for a % request', v_status;
    END IF;

    IF NEW.is_selected AND (TG_OP = 'INSERT' OR NOT OLD.is_selected) THEN
        IF NEW.valid_until < CURRENT_DATE THEN
            RAISE EXCEPTION 'This quote expired on %', NEW.valid_until;
        END IF;

        UPDATE quote SET is_selected = FALSE
        WHERE request_id = NEW.request_id AND quote_id <> NEW.quote_id AND is_selected;

        UPDATE purchase_request
        SET total_amount = NEW.total_price,
            status = CASE WHEN status = 'SUBMITTED' THEN 'QUOTED' ELSE status END
        WHERE request_id = NEW.request_id;
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER quote_check
BEFORE INSERT OR UPDATE ON quote
FOR EACH ROW EXECUTE FUNCTION trg_quote_check();


-- 4) ONAY KARARI

-- sıra kontrolü, rol kontrolü, red / son onay ve bütçe ayırma
CREATE OR REPLACE FUNCTION trg_approval_decision() RETURNS TRIGGER AS $$
DECLARE
    v_req purchase_request%ROWTYPE;
    v_level approval_level%ROWTYPE;
    v_user app_user%ROWTYPE;
BEGIN
    IF OLD.decision <> 'PENDING' THEN
        RAISE EXCEPTION 'This approval step was already decided (%)', OLD.decision;
    END IF;

    SELECT * INTO v_req FROM purchase_request WHERE request_id = NEW.request_id;
    SELECT * INTO v_level FROM approval_level WHERE level_id = NEW.level_id;
    SELECT * INTO v_user FROM app_user WHERE user_id = NEW.approver_id;

    IF v_req.status <> 'IN_APPROVAL' THEN
        RAISE EXCEPTION 'Request % is not in approval (status: %)', v_req.request_id, v_req.status;
    END IF;

    -- önceki seviye bitmeden bu seviye karar veremez
    IF EXISTS (SELECT 1 FROM approval_step s
               JOIN approval_level l ON l.level_id = s.level_id
               WHERE s.request_id = NEW.request_id
                 AND s.decision = 'PENDING'
                 AND l.level_order < v_level.level_order) THEN
        RAISE EXCEPTION 'Previous approval step is still pending';
    END IF;

    IF v_user.user_id IS NULL THEN
        RAISE EXCEPTION 'approver_id is required';
    END IF;
    IF v_user.role <> v_level.required_role THEN
        RAISE EXCEPTION 'This step needs role %, but the user has role %', v_level.required_role, v_user.role;
    END IF;
    IF v_level.required_role = 'DEPT_MANAGER' AND v_user.department_id <> v_req.department_id THEN
        RAISE EXCEPTION 'Department manager must be from the same department as the request';
    END IF;
    IF v_user.user_id = v_req.requester_id THEN
        RAISE EXCEPTION 'A user cannot approve their own request';
    END IF;

    NEW.decided_at := now();
    -- request_log'da durumu değiştiren kişi onaylayan olarak görünsün
    PERFORM set_config('app.user_id', NEW.approver_id::TEXT, true);

    IF NEW.decision = 'REJECTED' THEN
        UPDATE purchase_request SET status = 'REJECTED' WHERE request_id = NEW.request_id;

    ELSIF NOT EXISTS (SELECT 1 FROM approval_step
                      WHERE request_id = NEW.request_id
                        AND step_id <> NEW.step_id
                        AND decision <> 'APPROVED') THEN
        -- son seviye de onayladı: bütçeden ayır (CHECK kısıtı bütçe aşımını engeller)
        UPDATE department_budget
        SET reserved_amount = reserved_amount + v_req.total_amount
        WHERE department_id = v_req.department_id
          AND fiscal_year = EXTRACT(YEAR FROM v_req.created_at);

        UPDATE purchase_request SET status = 'APPROVED' WHERE request_id = NEW.request_id;
    END IF;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER approval_decision
BEFORE UPDATE OF decision ON approval_step
FOR EACH ROW WHEN (OLD.decision IS DISTINCT FROM NEW.decision)
EXECUTE FUNCTION trg_approval_decision();


-- 5) VIEWLAR (backend ve frontend için hazır sorgular)

-- onay adımları, backend ApprovalService formatında
-- status: approved / rejected / pending (sıradaki) / waiting
CREATE OR REPLACE VIEW v_approval_steps AS
SELECT s.step_id, s.request_id, l.level_order AS step_order, l.level_name, l.required_role,
       s.decision, s.approver_id, u.full_name AS approver_name, s.comment, s.decided_at,
       CASE
           WHEN s.decision = 'APPROVED' THEN 'approved'
           WHEN s.decision = 'REJECTED' THEN 'rejected'
           WHEN r.status = 'IN_APPROVAL' AND l.level_order = (
                SELECT min(l2.level_order)
                FROM approval_step s2 JOIN approval_level l2 ON l2.level_id = s2.level_id
                WHERE s2.request_id = s.request_id AND s2.decision = 'PENDING') THEN 'pending'
           ELSE 'waiting'
       END AS status
FROM approval_step s
JOIN approval_level l ON l.level_id = s.level_id
JOIN purchase_request r ON r.request_id = s.request_id
LEFT JOIN app_user u ON u.user_id = s.approver_id;


-- dashboard listesi: talep, talep eden, mevcut aşama, teklif sayısı
-- taslakta tutar henüz hesaplanmadığı için tahmini tutar gösterilir
CREATE OR REPLACE VIEW v_request_summary AS
SELECT r.request_id, 'REQ-' || r.request_id AS request_no, r.title,
       u.full_name AS requester, d.name AS department, r.department_id,
       CASE WHEN r.status = 'DRAFT' THEN calc_request_total(r.request_id) ELSE r.total_amount END AS total_amount,
       r.status, p.required_role AS waiting_role,
       CASE
           WHEN r.status = 'APPROVED' THEN 'Tamamlandı'
           WHEN r.status = 'REJECTED' THEN 'Reddedildi'
           WHEN p.step_order IS NOT NULL THEN p.step_order || '. ' || p.level_name
           ELSE r.status
       END AS current_stage,
       (SELECT count(*) FROM quote q WHERE q.request_id = r.request_id) AS quote_count,
       r.created_at
FROM purchase_request r
JOIN app_user u ON u.user_id = r.requester_id
JOIN department d ON d.department_id = r.department_id
LEFT JOIN v_approval_steps p ON p.request_id = r.request_id AND p.status = 'pending';
