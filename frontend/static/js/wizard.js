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

    // reddedilen talep düzeltiliyorsa adresde ?from=4 gibi eski talebin numarası var
    const revisionOf = new URLSearchParams(window.location.search).get('from');

    // Katalog artık veritabanından geliyor (GET /api/components)
    // yönetim sayfasında eklenen / pasife alınan parça burada hemen görünür
    const selectByCategory = {
        CPU: cpuSelect, MOTHERBOARD: mbSelect, RAM: ramSelect, GPU: gpuSelect,
        STORAGE: storageSelect, CASE: caseSelect, PSU: psuSelect
    };

    // seçenekte görünen kısa özellik bilgisi
    function specText(c) {
        const s = c.specs || {};
        if (c.category === 'CPU') return `Socket: ${s.socket_type} | TDP: ${s.tdp_watt}W`;
        if (c.category === 'MOTHERBOARD') return `${s.socket_type} | ${s.memory_type} | Max ${s.max_memory_gb}GB | ${s.form_factor} | ${s.m2_slots}x M.2`;
        if (c.category === 'GPU') return `TDP: ${s.tdp_watt}W`;
        if (c.category === 'STORAGE') return `${s.storage_interface}${s.m2_count ? ' | ' + s.m2_count + ' M.2 slots' : ''}`;
        if (c.category === 'CASE') return (s.supported_form_factors || []).join(' / ');
        return '';
    }

    async function loadCatalog() {
        const components = await apiGet('/components');
        components.forEach(c => {
            const sel = selectByCategory[c.category];
            if (!sel) return;
            const opt = document.createElement('option');
            opt.value = c.code;
            opt.setAttribute('data-price', c.price);
            if (c.specs && c.specs.socket_type) opt.setAttribute('data-socket', c.specs.socket_type);
            const info = specText(c);
            opt.textContent = `${c.name}${info ? ' (' + info + ')' : ''} - ${c.price.toLocaleString('en-US')} ₺`;
            sel.appendChild(opt);
        });
    }

    // reddedilen talebin parçalarını ve red sebebini getirip formu doldurur
    async function loadRevision() {
        const old = await apiGet(`/requests/${revisionOf}/parts`);
        const info = document.getElementById('revisionInfo');
        info.innerHTML = `<b>REQ-${old.request_id} was rejected</b> - ${old.reject_note || 'no reason given'}<br>`
            + 'Correct the parts and check the rules again. Sending creates a new request; the old request stays rejected.';
        info.classList.remove('d-none');
        requestTitle.value = old.title;
        quantityInput.value = old.quantity;
        cpuSelect.value = old.parts.cpu || '';
        cpuSelect.dispatchEvent(new Event('change'));
        mbSelect.value = old.parts.motherboard || '';
        ramSelect.value = old.parts.ram || '';
        gpuSelect.value = old.parts.gpu || '';
        storageSelect.value = old.parts.storage || '';
        caseSelect.value = old.parts.case || '';
        psuSelect.value = old.parts.psu || '';
        updateBudgetSummary();
        submitBtn.textContent = 'Send Corrected Request';
    }

    // CPU değiştiğinde uyumlu anakartları filtrele
    cpuSelect.addEventListener('change', (e) => {
        const selectedOption = e.target.options[e.target.selectedIndex];
        const requiredSocket = selectedOption.getAttribute('data-socket');

        mbSelect.disabled = !requiredSocket;
        mbSelect.value = "";

        Array.from(mbSelect.options).forEach(option => {
            if (option.value === "") {
                option.text = requiredSocket ? `Select an ${requiredSocket} motherboard...` : "Select a processor first...";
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
        unitPriceText.textContent = `${unitPrice.toLocaleString('en-US')} ₺`;
        totalPriceText.textContent = `${totalPrice.toLocaleString('en-US')} ₺`;

        // Rapor Table 3.1 Onay Kademeleri
        let route = "1. IT Lead → 2. Dept. Manager";
        if (totalPrice >= 1000000) {
            route += " → 3. Finance Director → 4. General Manager";
        } else if (totalPrice >= 250000) {
            route += " → 3. Finance Director";
        }
        approvalRouteHint.textContent = `Approval Route: ${route}`;
    }

    function resetStatus() {
        submitBtn.disabled = true;
        statusAlert.className = 'alert alert-secondary mb-3';
        statusAlert.textContent = 'The selection changed. Please check the rules again.';
        document.getElementById('rule-socket').innerHTML = '<small>🔄 1. CPU - Motherboard Socket: Waiting</small>';
        document.getElementById('rule-ram').innerHTML = '<small>🔄 2. RAM Type & Capacity: Waiting</small>';
        document.getElementById('rule-power').innerHTML = '<small>🔄 3. PSU Power Formula: Waiting</small>';
        document.getElementById('rule-storage').innerHTML = '<small>🔄 4. Storage Slots: Waiting</small>';
        document.getElementById('rule-case').innerHTML = '<small>🔄 5. Case Form Factor (Warning): Waiting</small>';
        document.getElementById('rule-other').classList.add('d-none');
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
        'rule-socket': '1. CPU - Motherboard Socket',
        'rule-ram': '2. RAM Type & Capacity',
        'rule-power': '3. PSU Power Formula',
        'rule-storage': '4. Storage Slots',
        'rule-case': '5. Case Form Factor',
        'rule-other': '6. Other Rules'
    };

    // Uyumluluk kontrolü artık backend'de yapılıyor (veritabanındaki check_parts fonksiyonu)
    checkRulesBtn.addEventListener('click', async () => {
        const parts = selectedParts();
        if (Object.values(parts).some(v => !v)) {
            alert("Please select a part from every hardware category.");
            return;
        }

        let result;
        try {
            result = await apiPost('/requests/check', parts);
        } catch (err) {
            statusAlert.className = 'alert alert-danger fw-bold mb-3';
            statusAlert.textContent = 'Backend error: ' + err.message;
            return;
        }

        // ihlal edilen kuralları satırlara göre grupla
        // yönetim sayfasından eklenen yeni kurallar "Diğer Kurallar" satırında gösterilir
        const problems = {};
        result.rules.forEach(r => {
            const id = ruleRows[r.rule_name] || 'rule-other';
            if (!problems[id]) problems[id] = [];
            problems[id].push(r);
        });

        document.getElementById('rule-other').classList.toggle('d-none', !problems['rule-other']);
        Object.keys(ruleTitles).forEach(id => {
            const el = document.getElementById(id);
            const list = problems[id];
            if (!list) {
                el.innerHTML = `<small class="text-success">✅ ${ruleTitles[id]}: Passed</small>`;
            } else if (list.some(r => r.severity === 'BLOCKING')) {
                el.innerHTML = `<small class="text-danger fw-bold">❌ ${ruleTitles[id]}: ${list.map(r => r.message).join(' ')}</small>`;
            } else {
                el.innerHTML = `<small class="text-warning fw-bold">⚠️ ${ruleTitles[id]}: ${list.map(r => r.message).join(' ')}</small>`;
            }
        });

        // Figure 3.2 Karar Mekanizması
        if (result.errors.length > 0) {
            statusAlert.className = 'alert alert-danger fw-bold mb-3';
            statusAlert.textContent = `❌ ${result.errors.length} blocking error(s) found! The request cannot be submitted.`;
            submitBtn.disabled = true;
        } else if (result.warnings.length > 0) {
            statusAlert.className = 'alert alert-warning fw-bold mb-3';
            statusAlert.textContent = `⚠️ No blocking errors, but ${result.warnings.length} warning(s). You can still submit the request.`;
            submitBtn.disabled = false;
        } else {
            statusAlert.className = 'alert alert-success fw-bold mb-3';
            statusAlert.textContent = '✅ All rules passed! The request is ready to be created.';
            submitBtn.disabled = false;
        }
    });

    // Talebi veritabanına kaydet (POST /api/requests)
    // talep önce tedarikçi tekliflerine çıkar, teklif seçilince Satın Alma onaya gönderir
    document.getElementById('configuratorForm').addEventListener('submit', async (e) => {
        e.preventDefault();
        const user = getCurrentUser();

        const body = selectedParts();
        body.requester_id = user.user_id;
        body.title = requestTitle.value;
        body.quantity = parseInt(quantityInput.value) || 1;
        if (revisionOf) body.revision_of = parseInt(revisionOf);

        submitBtn.disabled = true;
        try {
            const res = await apiPost('/requests', body);
            const total = res.data.total_amount.toLocaleString('en-US');
            const extra = revisionOf ? ` (corrected version of REQ-${revisionOf})` : '';
            alert(`Request REQ-${res.data.request_id}${extra} was created (estimated ${total} ₺). It will be sent to approval after procurement collects the supplier quotes.`);
            window.location.href = '/dashboard';
        } catch (err) {
            // örn. bütçe yetersiz, uyumluluk hatası (veritabanı trigger mesajı)
            statusAlert.className = 'alert alert-danger fw-bold mb-3';
            statusAlert.textContent = 'The request could not be saved: ' + err.message;
            submitBtn.disabled = false;
        }
    });

    // önce katalog yüklenir, düzeltme ise sonra form doldurulur
    loadCatalog()
        .then(() => { if (revisionOf) return loadRevision(); })
        .catch(err => {
            statusAlert.className = 'alert alert-danger fw-bold mb-3';
            statusAlert.textContent = 'The catalogue could not be loaded: ' + err.message;
        });
});
