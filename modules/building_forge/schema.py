"""Schema definitions, presets, and Cambodia x Thailand kit specs for Building Forge.

All coordinates are in local metric space (metres):
- +X: right
- +Y: up (floor 0 at y=0, floor f at y = f * story_height)
- +Z: front (main entrance faces +Z)
- Rect dicts use {"x": min_x, "z": min_z, "w": width_x, "d": depth_z}.
"""

from __future__ import annotations

import copy
import json
from pathlib import Path
from typing import Any

SCHEMA_VERSION = "1.0"

# Architectural constants (ported from Borderline's verified SAT solver)
WALL_THICKNESS = 0.22
PARTITION_THICKNESS = 0.16
SLAB_THICKNESS = 0.18
DOOR_HEIGHT = 2.45
MIN_HEADROOM = 2.05
MIN_STAIR_WIDTH = 1.10
MIN_LANDING_DEPTH = 1.10
MIN_RISER = 0.145
MAX_RISER = 0.195
MIN_TREAD = 0.25
BLONDEL_MIN = 0.57
BLONDEL_MAX = 0.67

DEFAULT_MATERIALS: dict[str, dict[str, Any]] = {
    "exterior": {"color": "#dfd2b4", "roughness": 0.86, "metallic": 0.0},
    "roof": {"color": "#9c4f3b", "roughness": 0.78, "metallic": 0.05},
    "trim": {"color": "#ebe3d0", "roughness": 0.75, "metallic": 0.0},
    "plinth": {"color": "#9e9684", "roughness": 0.92, "metallic": 0.0},
    "veranda": {"color": "#a89f8c", "roughness": 0.90, "metallic": 0.0},
    "floor": {"color": "#c9bfa8", "roughness": 0.82, "metallic": 0.0},
    "slab": {"color": "#b5ad98", "roughness": 0.88, "metallic": 0.0},
    "interior_wall": {"color": "#ebe4d4", "roughness": 0.85, "metallic": 0.0},
    "stair": {"color": "#9ea69c", "roughness": 0.84, "metallic": 0.0},
    "railing": {"color": "#455450", "roughness": 0.42, "metallic": 0.65},
    "wood_frame": {"color": "#6b4f3a", "roughness": 0.68, "metallic": 0.0},
    "glass": {"color": "#7aa8b0", "alpha": 0.38, "roughness": 0.12, "metallic": 0.1},
    "light_fixture": {"color": "#f8f1d4", "roughness": 0.35, "metallic": 0.0, "emission_strength": 1.2},
    # Per-room floor finishes (inspired by hotel-studio, office-floor-studio, apartment-studio)
    "floor_corridor": {"color": "#e2d7be", "roughness": 0.76, "metallic": 0.0},
    "floor_lobby": {"color": "#e6d8bb", "roughness": 0.72, "metallic": 0.0},
    "floor_guest_honey": {"color": "#e5c798", "roughness": 0.78, "metallic": 0.0},
    "floor_guest_sage": {"color": "#c7d3b4", "roughness": 0.85, "metallic": 0.0},
    "floor_guest_lavender": {"color": "#cbc2d4", "roughness": 0.85, "metallic": 0.0},
    "floor_bath": {"color": "#d5e0d9", "roughness": 0.58, "metallic": 0.0},
    "floor_office": {"color": "#cfd9d4", "roughness": 0.80, "metallic": 0.0},
    "floor_meeting": {"color": "#d8cbb2", "roughness": 0.74, "metallic": 0.0},
    "floor_retail": {"color": "#d7c8ae", "roughness": 0.82, "metallic": 0.0},
    "floor_service": {"color": "#c2c6bc", "roughness": 0.88, "metallic": 0.0},
    # Rich low-poly interior furniture palette
    "furn_linen": {"color": "#f3ecda", "roughness": 0.90, "metallic": 0.0},
    "furn_pillow": {"color": "#fdf9ef", "roughness": 0.92, "metallic": 0.0},
    "furn_headboard": {"color": "#ba9b75", "roughness": 0.68, "metallic": 0.0},
    "furn_wood": {"color": "#9f7b5b", "roughness": 0.66, "metallic": 0.0},
    "furn_wood_light": {"color": "#d6be98", "roughness": 0.64, "metallic": 0.0},
    "furn_sofa": {"color": "#758d7f", "roughness": 0.86, "metallic": 0.0},
    "furn_chair": {"color": "#4d6d6e", "roughness": 0.78, "metallic": 0.0},
    "furn_ceramic": {"color": "#f7f5ec", "roughness": 0.25, "metallic": 0.0},
    "furn_tub": {"color": "#aed0cd", "roughness": 0.22, "metallic": 0.05},
    "furn_vanity": {"color": "#d0c5ad", "roughness": 0.65, "metallic": 0.0},
    "furn_crate": {"color": "#b58c5a", "roughness": 0.84, "metallic": 0.0},
    "furn_monitor": {"color": "#36444a", "roughness": 0.35, "metallic": 0.45},
}

BALCONY_ACCESS_MODES: tuple[str, ...] = ("sliding_door", "hinged_door", "window", "none")
DEFAULT_BALCONY_RAILING_HEIGHT = 1.02

DEFAULT_BALCONY_ACCESS_BY_STYLE: dict[str, str] = {
    "hotel": "sliding_door",
    "apartment": "sliding_door",
    "shophouse": "hinged_door",
    "shophouse_single": "hinged_door",
    "office": "none",
    "civic": "none",
}

PRESET_DEFAULTS: dict[str, dict[str, Any]] = {
    "office": {
        "style": "office",
        "commerce_fitout": True,
        "label": "Commercial Office",
        "front_label": "Lobby & Reception",
        "back_label": "Open Office",
        "size": [20.0, 18.0],
        "stories": 3,
        "story_height": 3.40,
        "entrance_width": 1.92,
        "passage_width": 2.0,
        "veranda_depth": 2.0,
        "balcony_depth": 0.0,
        "balcony_access": "none",
        "balcony_railing_height": DEFAULT_BALCONY_RAILING_HEIGHT,
        "roof_style": "flat",
        "include_stairs": True,
        "seed": 101,
        "materials": {
            "exterior": {"color": "#c5baa5"},
            "roof": {"color": "#4c5b58"},
            "trim": {"color": "#e3dccb"},
        },
    },
    "hotel": {
        "style": "hotel",
        "label": "Boutique Hotel",
        "front_label": "Hotel Lobby",
        "back_label": "Lounge & Service",
        "size": [22.0, 16.0],
        "stories": 3,
        "story_height": 3.20,
        "entrance_width": 1.92,
        "passage_width": 2.0,
        "veranda_depth": 2.0,
        "balcony_depth": 1.15,
        "balcony_access": "sliding_door",
        "balcony_railing_height": DEFAULT_BALCONY_RAILING_HEIGHT,
        "roof_style": "hip_sea",
        "include_stairs": True,
        "seed": 202,
        "materials": {
            "exterior": {"color": "#dec88e"},
            "roof": {"color": "#9c4f3b"},
            "trim": {"color": "#efe6d2"},
        },
    },
    "apartment": {
        "style": "apartment",
        "label": "Apartment Block",
        "front_label": "Entry Hall",
        "back_label": "Courtyard Hall",
        "size": [18.0, 15.0],
        "stories": 3,
        "story_height": 3.10,
        "entrance_width": 1.24,
        "passage_width": 1.8,
        "veranda_depth": 1.6,
        "balcony_depth": 1.20,
        "balcony_access": "sliding_door",
        "balcony_railing_height": DEFAULT_BALCONY_RAILING_HEIGHT,
        "roof_style": "flat",
        "include_stairs": True,
        "seed": 303,
        "materials": {
            "exterior": {"color": "#b4c2b1"},
            "roof": {"color": "#3e5c58"},
            "trim": {"color": "#e2ddd0"},
        },
    },
    "shophouse": {
        "style": "shophouse",
        "commerce_fitout": True,
        "label": "Shophouse",
        "front_label": "Shopfront",
        "back_label": "Back hall",
        "size": [8.4, 14.0],
        "stories": 2,
        "story_height": 3.40,
        "entrance_width": 1.84,
        "passage_width": 1.8,
        "veranda_depth": 2.0,
        "balcony_depth": 1.05,
        "balcony_access": "hinged_door",
        "balcony_railing_height": DEFAULT_BALCONY_RAILING_HEIGHT,
        "roof_style": "gable_sea",
        "include_stairs": True,
        "seed": 404,
        "materials": {
            "exterior": {"color": "#e2d4b7"},
            "roof": {"color": "#9c4f3b"},
            "trim": {"color": "#efe7d5"},
        },
    },
    "shophouse_single": {
        "style": "shophouse_single",
        "label": "Narrow Shophouse",
        "front_label": "Shopfront",
        "back_label": "Kitchen & stair",
        "size": [4.5, 14.0],
        "stories": 3,
        "story_height": 3.30,
        "entrance_width": 1.8,
        "passage_width": 1.4,
        "veranda_depth": 1.8,
        "balcony_depth": 0.95,
        "balcony_access": "hinged_door",
        "balcony_railing_height": DEFAULT_BALCONY_RAILING_HEIGHT,
        "roof_style": "gable_sea",
        "include_stairs": True,
        "seed": 505,
        "materials": {
            "exterior": {"color": "#d5ab74"},
            "roof": {"color": "#3e5c58"},
            "trim": {"color": "#ece4d2"},
        },
    },
    "civic": {
        "style": "civic",
        "label": "Civic Hall",
        "front_label": "Public Lobby",
        "back_label": "Archive",
        "size": [16.0, 13.0],
        "stories": 2,
        "story_height": 3.20,
        "entrance_width": 2.4,
        "passage_width": 2.0,
        "veranda_depth": 1.6,
        "balcony_depth": 0.0,
        "balcony_access": "none",
        "balcony_railing_height": DEFAULT_BALCONY_RAILING_HEIGHT,
        "roof_style": "hip_sea",
        "include_stairs": True,
        "seed": 606,
        "materials": {
            "exterior": {"color": "#dfd2b4"},
            "roof": {"color": "#9c4f3b"},
            "trim": {"color": "#f0e8d6"},
        },
    },
}

# Standard Cambodia x Thailand regional architectural kit
KIT_SPECS: list[dict[str, Any]] = [
    {
        "id": "civic_office",
        "style": "civic",
        "label": "Records Office",
        "front_label": "Reception",
        "back_label": "Archive",
        "size": [28.0, 20.0],
        "stories": 2,
        "story_height": 3.40,
        "entrance_width": 2.6,
        "passage_width": 2.0,
        "veranda_depth": 1.8,
        "balcony_depth": 0.0,
        "balcony_access": "none",
        "balcony_railing_height": DEFAULT_BALCONY_RAILING_HEIGHT,
        "roof_style": "hip_sea",
        "include_stairs": True,
        "seed": 11,
        "save_blend": True,
        "materials": {
            "exterior": {"color": "#dfd2b4"},
            "roof": {"color": "#9c4f3b"},
            "trim": {"color": "#f0e8d6"},
        },
    },
    {
        "id": "civic_grocer",
        "style": "shophouse",
        "commerce_fitout": False,
        "label": "Civic Grocer",
        "front_label": "Shop floor",
        "back_label": "Stockroom",
        "size": [22.0, 20.0],
        "stories": 2,
        "story_height": 3.40,
        "entrance_width": 2.6,
        "passage_width": 2.0,
        "veranda_depth": 2.0,
        "balcony_depth": 0.0,
        "balcony_access": "none",
        "balcony_railing_height": DEFAULT_BALCONY_RAILING_HEIGHT,
        "roof_style": "gable_sea",
        "include_stairs": True,
        "seed": 22,
        "save_blend": False,
        "materials": {
            "exterior": {"color": "#b4c2b1"},
            "roof": {"color": "#3e5c58"},
            "trim": {"color": "#e5e0d2"},
        },
    },
    {
        "id": "shophouse",
        "style": "shophouse",
        "label": "Shophouse",
        "front_label": "Shopfront",
        "back_label": "Back hall",
        "size": [8.4, 14.0],
        "stories": 2,
        "story_height": 3.40,
        "entrance_width": 1.84,
        "passage_width": 1.8,
        "veranda_depth": 2.0,
        "balcony_depth": 1.05,
        "balcony_access": "hinged_door",
        "balcony_railing_height": DEFAULT_BALCONY_RAILING_HEIGHT,
        "roof_style": "gable_sea",
        "include_stairs": True,
        "seed": 33,
        "save_blend": True,
        "materials": {
            "exterior": {"color": "#e2d4b7"},
            "roof": {"color": "#9c4f3b"},
            "trim": {"color": "#efe7d5"},
        },
    },
    {
        "id": "shophouse_single",
        "style": "shophouse_single",
        "label": "Narrow Shophouse",
        "front_label": "Shopfront",
        "back_label": "Kitchen & stair",
        "size": [4.5, 14.0],
        "stories": 3,
        "story_height": 3.30,
        "entrance_width": 1.8,
        "passage_width": 1.4,
        "veranda_depth": 1.8,
        "balcony_depth": 0.95,
        "balcony_access": "hinged_door",
        "balcony_railing_height": DEFAULT_BALCONY_RAILING_HEIGHT,
        "roof_style": "gable_sea",
        "include_stairs": True,
        "seed": 44,
        "save_blend": False,
        "materials": {
            "exterior": {"color": "#d5ab74"},
            "roof": {"color": "#3e5c58"},
            "trim": {"color": "#ece4d2"},
        },
    },
    {
        "id": "office",
        "style": "office",
        "label": "Commercial Office",
        "front_label": "Lobby & Reception",
        "back_label": "Open Office",
        "size": [20.0, 18.0],
        "stories": 3,
        "story_height": 3.40,
        "entrance_width": 1.92,
        "passage_width": 2.0,
        "veranda_depth": 2.0,
        "balcony_depth": 0.0,
        "balcony_access": "none",
        "balcony_railing_height": DEFAULT_BALCONY_RAILING_HEIGHT,
        "roof_style": "flat",
        "include_stairs": True,
        "seed": 55,
        "save_blend": False,
        "materials": {
            "exterior": {"color": "#c5baa5"},
            "roof": {"color": "#4c5b58"},
            "trim": {"color": "#e3dccb"},
        },
    },
    {
        "id": "hotel",
        "style": "hotel",
        "label": "Boutique Hotel",
        "front_label": "Hotel Lobby",
        "back_label": "Lounge & Service",
        "size": [22.0, 16.0],
        "stories": 3,
        "story_height": 3.20,
        "entrance_width": 1.92,
        "locked_entrance": "center",
        "passage_width": 2.0,
        "veranda_depth": 2.0,
        "balcony_depth": 1.15,
        "balcony_access": "sliding_door",
        "balcony_railing_height": DEFAULT_BALCONY_RAILING_HEIGHT,
        "roof_style": "hip_sea",
        "include_stairs": True,
        "seed": 66,
        "save_blend": True,
        "materials": {
            "exterior": {"color": "#dec88e"},
            "roof": {"color": "#9c4f3b"},
            "trim": {"color": "#efe6d2"},
        },
    },
    {
        "id": "apartment",
        "style": "apartment",
        "label": "Apartment Block",
        "front_label": "Entry Hall",
        "back_label": "Courtyard Hall",
        "size": [18.0, 15.0],
        "stories": 3,
        "story_height": 3.10,
        "entrance_width": 1.24,
        "passage_width": 1.8,
        "veranda_depth": 1.6,
        "balcony_depth": 1.20,
        "balcony_access": "sliding_door",
        "balcony_railing_height": DEFAULT_BALCONY_RAILING_HEIGHT,
        "roof_style": "flat",
        "include_stairs": True,
        "seed": 77,
        "save_blend": False,
        "materials": {
            "exterior": {"color": "#b4c2b1"},
            "roof": {"color": "#3e5c58"},
            "trim": {"color": "#e2ddd0"},
        },
    },
]


def merge_materials(overrides: dict[str, Any] | None = None) -> dict[str, dict[str, Any]]:
    """Deep-merge material overrides into DEFAULT_MATERIALS."""
    mats = copy.deepcopy(DEFAULT_MATERIALS)
    if not overrides:
        return mats
    for key, val in overrides.items():
        if isinstance(val, str):
            mats.setdefault(key, {"roughness": 0.85, "metallic": 0.0})["color"] = val
        elif isinstance(val, dict):
            mats.setdefault(key, {"color": "#cccccc", "roughness": 0.85, "metallic": 0.0}).update(val)
    return mats


ROOM_DENSITY_PRESETS: dict[str, float] = {
    "low": 0.7,
    "medium": 1.0,
    "high": 1.35,
}


def normalize_room_density(value: Any) -> float:
    """Normalize room_density ('low'|'medium'|'high' or float 0.5..1.5, default 1.0)."""
    if value is None:
        return 1.0
    if isinstance(value, str):
        low = value.strip().lower()
        if low in ROOM_DENSITY_PRESETS:
            return ROOM_DENSITY_PRESETS[low]
        value = float(low)
    return max(0.5, min(1.5, float(value)))


def normalize_window_density(value: Any) -> float:
    """Normalize window_density (float 0.35..2.0, default 1.0)."""
    if value is None:
        return 1.0
    return max(0.35, min(2.0, float(value)))


def normalize_balcony_access(value: Any, style: str = "custom") -> str:
    """Normalize balcony_access ('sliding_door'|'hinged_door'|'window'|'none')."""
    if value is None or str(value).strip() == "":
        return DEFAULT_BALCONY_ACCESS_BY_STYLE.get(style, "none")
    low = str(value).strip().lower()
    if low not in BALCONY_ACCESS_MODES:
        raise ValueError(f"Unsupported balcony_access {value!r}; expected one of {BALCONY_ACCESS_MODES}.")
    return low


def normalize_balcony_railing_height(value: Any) -> float:
    if value is None:
        return DEFAULT_BALCONY_RAILING_HEIGHT
    return max(0.85, min(1.30, float(value)))


def preset_spec(style: str, overrides: dict[str, Any] | None = None) -> dict[str, Any]:
    """Build a complete BuildingSpec dictionary from a style preset and optional overrides."""
    base = copy.deepcopy(
        PRESET_DEFAULTS.get(
            style,
            {
                "style": style,
                "label": "Building",
                "front_label": "Lobby",
                "back_label": "Back room",
                "size": [12.0, 10.0],
                "stories": 1,
                "story_height": 3.20,
                "entrance_width": 2.4,
                "passage_width": 2.0,
                "veranda_depth": 0.0,
                "balcony_depth": 0.0,
                "balcony_access": DEFAULT_BALCONY_ACCESS_BY_STYLE.get(style, "none"),
                "balcony_railing_height": DEFAULT_BALCONY_RAILING_HEIGHT,
                "roof_style": "flat",
                "include_stairs": False,
                "seed": 1,
                "room_density": 1.0,
                "window_density": 1.0,
                "materials": {},
            },
        )
    )
    base.setdefault("id", style)
    base.setdefault("room_density", 1.0)
    base.setdefault("window_density", 1.0)
    base.setdefault("balcony_access", DEFAULT_BALCONY_ACCESS_BY_STYLE.get(style, "none"))
    base.setdefault("balcony_railing_height", DEFAULT_BALCONY_RAILING_HEIGHT)
    if overrides:
        mat_override = overrides.get("materials")
        for k, v in overrides.items():
            if k == "materials":
                continue
            base[k] = copy.deepcopy(v)
        base["materials"] = merge_materials(base.get("materials"))
        if mat_override:
            for k, v in mat_override.items():
                if isinstance(v, str):
                    base["materials"].setdefault(k, {"roughness": 0.85, "metallic": 0.0})["color"] = v
                elif isinstance(v, dict):
                    base["materials"].setdefault(k, {"color": "#cccccc", "roughness": 0.85, "metallic": 0.0}).update(v)
    else:
        base["materials"] = merge_materials(base.get("materials"))
    base["room_density"] = normalize_room_density(base.get("room_density"))
    base["window_density"] = normalize_window_density(base.get("window_density"))
    base["balcony_access"] = normalize_balcony_access(base.get("balcony_access"), style)
    base["balcony_railing_height"] = normalize_balcony_railing_height(base.get("balcony_railing_height"))
    # If caller explicitly requests balcony_access != 'none' on a style with balcony_depth=0, supply a sensible default depth
    if base["balcony_access"] != "none" and float(base.get("balcony_depth", 0.0)) <= 0.0:
        if overrides and "balcony_access" in overrides and "balcony_depth" not in overrides:
            base["balcony_depth"] = 1.10
    if base["balcony_access"] == "none":
        base["balcony_depth"] = 0.0
    return base


def load_json_schema() -> dict[str, Any]:
    """Load the bundled JSON Schema for Building IR."""
    schema_path = Path(__file__).parent / "schema" / "building_ir.schema.json"
    return json.loads(schema_path.read_text(encoding="utf-8"))


def _is_rect(obj: Any) -> bool:
    return (
        isinstance(obj, dict)
        and all(k in obj and isinstance(obj[k], (int, float)) for k in ("x", "z", "w", "d"))
        and obj["w"] > 0
        and obj["d"] > 0
    )


def validate_ir_schema(ir: dict[str, Any]) -> list[str]:
    """Zero-dependency structural validation against the Building IR v1.0 contract."""
    errors: list[str] = []
    if not isinstance(ir, dict):
        return ["IR root must be a JSON object."]

    required_top = [
        "schema_version",
        "id",
        "style",
        "label",
        "size",
        "bounds",
        "stories",
        "story_height",
        "entrance",
        "partition_z",
        "passage",
        "roof_style",
        "materials",
        "floors",
        "stairs",
        "windows",
        "balconies",
        "fixtures",
    ]
    for key in required_top:
        if key not in ir:
            errors.append(f"Missing required top-level key: '{key}'.")

    if ir.get("schema_version") != SCHEMA_VERSION:
        errors.append(f"Unsupported schema_version: {ir.get('schema_version')!r} (expected {SCHEMA_VERSION!r}).")

    size = ir.get("size")
    if not (isinstance(size, list) and len(size) == 2 and all(isinstance(v, (int, float)) and v > 0 for v in size)):
        errors.append("'size' must be [width, depth] of positive numbers.")

    if not _is_rect(ir.get("bounds")):
        errors.append("'bounds' must be a valid rect {x, z, w, d}.")

    stories = ir.get("stories")
    if not (isinstance(stories, int) and stories >= 1):
        errors.append("'stories' must be an integer >= 1.")

    story_height = ir.get("story_height")
    if not (isinstance(story_height, (int, float)) and story_height >= 2.6):
        errors.append("'story_height' must be a number >= 2.6.")

    floors = ir.get("floors")
    if not isinstance(floors, list) or (isinstance(stories, int) and len(floors) != stories):
        errors.append("'floors' must be a list with length equal to 'stories'.")
    else:
        for i, fl in enumerate(floors):
            if not isinstance(fl, dict):
                errors.append(f"floors[{i}] must be an object.")
                continue
            for fk in ("floor", "elevation", "rooms", "corridors", "doors", "walls", "slab_rects"):
                if fk not in fl:
                    errors.append(f"floors[{i}] missing required key '{fk}'.")
            for ri, rm in enumerate(fl.get("rooms", [])):
                if not _is_rect(rm.get("rect")):
                    errors.append(f"floors[{i}].rooms[{ri}] has invalid rect.")

    for si, st in enumerate(ir.get("stairs", [])):
        for rk in ("rect", "bottom_landing", "top_landing", "opening"):
            if not _is_rect(st.get(rk)):
                errors.append(f"stairs[{si}].{rk} must be a valid rect.")

    for wi, win in enumerate(ir.get("windows", [])):
        for wk in ("floor", "axis", "line", "at", "width", "bottom", "top"):
            if wk not in win:
                errors.append(f"windows[{wi}] missing '{wk}'.")

    for bi, bal in enumerate(ir.get("balconies", [])):
        if not _is_rect(bal.get("rect")):
            errors.append(f"balconies[{bi}].rect must be a valid rect.")

    for fi, fx in enumerate(ir.get("fixtures", [])):
        c = fx.get("center")
        s = fx.get("size")
        if not (isinstance(c, list) and len(c) == 3):
            errors.append(f"fixtures[{fi}].center must be [x, y, z].")
        if not (isinstance(s, list) and len(s) == 3 and all(isinstance(v, (int, float)) and v > 0 for v in s)):
            errors.append(f"fixtures[{fi}].size must be [sx, sy, sz] of positive numbers.")

    return errors
