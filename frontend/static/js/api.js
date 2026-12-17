// Backend (Doğukan) + veritabanı (Şükrü) API adresi
// Backend uvicorn ile 8000 portunda çalışıyor, frontend 5000 portunda
const API_URL = "http://127.0.0.1:8000/api";

// Giriş yapan kullanıcı (login.html'de kaydediliyor)
function getCurrentUser() {
    const data = localStorage.getItem('currentUser');
    return data ? JSON.parse(data) : null;
}

function logout() {
    localStorage.removeItem('currentUser');
    localStorage.removeItem('userRole');
    window.location.href = '/';
}

// Backend hata mesajını okunabilir hale getir
function errorText(data) {
    if (!data || !data.detail) return "Unknown error";
    if (typeof data.detail === 'string') return data.detail;
    return JSON.stringify(data.detail);
}

async function apiGet(path) {
    const res = await fetch(API_URL + path);
    const data = await res.json();
    if (!res.ok) throw new Error(errorText(data));
    return data;
}

async function apiPut(path, body) {
    const res = await fetch(API_URL + path, {
        method: 'PUT',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify(body || {})
    });
    const data = await res.json();
    if (!res.ok) throw new Error(errorText(data));
    return data;
}

async function apiPost(path, body) {
    const res = await fetch(API_URL + path, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify(body || {})
    });
    const data = await res.json();
    if (!res.ok) throw new Error(errorText(data));
    return data;
}
