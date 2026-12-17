from pathlib import Path
from fastapi import FastAPI, Request # pyright: ignore[reportMissingImports]
from fastapi.responses import HTMLResponse # type: ignore
from fastapi.staticfiles import StaticFiles # type: ignore
from fastapi.templating import Jinja2Templates # type: ignore
import uvicorn # type: ignore

BASE_DIR = Path(__file__).resolve().parent

app = FastAPI(title="ÇÜ Computer Acquisition System - UI")

# Statik dosyaları (CSS, JS, Assets) bağlama
app.mount("/static", StaticFiles(directory=BASE_DIR / "static"), name="static")

# HTML şablon klasörünü bağlama
templates = Jinja2Templates(directory=BASE_DIR / "templates")


@app.get("/", response_class=HTMLResponse)
async def login_page(request: Request):
    return templates.TemplateResponse(request=request, name="login.html")


@app.get("/dashboard", response_class=HTMLResponse)
async def dashboard_page(request: Request):
    return templates.TemplateResponse(request=request, name="dashboard.html")


@app.get("/configurator", response_class=HTMLResponse)
async def configurator_page(request: Request):
    return templates.TemplateResponse(request=request, name="configurator.html")


# tedarikçi firmalar: kayıt sayfası ve teklif portalı
@app.get("/supplier-register", response_class=HTMLResponse)
async def supplier_register_page(request: Request):
    return templates.TemplateResponse(request=request, name="firma_kayit.html")


@app.get("/supplier-portal", response_class=HTMLResponse)
async def supplier_portal_page(request: Request):
    return templates.TemplateResponse(request=request, name="tedarikci.html")


# sistem yöneticisi: parça kataloğu, uyumluluk kuralları ve ayarlar
@app.get("/admin", response_class=HTMLResponse)
async def admin_page(request: Request):
    return templates.TemplateResponse(request=request, name="yonetim.html")


if __name__ == "__main__":
    uvicorn.run("app_ui:app", host="127.0.0.1", port=5000, reload=True, app_dir=str(BASE_DIR))