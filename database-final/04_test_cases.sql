-- test senaryoları (rapor Table 4.2 + onay akışı, tedarikçi portalı, geri gönderme, tahmin/teklif farkı, geçmiş, bütçe, yeniden gönderme, yönetim ve teklif tarihi testleri)
-- örnek verilerle kurulu veritabanında çalıştırılır
-- hepsi tek transaction içinde, sonda ROLLBACK yapıldığı için veriler değişmez

SET client_encoding = 'UTF8';

BEGIN;

-- testlerde Bilgisayar Mühendisliği'nden çok sayıda talep onaya gönderildiği için (onaydakiler de bütçeden düşülüyor)
-- bu birimin bütçesi geçici olarak artırılır, sondaki ROLLBACK ile geri alınır
UPDATE department_budget SET total_amount = 20000000 WHERE department_id = 1;

CREATE TEMP TABLE test_result (
    test VARCHAR(5),
    description TEXT,
    expected TEXT,
    result TEXT
);

-- yardımcı: parça kodlarını kontrol eder, ihlal edilen kural isimlerini döner (yoksa 'Pass')
CREATE FUNCTION pg_temp.check_codes(p_codes TEXT[], p_qty INT[] DEFAULT NULL) RETURNS TEXT AS $$
    SELECT COALESCE(string_agg(rule_name, ', ' ORDER BY rule_name), 'Pass')
    FROM check_parts(
        ARRAY(SELECT c.component_id FROM unnest(p_codes) WITH ORDINALITY AS u(code, n)
              JOIN component c ON c.code = u.code ORDER BY u.n),
        COALESCE(p_qty, array_fill(1, ARRAY[array_length(p_codes, 1)]))
    );
$$ LANGUAGE sql;

-- yardımcı: e-postadan kullanıcı id'si (tedarikçi hesapları sonradan eklendiği için id'leri sabit değil)
CREATE FUNCTION pg_temp.uid(p_email TEXT) RETURNS INT AS $$
    SELECT user_id FROM app_user WHERE email = p_email;
$$ LANGUAGE sql;

-- yardımcı: uyumlu bir talep oluşturup verilen tutarda teklif seçer ve onaya gönderir
CREATE FUNCTION pg_temp.new_request(p_amount NUMERIC, p_user INT, p_dept INT) RETURNS INT AS $$
DECLARE
    v_id INT;
    v_cfg INT;
BEGIN
    INSERT INTO purchase_request (requester_id, department_id, title)
    VALUES (p_user, p_dept, 'Test talebi ' || p_amount) RETURNING request_id INTO v_id;
    INSERT INTO configuration (request_id, quantity) VALUES (v_id, 1) RETURNING configuration_id INTO v_cfg;
    INSERT INTO configuration_item (configuration_id, component_id)
    SELECT v_cfg, component_id FROM component WHERE code IN ('cpu_4', 'mb_1', 'ram_1', 'st_1', 'case_1', 'psu_2');
    UPDATE purchase_request SET status = 'SUBMITTED' WHERE request_id = v_id;
    -- satın alma (4) teklife açar, Vatan teklif verir, satın alma seçer
    PERFORM set_config('app.user_id', '4', true);
    UPDATE purchase_request SET quote_open = TRUE, quote_deadline = CURRENT_DATE + 7 WHERE request_id = v_id;
    PERFORM set_config('app.user_id', pg_temp.uid('vatan@tedarikci.com')::TEXT, true);
    INSERT INTO quote (request_id, supplier_id, total_price, valid_until) VALUES (v_id, 1, p_amount, CURRENT_DATE + 10);
    PERFORM set_config('app.user_id', '4', true);
    UPDATE quote SET is_selected = TRUE WHERE request_id = v_id AND supplier_id = 1;
    PERFORM set_config('app.user_id', '', true);
    UPDATE purchase_request SET status = 'IN_APPROVAL' WHERE request_id = v_id;
    RETURN v_id;
END;
$$ LANGUAGE plpgsql;


-- T1 - T9: uyumluluk kuralları

INSERT INTO test_result VALUES
('T1', 'Ryzen 7 7700X + B650 TOMAHAWK (AM5/AM5)', 'Pass',
 pg_temp.check_codes(ARRAY['cpu_4', 'mb_1'])),
('T2', 'Core i7-13700K + B650 TOMAHAWK (LGA1700/AM5)', 'CPU socket match',
 pg_temp.check_codes(ARRAY['cpu_2', 'mb_1'])),
('T3', 'DDR4 RAM + DDR5 anakart', 'RAM type match',
 pg_temp.check_codes(ARRAY['ram_3', 'mb_1'])),
('T4', '2 x 128GB RAM + max 128GB anakart', 'RAM capacity, RAM slots',
 pg_temp.check_codes(ARRAY['ram_2', 'mb_1'], ARRAY[2, 1])),
('T5', 'Rapordaki örnek (325 W gerekli) + 500 W PSU', 'Pass',
 pg_temp.check_codes(ARRAY['cpu_4', 'mb_1', 'ram_1', 'gpu_1', 'st_3', 'case_1', 'psu_4'])),
('T6', 'Aynı konfigürasyon + 300 W PSU', 'PSU power',
 pg_temp.check_codes(ARRAY['cpu_4', 'mb_1', 'ram_1', 'gpu_1', 'st_3', 'case_1', 'psu_5'])),
('T7', 'ATX anakart + sadece Micro-ATX/Mini-ITX kasa', 'Case form factor',
 pg_temp.check_codes(ARRAY['mb_1', 'case_2'])),
('T8', '2 M.2 disk + tek M.2 slotlu anakart', 'M.2 slots',
 pg_temp.check_codes(ARRAY['st_2', 'mb_3']));

-- T7 uyarı mı (WARNING) kontrolü
INSERT INTO test_result
SELECT 'T7b', 'Kasa kuralı engellemiyor, sadece uyarı', 'WARNING', string_agg(severity, ', ')
FROM check_parts(ARRAY(SELECT component_id FROM component WHERE code IN ('mb_1', 'case_2')), ARRAY[1, 1]);

-- T9: pasif kural atlanır (T2 tekrar)
UPDATE compatibility_rule SET is_active = FALSE WHERE name = 'CPU socket match';
INSERT INTO test_result VALUES
('T9', 'is_active = FALSE olan kural atlanır (T2 tekrar)', 'Pass',
 pg_temp.check_codes(ARRAY['cpu_2', 'mb_1']));
UPDATE compatibility_rule SET is_active = TRUE WHERE name = 'CPU socket match';


-- T10: tutara göre onay seviyeleri

DO $$
DECLARE
    t RECORD;
    v_id INT;
    v_levels TEXT;
BEGIN
    FOR t IN SELECT * FROM (VALUES (120000, '1-2'), (400000, '1-2-3'), (1200000, '1-2-3-4')) AS x(amount, expected) LOOP
        v_id := pg_temp.new_request(t.amount, 2, 1);
        SELECT string_agg(step_order::TEXT, '-' ORDER BY step_order) INTO v_levels
        FROM v_approval_steps WHERE request_id = v_id;
        INSERT INTO test_result VALUES ('T10', t.amount || ' TL talep', t.expected, v_levels);
    END LOOP;
END $$;


-- T11 - T18: onay akışı ve triggerlar

-- T11: uyumsuz taslak gönderilemez
DO $$
BEGIN
    INSERT INTO purchase_request (request_id, requester_id, department_id, title) VALUES (901, 1, 1, 'Uyumsuz talep');
    INSERT INTO configuration (configuration_id, request_id) VALUES (901, 901);
    INSERT INTO configuration_item (configuration_id, component_id)
    SELECT 901, component_id FROM component WHERE code IN ('cpu_2', 'mb_1', 'ram_1', 'psu_2');
    UPDATE purchase_request SET status = 'SUBMITTED' WHERE request_id = 901;
    INSERT INTO test_result VALUES ('T11', 'Uyumsuz taslak gönderilemez', 'error', 'no error');
EXCEPTION WHEN others THEN
    INSERT INTO test_result VALUES ('T11', 'Uyumsuz taslak gönderilemez', 'error', 'error: ' || SQLERRM);
END $$;

-- T12: sıra atlanamaz (IT Lead onaylamadan birim müdürü onaylayamaz)
DO $$
DECLARE
    v_id INT := pg_temp.new_request(1200000, 2, 1);
BEGIN
    UPDATE approval_step SET decision = 'APPROVED', approver_id = 6 WHERE request_id = v_id AND level_id = 2;
    INSERT INTO test_result VALUES ('T12', 'IT Lead onayı olmadan birim müdürü onaylayamaz', 'error', 'no error');
EXCEPTION WHEN others THEN
    INSERT INTO test_result VALUES ('T12', 'IT Lead onayı olmadan birim müdürü onaylayamaz', 'error', 'error: ' || SQLERRM);
END $$;

-- T13: yanlış rol onaylayamaz (finans kullanıcısı IT Lead adımında)
DO $$
DECLARE
    v_id INT := pg_temp.new_request(120000, 2, 1);
BEGIN
    UPDATE approval_step SET decision = 'APPROVED', approver_id = 9 WHERE request_id = v_id AND level_id = 1;
    INSERT INTO test_result VALUES ('T13', 'Yanlış rol onaylayamaz', 'error', 'no error');
EXCEPTION WHEN others THEN
    INSERT INTO test_result VALUES ('T13', 'Yanlış rol onaylayamaz', 'error', 'error: ' || SQLERRM);
END $$;

-- T14: başka birimin müdürü onaylayamaz
DO $$
DECLARE
    v_id INT := pg_temp.new_request(120000, 2, 1);
BEGIN
    UPDATE approval_step SET decision = 'APPROVED', approver_id = 5 WHERE request_id = v_id AND level_id = 1;
    UPDATE approval_step SET decision = 'APPROVED', approver_id = 7 WHERE request_id = v_id AND level_id = 2;
    INSERT INTO test_result VALUES ('T14', 'Başka birimin müdürü onaylayamaz', 'error', 'no error');
EXCEPTION WHEN others THEN
    INSERT INTO test_result VALUES ('T14', 'Başka birimin müdürü onaylayamaz', 'error', 'error: ' || SQLERRM);
END $$;

-- T15: son onayda talep APPROVED olur ve bütçeden ayrılır (talep 2, finans onaylıyor)
UPDATE approval_step SET decision = 'APPROVED', approver_id = 9 WHERE request_id = 2 AND level_id = 3;
INSERT INTO test_result
SELECT 'T15', 'Son onay: durum ve ayrılan bütçe', 'APPROVED / 285000.00',
       (SELECT status FROM purchase_request WHERE request_id = 2) || ' / ' || reserved_amount
FROM department_budget WHERE department_id = 2 AND fiscal_year = EXTRACT(YEAR FROM now());

-- T16: onaya gönderilen talebin seçili teklifi değiştirilemez (onaycılar kesin fiyatı onaylar)
DO $$
DECLARE
    v_id INT := pg_temp.new_request(240000, 2, 1);
BEGIN
    INSERT INTO quote (request_id, supplier_id, total_price, valid_until) VALUES (v_id, 2, 260000, CURRENT_DATE + 10);
    PERFORM set_config('app.user_id', '4', true);
    UPDATE quote SET is_selected = TRUE WHERE request_id = v_id AND supplier_id = 2;
    PERFORM set_config('app.user_id', '', true);
    INSERT INTO test_result VALUES ('T16', 'Onaydaki talebin teklif seçimi değiştirilemez', 'error', 'no error');
EXCEPTION WHEN others THEN
    PERFORM set_config('app.user_id', '', true);
    INSERT INTO test_result VALUES ('T16', 'Onaydaki talebin teklif seçimi değiştirilemez', 'error', 'error: ' || SQLERRM);
END $$;

-- T17: birim bütçesi yetmezse onaya gönderilemez (Öğrenci İşleri bütçesi 600.000)
DO $$
BEGIN
    PERFORM pg_temp.new_request(700000, 3, 2);
    INSERT INTO test_result VALUES ('T17', 'Bütçe yetmezse onaya gönderilemez', 'error', 'no error');
EXCEPTION WHEN others THEN
    INSERT INTO test_result VALUES ('T17', 'Bütçe yetmezse onaya gönderilemez', 'error', 'error: ' || SQLERRM);
END $$;

-- T18: reddedilen talep tekrar açılamaz (talep 4)
DO $$
BEGIN
    UPDATE purchase_request SET status = 'IN_APPROVAL' WHERE request_id = 4;
    INSERT INTO test_result VALUES ('T18', 'Kapanmış talep değiştirilemez', 'error', 'no error');
EXCEPTION WHEN others THEN
    INSERT INTO test_result VALUES ('T18', 'Kapanmış talep değiştirilemez', 'error', 'error: ' || SQLERRM);
END $$;

-- T19 - T26: tedarikçi portalı, teklif yetkileri ve firma kaydı
-- Vatan = tedarikçi 1, İncehesap = tedarikçi 2 (örnek veri)

-- teklife açık bir test talebi (903, SUBMITTED): İncehesap teklif vermiş, Vatan vermemiş
DO $$
BEGIN
    INSERT INTO purchase_request (request_id, requester_id, department_id, title) VALUES (903, 2, 1, 'Teklif portalı test talebi');
    INSERT INTO configuration (configuration_id, request_id, quantity) VALUES (903, 903, 5);
    INSERT INTO configuration_item (configuration_id, component_id)
    SELECT 903, component_id FROM component WHERE code IN ('cpu_4', 'mb_1', 'ram_1', 'st_1', 'case_1', 'psu_2');
    UPDATE purchase_request SET status = 'SUBMITTED' WHERE request_id = 903;
    PERFORM set_config('app.user_id', '4', true);
    UPDATE purchase_request SET quote_open = TRUE, quote_deadline = CURRENT_DATE + 7 WHERE request_id = 903;
    PERFORM set_config('app.user_id', pg_temp.uid('incehesap@tedarikci.com')::TEXT, true);
    INSERT INTO quote (request_id, supplier_id, total_price, valid_until) VALUES (903, 2, 224000, CURRENT_DATE + 10);
    PERFORM set_config('app.user_id', '', true);

    -- 906: gönderilmiş ama teklife açılmamış talep (T22 için)
    INSERT INTO purchase_request (request_id, requester_id, department_id, title) VALUES (906, 2, 1, 'Teklife açılmamış talep');
    INSERT INTO configuration (configuration_id, request_id) VALUES (906, 906);
    INSERT INTO configuration_item (configuration_id, component_id)
    SELECT 906, component_id FROM component WHERE code IN ('cpu_4', 'mb_1', 'ram_1', 'st_1', 'case_1', 'psu_2');
    UPDATE purchase_request SET status = 'SUBMITTED' WHERE request_id = 906;
END $$;

-- yardımcı: verilen kullanıcıyla bir SQL çalıştırır, hata beklenen testler için
CREATE FUNCTION pg_temp.try_as(p_test TEXT, p_desc TEXT, p_user INT, p_sql TEXT) RETURNS VOID AS $$
BEGIN
    PERFORM set_config('app.user_id', p_user::TEXT, true);
    EXECUTE p_sql;
    PERFORM set_config('app.user_id', '', true);
    INSERT INTO test_result VALUES (p_test, p_desc, 'error', 'no error');
EXCEPTION WHEN others THEN
    PERFORM set_config('app.user_id', '', true);
    INSERT INTO test_result VALUES (p_test, p_desc, 'error', 'error: ' || SQLERRM);
END;
$$ LANGUAGE plpgsql;

DO $$
BEGIN
    PERFORM pg_temp.try_as('T19', 'Talep eden teklif ekleyemez', 2,
        'INSERT INTO quote (request_id, supplier_id, total_price, valid_until) VALUES (903, 1, 220000, CURRENT_DATE + 10)');
    PERFORM pg_temp.try_as('T20', 'Satın alma teklif fiyatı giremez', 4,
        'INSERT INTO quote (request_id, supplier_id, total_price, valid_until) VALUES (903, 1, 220000, CURRENT_DATE + 10)');
    PERFORM pg_temp.try_as('T21', 'Tedarikçi başka firma adına teklif veremez', pg_temp.uid('vatan@tedarikci.com'),
        'INSERT INTO quote (request_id, supplier_id, total_price, valid_until) VALUES (903, 3, 220000, CURRENT_DATE + 10)');
    PERFORM pg_temp.try_as('T22', 'Tedarikçi teklife açık olmayan talebe teklif veremez', pg_temp.uid('vatan@tedarikci.com'),
        'INSERT INTO quote (request_id, supplier_id, total_price, valid_until) VALUES (906, 1, 40000, CURRENT_DATE + 10)');
    PERFORM pg_temp.try_as('T23', 'Tedarikçi teklif seçemez', pg_temp.uid('incehesap@tedarikci.com'),
        'UPDATE quote SET is_selected = TRUE WHERE request_id = 903 AND supplier_id = 2');
    PERFORM pg_temp.try_as('T24', 'Satın alma dışındaki rol talebi teklife açamaz', 5,
        'UPDATE purchase_request SET quote_open = TRUE, quote_deadline = CURRENT_DATE + 7 WHERE request_id = 1');
END $$;

-- T25: tam akış - Vatan teklif verir, aynı firma ikinci kez veremez, satın alma seçer, teklif toplama kapanır
DO $$
DECLARE
    v_second TEXT;
BEGIN
    PERFORM set_config('app.user_id', pg_temp.uid('vatan@tedarikci.com')::TEXT, true);
    INSERT INTO quote (request_id, supplier_id, total_price, valid_until, delivery_days)
    VALUES (903, 1, 219500, CURRENT_DATE + 15, 7);
    BEGIN
        INSERT INTO quote (request_id, supplier_id, total_price, valid_until) VALUES (903, 1, 218000, CURRENT_DATE + 10);
        v_second := 'no error';
    EXCEPTION WHEN others THEN
        v_second := 'error';
    END;
    PERFORM set_config('app.user_id', '4', true);
    UPDATE quote SET is_selected = TRUE WHERE request_id = 903 AND supplier_id = 1;
    PERFORM set_config('app.user_id', '', true);
    INSERT INTO test_result
    SELECT 'T25', 'Tedarikçi teklif verir, ikinci teklif engellenir, seçilince talep kapanır',
           'error / 219500.00 / closed',
           v_second || ' / ' || total_amount || ' / ' || CASE WHEN quote_open THEN 'open' ELSE 'closed' END
    FROM purchase_request WHERE request_id = 903;
END $$;

-- T26: firma kaydı - yeni firma kaydolur, aynı vergi numarasıyla ikinci kayıt yapılamaz
DO $$
DECLARE
    v_user INT;
    v_second TEXT;
BEGIN
    v_user := register_supplier('Test Bilişim Ltd.', '1234567890', 'Test Yetkili', 'test@tedarikci.com', NULL, 'gizli123');
    BEGIN
        PERFORM register_supplier('Test Bilişim 2', '1234567890', 'Başka Kişi', 'baska@tedarikci.com', NULL, 'gizli123');
        v_second := 'no error';
    EXCEPTION WHEN others THEN
        v_second := 'error';
    END;
    INSERT INTO test_result
    SELECT 'T26', 'Firma kaydı: rol, giriş ve aynı vergi no', 'SUPPLIER / login ok / error',
           role || ' / ' || CASE WHEN password_hash = crypt('gizli123', password_hash) THEN 'login ok' ELSE 'login fail' END
                || ' / ' || v_second
    FROM app_user WHERE user_id = v_user;
END $$;


-- T27 - T29: iş akışı sırası ve talep açma yetkisi

DO $$
BEGIN
    -- T27: teklifi seçilmemiş talep onaya gönderilemez
    INSERT INTO purchase_request (request_id, requester_id, department_id, title) VALUES (904, 2, 1, 'Teklifsiz talep');
    INSERT INTO configuration (configuration_id, request_id) VALUES (904, 904);
    INSERT INTO configuration_item (configuration_id, component_id)
    SELECT 904, component_id FROM component WHERE code IN ('cpu_4', 'mb_1', 'ram_1', 'st_1', 'case_1', 'psu_2');
    UPDATE purchase_request SET status = 'SUBMITTED' WHERE request_id = 904;
    PERFORM pg_temp.try_as('T27', 'Teklif seçilmeden onaya gönderilemez', 4,
        'UPDATE purchase_request SET status = ''IN_APPROVAL'' WHERE request_id = 904');

    -- T28: IT Lead (5) talep açamaz, yoksa kendi adımını onaylayacak kimse olmaz
    INSERT INTO purchase_request (request_id, requester_id, department_id, title) VALUES (905, 5, 3, 'IT talebi');
    INSERT INTO configuration (configuration_id, request_id) VALUES (905, 905);
    INSERT INTO configuration_item (configuration_id, component_id)
    SELECT 905, component_id FROM component WHERE code IN ('cpu_4', 'mb_1', 'ram_1', 'st_1', 'case_1', 'psu_2');
    PERFORM pg_temp.try_as('T28', 'Talep eden rolü dışındaki kullanıcı talep gönderemez', 5,
        'UPDATE purchase_request SET status = ''SUBMITTED'' WHERE request_id = 905');

    -- T29: teklifi seçilmiş talebi satın alma dışındaki rol onaya gönderemez
    PERFORM set_config('app.user_id', '4', true);
    UPDATE purchase_request SET quote_open = TRUE, quote_deadline = CURRENT_DATE + 7 WHERE request_id = 904;
    PERFORM set_config('app.user_id', pg_temp.uid('vatan@tedarikci.com')::TEXT, true);
    INSERT INTO quote (request_id, supplier_id, total_price, valid_until) VALUES (904, 1, 45000, CURRENT_DATE + 10);
    PERFORM set_config('app.user_id', '4', true);
    UPDATE quote SET is_selected = TRUE WHERE request_id = 904;
    PERFORM set_config('app.user_id', '', true);
    PERFORM pg_temp.try_as('T29', 'Satın alma dışındaki rol talebi onaya gönderemez', 2,
        'UPDATE purchase_request SET status = ''IN_APPROVAL'' WHERE request_id = 904');
END $$;


-- T30: firma kaydında e-posta @tedarikci.com uzantılı olmak zorunda
DO $$
BEGIN
    PERFORM register_supplier('Yanlış Uzantı Ltd.', '5550001112', 'Ali Veli', 'satis@firma.com', NULL, 'gizli123');
    INSERT INTO test_result VALUES ('T30', 'Firma kaydında farklı e-posta uzantısı kabul edilmez', 'error', 'no error');
EXCEPTION WHEN others THEN
    INSERT INTO test_result VALUES ('T30', 'Firma kaydında farklı e-posta uzantısı kabul edilmez', 'error', 'error: ' || SQLERRM);
END $$;


-- T31 - T33: onaycının talebi satın almaya geri göndermesi
-- Vatan 260.000 (finans onayı gerekir), İncehesap 240.000 teklif verir, satın alma Vatan'ı seçip onaya gönderir
-- IT Lead onaylar, birim müdürü daha ucuz teklif için geri gönderir
DO $$
DECLARE
    v_steps TEXT;
BEGIN
    INSERT INTO purchase_request (request_id, requester_id, department_id, title) VALUES (907, 2, 1, 'Geri gönderme testi');
    INSERT INTO configuration (configuration_id, request_id) VALUES (907, 907);
    INSERT INTO configuration_item (configuration_id, component_id)
    SELECT 907, component_id FROM component WHERE code IN ('cpu_4', 'mb_1', 'ram_1', 'st_1', 'case_1', 'psu_2');
    UPDATE purchase_request SET status = 'SUBMITTED' WHERE request_id = 907;
    PERFORM set_config('app.user_id', '4', true);
    UPDATE purchase_request SET quote_open = TRUE, quote_deadline = CURRENT_DATE + 7 WHERE request_id = 907;
    PERFORM set_config('app.user_id', pg_temp.uid('vatan@tedarikci.com')::TEXT, true);
    INSERT INTO quote (request_id, supplier_id, total_price, valid_until) VALUES (907, 1, 260000, CURRENT_DATE + 10);
    PERFORM set_config('app.user_id', pg_temp.uid('incehesap@tedarikci.com')::TEXT, true);
    INSERT INTO quote (request_id, supplier_id, total_price, valid_until) VALUES (907, 2, 240000, CURRENT_DATE + 10);
    PERFORM set_config('app.user_id', '4', true);
    UPDATE quote SET is_selected = TRUE WHERE request_id = 907 AND supplier_id = 1;
    UPDATE purchase_request SET status = 'IN_APPROVAL' WHERE request_id = 907;
    PERFORM set_config('app.user_id', '', true);
    UPDATE approval_step SET decision = 'APPROVED', approver_id = 5 WHERE request_id = 907 AND level_id = 1;

    -- T32: sebep yazmadan geri gönderilemez
    PERFORM pg_temp.try_as('T32', 'Sebep yazmadan geri gönderilemez', 6,
        'UPDATE approval_step SET decision = ''RETURNED'', approver_id = 6 WHERE request_id = 907 AND level_id = 2');

    -- T33: satın alma onaydaki talebi kendisi geri çekemez
    PERFORM pg_temp.try_as('T33', 'Satın alma onaydaki talebi geri çekemez', 4,
        'UPDATE purchase_request SET status = ''QUOTED'' WHERE request_id = 907');

    UPDATE approval_step SET decision = 'RETURNED', approver_id = 6, comment = 'İncehesap teklifi daha uygun'
    WHERE request_id = 907 AND level_id = 2;

    -- satın alma İncehesap'ı seçip tekrar gönderir, onay baştan ve yeni tutara göre başlar
    PERFORM set_config('app.user_id', '4', true);
    UPDATE quote SET is_selected = TRUE WHERE request_id = 907 AND supplier_id = 2;
    UPDATE purchase_request SET status = 'IN_APPROVAL' WHERE request_id = 907;
    PERFORM set_config('app.user_id', '', true);

    SELECT string_agg(required_role || ':' || decision, ', ' ORDER BY step_order) INTO v_steps
    FROM v_approval_steps WHERE request_id = 907;
    INSERT INTO test_result
    SELECT 'T31', 'Geri gönderilen talep yeni teklifle baştan onaya gider',
           'IN_APPROVAL / 240000.00 / IT_LEAD:PENDING, DEPT_MANAGER:PENDING',
           status || ' / ' || total_amount || ' / ' || v_steps
    FROM purchase_request WHERE request_id = 907;
END $$;


-- T34: listede katalog tahmini ve seçilen teklif ayrı, %20'den fazla farkta uyarı
DO $$
DECLARE
    v_est NUMERIC;
    v_a INT;
    v_b INT;
BEGIN
    SELECT sum(unit_price) INTO v_est FROM component WHERE code IN ('cpu_4', 'mb_1', 'ram_1', 'st_1', 'case_1', 'psu_2');
    v_a := pg_temp.new_request(round(v_est * 1.05), 2, 1);
    v_b := pg_temp.new_request(round(v_est * 1.5), 2, 1);
    INSERT INTO test_result
    SELECT 'T34', 'Tahmini tutar ve teklif farkı (%5 ve %50 pahalı teklif)', 'true / 5.0 false / 50.0 true',
           bool_and(a.estimated_amount = v_est AND b.estimated_amount = v_est) || ' / '
           || min(a.quote_diff_pct) || ' ' || bool_and(a.price_warning) || ' / '
           || min(b.quote_diff_pct) || ' ' || bool_and(b.price_warning)
    FROM v_request_summary a, v_request_summary b
    WHERE a.request_id = v_a AND b.request_id = v_b;
END $$;


-- T35 - T42: talep geçmişi, bütçe kontrolü, red sebebi, yeniden gönderme, yönetim yetkisi

-- yardımcı: uyumlu taslak talep oluşturur ve gönderir (SUBMITTED)
CREATE FUNCTION pg_temp.submitted(p_user INT, p_dept INT, p_revision INT DEFAULT NULL) RETURNS INT AS $$
DECLARE
    v_id INT;
    v_cfg INT;
BEGIN
    INSERT INTO purchase_request (requester_id, department_id, title, revision_of)
    VALUES (p_user, p_dept, 'Test talebi', p_revision) RETURNING request_id INTO v_id;
    INSERT INTO configuration (request_id, quantity) VALUES (v_id, 1) RETURNING configuration_id INTO v_cfg;
    INSERT INTO configuration_item (configuration_id, component_id)
    SELECT v_cfg, component_id FROM component WHERE code IN ('cpu_4', 'mb_1', 'ram_1', 'st_1', 'case_1', 'psu_2');
    UPDATE purchase_request SET status = 'SUBMITTED' WHERE request_id = v_id;
    RETURN v_id;
END;
$$ LANGUAGE plpgsql;

-- T35: geçmişte teklif, seçim ve ara onay adımı da görünür
DO $$
DECLARE
    v_id INT := pg_temp.new_request(50000, 2, 1);
BEGIN
    UPDATE approval_step SET decision = 'APPROVED', approver_id = 5 WHERE request_id = v_id AND level_id = 1;
    INSERT INTO test_result
    SELECT 'T35', 'Talep geçmişi: teklif, seçim, onaya gönderme ve IT onayı', 'true / true / true / true',
           bool_or(action LIKE 'Vatan Kurumsal sent a quote%') || ' / ' || bool_or(action LIKE 'Quote selected: Vatan%')
           || ' / ' || bool_or(action = 'Sent to approval')
           || ' / ' || bool_or(action = 'IT Systems Lead Approval: approved' AND user_role = 'IT_LEAD')
    FROM v_request_history WHERE request_id = v_id;
END $$;

-- T36: onayda bekleyen talepler de bütçeden düşülür
-- Öğrenci İşleri: T15'ten sonra 315.000 kaldı; 200.000'lik talep onayda bekliyorken
-- ikinci 200.000'lik talep tek başına sığsa da ikisi birlikte sığmaz
DO $$
DECLARE
    v_first INT := pg_temp.new_request(200000, 3, 2);
    v_id INT := pg_temp.submitted(3, 2);
BEGIN
    PERFORM set_config('app.user_id', '4', true);
    UPDATE purchase_request SET quote_open = TRUE, quote_deadline = CURRENT_DATE + 7 WHERE request_id = v_id;
    PERFORM set_config('app.user_id', pg_temp.uid('vatan@tedarikci.com')::TEXT, true);
    INSERT INTO quote (request_id, supplier_id, total_price, valid_until) VALUES (v_id, 1, 200000, CURRENT_DATE + 10);
    PERFORM set_config('app.user_id', '4', true);
    UPDATE quote SET is_selected = TRUE WHERE request_id = v_id;
    PERFORM set_config('app.user_id', '', true);
    PERFORM pg_temp.try_as('T36', 'Onaydaki taleplerle birlikte bütçe aşılırsa onaya gönderilemez', 4,
        'UPDATE purchase_request SET status = ''IN_APPROVAL'' WHERE request_id = ' || v_id);
END $$;

-- T37: bu yıl için bütçesi tanımlı olmayan birim onaya gönderemez
DO $$
DECLARE
    v_id INT := pg_temp.submitted(3, 2);
BEGIN
    PERFORM set_config('app.user_id', '4', true);
    UPDATE purchase_request SET quote_open = TRUE, quote_deadline = CURRENT_DATE + 7 WHERE request_id = v_id;
    PERFORM set_config('app.user_id', pg_temp.uid('vatan@tedarikci.com')::TEXT, true);
    INSERT INTO quote (request_id, supplier_id, total_price, valid_until) VALUES (v_id, 1, 30000, CURRENT_DATE + 10);
    PERFORM set_config('app.user_id', '4', true);
    UPDATE quote SET is_selected = TRUE WHERE request_id = v_id;
    PERFORM set_config('app.user_id', '', true);
    BEGIN
        -- bütçe satırı geçici olarak silinir (hata olunca bu blok geri alınır)
        DELETE FROM department_budget WHERE department_id = 2 AND fiscal_year = EXTRACT(YEAR FROM CURRENT_DATE);
        UPDATE purchase_request SET status = 'IN_APPROVAL' WHERE request_id = v_id;
        INSERT INTO test_result VALUES ('T37', 'Bütçesi tanımlı olmayan yıl için onaya gönderilemez', 'error', 'no error');
    EXCEPTION WHEN others THEN
        INSERT INTO test_result VALUES ('T37', 'Bütçesi tanımlı olmayan yıl için onaya gönderilemez', 'error', 'error: ' || SQLERRM);
    END;
END $$;

-- T38: bütçe yılı onaya gönderildiği yıl, son onayda o yılın bütçesinden ayrılır
DO $$
DECLARE
    v_id INT := pg_temp.new_request(40000, 2, 1);
    v_before NUMERIC;
BEGIN
    SELECT reserved_amount INTO v_before FROM department_budget
    WHERE department_id = 1 AND fiscal_year = EXTRACT(YEAR FROM CURRENT_DATE);
    UPDATE approval_step SET decision = 'APPROVED', approver_id = 5 WHERE request_id = v_id AND level_id = 1;
    UPDATE approval_step SET decision = 'APPROVED', approver_id = 6 WHERE request_id = v_id AND level_id = 2;
    INSERT INTO test_result
    SELECT 'T38', 'Bütçe yılı = onaya gönderilen yıl, onayda o yıldan ayrılır', 'true / 40000.00',
           (r.budget_year = EXTRACT(YEAR FROM CURRENT_DATE)) || ' / ' || (b.reserved_amount - v_before)
    FROM purchase_request r
    JOIN department_budget b ON b.department_id = r.department_id AND b.fiscal_year = r.budget_year
    WHERE r.request_id = v_id;
END $$;

-- T39: sebep yazmadan reddedilemez
DO $$
DECLARE
    v_id INT := pg_temp.new_request(45000, 2, 1);
BEGIN
    PERFORM pg_temp.try_as('T39', 'Sebep yazmadan reddedilemez', 5,
        'UPDATE approval_step SET decision = ''REJECTED'', approver_id = 5 WHERE request_id = ' || v_id || ' AND level_id = 1');
END $$;

-- T40 - T41: reddedilen REQ-4 (Mehmet Yılmaz) düzeltilip yeniden gönderilir, ikinci kez düzeltilemez,
-- başka biri de düzeltemez
DO $$
DECLARE
    v_id INT := pg_temp.submitted(1, 1, 4);
    v_second TEXT;
BEGIN
    BEGIN
        PERFORM pg_temp.submitted(1, 1, 4);
        v_second := 'no error';
    EXCEPTION WHEN others THEN
        v_second := 'error';
    END;
    INSERT INTO test_result
    SELECT 'T40', 'Reddedilen talep düzeltilip yeniden gönderilir, ikinci kez gönderilemez',
           'SUBMITTED / REQ-4 / true / error',
           r.status || ' / REQ-' || r.revision_of || ' / '
           || EXISTS (SELECT 1 FROM v_request_history WHERE request_id = 4 AND action = 'Corrected and sent again as REQ-' || v_id)
           || ' / ' || v_second
    FROM purchase_request r WHERE r.request_id = v_id;

    BEGIN
        PERFORM pg_temp.submitted(2, 1, 4);
        INSERT INTO test_result VALUES ('T41', 'Başkasının reddedilen talebi düzeltilemez', 'error', 'no error');
    EXCEPTION WHEN others THEN
        INSERT INTO test_result VALUES ('T41', 'Başkasının reddedilen talebi düzeltilemez', 'error', 'error: ' || SQLERRM);
    END;
END $$;

-- T42: parça fiyatını sadece sistem yöneticisi değiştirir
DO $$
DECLARE
    v_it TEXT;
BEGIN
    BEGIN
        PERFORM set_config('app.user_id', '5', true);
        UPDATE component SET unit_price = 9900 WHERE code = 'cpu_4';
        v_it := 'no error';
    EXCEPTION WHEN others THEN
        v_it := 'error';
    END;
    PERFORM set_config('app.user_id', pg_temp.uid('admin@cu.edu.tr')::TEXT, true);
    UPDATE component SET unit_price = 9900 WHERE code = 'cpu_4';
    PERFORM set_config('app.user_id', '', true);
    INSERT INTO test_result
    SELECT 'T42', 'IT Lead parça fiyatı değiştiremez, sistem yöneticisi değiştirir', 'error / 9900.00',
           v_it || ' / ' || unit_price
    FROM component WHERE code = 'cpu_4';
END $$;


-- T43 - T45: teklif geçerlilik tarihi ve teklif toplama süresi
DO $$
DECLARE
    v_id INT := pg_temp.submitted(3, 2);
    v_empty TEXT;
    v_past TEXT;
    v_select TEXT;
    v_open BOOLEAN;
    v_expired BOOLEAN;
BEGIN
    PERFORM set_config('app.user_id', '4', true);
    UPDATE purchase_request SET quote_open = TRUE, quote_deadline = CURRENT_DATE + 7 WHERE request_id = v_id;
    PERFORM set_config('app.user_id', pg_temp.uid('vatan@tedarikci.com')::TEXT, true);
    -- T43: geçerlilik tarihi boş veya geçmiş olamaz
    BEGIN
        INSERT INTO quote (request_id, supplier_id, total_price) VALUES (v_id, 1, 30000);
        v_empty := 'no error';
    EXCEPTION WHEN others THEN
        v_empty := 'error';
    END;
    BEGIN
        INSERT INTO quote (request_id, supplier_id, total_price, valid_until) VALUES (v_id, 1, 30000, CURRENT_DATE - 1);
        v_past := 'no error';
    EXCEPTION WHEN others THEN
        v_past := 'error';
    END;
    INSERT INTO test_result VALUES ('T43', 'Teklif geçerlilik tarihi boş veya geçmiş olamaz', 'error / error', v_empty || ' / ' || v_past);

    -- T44: süresi dolmuş teklif seçilemez (teklif verildikten sonra süresi geçmiş gibi tarih geri alınır)
    INSERT INTO quote (request_id, supplier_id, total_price, valid_until) VALUES (v_id, 1, 30000, CURRENT_DATE + 3);
    PERFORM set_config('app.user_id', '', true);
    UPDATE quote SET valid_until = CURRENT_DATE - 1 WHERE request_id = v_id;
    BEGIN
        PERFORM set_config('app.user_id', '4', true);
        UPDATE quote SET is_selected = TRUE WHERE request_id = v_id;
        v_select := 'no error';
    EXCEPTION WHEN others THEN
        v_select := 'error';
    END;
    INSERT INTO test_result VALUES ('T44', 'Süresi dolmuş teklif seçilemez', 'error', v_select);

    -- T45: son teklif günü geçince talep teklife açık görünmez, tedarikçi portalından düşer
    -- günün geçmesi beklenemeyeceği için son gün trigger kapatılarak düne çekilir
    PERFORM set_config('app.user_id', '', true);
    ALTER TABLE purchase_request DISABLE TRIGGER request_status;
    UPDATE purchase_request SET quote_deadline = CURRENT_DATE - 1 WHERE request_id = v_id;
    ALTER TABLE purchase_request ENABLE TRIGGER request_status;
    SELECT quote_open, quote_expired INTO v_open, v_expired FROM v_request_summary WHERE request_id = v_id;
    INSERT INTO test_result
    SELECT 'T45', 'Son teklif günü geçince "teklife açık" kalkar', 'false / true / false',
           v_open || ' / ' || v_expired || ' / ' || EXISTS (SELECT 1 FROM v_open_rfq WHERE request_id = v_id);
END $$;


-- sonuçlar
SELECT test, description, expected, result,
       CASE WHEN result = expected OR (expected = 'error' AND result LIKE 'error:%') THEN 'OK' ELSE 'FAIL' END AS ok
FROM test_result;

ROLLBACK;

-- testlerde kullanılan id'ler geri alınmaz, sayaçları eski yerine çek
SELECT setval('purchase_request_request_id_seq', (SELECT max(request_id) FROM purchase_request));
SELECT setval('configuration_configuration_id_seq', (SELECT max(configuration_id) FROM configuration));
SELECT setval('quote_quote_id_seq', (SELECT max(quote_id) FROM quote));
SELECT setval('approval_step_step_id_seq', (SELECT max(step_id) FROM approval_step));
SELECT setval('supplier_supplier_id_seq', (SELECT max(supplier_id) FROM supplier));
SELECT setval('app_user_user_id_seq', (SELECT max(user_id) FROM app_user));
SELECT setval('request_log_log_id_seq', (SELECT max(log_id) FROM request_log));
