document.addEventListener('DOMContentLoaded', () => {
    const cpuSelect = document.getElementById('cpuSelect');
    const mbSelect = document.getElementById('mbSelect');
    const ramSelect = document.getElementById('ramSelect');
    const gpuSelect = document.getElementById('gpuSelect');
    const storageSelect = document.getElementById('storageSelect');
    const caseSelect = document.getElementById('caseSelect');
    const psuSelect = document.getElementById('psuSelect');
    const quantityInput = document.getElementById('quantityInput');
    const requestTitle = document.getElementById('requestTitle');

    const checkRulesBtn = document.getElementById('checkRulesBtn');
    const submitBtn = document.getElementById('submitBtn');
    const statusAlert = document.getElementById('statusAlert');

    const unitPriceText = document.getElementById('unitPriceText');
    const totalPriceText = document.getElementById('totalPriceText');
    const approvalRouteHint = document.getElementById('approvalRouteHint');

    // CPU değiştiğinde uyumlu anakartları filtrele
    cpuSelect.addEventListener('change', (e) => {
        const selectedOption = e.target.options[e.target.selectedIndex];
        const requiredSocket = selectedOption.getAttribute('data-socket');

        mbSelect.disabled = !requiredSocket;
        mbSelect.value = "";

        Array.from(mbSelect.options).forEach(option => {
            if (option.value === "") {
                option.text = requiredSocket ? `${requiredSocket} Uyumlu Anakart Seçin...` : "Önce İşlemci Seçin...";
                return;
            }
            const mbSocket = option.getAttribute('data-socket');
            option.style.display = (mbSocket === requiredSocket) ? 'block' : 'none';
        });

        updateBudgetSummary();
        resetStatus();
    });

    // Herhangi bir parça veya adet değiştiğinde bütçeyi güncelle ve onayı sıfırla
    [mbSelect, ramSelect, gpuSelect, storageSelect, caseSelect, psuSelect, quantityInput].forEach(el => {
        el.addEventListener('change', () => {
            updateBudgetSummary();
            resetStatus();
        });
    });

    function calculateTotals() {
        const selects = [cpuSelect, mbSelect, ramSelect, gpuSelect, storageSelect, caseSelect, psuSelect];
        let unitPrice = 0;
        selects.forEach(sel => {
            const opt = sel.options[sel.selectedIndex];
            if (opt && opt.getAttribute('data-price')) {
                unitPrice += parseFloat(opt.getAttribute('data-price'));
            }
        });
        const qty = parseInt(quantityInput.value) || 1;
        return { unitPrice, totalPrice: unitPrice * qty, qty };
    }

    function updateBudgetSummary() {
        const { unitPrice, totalPrice } = calculateTotals();
        unitPriceText.textContent = `${unitPrice.toLocaleString('tr-TR')} ₺`;
        totalPriceText.textContent = `${totalPrice.toLocaleString('tr-TR')} ₺`;

        // Rapor Table 3.1 Onay Kademeleri
        let route = "1. IT Lead → 2. Birim Müdürü";
        if (totalPrice >= 1000000) {
            route += " → 3. Finans Direktörü → 4. Genel Müdür";
        } else if (totalPrice >= 250000) {
            route += " → 3. Finans Direktörü";
        }
        approvalRouteHint.textContent = `Onay Rotası: ${route}`;
    }

    function resetStatus() {
        submitBtn.disabled = true;
        statusAlert.className = 'alert alert-secondary mb-3';
        statusAlert.textContent = 'Seçim güncellendi. Lütfen kuralları tekrar denetleyin.';
        document.getElementById('rule-socket').innerHTML = '<small>🔄 1. CPU - Anakart Soketi: Bekleniyor</small>';
        document.getElementById('rule-ram').innerHTML = '<small>🔄 2. RAM Tipi & Kapasite: Bekleniyor</small>';
        document.getElementById('rule-power').innerHTML = '<small>🔄 3. PSU Güç Formülü: Bekleniyor</small>';
        document.getElementById('rule-storage').innerHTML = '<small>🔄 4. Depolama Slotu: Bekleniyor</small>';
        document.getElementById('rule-case').innerHTML = '<small>🔄 5. Kasa Form Faktörü (Uyarı): Bekleniyor</small>';
    }

    // Seçilen parçaların kodları (backend'deki WizardPayload ile aynı alanlar)
    function selectedParts() {
        return {
            cpu: cpuSelect.value,
            motherboard: mbSelect.value,
            ram: ramSelect.value,
            gpu: gpuSelect.value,
            storage: storageSelect.value,
            case: caseSelect.value,
            psu: psuSelect.value
        };
    }

    // Veritabanındaki kural adı (compatibility_rule.name) -> ekrandaki satır
    const ruleRows = {
        'CPU socket match': 'rule-socket',
        'RAM type match': 'rule-ram',
        'CPU memory support': 'rule-ram',
        'RAM capacity': 'rule-ram',
        'RAM slots': 'rule-ram',
        'PSU power': 'rule-power',
        'Storage interface': 'rule-storage',
        'M.2 slots': 'rule-storage',
        'Case form factor': 'rule-case'
    };

    const ruleTitles = {
        'rule-socket': '1. CPU - Anakart Soketi',
        'rule-ram': '2. RAM Tipi & Kapasite',
        'rule-power': '3. PSU Güç Formülü',
        'rule-storage': '4. Depolama Slotu',
        'rule-case': '5. Kasa Form Faktörü'
    };

    // Uyumluluk kontrolü artık backend'de yapılıyor (veritabanındaki check_parts fonksiyonu)
    checkRulesBtn.addEventListener('click', async () => {
        const parts = selectedParts();
        if (Object.values(parts).some(v => !v)) {
            alert("Lütfen tüm donanım kategorilerinden seçim yapın.");
            return;
        }

        let result;
        try {
            result = await apiPost('/requests/check', parts);
        } catch (err) {
            statusAlert.className = 'alert alert-danger fw-bold mb-3';
            statusAlert.textContent = 'Backend hatası: ' + err.message;
            return;
        }

        // ihlal edilen kuralları satırlara göre grupla
        const problems = {};
        result.rules.forEach(r => {
            const id = ruleRows[r.rule_name];
            if (!id) return;
            if (!problems[id]) problems[id] = [];
            problems[id].push(r);
        });

        Object.keys(ruleTitles).forEach(id => {
            const el = document.getElementById(id);
            const list = problems[id];
            if (!list) {
                el.innerHTML = `<small class="text-success">✅ ${ruleTitles[id]}: Başarılı</small>`;
            } else if (list.some(r => r.severity === 'BLOCKING')) {
                el.innerHTML = `<small class="text-danger fw-bold">❌ ${ruleTitles[id]}: ${list.map(r => r.message).join(' ')}</small>`;
            } else {
                el.innerHTML = `<small class="text-warning fw-bold">⚠️ ${ruleTitles[id]}: ${list.map(r => r.message).join(' ')}</small>`;
            }
        });

        // Figure 3.2 Karar Mekanizması
        if (result.errors.length > 0) {
            statusAlert.className = 'alert alert-danger fw-bold mb-3';
            statusAlert.textContent = `❌ ${result.errors.length} adet engelleyici hata (Blocking Error) bulundu! Talep gönderilemez.`;
            submitBtn.disabled = true;
        } else if (result.warnings.length > 0) {
            statusAlert.className = 'alert alert-warning fw-bold mb-3';
            statusAlert.textContent = `⚠️ Engelleyici hata yok ancak ${result.warnings.length} uyarı mevcut. İsterseniz talebi gönderebilirsiniz.`;
            submitBtn.disabled = false;
        } else {
            statusAlert.className = 'alert alert-success fw-bold mb-3';
            statusAlert.textContent = '✅ Tüm kurallar doğrulandı! Talep oluşturulmaya hazır.';
            submitBtn.disabled = false;
        }
    });

    // Talebi veritabanına kaydet ve onaya gönder (POST /api/requests)
    document.getElementById('configuratorForm').addEventListener('submit', async (e) => {
        e.preventDefault();
        const user = getCurrentUser();

        const body = selectedParts();
        body.requester_id = user.user_id;
        body.title = requestTitle.value;
        body.quantity = parseInt(quantityInput.value) || 1;

        submitBtn.disabled = true;
        try {
            const res = await apiPost('/requests', body);
            const total = res.data.total_amount.toLocaleString('tr-TR');
            alert(`REQ-${res.data.request_id} numaralı talep oluşturuldu ve onaya gönderildi (${total} ₺). Onay Paneline yönlendiriliyorsunuz.`);
            window.location.href = '/dashboard';
        } catch (err) {
            // örn. bütçe yetersiz, uyumluluk hatası (veritabanı trigger mesajı)
            statusAlert.className = 'alert alert-danger fw-bold mb-3';
            statusAlert.textContent = 'Talep kaydedilemedi: ' + err.message;
            submitBtn.disabled = false;
        }
    });
});
