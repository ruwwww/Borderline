"""Building Forge: Standalone Python + Blender 5.1 procedural building generator.

Exports semantic Building IR JSON (`*_plan.json` / `*.ir.json`), Godot-ready PBR
glTF 2.0 shell & fit-out meshes (`*_shell.glb`, `*_fitout.glb`) with `-colonly`
colliders, and optional editable `.blend` files.
"""

from .schema import (
    SCHEMA_VERSION,
    DEFAULT_MATERIALS,
    KIT_SPECS,
    PRESET_DEFAULTS,
    normalize_balcony_access,
    normalize_room_density,
    normalize_window_density,
    preset_spec,
    validate_ir_schema,
)
from .solver import solve_building, solve_cnf, compute_stair_metrics
from .validator import validate_ir, validate_balconies, validate_windows, patch_ir

__all__ = [
    "SCHEMA_VERSION",
    "DEFAULT_MATERIALS",
    "KIT_SPECS",
    "PRESET_DEFAULTS",
    "normalize_balcony_access",
    "normalize_room_density",
    "normalize_window_density",
    "preset_spec",
    "validate_ir_schema",
    "solve_building",
    "solve_cnf",
    "compute_stair_metrics",
    "validate_ir",
    "validate_balconies",
    "validate_windows",
    "patch_ir",
]
