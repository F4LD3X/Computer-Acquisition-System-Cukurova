# Veritabanı (final) – Computer Acquisition System

PostgreSQL 16 veritabanı + backend'in boş olan `Entities/models.py` ve `DataAccess/repositories.py` dosyaları.
Ara rapordaki 8 tablolu taslak 15 tabloya genişletildi. Bu klasör `database-interim-report/` içindeki `schema.sql`, `rules_and_workflow.sql` ve `sample_data.sql` dosyalarının yerine geçer.

## Dosyalar

| Dosya | Ne işe yarıyor |
|---|---|
| `01_schema.sql` | 15 tablo, CHECK / UNIQUE / FK kısıtları, indexler |
| `02_functions_triggers.sql` | Uyumluluk kontrol fonksiyonları, onay akışı trigger'ları, viewlar |
| `03_sample_data.sql` | Örnek kurum, kullanıcılar, bütçeler, katalog (frontend ile aynı), kurallar, 5 örnek talep |
| `04_test_cases.sql` | Rapor Table 4.2 testleri (T1–T10) ve onay akışı testleri (T11–T18), veriyi değiştirmez |
| `install.sql` | 01 + 02 + 03'ü sırayla çalıştırır |
| `er_diagram_final.png` | Final ER diyagramı (final raporu için) |
| `backend/Entities/models.py` | SQLAlchemy modelleri (15 tablo) |
| `backend/DataAccess/repositories.py` | Veritabanı işlemleri (katalog, talep, teklif, onay, login) |
| `backend/api/routers_db.py` | İsteğe bağlı: DB'ye bağlı endpoint örneği (Doğukan için) |
| `backend/.env.example`, `backend/requirements-db.txt` | Bağlantı ayarı ve gerekli paketler |

## Kurulum

PostgreSQL 16 kurulu olmalı. Backend'deki `config.py` şifreyi `123456` kabul ediyor, farklıysa `.env`'de değiştir.

```
cd database-final
psql -U postgres -c "CREATE DATABASE computer_acquisition_db"
psql -U postgres -d computer_acquisition_db -f install.sql
psql -U postgres -d computer_acquisition_db -f 04_test_cases.sql
```

Son komut 21 satırlık bir tablo verir, `ok` sütununun hepsi `OK` olmalı.

- Windows'ta psql PATH'te değilse: `"C:\Program Files\PostgreSQL\16\bin\psql.exe"`
- pgAdmin ile: Query Tool'da `01`, `02`, `03` dosyalarını sırayla açıp çalıştır (`install.sql` içindeki `\ir` pgAdmin'de çalışmaz).
- Baştan kurmak için: `DROP DATABASE computer_acquisition_db;` sonra yukarıdaki adımlar.

### Backend'e bağlama

1. `backend/Entities/models.py` → `Backend/Entities/models.py`
2. `backend/DataAccess/repositories.py` → `Backend/DataAccess/repositories.py`
3. `backend/.env.example` → `Backend/.env`
4. `pip install -r requirements-db.txt`
5. (isteğe bağlı) `backend/api/routers_db.py` → `Backend/api/`, `main.py`'ye `app.include_router(db_router)` eklenir ve `routers.py`'deki mock `POST/GET /api/requests` silinir.

Not: SQLAlchemy 2.1'de `postgresql://` adresi artık psycopg 3 sürücüsünü istiyor (2.0'da psycopg2). İkisi de requirements'ta var, hangi sürüm kurulu olursa çalışır.

## Şema (15 tablo)

| Grup | Tablolar |
|---|---|
| Kurum ve kullanıcı | `institution`, `department`, `app_user`, `department_budget` |
| Katalog ve kurallar | `component`, `compatibility_rule`, `system_setting` |
| Talep | `purchase_request`, `configuration`, `configuration_item` |
| Teklif | `supplier`, `quote` |
| Onay | `approval_level`, `approval_step`, `request_log` |

Ara rapordan sonra değişenler (final raporu için):

- Rapor Bölüm 5'te planlanan `department`, `department_budget`, `supplier` tabloları ve teklif/audit log için `request_log` eklendi. `institution` kamu/özel ayrımı için.
- `request_item` yerine `configuration` + `configuration_item`: bir talepte "8 adet ofis PC" gibi adetli konfigürasyonlar tutuluyor. `configuration_item.unit_price` talep anındaki fiyatı saklıyor.
- `compatibility_rule`'a raporda (4.6, 4.7) söz verilen `severity` (BLOCKING / WARNING) eklendi.
- Rapordaki "toplam gerektiren kurallar tek satıra sığmıyor" sorunu `<=` operatörüyle çözüldü: RAM kapasitesi, RAM slot sayısı ve M.2 slot sayısı artık tabloda birer satır. Güç kuralı formül olduğu için `check_parts()` fonksiyonunda, 1.25 ve 30 W değerleri `system_setting` tablosunda (kod değiştirmeden değiştirilebilir).
- `component.code` eklendi (frontend'deki `cpu_1`, `mb_2` değerleri). `specs` anahtarları backend validator ile aynı yapıldı: `socket_type`, `memory_type`, `memory_capacity_gb`, `max_memory_gb`, `storage_interface`, `tdp_watt`.
- `app_user.password_hash` (pgcrypto bcrypt) ve rol CHECK kısıtı eklendi.

## Veritabanının kendi yaptığı kontroller

| Ne zaman | Kontrol |
|---|---|
| DRAFT → SUBMITTED | Engelleyici (BLOCKING) uyumluluk hatası varsa gönderilemez, uyarılar engellemez. Tutar katalog fiyatından hesaplanır. |
| Teklif seçilince | Diğer teklifin seçimi kalkar, talep tutarı teklif tutarı olur, talep QUOTED olur. Süresi geçmiş teklif seçilemez. |
| → IN_APPROVAL | Birim bütçesi yetmiyorsa gönderilemez. Tutara göre onay adımları oluşur (≥250.000 ₺ finans, ≥1.000.000 ₺ genel müdür). |
| Onay sırasında tutar artarsa | Eşik geçildiyse eksik onay seviyesi otomatik eklenir. |
| Onay kararı | Önceki adım bitmeden karar verilemez, rol adımın rolü ile aynı olmalı, birim müdürü aynı birimden olmalı, kişi kendi talebini onaylayamaz. Red talebi kapatır, son onay talebi APPROVED yapar ve bütçeden ayırır. |
| Her durum değişikliği | `request_log`'a kim, ne zaman, hangi durumdan hangi duruma yazılır. |
| Kapanmış talep | APPROVED / REJECTED talep tekrar değiştirilemez. |

Hazır viewlar: `v_request_summary` (dashboard listesi, mevcut aşama "3. Finans Direktörü Onayı" gibi) ve `v_approval_steps` (adımlar, backend `ApprovalService` formatında `pending / waiting / approved / rejected`).

## Örnek veriler

Bütün kullanıcıların şifresi `123456`.

| E-posta | Rol | Birim |
|---|---|---|
| mehmet.yilmaz@cu.edu.tr | REQUESTER | Bilgisayar Müh. |
| ahmet.kaya@cu.edu.tr | REQUESTER | Bilgisayar Müh. |
| ayse.demir@cu.edu.tr | REQUESTER | Öğrenci İşleri |
| satinalma@cu.edu.tr | PROCUREMENT | Bilgi İşlem |
| it.lead@cu.edu.tr | IT_LEAD | Bilgi İşlem |
| bm.mudur@cu.edu.tr / oidb.mudur@cu.edu.tr / bidb.mudur@cu.edu.tr | DEPT_MANAGER | her birimin kendi müdürü |
| finans@cu.edu.tr | FINANCE | Strateji Geliştirme |
| genel.mudur@cu.edu.tr | GENERAL_MANAGER | Rektörlük |

Talepler (dashboard'daki örneklerle aynı): REQ-1 GPU sunucu 1.120.000 ₺ (genel müdürde bekliyor), REQ-2 ofis PC 285.000 ₺ (finansta bekliyor), REQ-3 onaylandı, REQ-4 reddedildi, REQ-5 taslak.

## Backend / frontend ile uyumsuzluklar

Veritabanı rapora ve frontend'e göre yapıldı. Backend'de şunlar farklı:

| # | Şu an | Olması gereken | Kim |
|---|---|---|---|
| 1 | `models.py`, `repositories.py` boş | Bu klasördekiler kopyalanacak | Şükrü |
| 2 | `approval_service.py` eşikleri 1.500 / 5.000, roller dept_manager → finance_manager → director | IT Lead → Birim Müdürü → Finans (≥250.000 ₺) → Genel Müdür (≥1.000.000 ₺). `ApprovalRepository.preview_steps()` eşikleri DB'den okuyor | Doğukan |
| 3 | `MOCK_CATALOG` kodları frontend ile aynı ama ürün ve fiyatlar farklı (cpu_1 = Ryzen 7 7845HS, 450) | DB frontend'deki ürün ve ₺ fiyatlarını kullanıyor, `ComponentRepository.get_by_code()` | Doğukan |
| 4 | `FrontendRequestPayload` sadece cpu / motherboard / ram / psu alıyor | Frontend'de 7 parça + adet + başlık var, `routers_db.py`'deki `WizardPayload` | Doğukan |
| 5 | `wizard.js`'teki (yorum satırındaki) fetch başka bir body gönderiyor (id, summary, quotes ...) | Body: `{requester_id, title, quantity, cpu, motherboard, ram, gpu, storage, case, psu}`. Dashboard ve teklifler localStorage yerine `/api/requests` | Mehmet |
| 6 | Güç formülü backend'de 1.2 × tüm TDP toplamı | Rapor, frontend ve DB: 1.25 × (CPU + GPU + depolama + 30 W) | Doğukan |
| 7 | Backend validator'da M.2 slot, RAM slot ve kasa kuralı yok | DB `check_parts()` hepsine bakıyor (`POST /api/requests/check`) | Doğukan |
| 8 | Durumlar `pending_approval / approved / rejected` | Frontend ve DB: `IN_APPROVAL / APPROVED / REJECTED` | Doğukan |
| 9 | `SAVED_REQUESTS` RAM'de, sunucu kapanınca siliniyor | `RequestRepository` | Doğukan |
| 10 | Login ekranı şifreye bakmıyor | `POST /api/login` (`UserRepository.login`) | Mehmet + Doğukan |

Küçük not: `Core/database.py`'deki `declarative_base` import'u SQLAlchemy 2'de uyarı veriyor ama çalışıyor (`from sqlalchemy.orm import declarative_base` ile uyarı gider).

## routers_db.py endpointleri

| Endpoint | Açıklama |
|---|---|
| `POST /api/login` | e-posta + şifre, kullanıcı ve rolü döner |
| `GET /api/components?category=cpu` | katalog |
| `POST /api/requests/check` | kaydetmeden kural kontrolü (errors + warnings) |
| `POST /api/requests` | talebi kaydeder ve onaya gönderir |
| `GET /api/requests` | dashboard formatında tüm talepler |
| `GET /api/requests/{id}/steps` | onay adımları |
| `POST /api/requests/{id}/decision` | sıradaki adımı onayla / reddet |
| `GET/POST /api/requests/{id}/quotes`, `POST /api/quotes/{id}/select` | teklif ekle, listele, seç |
| `GET /api/approvals/inbox/{user_id}` | kullanıcının onayını bekleyen talepler |

## Test edildi

PostgreSQL 16.15, SQLAlchemy 2.1, FastAPI 0.166, psycopg 3 ve psycopg2 ile denendi: 21 SQL testinin hepsi OK; backend'in kendi `CompatibilityValidator` ve `ApprovalService` sınıfları DB'den gelen verilerle çalışıyor; `routers_db.py` endpointleri talep oluşturma → teklif → onay / red akışında doğru sonuç ve hata mesajı veriyor.
