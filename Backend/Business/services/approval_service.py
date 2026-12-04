from typing import List, Dict, Any, Optional
from datetime import datetime


class ApprovalService:
    """
    Business logic for the multi-stage budget approval workflow.
    Designed to be decoupled from database models until DB schema is finalized.
    """

    # Budget thresholds (can be adjusted to fit company/institution policy)
    TIER_1_LIMIT = 1500.0
    TIER_2_LIMIT = 5000.0

    @classmethod
    def generate_approval_steps(cls, total_budget: float) -> List[Dict[str, Any]]:
        """
        Determines the required sequential approval chain based on total estimated cost.
        Step 1 starts as 'pending'; subsequent steps start as 'waiting'.
        """
        if total_budget <= 0:
            raise ValueError("Total budget must be greater than zero to initiate approval workflow.")

        required_roles = ["dept_manager"]

        if total_budget > cls.TIER_1_LIMIT:
            required_roles.append("finance_manager")

        if total_budget > cls.TIER_2_LIMIT:
            required_roles.append("director")

        steps: List[Dict[str, Any]] = []
        for index, role in enumerate(required_roles, start=1):
            steps.append({
                "step_order": index,
                "required_role": role,
                "status": "pending" if index == 1 else "waiting",
                "approver_id": None,
                "comment": None,
                "decided_at": None
            })

        return steps

    @staticmethod
    def process_approval(
        steps: List[Dict[str, Any]],
        approver_id: int,
        approver_role: str,
        approved: bool,
        comment: Optional[str] = None
    ) -> Dict[str, Any]:
        """
        Processes a decision on the currently active ('pending') approval step.
        Advances the workflow to the next step on approval, or terminates on rejection.
        """
        # Sort steps by order to ensure sequential processing
        ordered_steps = sorted(steps, key=lambda s: s["step_order"])

        # Find the active step currently waiting for decision
        active_step = next((s for s in ordered_steps if s["status"] == "pending"), None)

        if not active_step:
            raise ValueError("Workflow Error: There is no active approval step pending for this request.")

        # Role authorization check
        if active_step["required_role"] != approver_role:
            raise PermissionError(
                f"Authorization Error: Current step requires '{active_step['required_role']}' role, "
                f"but user has '{approver_role}' role."
            )

        # Record decision on the active step
        active_step["approver_id"] = approver_id
        active_step["comment"] = comment
        active_step["decided_at"] = datetime.utcnow()

        if not approved:
            active_step["status"] = "rejected"
            return {
                "request_status": "rejected",
                "steps": ordered_steps,
                "message": f"Request rejected at Step {active_step['step_order']} ({approver_role})."
            }

        # Step approved -> check if there is a next step
        active_step["status"] = "approved"
        next_step = next(
            (s for s in ordered_steps if s["step_order"] == active_step["step_order"] + 1),
            None
        )

        if next_step:
            next_step["status"] = "pending"
            return {
                "request_status": "pending_approval",
                "steps": ordered_steps,
                "message": (
                    f"Step {active_step['step_order']} approved. "
                    f"Request forwarded to Step {next_step['step_order']} ({next_step['required_role']})."
                )
            }

        # No remaining steps -> all stages approved
        return {
            "request_status": "approved",
            "steps": ordered_steps,
            "message": "Final approval granted. Acquisition request is fully approved."
        }
