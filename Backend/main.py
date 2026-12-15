from fastapi import FastAPI
from fastapi.middleware.cors import CORSMiddleware
from Core.config import settings
from api.routers import router as api_router

app = FastAPI(
    title=settings.PROJECT_NAME,
    description="Backend API for Computer & Hardware Acquisition System with Compatibility Rules and Multi-Stage Budget Approval Workflow",
    version="1.0.0"
)

# Frontend (React/Vue/Angular) bağlantısı için CORS izni
app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],  # Geliştirme aşamasında tüm frontend portlarına izin verir
    allow_credentials=True,
    allow_methods=["*"],
    allow_headers=["*"],
)


from api.routers_db import router as db_router
app.include_router(db_router)
app.include_router(api_router)


@app.get("/", tags=["Health Check"])
def root():
    return {
        "status": "running",
        "project": settings.PROJECT_NAME,
        "docs_url": "/docs"
    }