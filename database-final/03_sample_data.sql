-- örnek veriler
-- 01 ve 02'den sonra boş veritabanında çalıştırılır
-- tüm kullanıcıların şifresi: 123456 (giriş ekranındaki demo şifre)

SET client_encoding = 'UTF8';


-- kurum, birimler, kullanıcılar

INSERT INTO institution (name, type) VALUES
('Çukurova Üniversitesi', 'PUBLIC'),
('Örnek Teknoloji A.Ş.', 'PRIVATE');

INSERT INTO department (institution_id, name) VALUES
(1, 'Bilgisayar Mühendisliği Bölümü'),
(1, 'Öğrenci İşleri Daire Başkanlığı'),
(1, 'Bilgi İşlem Daire Başkanlığı'),
(1, 'Strateji Geliştirme Daire Başkanlığı'),
(1, 'Rektörlük'),
(2, 'Yazılım Geliştirme');

INSERT INTO app_user (department_id, full_name, email, password_hash, role) VALUES
(1, 'Mehmet Yılmaz', 'mehmet.yilmaz@cu.edu.tr', crypt('123456', gen_salt('bf')), 'REQUESTER'),
(1, 'Dr. Öğr. Üyesi Ahmet Kaya', 'ahmet.kaya@cu.edu.tr', crypt('123456', gen_salt('bf')), 'REQUESTER'),
(2, 'Ayşe Demir', 'ayse.demir@cu.edu.tr', crypt('123456', gen_salt('bf')), 'REQUESTER'),
(3, 'Can Öztürk', 'satinalma@cu.edu.tr', crypt('123456', gen_salt('bf')), 'PROCUREMENT'),
(3, 'Emre Şahin', 'it.lead@cu.edu.tr', crypt('123456', gen_salt('bf')), 'IT_LEAD'),
(1, 'Prof. Dr. Zeynep Arslan', 'bm.mudur@cu.edu.tr', crypt('123456', gen_salt('bf')), 'DEPT_MANAGER'),
(2, 'Hakan Yıldız', 'oidb.mudur@cu.edu.tr', crypt('123456', gen_salt('bf')), 'DEPT_MANAGER'),
(3, 'Selin Koç', 'bidb.mudur@cu.edu.tr', crypt('123456', gen_salt('bf')), 'DEPT_MANAGER'),
(4, 'Murat Aydın', 'finans@cu.edu.tr', crypt('123456', gen_salt('bf')), 'FINANCE'),
(5, 'Prof. Dr. Ali Çelik', 'genel.mudur@cu.edu.tr', crypt('123456', gen_salt('bf')), 'GENERAL_MANAGER');

-- 2026 ve 2027 bütçeleri (final sunumu 2027'ye kalırsa diye)
INSERT INTO department_budget (department_id, fiscal_year, total_amount) VALUES
(1, 2026, 3000000), (2, 2026, 600000), (3, 2026, 1500000),
(1, 2027, 3000000), (2, 2027, 600000), (3, 2027, 1500000);


-- katalog (kod, isim ve fiyatlar frontend'deki configurator.html ile aynı)

INSERT INTO component (code, category, brand, model, unit_price, specs) VALUES
('cpu_1', 'CPU', 'AMD', 'Ryzen 7 7800X3D', 14500,
 '{"socket_type": "AM5", "memory_type": "DDR5", "tdp_watt": 120}'),
('cpu_2', 'CPU', 'Intel', 'Core i7-13700K', 15200,
 '{"socket_type": "LGA1700", "tdp_watt": 125, "max_turbo_watt": 253}'),
('cpu_3', 'CPU', 'AMD', 'Ryzen 5 5600', 6200,
 '{"socket_type": "AM4", "memory_type": "DDR4", "tdp_watt": 65}'),

('mb_1', 'MOTHERBOARD', 'MSI', 'MAG B650 TOMAHAWK', 8500,
 '{"socket_type": "AM5", "memory_type": "DDR5", "max_memory_gb": 128, "ram_slots": 4,
   "form_factor": "ATX", "m2_slots": 3, "storage_interfaces": ["NVME", "SATA"]}'),
('mb_2', 'MOTHERBOARD', 'ASUS', 'TUF GAMING Z790', 11200,
 '{"socket_type": "LGA1700", "memory_type": "DDR5", "max_memory_gb": 192, "ram_slots": 4,
   "form_factor": "ATX", "m2_slots": 4, "storage_interfaces": ["NVME", "SATA"]}'),
('mb_3', 'MOTHERBOARD', 'Gigabyte', 'B450M S2H', 3200,
 '{"socket_type": "AM4", "memory_type": "DDR4", "max_memory_gb": 64, "ram_slots": 2,
   "form_factor": "Micro-ATX", "m2_slots": 1, "storage_interfaces": ["NVME", "SATA"]}'),

('ram_1', 'RAM', 'Corsair', 'Vengeance 32GB (2x16GB) DDR5 6000MHz', 4800,
 '{"memory_type": "DDR5", "memory_capacity_gb": 32, "modules": 2}'),
('ram_2', 'RAM', 'Kingston', 'Fury 128GB (4x32GB) DDR5 5600MHz', 18500,
 '{"memory_type": "DDR5", "memory_capacity_gb": 128, "modules": 4}'),
('ram_3', 'RAM', 'Kingston', 'Fury Beast 16GB (2x8GB) DDR4 3200MHz', 1900,
 '{"memory_type": "DDR4", "memory_capacity_gb": 16, "modules": 2}'),

('gpu_0', 'GPU', 'Onboard', 'Onboard Graphics (No Dedicated GPU)', 0, '{"tdp_watt": 0}'),
('gpu_1', 'GPU', 'NVIDIA', 'RTX 4060 8GB', 13500, '{"tdp_watt": 115}'),
('gpu_2', 'GPU', 'NVIDIA', 'RTX 4080 Super 16GB', 36000, '{"tdp_watt": 320}'),

('st_1', 'STORAGE', 'Samsung', '980 PRO 1TB NVMe M.2', 3100,
 '{"storage_interface": "NVME", "m2_count": 1, "tdp_watt": 8}'),
('st_2', 'STORAGE', 'Samsung', '2x 980 PRO 1TB NVMe M.2', 6200,
 '{"storage_interface": "NVME", "m2_count": 2, "tdp_watt": 15}'),

('case_1', 'CASE', 'NZXT', 'H5 Flow Mid-Tower', 3400,
 '{"supported_form_factors": ["ATX", "Micro-ATX", "Mini-ITX"]}'),
('case_2', 'CASE', 'Cooler Master', 'MasterBox Q300L', 2100,
 '{"supported_form_factors": ["Micro-ATX", "Mini-ITX"]}'),

('psu_1', 'PSU', 'Corsair', 'RM850x 850W 80+ Gold', 5200, '{"wattage": 850}'),
('psu_2', 'PSU', 'MSI', 'MAG A650BN 650W 80+ Bronze', 3100, '{"wattage": 650}'),
('psu_3', 'PSU', 'Generic', 'Standard 400W Office PSU', 1400, '{"wattage": 400}');

-- rapordaki örnek ve test senaryoları için ek parçalar (Table 4.2)
INSERT INTO component (code, category, brand, model, unit_price, specs) VALUES
('cpu_4', 'CPU', 'AMD', 'Ryzen 7 7700X', 9500,
 '{"socket_type": "AM5", "memory_type": "DDR5", "tdp_watt": 105}'),
('st_3', 'STORAGE', 'Kingston', 'NV2 1TB NVMe M.2', 2000,
 '{"storage_interface": "NVME", "m2_count": 1, "tdp_watt": 10}'),
('st_4', 'STORAGE', 'Samsung', '870 EVO 1TB SATA SSD', 2600,
 '{"storage_interface": "SATA", "m2_count": 0, "tdp_watt": 5}'),
('psu_4', 'PSU', 'FSP', 'Hydro 500W 80+ Bronze', 2200, '{"wattage": 500}'),
('psu_5', 'PSU', 'Generic', '300W Mini PSU', 900, '{"wattage": 300}');


-- uyumluluk kuralları (rapor Table 1.1)
-- güç kuralı formül olduğu için check_parts() içinde, katsayılar system_setting'de

INSERT INTO compatibility_rule (name, source_category, source_attr, operator, target_category, target_attr, severity, error_message) VALUES
('CPU socket match', 'CPU', 'socket_type', '=', 'MOTHERBOARD', 'socket_type', 'BLOCKING',
 'The CPU socket does not match the motherboard socket.'),
('RAM type match', 'RAM', 'memory_type', '=', 'MOTHERBOARD', 'memory_type', 'BLOCKING',
 'The RAM type is not supported by the motherboard.'),
('CPU memory support', 'RAM', 'memory_type', '=', 'CPU', 'memory_type', 'BLOCKING',
 'The RAM type is not supported by the CPU.'),
('RAM capacity', 'RAM', 'memory_capacity_gb', '<=', 'MOTHERBOARD', 'max_memory_gb', 'BLOCKING',
 'Total RAM capacity exceeds the motherboard maximum.'),
('RAM slots', 'RAM', 'modules', '<=', 'MOTHERBOARD', 'ram_slots', 'BLOCKING',
 'Number of RAM modules exceeds the motherboard RAM slots.'),
('Storage interface', 'STORAGE', 'storage_interface', 'IN', 'MOTHERBOARD', 'storage_interfaces', 'BLOCKING',
 'The storage interface is not supported by the motherboard.'),
('M.2 slots', 'STORAGE', 'm2_count', '<=', 'MOTHERBOARD', 'm2_slots', 'BLOCKING',
 'Not enough M.2 slots on the motherboard.'),
('Case form factor', 'MOTHERBOARD', 'form_factor', 'IN', 'CASE', 'supported_form_factors', 'WARNING',
 'The case does not support the motherboard form factor.');

INSERT INTO system_setting (setting_key, setting_value, description) VALUES
('psu_safety_factor', 1.25, 'PSU >= factor x total power'),
('psu_base_watt', 30, 'extra watt for motherboard, RAM and fans'),
('quote_diff_warning_pct', 20, 'warn if the selected quote differs from the catalogue estimate more than this %');


-- tedarikçiler ve onay seviyeleri (rapor Table 3.1)

INSERT INTO supplier (name) VALUES
('Vatan Kurumsal'), ('İncehesap B2B'), ('Teknosa Kurumsal'), ('Hepsiburada Kurumsal');

-- iki firma tedarikçi portalına kayıtlı (kayıt sayfasının kullandığı fonksiyonla eklendi, şifre 123456)
-- Teknosa ve Hepsiburada'nın hesabı yok, isterlerse kayıt sayfasından kaydolabilirler
SELECT register_supplier('Vatan Kurumsal', '9220034561', 'Kemal Aksoy', 'vatan@tedarikci.com', '0322 444 00 01', '123456');
SELECT register_supplier('İncehesap B2B', '4710056782', 'Deniz Kurt', 'incehesap@tedarikci.com', '0322 444 00 02', '123456');

-- sistem yöneticisi: parça, kural ve ayarları yönetim sayfasından değiştirir
INSERT INTO app_user (department_id, full_name, email, password_hash, role) VALUES
(3, 'Burak Er', 'admin@cu.edu.tr', crypt('123456', gen_salt('bf')), 'ADMIN');

INSERT INTO approval_level (level_order, level_name, required_role, min_amount) VALUES
(1, 'IT Systems Lead Approval', 'IT_LEAD', 0),
(2, 'Department Manager Approval', 'DEPT_MANAGER', 0),
(3, 'Finance Director Approval', 'FINANCE', 250000),
(4, 'General Manager Approval', 'GENERAL_MANAGER', 1000000);


-- örnek talepler (dashboard'daki örneklerle aynı)
-- normal akışla eklendi: DRAFT -> SUBMITTED -> teklif seçimi (QUOTED) -> IN_APPROVAL -> kararlar

-- talep 1: 10 adet GPU iş istasyonu, 1.120.000 TL -> 4 seviye, genel müdürde bekliyor
INSERT INTO purchase_request (requester_id, department_id, title, justification)
VALUES (2, 1, 'Yapay Zeka Lab. GPU Sunucu Talebi', 'Derin öğrenme dersleri ve proje çalışmaları için GPU iş istasyonu');
INSERT INTO configuration (request_id, name, quantity) VALUES (1, 'GPU iş istasyonu', 10);
INSERT INTO configuration_item (configuration_id, component_id)
SELECT 1, component_id FROM component
WHERE code IN ('cpu_1', 'mb_1', 'ram_2', 'gpu_2', 'st_1', 'case_1', 'psu_1');
UPDATE purchase_request SET status = 'SUBMITTED' WHERE request_id = 1;
INSERT INTO quote (request_id, supplier_id, total_price, valid_until) VALUES
(1, 1, 1120000, CURRENT_DATE + 30),
(1, 2, 1145000, CURRENT_DATE + 30);
UPDATE quote SET is_selected = TRUE WHERE quote_id = 1;
UPDATE purchase_request SET status = 'IN_APPROVAL' WHERE request_id = 1;
UPDATE approval_step SET decision = 'APPROVED', approver_id = 5 WHERE request_id = 1 AND level_id = 1;
UPDATE approval_step SET decision = 'APPROVED', approver_id = 6 WHERE request_id = 1 AND level_id = 2;
UPDATE approval_step SET decision = 'APPROVED', approver_id = 9, comment = 'The quote is acceptable.' WHERE request_id = 1 AND level_id = 3;

-- talep 2: 8 ofis bilgisayarı, 285.000 TL -> 3 seviye, finansta bekliyor
INSERT INTO purchase_request (requester_id, department_id, title, justification)
VALUES (3, 2, 'Öğrenci İşleri Ofis Bilgisayarları', 'Eski bilgisayarların yenilenmesi (monitör ve kurulum teklife dahil)');
INSERT INTO configuration (request_id, name, quantity) VALUES (2, 'Ofis bilgisayarı', 8);
INSERT INTO configuration_item (configuration_id, component_id)
SELECT 2, component_id FROM component
WHERE code IN ('cpu_3', 'mb_3', 'ram_3', 'gpu_0', 'st_1', 'case_2', 'psu_3');
UPDATE purchase_request SET status = 'SUBMITTED' WHERE request_id = 2;
INSERT INTO quote (request_id, supplier_id, total_price, valid_until) VALUES
(2, 3, 285000, CURRENT_DATE + 30),
(2, 4, 292000, CURRENT_DATE + 30);
UPDATE quote SET is_selected = TRUE WHERE quote_id = 3;
UPDATE purchase_request SET status = 'IN_APPROVAL' WHERE request_id = 2;
UPDATE approval_step SET decision = 'APPROVED', approver_id = 5 WHERE request_id = 2 AND level_id = 1;
UPDATE approval_step SET decision = 'APPROVED', approver_id = 7 WHERE request_id = 2 AND level_id = 2;

-- talep 3: 2 iş istasyonu, 108.600 TL -> 2 seviye, onaylandı (bütçeden ayrıldı)
INSERT INTO purchase_request (requester_id, department_id, title)
VALUES (1, 1, 'Bilgisayar Mühendisliği Lab - 2 Adet İş İstasyonu');
INSERT INTO configuration (request_id, name, quantity) VALUES (3, 'İş istasyonu', 2);
INSERT INTO configuration_item (configuration_id, component_id)
SELECT 3, component_id FROM component
WHERE code IN ('cpu_2', 'mb_2', 'ram_1', 'gpu_1', 'st_1', 'case_1', 'psu_2');
UPDATE purchase_request SET status = 'SUBMITTED' WHERE request_id = 3;
INSERT INTO quote (request_id, supplier_id, total_price, valid_until) VALUES
(3, 1, 108600, CURRENT_DATE + 30),
(3, 2, 111200, CURRENT_DATE + 30);
UPDATE quote SET is_selected = TRUE WHERE request_id = 3 AND supplier_id = 1;
UPDATE purchase_request SET status = 'IN_APPROVAL' WHERE request_id = 3;
UPDATE approval_step SET decision = 'APPROVED', approver_id = 5 WHERE request_id = 3 AND level_id = 1;
UPDATE approval_step SET decision = 'APPROVED', approver_id = 6 WHERE request_id = 3 AND level_id = 2;

-- talep 4: birim müdürü reddetti
INSERT INTO purchase_request (requester_id, department_id, title)
VALUES (1, 1, 'Proje Odası Bilgisayarı');
INSERT INTO configuration (request_id, name, quantity) VALUES (4, 'Proje bilgisayarı', 1);
INSERT INTO configuration_item (configuration_id, component_id)
SELECT 4, component_id FROM component
WHERE code IN ('cpu_1', 'mb_1', 'ram_1', 'gpu_1', 'st_2', 'case_1', 'psu_2');
UPDATE purchase_request SET status = 'SUBMITTED' WHERE request_id = 4;
INSERT INTO quote (request_id, supplier_id, total_price, valid_until, is_selected) VALUES
(4, 4, 54000, CURRENT_DATE + 30, TRUE);
UPDATE purchase_request SET status = 'IN_APPROVAL' WHERE request_id = 4;
UPDATE approval_step SET decision = 'APPROVED', approver_id = 5 WHERE request_id = 4 AND level_id = 1;
UPDATE approval_step SET decision = 'REJECTED', approver_id = 6, comment = 'There is no room in the budget this term, it should wait for the next term.'
WHERE request_id = 4 AND level_id = 2;

-- talep 5: taslak (henüz gönderilmedi)
INSERT INTO purchase_request (requester_id, department_id, title)
VALUES (3, 2, 'Arşiv Birimi Bilgisayarı');
INSERT INTO configuration (request_id, name, quantity) VALUES (5, 'Ofis bilgisayarı', 1);
INSERT INTO configuration_item (configuration_id, component_id)
SELECT 5, component_id FROM component
WHERE code IN ('cpu_3', 'mb_3', 'ram_3', 'gpu_0', 'st_1', 'case_2', 'psu_3');
