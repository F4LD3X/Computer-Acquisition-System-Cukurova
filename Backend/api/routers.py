from fastapi import APIRouter, HTTPException
from pydantic import BaseModel, Field
from typing import List, Optional, Dict, Any
from Business.validators.compatibility_validator import CompatibilityValidator
from Business.services.approval_service import ApprovalService

router = APIRouter(prefix="/api/v1", tags=["Acquisition & Business Rules"])


# --- REQUEST / RESPONSE SCHEMAS FOR ENDPOINTS ---

class ComponentInput(BaseModel):
    type: str = Field(..., example="CPU", description="CPU, MOTHERBOARD, RAM, STORAGE, GPU, PSU")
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


# --- API ENDPOINTS ---

@router.post("/validate-compatibility", summary="Check Hardware Compatibility Rules")
def validate_hardware_compatibility(payload: CompatibilityCheckRequest):
    """
    Validates CPU-Motherboard socket, RAM generation/capacity,
    Storage interface (NVMe/SATA), and PSU wattage rules.
    """
    component_dicts = [comp.model_dump() for comp in payload.components]
    result = CompatibilityValidator.validate_build(component_dicts)
    return result


@router.post("/approval-workflow/preview", summary="Generate Multi-Stage Approval Chain by Budget")
def preview_approval_workflow(payload: ApprovalPlanRequest):
    """
    Generates required approval stages based on total estimated budget:
    - <= $1,500: dept_manager
    - <= $5,000: dept_manager -> finance_manager
    - > $5,000: dept_manager -> finance_manager -> director
    """
    try:
        steps = ApprovalService.generate_approval_steps(payload.total_budget)
        return {
            "total_budget": payload.total_budget,
            "total_stages": len(steps),
            "steps": steps
        }
    except ValueError as e:
        raise HTTPException(status_code=400, detail=str(e))


@router.post("/approval-workflow/process", summary="Process Active Approval Step")
def process_approval_step(payload: ProcessApprovalRequest):
    """
    Approves or rejects the currently active ('pending') step in the workflow.
    """
    try:
        step_dicts = [s.model_dump() for s in payload.steps]
        result = ApprovalService.process_approval(
            steps=step_dicts,
            approver_id=payload.approver_id,
            approver_role=payload.approver_role,
            approved=payload.approved,
            comment=payload.comment
        )
        return result
    except PermissionError as e:
        raise HTTPException(status_code=403, detail=str(e))
    except ValueError as e:
        raise HTTPException(status_code=400, detail=str(e))