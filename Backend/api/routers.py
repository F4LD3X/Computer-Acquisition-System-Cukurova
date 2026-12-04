from fastapi import APIRouter, HTTPException
from pydantic import BaseModel, Field
from typing import List, Optional, Dict, Any
from Business.validators.compatibility_validator import CompatibilityValidator
from Business.services.approval_service import ApprovalService

router = APIRouter(tags=["Acquisition & Business Rules"])

# Arkadaşının HTML'deki <option value="..."> değerleriyle birebir eşleşen katalog
MOCK_CATALOG: Dict[str, Dict[str, Any]] = {
    "cpu_1": {"type": "CPU", "name": "AMD Ryzen 7 7845HS", "socket_type": "AM5", "memory_type": "DDR5", "tdp_watt": 65, "price": 450.0},
    "cpu_2": {"type": "CPU", "name": "Intel Core i7-13700K", "socket_type": "LGA1700", "memory_type": "DDR5", "tdp_watt": 125, "price": 410.0},
    "mb_1": {"type": "MOTHERBOARD", "name": "MSI MAG B650 TOMAHAWK", "socket_type": "AM5", "memory_type": "DDR5", "max_memory_gb": 128, "storage_interface": "NVMe,SATA", "tdp_watt": 40, "price": 220.0},
    "mb_2": {"type": "MOTHERBOARD", "name": "ASUS TUF GAMING Z790", "socket_type": "LGA1700", "memory_type": "DDR5", "max_memory_gb": 128, "storage_interface": "NVMe,SATA", "tdp_watt": 50, "price": 260.0},
    "mb_3": {"type": "MOTHERBOARD", "name": "Gigabyte B450M S2H", "socket_type": "AM4", "memory_type": "DDR4", "max_memory_gb": 64, "storage_interface": "NVMe,SATA", "tdp_watt": 35, "price": 90.0},
    "ram_1": {"type": "RAM", "name": "Corsair Vengeance 32GB (2x16GB) DDR5 6000MHz", "memory_type": "DDR5", "memory_capacity_gb": 32, "tdp_watt": 10, "price": 130.0},
    "ram_2": {"type": "RAM", "name": "Kingston Fury Beast 16GB DDR4 3200MHz", "memory_type": "DDR4", "memory_capacity_gb": 16, "tdp_watt": 8, "price": 55.0},
    "psu_1": {"type": "PSU", "name": "Corsair RM850x 850W 80+ Gold", "tdp_watt": 850, "price": 150.0},
    "psu_2": {"type": "PSU", "name": "FSP Hydro 500W 80+ Bronze", "tdp_watt": 500, "price": 65.0},
}

SAVED_REQUESTS: List[Dict[str, Any]] = []


# Arkadaşının wizard.js dosyasındaki requestData formatıyla birebir aynı şema
class FrontendRequestPayload(BaseModel):
    cpu: str
    motherboard: str
    ram: str
    psu: str


class ComponentInput(BaseModel):
    type: str = Field(..., example="CPU")
    name: str = Field(..., example="Intel Core i7-13700K")
    socket_type: Optional[str] = Field(None, example="LGA1700")
    memory_type: Optional[str] = Field(None, example="DDR5")
    memory_capacity_gb: Optional[int] = Field(None, example=32)
    max_memory_gb: Optional[int] = Field(None, example=128)
    storage_interface: Optional[str] = Field(None, example="NVMe")
    tdp_watt: int = Field(0, example=125)
    quantity: int = Field(1, ge=1)


class CompatibilityCheckRequest(BaseModel):
    components: List[ComponentInput]


class ApprovalPlanRequest(BaseModel):
    total_budget: float = Field(..., gt=0, example=3200.0)


class ApprovalStepItem(BaseModel):
    step_order: int
    required_role: str
    status: str
    approver_id: Optional[int] = None
    comment: Optional[str] = None
    decided_at: Optional[Any] = None


class ProcessApprovalRequest(BaseModel):
    steps: List[ApprovalStepItem]
    approver_id: int = Field(..., example=101)
    approver_role: str = Field(..., example="dept_manager")
    approved: bool = Field(..., example=True)
    comment: Optional[str] = Field(None, example="Approved for Q4 engineering budget.")


# --- ARKADAŞININ FRONTEND'İNİN BEKLEDİĞİ UÇLAR ---

@router.post("/api/requests", summary="Create Request from Frontend (wizard.js format)")
def create_request_from_frontend(payload: FrontendRequestPayload):
    selected_ids = [payload.cpu, payload.motherboard, payload.ram, payload.psu]
    components = []
    total_cost = 0.0

    for cid in selected_ids:
        if cid not in MOCK_CATALOG:
            raise HTTPException(status_code=400, detail=f"Invalid component ID: {cid}")
        item = MOCK_CATALOG[cid].copy()
        item["quantity"] = 1
        components.append(item)
        total_cost += item["price"]

    # 1. Donanım Uyumluluk Kuralı Denetimi
    validation = CompatibilityValidator.validate_build(components)
    if not validation["is_valid"]:
        raise HTTPException(
            status_code=400,
            detail={
                "status": "error",
                "message": "Hardware compatibility check failed.",
                "errors": validation["errors"]
            }
        )

    # 2. Bütçe Onay İş Akışı Oluşturma
    approval_steps = ApprovalService.generate_approval_steps(total_cost)

    new_request = {
        "id": len(SAVED_REQUESTS) + 1,
        "cpu": payload.cpu,
        "motherboard": payload.motherboard,
        "ram": payload.ram,
        "psu": payload.psu,
        "components": [c["name"] for c in components],
        "total_estimated_cost": total_cost,
        "status": "pending_approval",
        "approval_steps": approval_steps
    }
    SAVED_REQUESTS.append(new_request)

    return {
        "status": "success",
        "message": "Request created and routed for budget approval.",
        "data": new_request
    }


@router.get("/api/requests", summary="Get All Requests")
def get_all_requests():
    return SAVED_REQUESTS


# --- MEVCUT V1 ENDPOINT'LERİ ---

@router.post("/api/v1/validate-compatibility", summary="Check Hardware Compatibility Rules")
def validate_hardware_compatibility(payload: CompatibilityCheckRequest):
    component_dicts = [comp.model_dump() for comp in payload.components]
    return CompatibilityValidator.validate_build(component_dicts)


@router.post("/api/v1/approval-workflow/preview", summary="Generate Multi-Stage Approval Chain by Budget")
def preview_approval_workflow(payload: ApprovalPlanRequest):
    try:
        steps = ApprovalService.generate_approval_steps(payload.total_budget)
        return {
            "total_budget": payload.total_budget,
            "total_stages": len(steps),
            "steps": steps
        }
    except ValueError as e:
        raise HTTPException(status_code=400, detail=str(e))


@router.post("/api/v1/approval-workflow/process", summary="Process Active Approval Step")
def process_approval_step(payload: ProcessApprovalRequest):
    try:
        step_dicts = [s.model_dump() for s in payload.steps]
        return ApprovalService.process_approval(
            steps=step_dicts,
            approver_id=payload.approver_id,
            approver_role=payload.approver_role,
            approved=payload.approved,
            comment=payload.comment
        )
    except PermissionError as e:
        raise HTTPException(status_code=403, detail=str(e))
    except ValueError as e:
        raise HTTPException(status_code=400, detail=str(e))