from typing import List, Dict, Any

class CompatibilityValidator:
    """
    Business rules engine to validate compatibility among hardware components
    (CPU, Motherboard, RAM, Storage, PSU).
    """

    @staticmethod
    def validate_build(components: List[Dict[str, Any]]) -> Dict[str, Any]:
        """
        Expected component dict format:
        [
            {"type": "CPU", "name": "i7-13700K", "socket_type": "LGA1700", "memory_type": "DDR5", "tdp_watt": 125, "quantity": 1},
            {"type": "MOTHERBOARD", "name": "Z790", "socket_type": "LGA1700", "memory_type": "DDR5", "max_memory_gb": 128, "storage_interface": "NVMe", "tdp_watt": 50, "quantity": 1},
            ...
        ]
        """
        errors: List[str] = []

        # Group components by type
        cpus = [c for c in components if c.get("type") == "CPU"]
        motherboards = [c for c in components if c.get("type") == "MOTHERBOARD"]
        rams = [c for c in components if c.get("type") == "RAM"]
        storages = [c for c in components if c.get("type") == "STORAGE"]
        psus = [c for c in components if c.get("type") == "PSU"]

        # 1. Core Component Count Checks
        if len(cpus) > 1 or (cpus and cpus[0].get("quantity", 1) > 1):
            errors.append("Component Limit Exceeded: A system configuration can contain at most 1 CPU.")
        
        if len(motherboards) > 1 or (motherboards and motherboards[0].get("quantity", 1) > 1):
            errors.append("Component Limit Exceeded: A system configuration can contain at most 1 Motherboard.")

        cpu = cpus[0] if cpus else None
        mb = motherboards[0] if motherboards else None

        # 2. CPU and Motherboard Socket Compatibility
        if cpu and mb:
            if cpu.get("socket_type") != mb.get("socket_type"):
                errors.append(
                    f"Socket Mismatch: Selected CPU ({cpu.get('name')} - {cpu.get('socket_type')}) "
                    f"is incompatible with Motherboard ({mb.get('name')} - {mb.get('socket_type')})."
                )

        # 3. RAM Generation (DDR4 / DDR5) and Capacity Compatibility
        if rams:
            ram_types = set(r.get("memory_type") for r in rams if r.get("memory_type"))
            if len(ram_types) > 1:
                errors.append("Memory Generation Conflict: Mixed RAM generations (e.g., DDR4 and DDR5) cannot be used together.")

            selected_ram_type = next(iter(ram_types), None)

            if mb and selected_ram_type and mb.get("memory_type"):
                if selected_ram_type != mb.get("memory_type"):
                    errors.append(
                        f"Motherboard-RAM Mismatch: Motherboard supports {mb.get('memory_type')}, "
                        f"but {selected_ram_type} RAM was selected."
                    )

            if cpu and selected_ram_type and cpu.get("memory_type"):
                if selected_ram_type != cpu.get("memory_type"):
                    errors.append(
                        f"CPU-RAM Mismatch: CPU supports {cpu.get('memory_type')}, "
                        f"but {selected_ram_type} RAM was selected."
                    )

            # Maximum RAM Capacity Check
            if mb and mb.get("max_memory_gb"):
                total_ram_gb = sum((r.get("memory_capacity_gb", 0) * r.get("quantity", 1)) for r in rams)
                if total_ram_gb > mb["max_memory_gb"]:
                    errors.append(
                        f"Memory Capacity Exceeded: Total RAM ({total_ram_gb} GB) exceeds "
                        f"Motherboard maximum supported capacity ({mb['max_memory_gb']} GB)."
                    )

        # 4. Storage Interface Compatibility (NVMe / SATA)
        if mb and storages and mb.get("storage_interface"):
            supported_interfaces = [i.strip().upper() for i in mb["storage_interface"].split(",")]
            for st in storages:
                st_interface = (st.get("storage_interface") or "").upper()
                if st_interface and st_interface not in supported_interfaces:
                    errors.append(
                        f"Storage Interface Mismatch: {st.get('name')} ({st_interface}) is not supported by "
                        f"Motherboard interfaces ({mb['storage_interface']})."
                    )

        # 5. Power Supply (PSU) Wattage Sufficiency Check (with 20% headroom)
        if psus:
            total_psu_watt = sum((p.get("tdp_watt", 0) * p.get("quantity", 1)) for p in psus)
            system_watt = sum(
                (c.get("tdp_watt", 0) * c.get("quantity", 1)) 
                for c in components if c.get("type") != "PSU"
            )
            recommended_watt = int(system_watt * 1.2)
            if total_psu_watt < recommended_watt:
                errors.append(
                    f"Insufficient Power Supply: System requires at least {recommended_watt}W "
                    f"for safe operation (Selected PSU: {total_psu_watt}W)."
                )

        return {
            "is_valid": len(errors) == 0,
            "errors": errors
        }