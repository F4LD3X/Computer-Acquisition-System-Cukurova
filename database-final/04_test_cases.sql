-- test senaryoları (rapor Table 4.2 + onay akışı testleri)
-- örnek verilerle kurulu veritabanında çalıştırılır
-- hepsi tek transaction içinde, sonda ROLLBACK yapıldığı için veriler değişmez

SET client_encoding = 'UTF8';

BEGIN;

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
    INSERT INTO quote (request_id, supplier_id, total_price, is_selected) VALUES (v_id, 1, p_amount, TRUE);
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

-- T16: onay sırasında pahalı teklif seçilirse eksik seviye eklenir (240.000 -> 260.000)
DO $$
DECLARE
    v_id INT := pg_temp.new_request(240000, 2, 1);
    v_levels TEXT;
BEGIN
    INSERT INTO quote (request_id, supplier_id, total_price, is_selected) VALUES (v_id, 2, 260000, TRUE);
    SELECT string_agg(step_order::TEXT, '-' ORDER BY step_order) INTO v_levels FROM v_approval_steps WHERE request_id = v_id;
    INSERT INTO test_result VALUES ('T16', 'Onayda tutar 250.000 üstüne çıkınca finans eklenir', '1-2-3', v_levels);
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
SELECT setval('request_log_log_id_seq', (SELECT max(log_id) FROM request_log));
