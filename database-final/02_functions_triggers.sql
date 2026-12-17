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

-- tutarı geçmiş ekranı için yazar, örn. 209000 -> '209.000 ₺'
CREATE OR REPLACE FUNCTION tl(p_amount NUMERIC) RETURNS TEXT AS $$
    SELECT to_char(p_amount, 'FM999,999,999,990') || ' ₺';
$$ LANGUAGE sql IMMUTABLE;

-- talep geçmişine durum değişikliği olmayan bir işlem yazar (teklif, onay adımı ...)
-- işlemi yapan kişi app.user_id'den alınır
CREATE OR REPLACE FUNCTION add_log(p_request INT, p_note TEXT) RETURNS VOID AS $$
    INSERT INTO request_log (request_id, old_status, new_status, changed_by, note)
    SELECT request_id, status, status, NULLIF(current_setting('app.user_id', true), '')::INT, left(p_note, 300)
    FROM purchase_request WHERE request_id = p_request;
$$ LANGUAGE sql;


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
-- akış: DRAFT -> SUBMITTED -> (teklifler) -> QUOTED -> IN_APPROVAL -> APPROVED / REJECTED
-- onaycı talebi geri gönderirse IN_APPROVAL -> QUOTED olur, satın alma başka teklif seçip tekrar gönderir
-- DRAFT -> SUBMITTED olurken uyumluluk kontrolü yapılır ve tutar hesaplanır
-- teklife açma / kapatma ve onaya gönderme sadece satın alma tarafından yapılır
CREATE OR REPLACE FUNCTION trg_request_status() RETURNS TRIGGER AS $$
DECLARE
    v_errors TEXT;
    v_user INT;
BEGIN
    NEW.updated_at := now();

    -- son gün değişince de (tekrar açma) aynı kontroller yapılır
    IF NEW.quote_open IS DISTINCT FROM OLD.quote_open
       OR (NEW.quote_open AND NEW.quote_deadline IS DISTINCT FROM OLD.quote_deadline) THEN
        v_user := NULLIF(current_setting('app.user_id', true), '')::INT;
        IF v_user IS NOT NULL AND (SELECT role FROM app_user WHERE user_id = v_user) IS DISTINCT FROM 'PROCUREMENT' THEN
            RAISE EXCEPTION 'Only procurement staff can open or close a request for quotes';
        END IF;
        IF NEW.quote_open AND NEW.status NOT IN ('SUBMITTED', 'QUOTED') THEN
            RAISE EXCEPTION 'A % request cannot be opened for quotes', NEW.status;
        END IF;
        IF NEW.quote_open AND (NEW.quote_deadline IS NULL OR NEW.quote_deadline < CURRENT_DATE) THEN
            RAISE EXCEPTION 'Quote deadline must be today or a later date';
        END IF;
        -- sadece satın almanın kendi yaptığı açma / kapatma geçmişe yazılır (teklif seçilince kapanma ayrıca yazılıyor)
        IF pg_trigger_depth() = 1 THEN
            PERFORM add_log(NEW.request_id, CASE WHEN NEW.quote_open
                THEN 'Opened for supplier quotes (deadline: ' || to_char(NEW.quote_deadline, 'DD.MM.YYYY') || ')'
                ELSE 'Quote collection closed' END);
        END IF;
    END IF;

    -- talep kapanınca teklif toplama da kapanır
    IF NEW.status IN ('APPROVED', 'REJECTED') THEN
        NEW.quote_open := FALSE;
    END IF;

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

        -- talebi sadece talep eden rolü açar (yöneticinin kendi talebini onaylayacak kimse olmaz)
        IF (SELECT role FROM app_user WHERE user_id = NEW.requester_id) <> 'REQUESTER' THEN
            RAISE EXCEPTION 'Only users with the REQUESTER role can submit purchase requests';
        END IF;

        -- reddedilen talebin düzeltilmiş hali: eski talep REDDEDİLMİŞ ve aynı kişinin olmalı, bir kere düzeltilebilir
        IF NEW.revision_of IS NOT NULL THEN
            IF NOT EXISTS (SELECT 1 FROM purchase_request WHERE request_id = NEW.revision_of
                           AND status = 'REJECTED' AND requester_id = NEW.requester_id) THEN
                RAISE EXCEPTION 'Only your own rejected request can be revised';
            END IF;
            IF EXISTS (SELECT 1 FROM purchase_request WHERE revision_of = NEW.revision_of
                       AND request_id <> NEW.request_id AND status <> 'DRAFT') THEN
                RAISE EXCEPTION 'Request % was already revised and sent again', NEW.revision_of;
            END IF;
            PERFORM add_log(NEW.revision_of, 'Corrected and sent again as REQ-' || NEW.request_id);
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

    -- onaya sadece teklifi seçilmiş (QUOTED) talep gider, onaycılar kesin fiyatı onaylar
    IF NEW.status = 'IN_APPROVAL' THEN
        IF OLD.status <> 'QUOTED' OR NOT EXISTS (SELECT 1 FROM quote WHERE request_id = NEW.request_id AND is_selected) THEN
            RAISE EXCEPTION 'A supplier quote must be selected before the request is sent to approval';
        END IF;
        v_user := NULLIF(current_setting('app.user_id', true), '')::INT;
        IF v_user IS NOT NULL AND (SELECT role FROM app_user WHERE user_id = v_user) IS DISTINCT FROM 'PROCUREMENT' THEN
            RAISE EXCEPTION 'Only procurement staff can send a request to approval';
        END IF;
        NEW.quote_open := FALSE;
        -- bütçe, talebin açıldığı yıla değil onaya gönderildiği yıla göre kontrol edilir ve ayrılır
        NEW.budget_year := EXTRACT(YEAR FROM CURRENT_DATE)::INT;
    END IF;

    -- geri gönderme sadece onay adımındaki karar ile olur (trg_approval_decision içinden)
    IF OLD.status = 'IN_APPROVAL' AND NEW.status = 'QUOTED' AND pg_trigger_depth() < 2 THEN
        RAISE EXCEPTION 'Only the current approver can send a request back to procurement';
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


-- onaya gönderilince bütçeyi kontrol eder ve tutara göre seviyeleri oluşturur
-- (onay başladıktan sonra teklif değişemediği için tutar da değişmez)
-- geri gönderilip tekrar gelen talepte eski adımlar silinir, onay baştan başlar
CREATE OR REPLACE FUNCTION trg_request_approval_steps() RETURNS TRIGGER AS $$
DECLARE
    v_left NUMERIC;
    v_pending NUMERIC;
BEGIN
    IF NEW.status <> 'IN_APPROVAL' OR OLD.status = 'IN_APPROVAL' THEN
        RETURN NEW;
    END IF;

    -- birimin o yıl için bütçesi tanımlı olmalı
    -- FOR UPDATE: aynı birimden iki talep aynı anda gönderilirse ikincisi birincinin bitmesini bekler
    SELECT total_amount - reserved_amount INTO v_left
    FROM department_budget
    WHERE department_id = NEW.department_id
      AND fiscal_year = NEW.budget_year
    FOR UPDATE;

    IF v_left IS NULL THEN
        RAISE EXCEPTION 'No budget is defined for this department in %', NEW.budget_year;
    END IF;

    -- onayda bekleyen diğer talepler de bütçeden düşülür, yoksa ikisi ayrı ayrı geçip birlikte bütçeyi aşabilir
    SELECT COALESCE(SUM(total_amount), 0) INTO v_pending
    FROM purchase_request
    WHERE department_id = NEW.department_id
      AND budget_year = NEW.budget_year
      AND status = 'IN_APPROVAL'
      AND request_id <> NEW.request_id;

    IF v_left - v_pending < NEW.total_amount THEN
        RAISE EXCEPTION 'Department budget is not enough (left: %, waiting in approval: %, request: %)',
            v_left, v_pending, NEW.total_amount;
    END IF;

    DELETE FROM approval_step WHERE request_id = NEW.request_id;

    INSERT INTO approval_step (request_id, level_id)
    SELECT NEW.request_id, level_id
    FROM approval_level
    WHERE min_amount <= NEW.total_amount
    ON CONFLICT (request_id, level_id) DO NOTHING;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER request_approval_steps
AFTER UPDATE OF status ON purchase_request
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
        INSERT INTO request_log (request_id, old_status, new_status, changed_by, note)
        VALUES (NEW.request_id, NULL, NEW.status, v_user,
                CASE WHEN NEW.revision_of IS NOT NULL
                     THEN 'Created as the corrected version of rejected REQ-' || NEW.revision_of END);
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

-- tedarikçi (SUPPLIER): sadece kendi firması adına, teklife açık taleplere teklif verir / günceller
-- satın alma (PROCUREMENT): teklif giremez, fiyat değiştiremez, sadece teklif seçer
-- diğer roller teklif ekleyemez ve seçemez
-- teklif seçilince diğerlerinin seçimi kalkar, talebin tutarı teklif tutarı olur ve teklif toplama kapanır
-- talep onaya gönderildikten sonra teklifler ve seçim değiştirilemez
CREATE OR REPLACE FUNCTION trg_quote_check() RETURNS TRIGGER AS $$
DECLARE
    v_req purchase_request%ROWTYPE;
    v_user app_user%ROWTYPE;
BEGIN
    SELECT * INTO v_req FROM purchase_request WHERE request_id = NEW.request_id;

    IF v_req.status = 'IN_APPROVAL' THEN
        RAISE EXCEPTION 'Quotes cannot be changed after the request was sent to approval';
    END IF;
    IF v_req.status NOT IN ('SUBMITTED', 'QUOTED') THEN
        RAISE EXCEPTION 'Quotes cannot be added or selected for a % request', v_req.status;
    END IF;

    -- işlemi yapan kullanıcı backend'den app.user_id ile gelir
    -- (kurulum scriptlerinde kullanıcı yok, o yüzden sadece kullanıcı varsa bakılır)
    SELECT * INTO v_user FROM app_user
    WHERE user_id = NULLIF(current_setting('app.user_id', true), '')::INT;

    IF v_user.user_id IS NOT NULL THEN
        IF v_user.role = 'SUPPLIER' THEN
            IF NEW.supplier_id <> v_user.supplier_id OR (TG_OP = 'UPDATE' AND OLD.supplier_id <> v_user.supplier_id) THEN
                RAISE EXCEPTION 'A supplier can only send quotes for its own company';
            END IF;
            IF NOT v_req.quote_open OR v_req.quote_deadline < CURRENT_DATE THEN
                RAISE EXCEPTION 'Request % is not open for quotes', NEW.request_id;
            END IF;
            IF NEW.is_selected AND (TG_OP = 'INSERT' OR NOT OLD.is_selected) THEN
                RAISE EXCEPTION 'Only procurement staff can select quotes';
            END IF;
            IF TG_OP = 'UPDATE' AND OLD.is_selected THEN
                RAISE EXCEPTION 'A selected quote cannot be changed';
            END IF;
            -- geçerlilik tarihi boş olamaz ve geçmiş bir gün olamaz
            IF NEW.valid_until < CURRENT_DATE THEN
                RAISE EXCEPTION 'The validity date of the quote cannot be in the past';
            END IF;
            IF TG_OP = 'INSERT' AND EXISTS (SELECT 1 FROM quote WHERE request_id = NEW.request_id
                                                                 AND supplier_id = NEW.supplier_id) THEN
                RAISE EXCEPTION 'Your company already sent a quote for this request, update it instead';
            END IF;
            NEW.created_by := v_user.user_id;
            IF TG_OP = 'INSERT' OR NEW.total_price <> OLD.total_price THEN
                PERFORM add_log(NEW.request_id, (SELECT name FROM supplier WHERE supplier_id = NEW.supplier_id)
                    || CASE WHEN TG_OP = 'INSERT' THEN ' sent a quote: ' ELSE ' updated its quote: ' END
                    || tl(NEW.total_price));
            END IF;
        ELSIF v_user.role = 'PROCUREMENT' THEN
            IF TG_OP = 'INSERT' OR NEW.total_price <> OLD.total_price OR NEW.supplier_id <> OLD.supplier_id THEN
                RAISE EXCEPTION 'Quotes are entered by suppliers, procurement can only select them';
            END IF;
        ELSE
            RAISE EXCEPTION 'Only suppliers can send quotes and only procurement can select them (user role: %)', v_user.role;
        END IF;
    END IF;

    IF NEW.is_selected AND (TG_OP = 'INSERT' OR NOT OLD.is_selected) THEN
        IF NEW.valid_until < CURRENT_DATE THEN
            RAISE EXCEPTION 'This quote expired on %, it cannot be selected', to_char(NEW.valid_until, 'DD.MM.YYYY');
        END IF;

        UPDATE quote SET is_selected = FALSE
        WHERE request_id = NEW.request_id AND quote_id <> NEW.quote_id AND is_selected;

        PERFORM add_log(NEW.request_id, 'Quote selected: ' || (SELECT name FROM supplier WHERE supplier_id = NEW.supplier_id)
                                        || ' (' || tl(NEW.total_price) || ')');

        UPDATE purchase_request
        SET total_amount = NEW.total_price,
            quote_open = FALSE,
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
-- RETURNED: sıradaki onaycı talebi satın almaya geri gönderir (örn. daha uygun teklif varsa)
-- talep QUOTED olur, satın alma teklif seçimini değiştirip tekrar onaya gönderir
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

    -- red ve geri gönderme sebebi talep edene / satın almaya gösterildiği için zorunlu
    IF NEW.decision IN ('REJECTED', 'RETURNED') AND trim(COALESCE(NEW.comment, '')) = '' THEN
        RAISE EXCEPTION 'Please write a reason when you reject or send back a request';
    END IF;

    NEW.decided_at := now();
    -- request_log'da durumu değiştiren kişi onaylayan olarak görünsün
    PERFORM set_config('app.user_id', NEW.approver_id::TEXT, true);

    -- her onay adımı geçmişe yazılır (ara onaylar talebin durumunu değiştirmediği için)
    PERFORM add_log(NEW.request_id, v_level.level_name || ': '
        || CASE NEW.decision WHEN 'APPROVED' THEN 'approved' WHEN 'REJECTED' THEN 'rejected' ELSE 'sent back to procurement' END
        || COALESCE(' - ' || NULLIF(trim(NEW.comment), ''), ''));

    IF NEW.decision = 'RETURNED' THEN
        UPDATE purchase_request SET status = 'QUOTED' WHERE request_id = NEW.request_id;

    ELSIF NEW.decision = 'REJECTED' THEN
        UPDATE purchase_request SET status = 'REJECTED' WHERE request_id = NEW.request_id;

    ELSIF NOT EXISTS (SELECT 1 FROM approval_step
                      WHERE request_id = NEW.request_id
                        AND step_id <> NEW.step_id
                        AND decision <> 'APPROVED') THEN
        -- son seviye de onayladı: onaya gönderildiği yılın bütçesinden ayır (CHECK kısıtı bütçe aşımını engeller)
        -- (eski taleplerde budget_year boş olabilir, o zaman açıldığı yıl)
        UPDATE department_budget
        SET reserved_amount = reserved_amount + v_req.total_amount
        WHERE department_id = v_req.department_id
          AND fiscal_year = COALESCE(v_req.budget_year, EXTRACT(YEAR FROM v_req.created_at));
        IF NOT FOUND THEN
            RAISE EXCEPTION 'No budget is defined for this department in %',
                COALESCE(v_req.budget_year, EXTRACT(YEAR FROM v_req.created_at));
        END IF;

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
           WHEN s.decision = 'RETURNED' THEN 'returned'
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
-- estimated_amount: katalog fiyatıyla tahmini tutar, quote_amount: seçilen teklif
-- teklif tahminden quote_diff_warning_pct (%20) kadar farklıysa price_warning = true
CREATE OR REPLACE VIEW v_request_summary AS
SELECT r.request_id, 'REQ-' || r.request_id AS request_no, r.title,
       u.full_name AS requester, d.name AS department, r.department_id,
       CASE WHEN r.status = 'DRAFT' THEN calc_request_total(r.request_id) ELSE r.total_amount END AS total_amount,
       r.status, p.required_role AS waiting_role,
       CASE
           WHEN r.status = 'DRAFT' THEN 'Draft (not submitted)'
           WHEN r.status = 'APPROVED' THEN 'Completed'
           WHEN r.status = 'REJECTED' THEN 'Rejected'
           WHEN p.step_order IS NOT NULL THEN p.step_order || '. ' || p.level_name
           WHEN r.status = 'SUBMITTED' THEN 'Waiting for quotes'
           WHEN r.status = 'QUOTED' AND b.note IS NOT NULL THEN 'Sent back by approver, waiting for a new selection'
           WHEN r.status = 'QUOTED' THEN 'Quote selected, to be sent to approval'
           ELSE r.status
       END AS current_stage,
       (SELECT count(*) FROM quote q WHERE q.request_id = r.request_id) AS quote_count,
       -- son gün geçince talep teklife açık görünmez (quote_expired: süre doldu, seçim bekleniyor)
       r.created_at, (r.quote_open AND r.quote_deadline >= CURRENT_DATE) AS quote_open, r.quote_deadline, b.note AS return_note,
       calc_request_total(r.request_id) AS estimated_amount,
       sq.total_price AS quote_amount,
       round((sq.total_price - calc_request_total(r.request_id)) * 100 / NULLIF(calc_request_total(r.request_id), 0), 1) AS quote_diff_pct,
       COALESCE(abs(sq.total_price - calc_request_total(r.request_id)) * 100 / NULLIF(calc_request_total(r.request_id), 0)
                >= ss.setting_value, FALSE) AS price_warning,
       ss.setting_value AS diff_limit_pct,
       r.revision_of,
       (SELECT min(x.request_id) FROM purchase_request x
        WHERE x.revision_of = r.request_id AND x.status <> 'DRAFT') AS revised_as,
       (SELECT u3.full_name || ': ' || s3.comment FROM approval_step s3 JOIN app_user u3 ON u3.user_id = s3.approver_id
        WHERE s3.request_id = r.request_id AND s3.decision = 'REJECTED' LIMIT 1) AS reject_note,
       (r.quote_open AND r.quote_deadline < CURRENT_DATE) AS quote_expired
FROM purchase_request r
JOIN app_user u ON u.user_id = r.requester_id
JOIN department d ON d.department_id = r.department_id
LEFT JOIN v_approval_steps p ON p.request_id = r.request_id AND p.status = 'pending'
LEFT JOIN quote sq ON sq.request_id = r.request_id AND sq.is_selected
LEFT JOIN system_setting ss ON ss.setting_key = 'quote_diff_warning_pct'
-- geri gönderen onaycı ve sebebi (talep tekrar onaya gidince adımlar silindiği için kaybolur)
LEFT JOIN (SELECT s.request_id, u2.full_name || ': ' || s.comment AS note
           FROM approval_step s JOIN app_user u2 ON u2.user_id = s.approver_id
           WHERE s.decision = 'RETURNED') b ON b.request_id = r.request_id AND r.status = 'QUOTED';


-- talep geçmişi: kim, ne zaman, ne yaptı
-- note yazılmamış satırlar (durum değişiklikleri) için açıklama burada üretilir
CREATE OR REPLACE VIEW v_request_history AS
SELECT l.log_id, l.request_id, l.changed_at, u.full_name AS user_name, u.role AS user_role,
       sp.name AS company, l.old_status, l.new_status,
       COALESCE(l.note, CASE
           WHEN l.old_status IS NULL THEN 'Request created as a draft'
           WHEN l.new_status = 'SUBMITTED' THEN 'Request submitted (compatibility check passed)'
           WHEN l.new_status = 'IN_APPROVAL' THEN 'Sent to approval'
           WHEN l.new_status = 'APPROVED' THEN 'Request approved, amount reserved from the budget'
           WHEN l.new_status = 'REJECTED' THEN 'Request rejected'
           ELSE l.old_status || ' -> ' || l.new_status
       END) AS action
FROM request_log l
LEFT JOIN app_user u ON u.user_id = l.changed_by
LEFT JOIN supplier sp ON sp.supplier_id = u.supplier_id
-- teklif seçimi ve geri gönderme zaten ayrı satır olarak yazıldığı için durum satırları gösterilmez
WHERE NOT (l.note IS NULL AND l.new_status = 'QUOTED');


-- birim bütçeleri: onaylanan (ayrılan), onayda bekleyen ve kalan tutar
CREATE OR REPLACE VIEW v_department_budget AS
SELECT b.department_id, d.name AS department, b.fiscal_year, b.total_amount, b.reserved_amount,
       COALESCE(p.pending, 0) AS pending_amount,
       b.total_amount - b.reserved_amount - COALESCE(p.pending, 0) AS available_amount
FROM department_budget b
JOIN department d ON d.department_id = b.department_id
LEFT JOIN (SELECT department_id, budget_year, SUM(total_amount) AS pending
           FROM purchase_request WHERE status = 'IN_APPROVAL'
           GROUP BY department_id, budget_year) p
       ON p.department_id = b.department_id AND p.budget_year = b.fiscal_year;


-- tedarikçi portalı: teklife açık talepler ve parça listesi
-- fiyatlar ve diğer firmaların teklifleri burada yok, tedarikçi sadece ne istendiğini görür
CREATE OR REPLACE VIEW v_open_rfq AS
SELECT r.request_id, 'REQ-' || r.request_id AS request_no, r.title, d.name AS department,
       r.quote_deadline, c.quantity,
       string_agg(i.quantity || 'x ' || p.brand || ' ' || p.model, ', '
                  ORDER BY array_position(ARRAY['CPU', 'MOTHERBOARD', 'RAM', 'GPU', 'STORAGE', 'CASE', 'PSU'], p.category::TEXT)) AS parts
FROM purchase_request r
JOIN department d ON d.department_id = r.department_id
JOIN configuration c ON c.request_id = r.request_id
JOIN configuration_item i ON i.configuration_id = c.configuration_id
JOIN component p ON p.component_id = i.component_id
WHERE r.quote_open
  AND r.quote_deadline >= CURRENT_DATE
  AND r.status IN ('SUBMITTED', 'QUOTED')
  AND p.code <> 'gpu_0'
GROUP BY r.request_id, d.name, c.configuration_id;


-- 6) TEDARİKÇİ KAYDI

-- kayıt sayfasından gelen firma ve kullanıcı tek seferde eklenir, kullanıcı hemen giriş yapabilir
-- giriş e-postası kullanıcı adı + @tedarikci.com (yanlış uzantı girilmesin diye)
-- firma daha önce hesapsız olarak eklendiyse aynı kayıt kullanılır (eski teklifleri kaybolmaz)
CREATE OR REPLACE FUNCTION register_supplier(p_company VARCHAR, p_tax VARCHAR, p_contact VARCHAR,
                                             p_email VARCHAR, p_phone VARCHAR, p_password VARCHAR)
RETURNS INT AS $$
DECLARE
    v_supplier INT;
    v_user INT;
BEGIN
    IF trim(COALESCE(p_company, '')) = '' OR trim(COALESCE(p_contact, '')) = '' THEN
        RAISE EXCEPTION 'Company name and contact name are required';
    END IF;
    IF p_tax IS NULL OR p_tax !~ '^[0-9]{10,11}$' THEN
        RAISE EXCEPTION 'Tax number must be 10 or 11 digits';
    END IF;
    -- tedarikçi hesapları hep @tedarikci.com uzantılı, firma sadece kullanıcı adını yazar
    IF p_email IS NULL OR lower(p_email) !~ '^[a-z0-9._-]+@tedarikci\.com$' THEN
        RAISE EXCEPTION 'Supplier e-mail must be like username@tedarikci.com';
    END IF;
    IF length(COALESCE(p_password, '')) < 6 THEN
        RAISE EXCEPTION 'Password must be at least 6 characters';
    END IF;
    IF EXISTS (SELECT 1 FROM app_user WHERE lower(email) = lower(p_email)) THEN
        RAISE EXCEPTION 'This e-mail is already registered';
    END IF;
    IF EXISTS (SELECT 1 FROM supplier WHERE tax_number = p_tax) THEN
        RAISE EXCEPTION 'A company with this tax number is already registered';
    END IF;

    SELECT supplier_id INTO v_supplier FROM supplier WHERE lower(name) = lower(trim(p_company));
    IF v_supplier IS NOT NULL THEN
        IF EXISTS (SELECT 1 FROM app_user WHERE supplier_id = v_supplier) THEN
            RAISE EXCEPTION 'This company already has an account, please log in';
        END IF;
        UPDATE supplier SET tax_number = p_tax, email = lower(p_email), phone = p_phone
        WHERE supplier_id = v_supplier;
    ELSE
        INSERT INTO supplier (name, tax_number, email, phone)
        VALUES (trim(p_company), p_tax, lower(p_email), p_phone)
        RETURNING supplier_id INTO v_supplier;
    END IF;

    INSERT INTO app_user (supplier_id, full_name, email, password_hash, role)
    VALUES (v_supplier, trim(p_contact), lower(p_email), crypt(p_password, gen_salt('bf')), 'SUPPLIER')
    RETURNING user_id INTO v_user;

    RETURN v_user;
END;
$$ LANGUAGE plpgsql;


-- 7) YÖNETİM (katalog, kurallar, ayarlar)

-- parça, kural ve ayarları sadece sistem yöneticisi (ADMIN) değiştirir
-- kurulum scriptlerinde kullanıcı yok, o yüzden sadece app.user_id varsa bakılır
-- talepteki parça fiyatı configuration_item'da saklandığı için fiyat değişikliği eski talepleri etkilemez
CREATE OR REPLACE FUNCTION trg_admin_only() RETURNS TRIGGER AS $$
DECLARE
    v_user INT;
BEGIN
    v_user := NULLIF(current_setting('app.user_id', true), '')::INT;
    IF v_user IS NOT NULL AND (SELECT role FROM app_user WHERE user_id = v_user) IS DISTINCT FROM 'ADMIN' THEN
        RAISE EXCEPTION 'Only the system administrator can change the catalogue, the rules and the settings';
    END IF;
    IF TG_OP = 'DELETE' THEN
        RETURN OLD;
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER component_admin
BEFORE INSERT OR UPDATE OR DELETE ON component
FOR EACH ROW EXECUTE FUNCTION trg_admin_only();

CREATE TRIGGER rule_admin
BEFORE INSERT OR UPDATE OR DELETE ON compatibility_rule
FOR EACH ROW EXECUTE FUNCTION trg_admin_only();

CREATE TRIGGER setting_admin
BEFORE INSERT OR UPDATE OR DELETE ON system_setting
FOR EACH ROW EXECUTE FUNCTION trg_admin_only();
