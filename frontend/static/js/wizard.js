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

    // Uyumluluk Motoru Kontrolü (Rapor Table 1.1)
    checkRulesBtn.addEventListener('click', () => {
        const cpuOpt = cpuSelect.options[cpuSelect.selectedIndex];
        const mbOpt = mbSelect.options[mbSelect.selectedIndex];
        const ramOpt = ramSelect.options[ramSelect.selectedIndex];
        const gpuOpt = gpuSelect.options[gpuSelect.selectedIndex];
        const stOpt = storageSelect.options[storageSelect.selectedIndex];
        const caseOpt = caseSelect.options[caseSelect.selectedIndex];
        const psuOpt = psuSelect.options[psuSelect.selectedIndex];

        if (!cpuOpt.value || !mbOpt.value || !ramOpt.value || !gpuOpt.value || !stOpt.value || !caseOpt.value || !psuOpt.value) {
            alert("Lütfen tüm donanım kategorilerinden seçim yapın.");
            return;
        }

        let blockingErrors = 0;
        let warnings = 0;

        // Kural 1: CPU.socket = Motherboard.socket (Blocking error)
        if (cpuOpt.getAttribute('data-socket') === mbOpt.getAttribute('data-socket')) {
            document.getElementById('rule-socket').innerHTML = `<small class="text-success">✅ 1. Soket Uyumu (${cpuOpt.getAttribute('data-socket')}): Başarılı</small>`;
        } else {
            document.getElementById('rule-socket').innerHTML = `<small class="text-danger fw-bold">❌ 1. Soket Uyumu: Hatalı (Blocking Error)</small>`;
            blockingErrors++;
        }

        // Kural 2: RAM.type = Motherboard.ramType & capacity <= maxRam (Blocking error)
        const ramTypeOk = ramOpt.getAttribute('data-type') === mbOpt.getAttribute('data-ram');
        const ramCapOk = parseInt(ramOpt.getAttribute('data-cap')) <= parseInt(mbOpt.getAttribute('data-maxram'));
        if (ramTypeOk && ramCapOk) {
            document.getElementById('rule-ram').innerHTML = `<small class="text-success">✅ 2. RAM (${ramOpt.getAttribute('data-type')} / ${ramOpt.getAttribute('data-cap')}GB): Başarılı</small>`;
        } else {
            document.getElementById('rule-ram').innerHTML = `<small class="text-danger fw-bold">❌ 2. RAM Tipi/Kapasitesi Uyumsuz (Blocking Error)</small>`;
            blockingErrors++;
        }

        // Kural 3: PSU.wattage >= 1.25 * (Sum TDP + 30W) (Blocking error)
        const cpuTdp = parseInt(cpuOpt.getAttribute('data-tdp'));
        const gpuTdp = parseInt(gpuOpt.getAttribute('data-tdp'));
        const stTdp = parseInt(stOpt.getAttribute('data-tdp'));
        const requiredWatt = Math.ceil(1.25 * (cpuTdp + gpuTdp + stTdp + 30));
        const psuWatt = parseInt(psuOpt.getAttribute('data-watt'));

        if (psuWatt >= requiredWatt) {
            document.getElementById('rule-power').innerHTML = `<small class="text-success">✅ 3. Güç (${psuWatt}W ≥ ${requiredWatt}W): Başarılı</small>`;
        } else {
            document.getElementById('rule-power').innerHTML = `<small class="text-danger fw-bold">❌ 3. Yetersiz PSU (${psuWatt}W < Gerekli ${requiredWatt}W)</small>`;
            blockingErrors++;
        }

        // Kural 4: Storage M.2 slot sayısı <= Motherboard M.2 slot (Blocking error)
        const reqSlots = parseInt(stOpt.getAttribute('data-count'));
        const availSlots = parseInt(mbOpt.getAttribute('data-m2'));
        if (reqSlots <= availSlots) {
            document.getElementById('rule-storage').innerHTML = `<small class="text-success">✅ 4. Depolama Slotu (${reqSlots}/${availSlots} M.2): Başarılı</small>`;
        } else {
            document.getElementById('rule-storage').innerHTML = `<small class="text-danger fw-bold">❌ 4. Yetersiz M.2 Slotu (${reqSlots} > ${availSlots})</small>`;
            blockingErrors++;
        }

        // Kural 5: Case.supportedFormFactors contains Motherboard.formFactor (Warning - Engellemez ama uyarır)
        const supportedForms = caseOpt.getAttribute('data-forms').split(',');
        const mbForm = mbOpt.getAttribute('data-form');
        if (supportedForms.includes(mbForm)) {
            document.getElementById('rule-case').innerHTML = `<small class="text-success">✅ 5. Kasa Form Faktörü (${mbForm}): Başarılı</small>`;
        } else {
            document.getElementById('rule-case').innerHTML = `<small class="text-warning fw-bold">⚠️ 5. Uyarı: Kasa ${mbForm} anakartı desteklemiyor!</small>`;
            warnings++;
        }

        // Figure 3.2 Karar Mekanizması
        if (blockingErrors > 0) {
            statusAlert.className = 'alert alert-danger fw-bold mb-3';
            statusAlert.textContent = `❌ ${blockingErrors} adet engelleyici hata (Blocking Error) bulundu! Talep gönderilemez.`;
            submitBtn.disabled = true;
        } else if (warnings > 0) {
            statusAlert.className = 'alert alert-warning fw-bold mb-3';
            statusAlert.textContent = `⚠️ Engelleyici hata yok ancak ${warnings} uyarı mevcut. İsterseniz talebi gönderebilirsiniz.`;
            submitBtn.disabled = false;
        } else {
            statusAlert.className = 'alert alert-success fw-bold mb-3';
            statusAlert.textContent = '✅ Tüm kurallar doğrulandı! Talep oluşturulmaya hazır.';
            submitBtn.disabled = false;
        }
    });

    // Talebi Kaydetme (LocalStorage + Backend API Hazırlığı)
    document.getElementById('configuratorForm').addEventListener('submit', (e) => {
        e.preventDefault();
        const { totalPrice, qty } = calculateTotals();

        const newRequest = {
            id: "REQ-" + Math.floor(1000 + Math.random() * 9000),
            title: requestTitle.value,
            requester: "Mehmet Yılmaz",
            summary: `${qty}x (${cpuSelect.options[cpuSelect.selectedIndex].text.split('(')[0].trim()} + ${gpuSelect.options[gpuSelect.selectedIndex].text.split('(')[0].trim()})`,
            totalAmount: totalPrice,
            status: "IN_APPROVAL",
            currentStage: "1. IT Systems Lead Onayı",
            quotes: []
        };

        // Mevcut talepleri localStorage'a kaydet (Dashboard'da canlı görmek için)
        const existing = JSON.parse(localStorage.getItem('acquisitionRequests') || '[]');
        existing.unshift(newRequest);
        localStorage.setItem('acquisitionRequests', JSON.stringify(existing));

        /* Backend (Doğukan) API entegrasyonu hazır olduğunda açılacak blok:
        fetch('http://127.0.0.1:8000/api/requests', {
            method: 'POST',
            headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify(newRequest)
        });
        */

        alert(`${newRequest.id} numaralı talep başarıyla oluşturuldu! Onay Paneline yönlendiriliyorsunuz.`);
        window.location.href = '/dashboard';
    });
});