"""Pure-Python DPLL CNF SAT solver and multi-story architectural layout solver.

Ported from Borderline's verified SAT building solver (`addons/enterable_buildings/layout_solver.gd`),
supporting Cambodia x Thailand shophouses/civic halls and studio office/hotel/apartment archetypes.
Outputs a schema-compliant Semantic Building IR v1.0 dict.
"""

from __future__ import annotations

import math
import random
from dataclasses import dataclass
from typing import Any

from .interior_furnishing import furnish_interactive_interior
from .schema import (
    BLONDEL_MAX,
    BLONDEL_MIN,
    DOOR_HEIGHT,
    MAX_RISER,
    MIN_HEADROOM,
    MIN_LANDING_DEPTH,
    MIN_RISER,
    MIN_STAIR_WIDTH,
    MIN_TREAD,
    PARTITION_THICKNESS,
    SCHEMA_VERSION,
    SLAB_THICKNESS,
    WALL_THICKNESS,
    merge_materials,
    preset_spec,
)


@dataclass(frozen=True)
class Rect:
    """Axis-aligned 2D rectangle in local X/Z metres."""

    x: float
    z: float
    w: float
    d: float

    @property
    def x2(self) -> float:
        return self.x + self.w

    @property
    def z2(self) -> float:
        return self.z + self.d

    @property
    def cx(self) -> float:
        return self.x + self.w * 0.5

    @property
    def cz(self) -> float:
        return self.z + self.d * 0.5

    def is_valid(self) -> bool:
        return self.w > 1e-6 and self.d > 1e-6

    def grow(self, amount: float) -> Rect:
        return Rect(self.x - amount, self.z - amount, self.w + 2.0 * amount, self.d + 2.0 * amount)

    def grow_individual(self, left: float, top: float, right: float, bottom: float) -> Rect:
        """Matches Godot Rect2.grow_individual(left, top, right, bottom) where top is -Z and bottom is +Z."""
        return Rect(self.x - left, self.z - top, self.w + left + right, self.d + top + bottom)

    def intersects(self, other: Rect) -> bool:
        if not self.is_valid() or not other.is_valid():
            return False
        return (
            self.x < other.x2 - 1e-9
            and self.x2 > other.x + 1e-9
            and self.z < other.z2 - 1e-9
            and self.z2 > other.z + 1e-9
        )

    def encloses(self, other: Rect, eps: float = 1e-9) -> bool:
        return (
            other.x >= self.x - eps
            and other.z >= self.z - eps
            and other.x2 <= self.x2 + eps
            and other.z2 <= self.z2 + eps
        )

    def has_point(self, px: float, pz: float) -> bool:
        return self.x <= px <= self.x2 and self.z <= pz <= self.z2

    def intersection(self, other: Rect) -> Rect:
        nx = max(self.x, other.x)
        nz = max(self.z, other.z)
        nx2 = min(self.x2, other.x2)
        nz2 = min(self.z2, other.z2)
        return Rect(nx, nz, max(0.0, nx2 - nx), max(0.0, nz2 - nz))

    def subtract(self, hole: Rect) -> list[Rect]:
        inter = self.intersection(hole)
        if inter.w <= 0.001 or inter.d <= 0.001:
            return [self]
        out: list[Rect] = []
        if inter.z > self.z + 0.001:
            out.append(Rect(self.x, self.z, self.w, inter.z - self.z))
        if inter.z2 < self.z2 - 0.001:
            out.append(Rect(self.x, inter.z2, self.w, self.z2 - inter.z2))
        if inter.x > self.x + 0.001:
            out.append(Rect(self.x, inter.z, inter.x - self.x, inter.d))
        if inter.x2 < self.x2 - 0.001:
            out.append(Rect(inter.x2, inter.z, self.x2 - inter.x2, inter.d))
        return out

    def to_dict(self) -> dict[str, float]:
        return {
            "x": round(self.x, 4),
            "z": round(self.z, 4),
            "w": round(self.w, 4),
            "d": round(self.d, 4),
        }

    @classmethod
    def from_dict(cls, data: dict[str, Any]) -> Rect:
        return cls(float(data["x"]), float(data["z"]), float(data["w"]), float(data["d"]))


def _clamp(v: float, lo: float, hi: float) -> float:
    return max(lo, min(hi, v))


def _lerp(a: float, b: float, t: float) -> float:
    return a + (b - a) * t


def solve_cnf(
    clauses: list[list[int]],
    var_count: int,
    order: list[int] | None = None,
) -> dict[str, Any]:
    """Solve a CNF formula using DPLL with unit propagation and backtracking."""
    stats = {"decisions": 0, "propagations": 0, "backtracks": 0}
    assign = [0] * (var_count + 1)
    decision_order = list(order) if order else list(range(1, var_count + 1))

    result = _dpll_search(clauses, assign, decision_order, stats)
    return {
        "sat": bool(result),
        "assignment": result,
        "stats": stats,
    }


def _dpll_search(
    clauses: list[list[int]],
    assign: list[int],
    order: list[int],
    stats: dict[str, int],
) -> list[int]:
    changed = True
    while changed:
        changed = False
        for clause in clauses:
            unknown = 0
            last_lit = 0
            satisfied = False
            for lit in clause:
                val = assign[abs(lit)]
                sign = 1 if lit > 0 else -1
                if val == sign:
                    satisfied = True
                    break
                if val == 0:
                    unknown += 1
                    last_lit = lit
            if satisfied:
                continue
            if unknown == 0:
                return []
            if unknown == 1:
                assign[abs(last_lit)] = 1 if last_lit > 0 else -1
                stats["propagations"] += 1
                changed = True

    active: set[int] = set()
    all_satisfied = True
    for clause in clauses:
        sat = False
        for lit in clause:
            val = assign[abs(lit)]
            sign = 1 if lit > 0 else -1
            if val == sign:
                sat = True
                break
        if not sat:
            all_satisfied = False
            for lit in clause:
                if assign[abs(lit)] == 0:
                    active.add(abs(lit))
    if all_satisfied:
        return assign

    choice = 0
    for v in order:
        if assign[v] == 0 and v in active:
            choice = v
            break
    if choice == 0:
        return []

    stats["decisions"] += 1
    for branch in (1, -1):
        copy_assign = assign.copy()
        copy_assign[choice] = branch
        res = _dpll_search(clauses, copy_assign, order, stats)
        if res:
            return res
        stats["backtracks"] += 1
    return []


def add_at_most_one(clauses: list[list[int]], group: list[int]) -> None:
    for i in range(len(group)):
        for j in range(i + 1, len(group)):
            clauses.append([-group[i], -group[j]])


def add_exactly_one(clauses: list[list[int]], group: list[int]) -> None:
    if not group:
        clauses.append([])
        return
    clauses.append(list(group))
    add_at_most_one(clauses, group)


def compute_stair_metrics(
    story_height: float,
    available_depth: float,
    stair_width: float,
) -> dict[str, Any]:
    """Compute optimal Blondel-compliant stair geometry for a given story height and run."""
    best: dict[str, Any] = {"ok": False}
    best_score = 1e9
    for steps in range(12, 27):
        riser = story_height / float(steps)
        if riser < MIN_RISER or riser > MAX_RISER:
            continue
        ideal_tread = _clamp(0.63 - 2.0 * riser, MIN_TREAD, 0.32)
        min_flight_run = float(steps) * MIN_TREAD
        if min_flight_run + 2.0 * MIN_LANDING_DEPTH > available_depth + 0.001:
            continue
        max_tread = (available_depth - 2.0 * MIN_LANDING_DEPTH) / float(steps)
        tread = min(ideal_tread, max_tread)
        if tread < MIN_TREAD - 1e-4:
            continue
        blondel = 2.0 * riser + tread
        if blondel < BLONDEL_MIN or blondel > BLONDEL_MAX:
            continue
        score = abs(blondel - 0.63) + abs(riser - 0.17) * 0.5
        if score < best_score:
            best_score = score
            best = {
                "ok": True,
                "step_count": steps,
                "riser": riser,
                "tread": tread,
                "flight_run": float(steps) * tread,
                "blondel": blondel,
                "width": stair_width,
            }
    return best


def compute_slab_rects_for_floor(
    bounds: Rect,
    wall_thickness: float,
    floor_index: int,
    stairs: list[dict[str, Any]],
) -> list[dict[str, float]]:
    """Compute floor slab rectangles with exact stairwell openings cut out on upper floors."""
    rects = [bounds.grow(-wall_thickness)]
    if floor_index == 0:
        return [r.to_dict() for r in rects]
    for st in stairs:
        if int(st["to_floor"]) == floor_index:
            opening = Rect.from_dict(st["opening"])
            next_rects: list[Rect] = []
            for r in rects:
                next_rects.extend(r.subtract(opening))
            rects = next_rects
    return [r.to_dict() for r in rects]


def compute_veranda(
    bounds: Rect,
    veranda_depth: float,
    story_height: float,
    entrance_x: float,
    entrance_width: float,
) -> dict[str, Any] | None:
    """Compute Cambodia x Thailand covered veranda & columns with verified doorway clearance."""
    if veranda_depth <= 0.0:
        return None
    v_rect = Rect(bounds.x, bounds.z2, bounds.w, veranda_depth)
    canopy_y = min(story_height - 0.12, 3.05)
    col_count = max(2, int(round(bounds.w / 4.2)) + 1)
    columns: list[dict[str, float]] = []
    for ci in range(col_count):
        cx = _lerp(bounds.x + 0.16, bounds.x2 - 0.16, float(ci) / float(col_count - 1))
        # Veranda-column door clearance rule
        if abs(cx - entrance_x) < entrance_width * 0.5 + 0.35:
            continue
        columns.append({
            "x": round(cx, 4),
            "z": round(bounds.z2 + veranda_depth - 0.13, 4),
            "size": 0.26,
        })
    return {
        "depth": round(veranda_depth, 4),
        "rect": v_rect.to_dict(),
        "canopy_y": round(canopy_y, 4),
        "columns": columns,
    }


def solve_building(spec: dict[str, Any]) -> dict[str, Any]:
    """Solve a multi-story building layout into a validated Semantic Building IR v1.0.

    Returns:
        {"ok": True, "ir": {...}, "diagnostics": {...}} on SAT, or
        {"ok": False, "reason": "...", "diagnostics": {...}} on UNSAT.
    """
    style = str(spec.get("style", "shophouse"))
    cfg = preset_spec(style, spec)
    commerce = bool(cfg.get("commerce_fitout", False))

    bld_id = str(cfg.get("id", style))
    label = str(cfg.get("label", "Building"))
    front_label = str(cfg.get("front_label", "Lobby"))
    back_label = str(cfg.get("back_label", "Back room"))
    size_w, size_d = float(cfg["size"][0]), float(cfg["size"][1])
    stories = max(1, int(cfg.get("stories", 1)))
    story_height = float(cfg.get("story_height", 3.20))
    door_height = 2.23 if commerce else {"apartment": 2.14, "hotel": 2.23}.get(style, DOOR_HEIGHT)
    entrance_w = float(cfg.get("entrance_width", 2.2))
    passage_w = float(cfg.get("passage_width", 1.8))
    veranda_depth = float(cfg.get("veranda_depth", 0.0))
    balcony_depth = float(cfg.get("balcony_depth", 0.0))
    balcony_access = str(cfg.get("balcony_access", "none"))
    balcony_railing_height = float(cfg.get("balcony_railing_height", 1.02))
    room_density = float(cfg.get("room_density", 1.0))
    window_density = float(cfg.get("window_density", 1.0))
    roof_style = str(cfg.get("roof_style", "flat"))
    include_stairs = bool(cfg.get("include_stairs", stories > 1))
    seed_val = int(cfg.get("seed", 1))
    locked_entrance = str(cfg.get("locked_entrance", ""))
    locked_stair = str(cfg.get("locked_stair", ""))

    bounds = Rect(-size_w * 0.5, -size_d * 0.5, size_w, size_d)
    usable = bounds.grow(-WALL_THICKNESS)
    if usable.w < 3.2 or usable.d < 6.0:
        return {
            "ok": False,
            "reason": "Building footprint too small for usable interior.",
            "diagnostics": {"status": "UNSAT"},
        }

    half_x = usable.w * 0.5
    ent_margin = entrance_w * 0.5 + 0.25
    ent_candidates: list[dict[str, Any]] = []
    for slot in (
        {"id": "center", "x": 0.0},
        {"id": "left", "x": _clamp(-usable.w * 0.25, -half_x + ent_margin, half_x - ent_margin)},
        {"id": "right", "x": _clamp(usable.w * 0.25, -half_x + ent_margin, half_x - ent_margin)},
    ):
        if abs(slot["x"]) + entrance_w * 0.5 < half_x - 0.05:
            if not any(abs(e["x"] - slot["x"]) < 0.2 for e in ent_candidates):
                ent_candidates.append(slot)

    part_candidates: list[dict[str, Any]] = []
    ratios = (0.14, 0.05, -0.08) if include_stairs else (-0.08, 0.05, -0.18)
    for p_ratio in ratios:
        pz = _clamp(size_d * p_ratio, usable.z + 3.2, usable.z2 - 3.2)
        if abs(pz) + PARTITION_THICKNESS * 0.5 < usable.d * 0.5 - 2.5:
            if not any(abs(p["z"] - pz) < 0.15 for p in part_candidates):
                part_candidates.append({"id": f"p_{len(part_candidates)}", "z": pz})
    if not part_candidates:
        part_candidates.append({"id": "p_0", "z": 0.0})

    pass_margin = passage_w * 0.5 + 0.2
    pass_candidates: list[dict[str, Any]] = []
    for slot in (
        {"id": "center", "x": 0.0},
        {"id": "left", "x": _clamp(-usable.w * 0.22, -half_x + pass_margin, half_x - pass_margin)},
        {"id": "right", "x": _clamp(usable.w * 0.22, -half_x + pass_margin, half_x - pass_margin)},
    ):
        if abs(slot["x"]) + passage_w * 0.5 < half_x - 0.05:
            if not any(abs(p["x"] - slot["x"]) < 0.2 for p in pass_candidates):
                pass_candidates.append(slot)

    stair_w = _clamp(usable.w * 0.24, MIN_STAIR_WIDTH + 0.15, 2.0)
    stair_candidates: list[dict[str, Any]] = []
    if include_stairs:
        metrics = compute_stair_metrics(story_height, usable.d - 1.5, stair_w)
        if not metrics["ok"]:
            return {
                "ok": False,
                "reason": f"Cannot fit ergonomic stairs (Blondel + headroom) in usable depth {usable.d:.2f}m.",
                "diagnostics": {"status": "UNSAT"},
            }
        total_stair_d = float(metrics["flight_run"]) + 2.0 * MIN_LANDING_DEPTH
        stair_z_start = usable.z + 0.15
        if stair_z_start + total_stair_d > usable.z2 - 1.2:
            return {
                "ok": False,
                "reason": f"Stair length {total_stair_d:.2f}m exceeds usable depth {usable.d:.2f}m.",
                "diagnostics": {"status": "UNSAT"},
            }
        left_x = usable.x + 0.12
        right_x = usable.x2 - stair_w - 0.12
        center_x = -stair_w * 0.5
        for s_cand in (
            {"id": "back_left", "x": left_x, "z": stair_z_start, "w": stair_w, "d": total_stair_d, "dir": [0.0, -1.0], "metrics": metrics},
            {"id": "back_right", "x": right_x, "z": stair_z_start, "w": stair_w, "d": total_stair_d, "dir": [0.0, -1.0], "metrics": metrics},
            {"id": "back_center", "x": center_x, "z": stair_z_start, "w": stair_w, "d": total_stair_d, "dir": [0.0, -1.0], "metrics": metrics},
        ):
            if s_cand["x"] >= usable.x and s_cand["x"] + s_cand["w"] <= usable.x2:
                stair_candidates.append(s_cand)

    # Encode CNF SAT problem
    clauses: list[list[int]] = []
    var_meta: list[dict[str, Any] | None] = [None]
    ent_vars: list[int] = []
    part_vars: list[int] = []
    pass_vars: list[int] = []
    stair_vars: list[int] = []

    for e in ent_candidates:
        v = len(var_meta)
        var_meta.append({"kind": "entrance", "val": e})
        ent_vars.append(v)
        if locked_entrance and e["id"] != locked_entrance:
            clauses.append([-v])
    add_exactly_one(clauses, ent_vars)

    for p in part_candidates:
        v = len(var_meta)
        var_meta.append({"kind": "partition", "val": p})
        part_vars.append(v)
    add_exactly_one(clauses, part_vars)

    for ps in pass_candidates:
        v = len(var_meta)
        var_meta.append({"kind": "passage", "val": ps})
        pass_vars.append(v)
    add_exactly_one(clauses, pass_vars)

    if include_stairs:
        for st in stair_candidates:
            v = len(var_meta)
            var_meta.append({"kind": "stair", "val": st})
            stair_vars.append(v)
            if locked_stair and st["id"] != locked_stair:
                clauses.append([-v])
        add_exactly_one(clauses, stair_vars)

        for si, st in enumerate(stair_candidates):
            s_rect = Rect(st["x"], st["z"], st["w"], st["d"]).grow(0.15)
            for ei, e in enumerate(ent_candidates):
                e_rect = Rect(e["x"] - entrance_w * 0.5, usable.z2 - 1.5, entrance_w, 1.5)
                if s_rect.intersects(e_rect):
                    clauses.append([-stair_vars[si], -ent_vars[ei]])
            for psi, ps in enumerate(pass_candidates):
                ps_rect = Rect(ps["x"] - passage_w * 0.5, usable.z, passage_w, usable.d)
                for pi, pt in enumerate(part_candidates):
                    stair_crosses = (
                        st["z"] < pt["z"] + PARTITION_THICKNESS * 0.5
                        and st["z"] + st["d"] > pt["z"] - PARTITION_THICKNESS * 0.5
                    )
                    if stair_crosses and ps_rect.intersects(Rect(st["x"], st["z"], st["w"], st["d"]).grow(0.1)):
                        clauses.append([-stair_vars[si], -pass_vars[psi], -part_vars[pi]])
                    pass_box = Rect(
                        ps["x"] - passage_w * 0.5 - 0.1,
                        pt["z"] - PARTITION_THICKNESS * 0.5 - 0.8,
                        passage_w + 0.2,
                        PARTITION_THICKNESS + 1.6,
                    )
                    if s_rect.intersects(pass_box):
                        clauses.append([-stair_vars[si], -pass_vars[psi], -part_vars[pi]])

    rng = random.Random(seed_val)
    order: list[int] = []
    for group in (stair_vars, ent_vars, part_vars, pass_vars):
        shuffled = list(group)
        rng.shuffle(shuffled)
        order.extend(shuffled)

    sat_res = solve_cnf(clauses, len(var_meta) - 1, order)
    diag = dict(sat_res["stats"])
    diag["variables"] = len(var_meta) - 1
    diag["clauses"] = len(clauses)
    diag["status"] = "SAT" if sat_res["sat"] else "UNSAT"

    if not sat_res["sat"]:
        return {
            "ok": False,
            "reason": "SAT constraints unsat: no valid non-overlapping entrance/passage/stair placement.",
            "diagnostics": diag,
        }

    assign = sat_res["assignment"]
    chosen_ent: dict[str, Any] = {}
    chosen_part: dict[str, Any] = {}
    chosen_pass: dict[str, Any] = {}
    chosen_stair: dict[str, Any] = {}
    for v in range(1, len(var_meta)):
        if assign[v] == 1:
            meta = var_meta[v]
            assert meta is not None
            kind = meta["kind"]
            if kind == "entrance":
                chosen_ent = meta["val"]
            elif kind == "partition":
                chosen_part = meta["val"]
            elif kind == "passage":
                chosen_pass = meta["val"]
            elif kind == "stair":
                chosen_stair = meta["val"]

    stairs_out: list[dict[str, Any]] = []
    stair_rect = Rect(0.0, 0.0, 0.0, 0.0)
    if include_stairs and chosen_stair:
        m = chosen_stair["metrics"]
        stair_rect = Rect(chosen_stair["x"], chosen_stair["z"], chosen_stair["w"], chosen_stair["d"])
        top_landing = Rect(stair_rect.x, stair_rect.z, stair_rect.w, MIN_LANDING_DEPTH)
        bottom_landing = Rect(stair_rect.x, stair_rect.z2 - MIN_LANDING_DEPTH, stair_rect.w, MIN_LANDING_DEPTH)
        flight_start_z = bottom_landing.z
        slab_underside = story_height - SLAB_THICKNESS
        open_start_z = stair_rect.z
        open_end_z = top_landing.z2
        for step_i in range(int(m["step_count"])):
            step_top_y = float(step_i + 1) * float(m["riser"])
            step_front_z = flight_start_z - float(step_i) * float(m["tread"])
            if step_top_y + MIN_HEADROOM > slab_underside:
                open_end_z = max(open_end_z, step_front_z + 0.05)
        open_end_z = min(open_end_z, bottom_landing.z)
        opening_rect = Rect(stair_rect.x, open_start_z, stair_rect.w, open_end_z - open_start_z)

        for f in range(stories - 1):
            stairs_out.append({
                "id": f"stair_L{f}_to_L{f + 1}",
                "from_floor": f,
                "to_floor": f + 1,
                "rect": stair_rect.to_dict(),
                "direction": [0.0, -1.0],
                "width": round(float(chosen_stair["w"]), 4),
                "bottom_landing": bottom_landing.to_dict(),
                "top_landing": top_landing.to_dict(),
                "opening": opening_rect.to_dict(),
                "step_count": int(m["step_count"]),
                "riser": round(float(m["riser"]), 5),
                "tread": round(float(m["tread"]), 5),
                "blondel": round(float(m["blondel"]), 5),
            })

    ent_x = float(chosen_ent["x"])
    part_z = float(chosen_part["z"])
    pass_x = float(chosen_pass["x"])

    entrance_rect = Rect(ent_x - entrance_w * 0.5, bounds.z2 - WALL_THICKNESS, entrance_w, WALL_THICKNESS)
    passage_rect = Rect(pass_x - passage_w * 0.5, part_z - PARTITION_THICKNESS * 0.5, passage_w, PARTITION_THICKNESS)

    arch = _build_archetype_program(
        style=style,
        bounds=bounds,
        usable=usable,
        stories=stories,
        story_h=story_height,
        ent_x=ent_x,
        ent_w=entrance_w,
        entrance_rect=entrance_rect,
        part_z=part_z,
        pass_x=pass_x,
        pass_w=passage_w,
        stair_rect=stair_rect,
        stairs_out=stairs_out,
        front_label=front_label,
        back_label=back_label,
        balcony_depth=balcony_depth,
        balcony_access=balcony_access,
        balcony_railing_height=balcony_railing_height,
        room_density=room_density,
        window_density=window_density,
        door_height=door_height,
        commerce=commerce,
    )

    veranda = compute_veranda(bounds, veranda_depth, story_height, ent_x, entrance_w)

    ir: dict[str, Any] = {
        "schema_version": SCHEMA_VERSION,
        "id": bld_id,
        "style": style,
        "label": label,
        "front_label": front_label,
        "back_label": back_label,
        "coordinate_system": {
            "units": "meters",
            "right": "+X",
            "up": "+Y",
            "front": "+Z",
        },
        "size": [round(size_w, 4), round(size_d, 4)],
        "bounds": bounds.to_dict(),
        "stories": stories,
        "story_height": round(story_height, 4),
        "wall_thickness": WALL_THICKNESS,
        "partition_thickness": PARTITION_THICKNESS,
        "slab_thickness": SLAB_THICKNESS,
        "door_height": door_height,
        "entrance": {
            "x": round(ent_x, 4),
            "z": round(bounds.z2 - WALL_THICKNESS * 0.5, 4),
            "width": round(entrance_w, 4),
            "height": door_height,
            "rect": entrance_rect.to_dict(),
        },
        "partition_z": round(part_z, 4),
        "passage": {
            "x": round(pass_x, 4),
            "z": round(part_z, 4),
            "width": round(passage_w, 4),
            "rect": passage_rect.to_dict(),
        },
        "veranda_depth": round(veranda_depth, 4),
        "balcony_depth": round(balcony_depth, 4),
        "balcony_access": balcony_access,
        "balcony_railing_height": round(balcony_railing_height, 4),
        "room_density": round(room_density, 4),
        "window_density": round(window_density, 4),
        "roof_style": roof_style,
        "materials": merge_materials(cfg.get("materials")),
        "floors": arch["floors"],
        "stairs": stairs_out,
        "windows": arch["windows"],
        "balconies": arch["balconies"],
        "veranda": veranda,
        "fixtures": arch["fixtures"],
        "diagnostics": diag,
        "validation": {},
        "assets": {
            "shell_glb": f"{bld_id}_shell.glb",
            "fitout_glb": f"{bld_id}_fitout.glb",
            "blend": f"{bld_id}.blend" if cfg.get("save_blend") else None,
        },
    }

    if style in ("apartment", "hotel") or commerce:
        furnish_interactive_interior(ir, seed_val, commerce=commerce)

    # Deferred import to avoid cycle
    from .validator import validate_ir

    val = validate_ir(ir)
    ir["validation"] = val
    if not val["ok"]:
        return {
            "ok": False,
            "reason": "Generated IR failed strict architectural validation: " + "; ".join(val["errors"]),
            "diagnostics": diag,
            "ir": ir,
            "validation": val,
        }

    return {"ok": True, "ir": ir, "diagnostics": diag, "validation": val}


def _build_archetype_program(
    *,
    style: str,
    bounds: Rect,
    usable: Rect,
    stories: int,
    story_h: float,
    ent_x: float,
    ent_w: float,
    entrance_rect: Rect,
    part_z: float,
    pass_x: float,
    pass_w: float,
    stair_rect: Rect,
    stairs_out: list[dict[str, Any]],
    front_label: str,
    back_label: str,
    balcony_depth: float,
    balcony_access: str = "none",
    balcony_railing_height: float = 1.02,
    room_density: float = 1.0,
    window_density: float = 1.0,
    door_height: float = DOOR_HEIGHT,
    commerce: bool = False,
) -> dict[str, Any]:
    floors: list[dict[str, Any]] = []
    balconies: list[dict[str, Any]] = []
    fixtures: list[dict[str, Any]] = []

    door_w = 1.04 if commerce else {"apartment": 1.00, "hotel": 1.04}.get(style, 1.28)
    open_lobby = style == "hotel" or (commerce and style == "office")
    stair_clear = stair_rect.grow(0.18) if stair_rect.w > 0.1 else Rect(0.0, 0.0, 0.0, 0.0)
    ent_clear = Rect(ent_x - ent_w * 0.5 - 0.15, usable.z2 - 1.3, ent_w + 0.3, 1.3)
    pass_clear = Rect(pass_x - pass_w * 0.5 - 0.15, part_z - 0.9, pass_w + 0.3, 1.8)
    all_doors: list[Rect] = [ent_clear, pass_clear]

    fx_counter = 0
    bal_counter = 0

    for f in range(stories):
        if style in ("apartment", "hotel") or commerce:
            all_doors = [ent_clear] if f == 0 else []
        y0 = float(f) * story_h
        rooms_f: list[dict[str, Any]] = []
        walls_f: list[dict[str, Any]] = []
        doors_f: list[dict[str, Any]] = []

        if f == 0:
            doors_f.append({
                "id": "L0:entry",
                "floor": 0,
                "kind": "entry",
                "mechanic": "double_hinged" if style == "hotel" or commerce else "hinged",
                "axis": "x",
                "at": round(ent_x, 4),
                "line": round(bounds.z2 - WALL_THICKNESS * 0.5, 4),
                "width": round(ent_w, 4),
                "height": door_height,
                "rect": entrance_rect.to_dict(),
                "default_open": True,
            })

        is_wide_studio = usable.w >= 11.5 and (
            style in ("office", "hotel", "apartment") or (style == "civic" and f > 0)
        )

        if is_wide_studio:
            corr_h = 2.2
            corr_z0 = _clamp(part_z - corr_h * 0.5, usable.z + 3.4, usable.z2 - 3.4 - corr_h)
            corr_rect = Rect(usable.x, corr_z0, usable.w, corr_h)
            rooms_f.append({
                "id": f"L{f}:corridor",
                "label": "Lobby Spine" if f == 0 else "Corridor",
                "role": "corridor",
                "floor": f,
                "floor_material": "floor_lobby" if f == 0 else "floor_corridor",
                "rect": corr_rect.to_dict(),
            })

            back_d = corr_z0 - PARTITION_THICKNESS * 0.5 - usable.z
            front_z0 = corr_z0 + corr_h + PARTITION_THICKNESS * 0.5
            front_d = usable.z2 - front_z0

            wall_idx = 0
            placed_floor_boxes: list[Rect] = []
            for is_front in (True, False):
                wz = front_z0 if is_front else usable.z
                wd = front_d if is_front else back_d
                wall_z = corr_z0 + corr_h if is_front else corr_z0 - PARTITION_THICKNESS
                if open_lobby and f == 0 and is_front:
                    lobby = Rect(usable.x, corr_rect.z2, usable.w, usable.z2 - corr_rect.z2)
                    lobby_label = "Hotel Lobby" if style == "hotel" else "Commerce Lobby"
                    rooms_f.append({"id": "L0:lobby", "label": lobby_label, "role": "lobby", "floor": f,
                                    "floor_material": "floor_lobby", "rect": lobby.to_dict()})
                    doors_f[0]["room_id"] = "L0:lobby"
                    aisle = Rect(ent_x - ent_w / 2 - 0.35, lobby.z, ent_w + 0.70, lobby.d)
                    for fx in _public_lobby_fixtures(lobby, aisle, y0, commerce=commerce):
                        fx_counter = _try_place_fixture(fixtures, placed_floor_boxes, fx, [lobby], stair_clear,
                                                        [aisle], corr_rect, fx_counter, wall_margin=0.12)
                    continue
                if f == 0 and is_front:
                    split_count = 2 if usable.w >= 11.5 else 1
                else:
                    target_bay = max(3.4, 6.6 / room_density)
                    if style == "hotel" and is_front:
                        # The bed, bedside table and balcony route need more width than an office bay.
                        target_bay = max(6.6, target_bay)
                    split_count = max(2, min(5, int(round(usable.w / target_bay))))
                    if room_density <= 0.75 and usable.w < 22.0:
                        split_count = 2
                x_edges: list[float] = [usable.x]
                for k in range(1, split_count):
                    x_cand = _lerp(usable.x, usable.x2, float(k) / float(split_count))
                    # Snap partition lines to 0.5m structural bay grid for upper/lower facade alignment
                    x_cand = round(x_cand * 2.0) / 2.0
                    # Nudge split edge away from stair core X span
                    if (
                        stair_rect.w > 0.1
                        and not is_front
                        and stair_rect.x - 0.35 < x_cand < stair_rect.x2 + 0.35
                    ):
                        x_cand = stair_rect.x2 + 0.30 if stair_rect.x < 0.0 else stair_rect.x - 0.30
                    # Ground-floor front-wing entrance clearance rule
                    if f == 0 and is_front and abs(x_cand - ent_x) < ent_w * 0.5 + 0.35:
                        x_cand = ent_x + ent_w * 0.5 + 0.45 if ent_x <= 0.0 else ent_x - ent_w * 0.5 - 0.45
                    x_cand = _clamp(x_cand, usable.x + 2.8, usable.x2 - 2.8)
                    if x_cand - x_edges[-1] >= 2.6 and usable.x2 - x_cand >= 2.6:
                        x_edges.append(x_cand)
                x_edges.append(usable.x2)

                for ri in range(len(x_edges) - 1):
                    rx = x_edges[ri]
                    rw = x_edges[ri + 1] - rx
                    r_rect = Rect(rx, wz, rw, wd)
                    role_info = _room_role_and_label(style, f, is_front, ri)
                    r_role = role_info["role"]
                    r_label = role_info["label"]
                    r_id = f"L{f}:{'F' if is_front else 'B'}_{ri}"
                    has_stair = stair_rect.w > 0.1 and r_rect.intersects(stair_rect)
                    stair_hall = open_lobby and has_stair
                    if stair_hall:
                        r_role, r_label = "stair_hall", "Stair Hall"
                    elif style == "hotel" and f == 0 and not is_front:
                        r_role, r_label = ("lounge", "Breakfast Room") if ri == 0 else ("service", "Luggage & Linen")
                    elif style == "hotel" and r_role == "guest":
                        number = (10 if not is_front else 0) + ri + 1
                        r_label = f"{f + 1}{number:02d} · {r_label}"

                    # Carve en-suite bathroom in hotel/apartment upper rooms (and restroom alcove in large upper office rooms)
                    bath_rect: Rect | None = None
                    bath_on_right = (ri % 2 == 0)
                    can_carve_ensuite = (
                        f > 0
                        and not has_stair
                        and rw >= 4.4
                        and wd >= 4.6
                        and (
                            r_role in ("guest", "unit")
                            or (r_role == "office" and style in ("office", "civic") and ri == len(x_edges) - 2 and rw >= 5.5 and wd >= 5.2)
                        )
                    )

                    if can_carve_ensuite:
                        bath_w = round(_clamp(rw * 0.35, 1.95, 2.35), 4)
                        bath_d = round(_clamp(wd * 0.35, 1.85, 2.15), 4)
                        bath_x = (rx + rw - bath_w) if bath_on_right else rx
                        bath_z = wz if is_front else (wz + wd - bath_d)
                        bath_rect = Rect(bath_x, bath_z, bath_w, bath_d)
                        # Place corridor doorway centered in the entry foyer (opposite the en-suite bathroom!)
                        foyer_x0 = rx if bath_on_right else (rx + bath_w)
                        foyer_w = rw - bath_w
                        door_at = foyer_x0 + foyer_w * 0.5
                        door_at = _clamp(door_at, foyer_x0 + door_w * 0.5 + 0.15, foyer_x0 + foyer_w - door_w * 0.5 - 0.15)
                    elif stair_hall:
                        door_at = _clamp(stair_rect.cx, rx + 1.30, rx + rw - 1.30)
                    else:
                        door_at = rx + rw * 0.5
                        if has_stair:
                            door_at = stair_rect.x2 + 0.85 if stair_rect.x2 + 1.5 < rx + rw else rx + 0.85
                        door_at = _clamp(door_at, rx + door_w * 0.5 + 0.2, rx + rw - door_w * 0.5 - 0.2)

                    floor_mat = _floor_material_for_room(r_role, r_label, ri + (3 if not is_front else 0))
                    room_entry: dict[str, Any] = {
                        "id": r_id,
                        "label": r_label,
                        "role": r_role,
                        "floor": f,
                        "floor_material": floor_mat,
                        "rect": r_rect.to_dict(),
                    }
                    if bath_rect is not None:
                        room_entry["floor_rects"] = [sr.to_dict() for sr in r_rect.subtract(bath_rect)]
                    rooms_f.append(room_entry)

                    door_line = wall_z + PARTITION_THICKNESS * 0.5
                    opening_w = min(max(1.55, stair_rect.w + 0.24), rw - 0.60) if stair_hall else door_w
                    door_clear = Rect(door_at - opening_w * 0.5 - 0.1, wall_z - 0.85, opening_w + 0.2, PARTITION_THICKNESS + 1.7)
                    all_doors.append(door_clear)
                    door_rect = Rect(door_at - opening_w * 0.5, door_line - PARTITION_THICKNESS * 0.5, opening_w, PARTITION_THICKNESS)
                    mechanic = "arch" if stair_hall else "hinged"
                    if commerce and r_role == "meeting":
                        mechanic = "glazed_hinged"
                    doors_f.append({
                        "id": f"L{f}:door_{wall_idx}",
                        "floor": f,
                        "kind": "interior",
                        "mechanic": mechanic,
                        "axis": "x",
                        "at": round(door_at, 4),
                        "line": round(door_line, 4),
                        "width": round(opening_w, 4),
                        "height": door_height,
                        "rect": door_rect.to_dict(),
                        "default_open": stair_hall,
                        "room_id": r_id,
                    })
                    walls_f.append({
                        "id": f"L{f}:wall_{wall_idx}",
                        "axis": "x",
                        "line": round(door_line, 4),
                        "start": round(rx, 4),
                        "end": round(rx + rw, 4),
                        "thickness": PARTITION_THICKNESS,
                        "openings": [{"at": round(door_at, 4), "width": round(opening_w, 4), "height": door_height, "kind": "door"}],
                    })
                    wall_idx += 1

                    # Vertical divider wall between adjacent rooms in the same wing
                    if ri > 0:
                        div_rect = Rect(rx - PARTITION_THICKNESS * 0.5, wz, PARTITION_THICKNESS, wd)
                        if not stair_clear.intersects(div_rect):
                            walls_f.append({
                                "id": f"L{f}:wall_{wall_idx}",
                                "axis": "z",
                                "line": round(rx, 4),
                                "start": round(wz, 4),
                                "end": round(wz + wd, 4),
                                "thickness": PARTITION_THICKNESS,
                                "openings": [],
                            })
                            wall_idx += 1

                    # En-suite bathroom sub-room, walls, doorway, and bath fixtures
                    if bath_rect is not None:
                        bath_t = 0.12
                        bath_id = f"{r_id}:bath"
                        rooms_f.append({
                            "id": bath_id,
                            "label": "En-Suite Bath" if r_role in ("guest", "unit") else "Restroom",
                            "role": "bathroom",
                            "floor": f,
                            "floor_material": "floor_bath",
                            "rect": bath_rect.to_dict(),
                        })
                        # Vertical wall separating bath from entry foyer, with walkable 0.88m doorway near corridor side
                        b_wall_x = bath_rect.x if bath_on_right else bath_rect.x2
                        b_door_w = 0.88
                        b_door_at = (bath_rect.z + 0.64) if is_front else (bath_rect.z2 - 0.64)
                        b_door_rect = Rect(b_wall_x - bath_t * 0.5, b_door_at - b_door_w * 0.5, bath_t, b_door_w)
                        b_door_clear = Rect(b_wall_x - 0.72, b_door_at - b_door_w * 0.5 - 0.04, 1.44, b_door_w + 0.08)
                        all_doors.append(b_door_clear)
                        doors_f.append({
                            "id": f"L{f}:door_{wall_idx}",
                            "floor": f,
                            "kind": "bathroom",
                            "mechanic": "hinged",
                            "axis": "z",
                            "at": round(b_door_at, 4),
                            "line": round(b_wall_x, 4),
                            "width": b_door_w,
                            "height": door_height,
                            "rect": b_door_rect.to_dict(),
                            "default_open": False,
                            "room_id": bath_id,
                        })
                        walls_f.append({
                            "id": f"L{f}:wall_{wall_idx}",
                            "axis": "z",
                            "line": round(b_wall_x, 4),
                            "start": round(bath_rect.z, 4),
                            "end": round(bath_rect.z2, 4),
                            "thickness": bath_t,
                            "openings": [{"at": round(b_door_at, 4), "width": b_door_w, "height": door_height, "kind": "door"}],
                        })
                        wall_idx += 1
                        # Horizontal wall separating bath from main room sleeping/living zone
                        b_wall_z = bath_rect.z2 if is_front else bath_rect.z
                        walls_f.append({
                            "id": f"L{f}:wall_{wall_idx}",
                            "axis": "x",
                            "line": round(b_wall_z, 4),
                            "start": round(bath_rect.x, 4),
                            "end": round(bath_rect.x2, 4),
                            "thickness": bath_t,
                            "openings": [],
                        })
                        wall_idx += 1

                        # Bathroom interior fixtures (tub/shower, vanity+sink, toilet)
                        bath_inner = bath_rect.grow(-0.08)
                        for fx in _fixtures_for_bathroom(bath_inner, y0, f, is_front=is_front, door_on_left=bath_on_right):
                            fx_counter = _try_place_fixture(
                                fixtures, placed_floor_boxes, fx, [bath_inner],
                                stair_clear, all_doors, corr_rect, fx_counter, wall_margin=0.02,
                            )

                    has_balcony_door = False
                    bal_door_x = rx + rw * 0.5
                    if f > 0 and is_front and balcony_depth > 0.2 and balcony_access != "none":
                        bal_id = f"balcony_{bal_counter}"
                        bal_rect = Rect(rx + 0.35, usable.z2 + WALL_THICKNESS, max(1.8, rw - 0.70), balcony_depth)
                        balconies.append({
                            "id": bal_id,
                            "floor": f,
                            "rect": bal_rect.to_dict(),
                            "railing_height": round(balcony_railing_height, 4),
                            "access": balcony_access,
                            "room_id": r_id,
                        })
                        bal_counter += 1

                        # Cut walkable front exterior balcony door opening when sliding_door or hinged_door
                        if balcony_access in ("sliding_door", "hinged_door"):
                            # Respect corner pilasters (>= 0.52m), partition piers (>= 0.36m + half_t), and balcony deck ends
                            left_lim = max(rx + PARTITION_THICKNESS * 0.5 + 0.36, usable.x + 0.52, bal_rect.x + 0.16)
                            right_lim = min(rx + rw - PARTITION_THICKNESS * 0.5 - 0.36, usable.x2 - 0.52, bal_rect.x2 - 0.16)
                            clear_span = right_lim - left_lim
                            if balcony_access == "sliding_door" and clear_span >= 1.50:
                                bdw = round(_clamp(clear_span - 0.60, 1.50, 1.86 if style == "apartment" else 2.20), 4)
                                bdh = 2.14 if style == "apartment" else 2.25
                                b_mech = "sliding"
                            elif clear_span >= 1.05:
                                bdw = 1.05
                                bdh = 2.20
                                b_mech = "hinged"
                            else:
                                bdw = 0.0
                                bdh = 0.0
                                b_mech = ""
                            if bdw > 0.0:
                                bal_door_x = round((left_lim + right_lim) * 0.5, 4)
                                bal_line = round(usable.z2 + WALL_THICKNESS * 0.5, 4)
                                bal_door_rect = Rect(bal_door_x - bdw * 0.5, usable.z2, bdw, WALL_THICKNESS)
                                doors_f.append({
                                    "id": f"L{f}:balcony_door_{bal_counter - 1}",
                                    "floor": f,
                                    "kind": "balcony",
                                    "mechanic": b_mech,
                                    "axis": "x",
                                    "at": bal_door_x,
                                    "line": bal_line,
                                    "width": bdw,
                                    "height": bdh,
                                    "rect": bal_door_rect.to_dict(),
                                    "default_open": False,
                                    "room_id": r_id,
                                    "balcony_id": bal_id,
                                })
                                # Reserve clear walkway straight to the balcony door inside the room!
                                all_doors.append(Rect(bal_door_x - bdw * 0.5 - 0.10, usable.z2 - 1.35, bdw + 0.20, 1.35))
                                has_balcony_door = True

                    # Main room furniture clusters (strictly outside en-suite bathroom & doorway zones)
                    valid_zones = r_rect.subtract(bath_rect.grow(0.10)) if bath_rect is not None else [r_rect]
                    main_zone = _pick_largest_rect(valid_zones)
                    foyer_zone = _pick_foyer_rect(valid_zones, main_zone)
                    reserved = all_doors
                    if style == "hotel" and r_role == "guest":
                        if has_balcony_door:
                            # Link the balcony to the room entry in the common straight-through layout.
                            route_w = min(1.25, rw * 0.28)
                            if abs(door_at - bal_door_x) < 0.06:
                                reserved = all_doors + [Rect(min(door_at, bal_door_x) - route_w / 2, wz,
                                                             abs(door_at - bal_door_x) + route_w, wd)]
                            else:
                                turn = min(wz + (bath_rect.d + 0.66 if bath_rect else wd * 0.42), wz + wd - 1.50)
                                lane = 1.04
                                reserved = all_doors + [
                                    Rect(door_at - lane / 2, wz, lane, turn - wz + lane / 2),
                                    Rect(min(door_at, bal_door_x) - lane / 2, turn - lane / 2,
                                         abs(door_at - bal_door_x) + lane, lane),
                                    Rect(bal_door_x - lane / 2, turn, lane, wz + wd - turn),
                                ]
                        first_bed = fx_counter
                        fx_counter = _place_hotel_beds(fixtures, placed_floor_boxes, valid_zones, r_id, r_label,
                                                       ri, y0, f, is_front, stair_clear, reserved, corr_rect, fx_counter)
                        if fx_counter == first_bed:
                            single_label = r_label.split(" · ")[0] + " · Single Room"
                            fx_counter = _place_hotel_beds(fixtures, placed_floor_boxes, valid_zones, r_id, single_label,
                                                           ri, y0, f, is_front, stair_clear, reserved, corr_rect, fx_counter)
                            if fx_counter > first_bed:
                                room_entry["label"] = single_label
                    if style == "hotel" and r_role == "lounge":
                        selected_fixtures = _hotel_breakfast_fixtures(r_rect, y0)
                    else:
                        selected_fixtures = _fixtures_for_room(
                            r_role, r_label, main_zone, y0, f, is_front=is_front, foyer_rect=foyer_zone,
                            bath_on_right=bath_on_right, has_balcony_door=has_balcony_door,
                        )
                    placed_kinds: set[str] = set()
                    for fx in selected_fixtures:
                        if style == "hotel":
                            fx["room_id"] = r_id
                            if r_role == "guest" and fx["kind"] in ("bed_king", "bed_twin", "nightstand"):
                                continue
                            if r_role == "guest" and fx["kind"] == "wardrobe" and "wardrobe" in placed_kinds:
                                continue
                        first_available_id = fx_counter
                        fx_counter = _try_place_fixture(
                            fixtures, placed_floor_boxes, fx, valid_zones,
                            stair_clear, reserved, corr_rect, fx_counter, wall_margin=0.10,
                        )
                        if fx_counter > first_available_id:
                            placed_kinds.add(fx["kind"])
                        if style == "apartment" and fx_counter == first_available_id and fx["kind"] == "bed_king":
                            x, y, z = fx["center"]
                            # Recover a usable sleeping area if the centered layout hits a doorway.
                            for dx in (-0.75, 0.75, -1.10, 1.10):
                                candidate = dict(fx, center=[round(x + dx, 4), y, z])
                                fx_counter = _try_place_fixture(
                                    fixtures, placed_floor_boxes, candidate, valid_zones,
                                    stair_clear, all_doors, corr_rect, fx_counter, wall_margin=0.10,
                                )
                                if fx_counter > first_available_id:
                                    break
        else:
            if (style == "hotel" or commerce) and f == 0:
                doors_f[0]["room_id"] = "L0:front"
            front_edge = part_z + PARTITION_THICKNESS * 0.5
            back_edge = part_z - PARTITION_THICKNESS * 0.5
            f_rect = Rect(usable.x, front_edge, usable.w, usable.z2 - front_edge)
            b_rect = Rect(usable.x, usable.z, usable.w, back_edge - usable.z)
            f_lbl = front_label if f == 0 else ("Upper Hall" if style.startswith("shophouse") else "Upper Office")
            b_lbl = back_label if f == 0 else ("Bedroom" if style.startswith("shophouse") else "Study & Stair")
            f_role = "retail" if (f == 0 and style.startswith("shophouse")) else ("lobby" if f == 0 else "living")
            b_role = "service" if f == 0 else "bedroom"

            rooms_f.append({
                "id": f"L{f}:front", "label": f_lbl, "role": f_role, "floor": f,
                "floor_material": _floor_material_for_room(f_role, f_lbl, f * 2),
                "rect": f_rect.to_dict(),
            })
            rooms_f.append({
                "id": f"L{f}:back", "label": b_lbl, "role": b_role, "floor": f,
                "floor_material": _floor_material_for_room(b_role, b_lbl, f * 2 + 1),
                "rect": b_rect.to_dict(),
            })

            p_rect = Rect(pass_x - pass_w * 0.5, part_z - PARTITION_THICKNESS * 0.5, pass_w, PARTITION_THICKNESS)
            if style == "hotel" or commerce:
                all_doors.append(pass_clear)
            doors_f.append({
                "id": f"L{f}:passage",
                "floor": f,
                "kind": "interior",
                "mechanic": "hinged",
                "axis": "x",
                "at": round(pass_x, 4),
                "line": round(part_z, 4),
                "width": round(pass_w, 4),
                "height": door_height,
                "rect": p_rect.to_dict(),
                "default_open": False,
                "room_id": f"L{f}:front",
            })
            walls_f.append({
                "id": f"L{f}:partition",
                "axis": "x",
                "line": round(part_z, 4),
                "start": round(usable.x, 4),
                "end": round(usable.x2, 4),
                "thickness": PARTITION_THICKNESS,
                "openings": [{"at": round(pass_x, 4), "width": round(pass_w, 4), "height": door_height, "kind": "door"}],
            })

            # Upper-floor front balcony for shophouses / compact buildings when balcony_depth > 0.2
            has_balcony_door_compact = False
            if f > 0 and balcony_depth > 0.2 and balcony_access != "none":
                bal_id = f"balcony_{bal_counter}"
                bal_pad = 0.22 if usable.w < 6.0 else 0.35
                bal_rect = Rect(usable.x + bal_pad, usable.z2 + WALL_THICKNESS, max(1.6, usable.w - 2.0 * bal_pad), balcony_depth)
                balconies.append({
                    "id": bal_id,
                    "floor": f,
                    "rect": bal_rect.to_dict(),
                    "railing_height": round(balcony_railing_height, 4),
                    "access": balcony_access,
                    "room_id": f"L{f}:front",
                })
                bal_counter += 1
                if balcony_access in ("sliding_door", "hinged_door"):
                    left_lim = max(usable.x + 0.52, bal_rect.x + 0.16)
                    right_lim = min(usable.x2 - 0.52, bal_rect.x2 - 0.16)
                    clear_span = right_lim - left_lim
                    if balcony_access == "sliding_door" and clear_span >= 1.50:
                        bdw = round(_clamp(clear_span - 0.60, 1.50, 2.20), 4)
                        bdh = 2.25
                        b_mech = "sliding"
                    elif clear_span >= 1.05:
                        bdw = 1.05
                        bdh = 2.20
                        b_mech = "hinged"
                    else:
                        bdw = 0.0
                        bdh = 0.0
                        b_mech = ""
                    if bdw > 0.0:
                        bal_door_x = round((left_lim + right_lim) * 0.5, 4)
                        bal_line = round(usable.z2 + WALL_THICKNESS * 0.5, 4)
                        bal_door_rect = Rect(bal_door_x - bdw * 0.5, usable.z2, bdw, WALL_THICKNESS)
                        doors_f.append({
                            "id": f"L{f}:balcony_door_{bal_counter - 1}",
                            "floor": f,
                            "kind": "balcony",
                            "mechanic": b_mech,
                            "axis": "x",
                            "at": bal_door_x,
                            "line": bal_line,
                            "width": bdw,
                            "height": bdh,
                            "rect": bal_door_rect.to_dict(),
                            "default_open": False,
                            "room_id": f"L{f}:front",
                            "balcony_id": bal_id,
                        })
                        all_doors.append(Rect(bal_door_x - bdw * 0.5 - 0.10, usable.z2 - 1.35, bdw + 0.20, 1.35))
                        has_balcony_door_compact = True

            placed_floor_boxes = []
            empty_corr = Rect(0.0, 0.0, 0.0, 0.0)
            front_fixtures = _fixtures_for_room(f_role, f_lbl, f_rect, y0, f, is_front=True, has_balcony_door=has_balcony_door_compact)
            if commerce and f == 0 and f_role == "retail":
                left = min(ent_x, pass_x) - 0.73
                route = Rect(left, f_rect.z, abs(ent_x - pass_x) + 1.46, f_rect.d)
                all_doors.append(route)
                for fx in front_fixtures:
                    if fx["kind"] == "reception_counter":
                        fx["color"] = "#785333"
            for fx in front_fixtures:
                fx_counter = _try_place_fixture(
                    fixtures, placed_floor_boxes, fx, [f_rect],
                    stair_clear, all_doors, empty_corr, fx_counter, wall_margin=0.14,
                )
            for fx in _fixtures_for_room(b_role, b_lbl, b_rect, y0, f, is_front=False):
                if commerce and b_role == "bedroom" and fx["kind"].startswith("bed_"):
                    fx["accent"] = "#877046"
                fx_counter = _try_place_fixture(
                    fixtures, placed_floor_boxes, fx, [b_rect],
                    stair_clear, all_doors, empty_corr, fx_counter, wall_margin=0.14,
                )

        corridors_f = [r for r in rooms_f if r["role"] == "corridor"]
        slab_rects = compute_slab_rects_for_floor(bounds, WALL_THICKNESS, f, stairs_out)

        floors.append({
            "floor": f,
            "elevation": round(y0, 4),
            "rooms": rooms_f,
            "corridors": corridors_f,
            "doors": doors_f,
            "walls": walls_f,
            "slab_rects": slab_rects,
        })

    # Floorplan-coupled, density-aware window placement (NEVER crosses partition walls, corners, entrances, or stairs!)
    windows = _place_floorplan_windows(
        floors=floors,
        usable=usable,
        story_h=story_h,
        ent_x=ent_x,
        ent_w=ent_w,
        stairs_out=stairs_out,
        window_density=window_density,
    )

    return {
        "floors": floors,
        "windows": windows,
        "balconies": balconies,
        "fixtures": fixtures,
    }


def _subtract_intervals_1d(start: float, end: float, blocked: list[tuple[float, float]]) -> list[tuple[float, float]]:
    if end <= start + 1e-4:
        return []
    spans = [(start, end)]
    for b0, b1 in sorted(blocked):
        nxt: list[tuple[float, float]] = []
        for s0, s1 in spans:
            if b1 <= s0 + 1e-4 or b0 >= s1 - 1e-4:
                nxt.append((s0, s1))
            else:
                if b0 > s0 + 0.01:
                    nxt.append((s0, b0))
                if b1 < s1 - 0.01:
                    nxt.append((b1, s1))
        spans = nxt
    return spans


def _place_floorplan_windows(
    *,
    floors: list[dict[str, Any]],
    usable: Rect,
    story_h: float,
    ent_x: float,
    ent_w: float,
    stairs_out: list[dict[str, Any]],
    window_density: float,
) -> list[dict[str, Any]]:
    """Place architectural windows strictly inside per-room clear exterior wall spans.

    Enforces:
    - >= 0.52m from building exterior corners (pilasters)
    - >= 0.36m solid pier margin on EACH side of every interior partition wall T-junction
      (including en-suite bathroom walls & corridor walls)
    - >= 0.48m pier margin on each side of main entrance doorway
    - Stair cores omitted (never cut by treads/slabs)
    - Bathrooms/washrooms receive high narrow transom windows (sill >= 1.55m, h <= 0.65m, w <= 0.75m)
    - Vertical alignment preference with floor below when both floors share a clear span
    """
    windows: list[dict[str, Any]] = []
    win_counter = 0

    facades: list[dict[str, Any]] = [
        {"name": "front", "axis": "x", "line": usable.z2 + WALL_THICKNESS * 0.5, "face_coord": usable.z2, "u0": usable.x, "u1": usable.x2},
        {"name": "back", "axis": "x", "line": usable.z - WALL_THICKNESS * 0.5, "face_coord": usable.z, "u0": usable.x, "u1": usable.x2},
    ]
    # Standalone buildings (>= 9.5m wide) also get side-facade windows; narrow row shophouses stay front+back
    if usable.w >= 9.5 and usable.d >= 9.5:
        facades.extend([
            {"name": "left", "axis": "z", "line": usable.x - WALL_THICKNESS * 0.5, "face_coord": usable.x, "u0": usable.z, "u1": usable.z2},
            {"name": "right", "axis": "z", "line": usable.x2 + WALL_THICKNESS * 0.5, "face_coord": usable.x2, "u0": usable.z, "u1": usable.z2},
        ])

    prev_floor_centers: dict[str, list[float]] = {}

    for fl in floors:
        f = int(fl["floor"])
        y0 = float(fl["elevation"])
        std_bottom = round(y0 + 0.95, 4)
        std_top = round(y0 + min(story_h - 0.55, 2.45), 4)
        transom_bottom = round(y0 + 1.60, 4)
        transom_top = round(min(y0 + story_h - 0.45, y0 + 2.20), 4)
        cur_floor_centers: dict[str, list[float]] = {}

        for fac in facades:
            fname = fac["name"]
            axis = fac["axis"]
            line = fac["line"]
            face_c = fac["face_coord"]
            u_min, u_max = fac["u0"], fac["u1"]

            # 1. Collect all blocking intervals along this facade tangent
            blocked: list[tuple[float, float]] = [
                (u_min, u_min + 0.52),
                (u_max - 0.52, u_max),
            ]
            # Ground-floor main entrance & upper-floor balcony doors on front facade
            if f == 0 and fname == "front":
                blocked.append((ent_x - ent_w * 0.5 - 0.48, ent_x + ent_w * 0.5 + 0.48))
            if fname == "front":
                for d in fl.get("doors", []):
                    if d.get("kind") == "balcony":
                        dat = float(d["at"])
                        dw = float(d["width"])
                        blocked.append((dat - dw * 0.5 - 0.36, dat + dw * 0.5 + 0.36))

            # Every interior partition wall approaching or touching this exterior facade (including bathroom walls!)
            for w in fl.get("walls", []):
                w_axis = w["axis"]
                w_line = float(w["line"])
                w_start = float(w["start"])
                w_end = float(w["end"])
                w_half = float(w.get("thickness", PARTITION_THICKNESS)) * 0.5
                if w_axis != axis:
                    # Orthogonal wall T-junction hitting this facade
                    touches = (
                        (fname in ("front", "right") and w_end >= face_c - 0.40)
                        or (fname in ("back", "left") and w_start <= face_c + 0.40)
                    )
                    if touches:
                        blocked.append((w_line - w_half - 0.36, w_line + w_half + 0.36))
                else:
                    # Parallel interior wall sitting right inside this facade
                    if abs(w_line - face_c) < 0.45:
                        blocked.append((w_start - 0.36, w_end + 0.36))

            # Stair core flights/landings approaching this facade on this floor (or arriving on this floor)
            for st in stairs_out:
                if int(st["from_floor"]) != f and int(st["to_floor"]) != f:
                    continue
                sr = Rect.from_dict(st["rect"])
                if axis == "x":
                    near = (fname == "front" and sr.z2 >= face_c - 0.60) or (fname == "back" and sr.z <= face_c + 0.60)
                    if near:
                        blocked.append((sr.x - 0.36, sr.x2 + 0.36))
                else:
                    near = (fname == "right" and sr.x2 >= face_c - 0.60) or (fname == "left" and sr.x <= face_c + 0.60)
                    if near:
                        blocked.append((sr.z - 0.36, sr.z2 + 0.36))

            # 2. Collect per-room facade segments (using floor_rects if room had an en-suite bath carved out!)
            room_spans: list[tuple[dict[str, Any], float, float]] = []
            for rm in fl.get("rooms", []):
                sub_rects = [Rect.from_dict(r) for r in (rm.get("floor_rects") or [rm["rect"]])]
                for sr in sub_rects:
                    if fname == "front" and sr.z2 >= face_c - 0.12:
                        room_spans.append((rm, sr.x, sr.x2))
                    elif fname == "back" and sr.z <= face_c + 0.12:
                        room_spans.append((rm, sr.x, sr.x2))
                    elif fname == "left" and sr.x <= face_c + 0.12:
                        room_spans.append((rm, sr.z, sr.z2))
                    elif fname == "right" and sr.x2 >= face_c - 0.12:
                        room_spans.append((rm, sr.z, sr.z2))

            placed_centers: list[float] = []
            below_centers = prev_floor_centers.get(fname, [])

            # 3. Place windows strictly inside each room's clear sub-spans
            for rm, ru0, ru1 in room_spans:
                rm_role = str(rm.get("role", ""))
                rm_id = str(rm.get("id", ""))
                clear_spans = _subtract_intervals_1d(max(u_min, ru0), min(u_max, ru1), blocked)
                for c0, c1 in clear_spans:
                    span_len = c1 - c0
                    if rm_role in ("bathroom", "washroom"):
                        # High narrow frosted transom window for bathrooms (omit if < 1.05m clear)
                        if span_len < 1.05:
                            continue
                        w_width = round(_clamp(span_len - 0.30, 0.52, 0.75), 4)
                        w_at = round((c0 + c1) * 0.5, 4)
                        windows.append({
                            "id": f"win_{win_counter}",
                            "floor": f,
                            "facade": fname,
                            "axis": axis,
                            "line": round(line, 4),
                            "at": w_at,
                            "width": w_width,
                            "bottom": transom_bottom,
                            "top": transom_top,
                            "room_id": rm_id,
                            "style": "transom",
                        })
                        placed_centers.append(w_at)
                        win_counter += 1
                    else:
                        if span_len < 0.95:
                            continue
                        w_width = round(min(1.35, max(0.78, span_len - 0.22)), 4)
                        min_pier = 0.72
                        pitch = _clamp(3.6 / window_density, 2.15, 7.2)
                        max_fit = max(1, int(math.floor((span_len + min_pier) / (w_width + min_pier))))
                        desired = max(1, int(round((span_len + 0.35) / pitch)))
                        n_win = max(1, min(max_fit, desired))

                        # Prefer vertical alignment with floor below when valid
                        aligned = [
                            pc for pc in below_centers
                            if c0 + w_width * 0.5 <= pc <= c1 - w_width * 0.5
                        ]
                        # Ensure aligned centers have adequate spacing
                        clean_aligned: list[float] = []
                        for pc in sorted(aligned):
                            if not clean_aligned or pc - clean_aligned[-1] >= w_width + min_pier - 0.05:
                                clean_aligned.append(pc)

                        if len(clean_aligned) == n_win:
                            centers = clean_aligned
                        else:
                            # Balanced even distribution inside [c0, c1]
                            if n_win == 1:
                                centers = [(c0 + c1) * 0.5]
                            else:
                                pad = w_width * 0.5 + min(0.45, (span_len - n_win * w_width) / (2.0 * n_win))
                                centers = [
                                    _lerp(c0 + pad, c1 - pad, float(i) / float(n_win - 1))
                                    for i in range(n_win)
                                ]

                        for w_at_raw in centers:
                            w_at = round(w_at_raw, 4)
                            windows.append({
                                "id": f"win_{win_counter}",
                                "floor": f,
                                "facade": fname,
                                "axis": axis,
                                "line": round(line, 4),
                                "at": w_at,
                                "width": w_width,
                                "bottom": std_bottom,
                                "top": std_top,
                                "room_id": rm_id,
                                "style": "standard",
                            })
                            placed_centers.append(w_at)
                            win_counter += 1

            cur_floor_centers[fname] = sorted(placed_centers)
        prev_floor_centers = cur_floor_centers

    return windows


def _room_role_and_label(style: str, floor_idx: int, is_front: bool, idx: int) -> dict[str, str]:
    if style == "office":
        if floor_idx == 0 and is_front:
            return {"role": "lobby", "label": "Reception" if idx == 0 else "Waiting Lounge"}
        if not is_front and idx == 0:
            return {"role": "washroom", "label": "Restrooms"}
        if is_front and idx == 1:
            return {"role": "meeting", "label": "Meeting Room"}
        return {"role": "office", "label": f"Open Office {idx + 1}"}
    if style == "hotel":
        if floor_idx == 0 and is_front:
            return {"role": "lobby", "label": "Hotel Desk" if idx == 0 else "Lounge"}
        if floor_idx == 0 and not is_front:
            return {"role": "service", "label": "Back of House"}
        kinds = ("King Suite", "Twin Room", "Deluxe Room")
        return {"role": "guest", "label": kinds[idx % len(kinds)]}
    if style == "apartment":
        if floor_idx == 0 and is_front:
            return {"role": "lobby", "label": "Mail & Lobby" if idx == 0 else "Shop Unit"}
        letters = ("A", "B", "C")
        return {"role": "unit", "label": f"Unit {floor_idx + 1}{letters[idx % 3]}"}
    if floor_idx == 0 and is_front:
        return {"role": "lobby", "label": f"Public Hall {idx + 1}"}
    return {"role": "office", "label": f"Civic Room {idx + 1}"}


def _floor_material_for_room(role: str, label: str, variant_idx: int) -> str:
    if role in ("corridor", "stair_hall"):
        return "floor_corridor"
    if role in ("lobby", "lounge"):
        return "floor_lobby"
    if role in ("bathroom", "washroom"):
        return "floor_bath"
    if role == "meeting":
        return "floor_meeting"
    if role == "office":
        return "floor_office"
    if role == "retail":
        return "floor_retail"
    if role == "service":
        return "floor_service"
    if role in ("guest", "unit", "bedroom", "living"):
        low = label.lower()
        if "suite" in low:
            return "floor_guest_lavender"
        if "twin" in low or "bedroom" in low:
            return "floor_guest_sage"
        palette = ("floor_guest_honey", "floor_guest_sage", "floor_guest_lavender")
        return palette[variant_idx % len(palette)]
    return "floor"


def _pick_largest_rect(rects: list[Rect]) -> Rect:
    return max(rects, key=lambda r: r.w * r.d)


def _pick_foyer_rect(rects: list[Rect], main: Rect) -> Rect | None:
    others = [r for r in rects if r != main]
    if not others:
        return None
    return max(others, key=lambda r: r.w * r.d)


def _mk_fixture(
    floor_idx: int,
    role: str,
    kind: str,
    x: float,
    y: float,
    z: float,
    sx: float,
    sy: float,
    sz: float,
    color: str,
    facing: str = "+z",
) -> dict[str, Any]:
    return {
        "floor": floor_idx,
        "role": role,
        "kind": kind,
        "facing": facing,
        "center": [round(x, 4), round(y, 4), round(z, 4)],
        "size": [round(sx, 4), round(sy, 4), round(sz, 4)],
        "color": color,
        "collides": True,
    }


def _public_lobby_fixtures(room: Rect, aisle: Rect, y: float, *, commerce: bool = False) -> list[dict[str, Any]]:
    wings = [(room.x, aisle.x), (aisle.x2, room.x2)]
    (desk_lo, desk_hi), (seat_lo, seat_hi) = sorted(wings, key=lambda wing: wing[1] - wing[0])
    if desk_hi - desk_lo < 1.8:
        desk_lo, desk_hi = seat_lo, seat_lo + (seat_hi - seat_lo) * 0.43
        seat_lo = desk_hi
    desk_x = (desk_lo + desk_hi) / 2
    seat_x = (seat_lo + seat_hi) / 2
    desk_w = min(2.75, desk_hi - desk_lo - 0.28)
    seat_w = min(2.30, seat_hi - seat_lo - 0.30)
    seating_z = room.z2 - 0.76
    furniture = [
        _mk_fixture(0, "lobby", "reception_counter", desk_x, y + 0.52, room.cz, desk_w, 1.04, 0.82, "#365148"),
        _mk_fixture(0, "lobby", "sofa", seat_x, y + 0.42, seating_z, seat_w, 0.84, 0.86, "#52796e", "-z"),
        _mk_fixture(0, "lobby", "coffee_table", seat_x, y + 0.23, seating_z - 1.12, 1.35, 0.46, 0.66, "#b48b57"),
        _mk_fixture(0, "lobby", "sofa", seat_x, y + 0.42, seating_z - 2.24, seat_w, 0.84, 0.86, "#a86c47"),
        _mk_fixture(0, "lobby", "archive_cabinet", desk_x, y + 0.41, room.z + 0.47, desk_w, 0.82, 0.45, "#775b42"),
    ]
    if commerce:
        for item, color in zip(furniture, ("#344855", "#496879", "#97826a", "#637869", "#655956")):
            item["color"] = color
    for fx in furniture:
        fx["room_id"] = "L0:lobby"
    return [fx for fx in furniture if min(fx["size"]) > 0]


def _hotel_breakfast_fixtures(room: Rect, y: float) -> list[dict[str, Any]]:
    options = []
    for u in (0.25, 0.75):
        x = room.x + room.w * u
        z = room.z + 2.65
        options.extend([
            _mk_fixture(0, "lounge", "sofa", x, y + 0.40, z - 1.06, 1.56, 0.80, 0.77, "#496b61"),
            _mk_fixture(0, "lounge", "coffee_table", x, y + 0.33, z, 1.16, 0.66, 0.64, "#bd9a68"),
            _mk_fixture(0, "lounge", "waiting_bench", x, y + 0.23, z + 0.91, 1.35, 0.46, 0.46, "#9c754f"),
        ])
    return options


def _place_hotel_beds(fixtures, boxes, zones, room_id, label, variant, y, floor, front,
                      stair_clear, reserved, corridor, counter):
    twin = "Twin" in label
    single = "Single" in label
    bed_width = 1.0 if (twin or single) else 1.74
    bed_depth = 2.0 if (twin or single) else 2.06
    accent = ("#407a73", "#ad6e46", "#74658e")[variant % 3]
    # Test the beds and bedside table together before reserving their footprints.
    bed_clusters = (((-0.825, 0.825), (0.0,)), ((-1.65, 1.65), (-2.46, 2.46))) if twin else (
        ((0.0,), (bed_width / 2 + 0.34,)), ((0.0,), (-bed_width / 2 - 0.34,)),
    )
    for zone in sorted(zones, key=lambda r: r.w * r.d, reverse=True):
        x_candidates = sorted((zone.x + zone.w * u / 40 for u in range(1, 40)), key=lambda x: abs(x - zone.cx))
        for facing in (("+z", "-z") if front else ("-z", "+z")):
            direction = 1 if facing == "+z" else -1
            head_z = zone.z + 0.16 if direction == 1 else zone.z2 - 0.16
            for x in x_candidates:
                for bed_offsets, stand_offsets in bed_clusters:
                    bed_z = head_z + direction * bed_depth / 2
                    table_z = head_z + direction * 0.39
                    group = [_mk_fixture(floor, "guest", "bed_twin" if (twin or single) else "bed_king", x + dx,
                                         y + 0.48, bed_z, bed_width, 0.96, bed_depth, accent, facing)
                             for dx in bed_offsets]
                    group.extend(_mk_fixture(floor, "guest", "nightstand", x + dx, y + 0.30,
                                             table_z, 0.46, 0.60, 0.44, "#886748", facing) for dx in stand_offsets)
                    trial, trial_boxes = [], list(boxes)
                    for item in group:
                        item.update(room_id=room_id, accent=accent)
                        if item["kind"].startswith("bed_") and front and facing == "+z" and len(zones) == 1:
                            item["art_wall_z"] = round(zone.z + PARTITION_THICKNESS / 2, 4)
                        next_id = counter + len(trial)
                        if _try_place_fixture(trial, trial_boxes, item, zones, stair_clear, reserved, corridor,
                                              next_id, wall_margin=0.12) == next_id:
                            break
                    if len(trial) == len(group):
                        fixtures.extend(trial)
                        boxes[:] = trial_boxes
                        return counter + len(trial)
    return counter


def _fixtures_for_bathroom(
    rect: Rect,
    y0: float,
    floor_idx: int,
    *,
    is_front: bool,
    door_on_left: bool,
) -> list[dict[str, Any]]:
    """Populate an en-suite bathroom with bathtub/shower, vanity+sink, and toilet (clear of door!)."""
    out: list[dict[str, Any]] = []
    # Tub along the far wall away from the corridor-side doorway
    tub_w = min(1.58, rect.w - 0.14)
    tub_d = 0.64
    tub_x = (rect.x2 - tub_w * 0.5 - 0.04) if door_on_left else (rect.x + tub_w * 0.5 + 0.04)
    tub_z = (rect.z2 - tub_d * 0.5 - 0.04) if is_front else (rect.z + tub_d * 0.5 + 0.04)
    out.append(_mk_fixture(floor_idx, "bathroom", "bathtub", tub_x, y0 + 0.27, tub_z, tub_w, 0.54, tub_d, "#aed0cd", "-z" if is_front else "+z"))

    # Vanity + sink & toilet along corridor-side wall, tucked into the corner opposite the door
    van_w, van_d = 0.68, 0.44
    toi_w, toi_d = 0.40, 0.54
    near_z = (rect.z + 0.04) if is_front else (rect.z2 - 0.04)
    if door_on_left:
        van_x = rect.x2 - van_w * 0.5 - 0.04
        toi_x = rect.x2 - van_w - toi_w * 0.5 - 0.16
    else:
        van_x = rect.x + van_w * 0.5 + 0.04
        toi_x = rect.x + van_w + toi_w * 0.5 + 0.16
    van_cz = (near_z + van_d * 0.5) if is_front else (near_z - van_d * 0.5)
    toi_cz = (near_z + toi_d * 0.5) if is_front else (near_z - toi_d * 0.5)
    facing = "+z" if is_front else "-z"
    out.append(_mk_fixture(floor_idx, "bathroom", "vanity", van_x, y0 + 0.44, van_cz, van_w, 0.88, van_d, "#d0c5ad", facing))
    out.append(_mk_fixture(floor_idx, "bathroom", "toilet", toi_x, y0 + 0.38, toi_cz, toi_w, 0.76, toi_d, "#f7f5ec", facing))
    return out


def _fixtures_for_room(
    role: str,
    label: str,
    rect: Rect,
    y0: float,
    floor_idx: int,
    *,
    is_front: bool = True,
    foyer_rect: Rect | None = None,
    bath_on_right: bool = True,
    has_balcony_door: bool = False,
) -> list[dict[str, Any]]:
    out: list[dict[str, Any]] = []
    cx, cz = rect.cx, rect.cz

    if role == "lobby":
        # Reception counter + waiting lounge seating + coffee table
        rec_w = min(2.8, rect.w * 0.36)
        rec_z = rect.z + min(1.8, rect.d * 0.32) if is_front else rect.z2 - min(1.8, rect.d * 0.32)
        out.append(_mk_fixture(floor_idx, role, "reception_counter", cx, y0 + 0.52, rec_z, rec_w, 1.04, 0.82, "#9f7b5b", "+z" if is_front else "-z"))
        if rect.w >= 6.0 and rect.d >= 4.2:
            lz = rect.z2 - 1.55 if is_front else rect.z + 1.55
            out.append(_mk_fixture(floor_idx, role, "sofa", rect.x + 1.65, y0 + 0.38, lz, 1.85, 0.76, 0.78, "#758d7f", "-z" if is_front else "+z"))
            out.append(_mk_fixture(floor_idx, role, "coffee_table", rect.x + 1.65, y0 + 0.22, lz + (-0.95 if is_front else 0.95), 1.10, 0.44, 0.56, "#b6946e", "+z"))
            out.append(_mk_fixture(floor_idx, role, "waiting_bench", rect.x2 - 1.55, y0 + 0.24, lz, 1.55, 0.48, 0.52, "#a68262", "-z" if is_front else "+z"))
    elif role == "retail":
        # Checkout counter + parallel display shelving aisles
        chk_w = min(2.4, rect.w * 0.38)
        out.append(_mk_fixture(floor_idx, role, "reception_counter", rect.x2 - chk_w * 0.5 - 0.45, y0 + 0.50, rect.z + 1.25, chk_w, 1.0, 0.76, "#9f7b5b", "+z"))
        cols = max(1, min(4, int((rect.w - 2.2) / 2.6)))
        for ci in range(cols):
            sx = _lerp(rect.x + 1.25, rect.x2 - 1.55, (float(ci) + 0.5) / float(cols)) if cols > 1 else (rect.x + 1.25)
            for rz in (rect.cz + 0.9, rect.cz - 0.9):
                out.append(_mk_fixture(floor_idx, role, "retail_shelf", sx, y0 + 0.72, rz, 1.65, 1.44, 0.58, "#a68262", "+z"))
    elif role == "office":
        # Multi-desk workstation clusters (desk + monitor + chair) + archive credenza
        cols = max(1, min(3, int((rect.w - 1.0) / 2.35)))
        rows = 2 if rect.d >= 6.4 else 1
        for r_i in range(rows):
            dz = _lerp(rect.z + 1.65, rect.z2 - 1.65, (float(r_i) + 0.5) / float(rows)) if rows > 1 else cz
            for c_i in range(cols):
                dx = _lerp(rect.x + 1.15, rect.x2 - 1.15, (float(c_i) + 0.5) / float(cols)) if cols > 1 else cx
                out.append(_mk_fixture(floor_idx, role, "desk_workstation", dx, y0 + 0.50, dz, 1.38, 1.00, 1.18, "#d6be98", "-z" if is_front else "+z"))
        # Credenza / archive cabinet along window or side wall
        out.append(_mk_fixture(floor_idx, role, "archive_cabinet", rect.x + 0.45, y0 + 0.72, cz, 0.52, 1.44, min(1.8, rect.d * 0.35), "#8f7a62", "+x"))
    elif role == "meeting":
        # Conference table + tucked chairs + wall sideboard
        tw = min(3.4, rect.w * 0.52)
        td = min(2.15, rect.d * 0.48)
        out.append(_mk_fixture(floor_idx, role, "conference_table", cx, y0 + 0.40, cz, tw, 0.80, td, "#d6be98", "+z"))
        side_z = rect.z2 - 0.48 if is_front else rect.z + 0.48
        out.append(_mk_fixture(floor_idx, role, "archive_cabinet", cx, y0 + 0.44, side_z, min(2.0, rect.w * 0.36), 0.88, 0.48, "#9f7b5b", "-z" if is_front else "+z"))
    elif role in ("guest", "unit", "bedroom"):
        # Hotel / apartment / shophouse bedroom cluster: bed(s) + nightstands + wardrobe + desk/lounge!
        is_twin = "twin" in label.lower()
        if is_front and has_balcony_door:
            # Place bed against interior/corridor-side wall facing the balcony view so balcony door stays 100% clear!
            bed_z = rect.z + 1.22
            bed_facing = "+z"
        else:
            bed_z = (rect.z2 - 1.30) if is_front else (rect.z + 1.30)
            bed_facing = "-z" if is_front else "+z"
        if is_twin and rect.w >= 4.2:
            # Two twin beds with shared center nightstand
            out.append(_mk_fixture(floor_idx, role, "bed_twin", cx - 1.05, y0 + 0.46, bed_z, 1.08, 0.92, 1.96, "#f3ecda", bed_facing))
            out.append(_mk_fixture(floor_idx, role, "bed_twin", cx + 1.05, y0 + 0.46, bed_z, 1.08, 0.92, 1.96, "#f3ecda", bed_facing))
            ns_z = (bed_z + 0.65) if bed_facing == "-z" else (bed_z - 0.65)
            out.append(_mk_fixture(floor_idx, role, "nightstand", cx, y0 + 0.28, ns_z, 0.46, 0.56, 0.44, "#9f7b5b", bed_facing))
        else:
            # King bed + flanking nightstands
            bw = min(1.80, rect.w - 1.2)
            out.append(_mk_fixture(floor_idx, role, "bed_king", cx, y0 + 0.46, bed_z, bw, 0.92, 2.02, "#f3ecda", bed_facing))
            ns_z = (bed_z + 0.66) if bed_facing == "-z" else (bed_z - 0.66)
            for side in (-1.0, 1.0):
                out.append(_mk_fixture(floor_idx, role, "nightstand", cx + side * (bw * 0.5 + 0.34), y0 + 0.28, ns_z, 0.46, 0.56, 0.44, "#9f7b5b", bed_facing))

        # Desk workstation or lounge sofa + coffee table on opposite side of room
        if is_front and has_balcony_door:
            # Tuck desk & lounge chair to the left/right corners flanking the balcony door!
            opp_z = rect.z2 - 0.85
            if rect.w >= 5.2:
                out.append(_mk_fixture(floor_idx, role, "desk_workstation", rect.x + 0.95, y0 + 0.50, opp_z, 1.22, 1.00, 0.98, "#d6be98", "-z"))
                out.append(_mk_fixture(floor_idx, role, "sofa", rect.x2 - 1.15, y0 + 0.38, opp_z, 1.55, 0.76, 0.74, "#758d7f", "-z"))
        else:
            opp_z = (rect.z + 0.92) if is_front else (rect.z2 - 0.92)
            if rect.w >= 5.2 and rect.d >= 3.8:
                # Lounge seating corner + desk
                out.append(_mk_fixture(floor_idx, role, "sofa", rect.x + 1.25, y0 + 0.38, opp_z, 1.65, 0.76, 0.76, "#758d7f", "+z" if is_front else "-z"))
                out.append(_mk_fixture(floor_idx, role, "coffee_table", rect.x + 1.25, y0 + 0.22, opp_z + (0.85 if is_front else -0.85), 0.95, 0.44, 0.50, "#b6946e", "+z"))
                out.append(_mk_fixture(floor_idx, role, "desk_workstation", rect.x2 - 1.05, y0 + 0.50, opp_z, 1.28, 1.00, 1.02, "#d6be98", "+z" if is_front else "-z"))
            else:
                out.append(_mk_fixture(floor_idx, role, "desk_workstation", cx, y0 + 0.50, opp_z, 1.25, 1.00, 0.98, "#d6be98", "+z" if is_front else "-z"))

        # Wardrobe tucked neatly in foyer side wall or against main room side wall (respecting wall_margin >= 0.10)
        if foyer_rect is not None and foyer_rect.w >= 1.6 and foyer_rect.d >= 1.2:
            wx = (foyer_rect.x + 0.40) if bath_on_right else (foyer_rect.x2 - 0.40)
            wz_f = (foyer_rect.z2 - 0.68) if is_front else (foyer_rect.z + 0.68)
            out.append(_mk_fixture(floor_idx, role, "wardrobe", wx, y0 + 0.94, wz_f, 0.52, 1.88, min(1.05, foyer_rect.d - 0.40), "#9f7b5b", "+x" if bath_on_right else "-x"))
        if rect.w >= 3.6:
            # Side-wall wardrobe candidate in main zone (non-overlapping fallback if foyer is tight)
            wx_m = (rect.x2 - 0.40) if bath_on_right else (rect.x + 0.40)
            out.append(_mk_fixture(floor_idx, role, "wardrobe", wx_m, y0 + 0.94, cz, 0.52, 1.88, 1.15, "#9f7b5b", "-x" if bath_on_right else "+x"))
    elif role == "living":
        # Upper shophouse living hall: sofa + coffee table + desk + wardrobe
        out.append(_mk_fixture(floor_idx, role, "sofa", rect.x + 1.35, y0 + 0.38, rect.z2 - 1.0, min(1.9, rect.w * 0.45), 0.76, 0.78, "#758d7f", "-z"))
        out.append(_mk_fixture(floor_idx, role, "coffee_table", rect.x + 1.35, y0 + 0.22, rect.z2 - 1.95, 1.05, 0.44, 0.54, "#b6946e", "+z"))
        out.append(_mk_fixture(floor_idx, role, "desk_workstation", rect.x2 - 1.0, y0 + 0.50, cz, 1.26, 1.00, 1.06, "#d6be98", "-x"))
        out.append(_mk_fixture(floor_idx, role, "wardrobe", rect.x + 0.40, y0 + 0.94, rect.z + 1.0, 0.56, 1.88, 1.25, "#9f7b5b", "+x"))
    elif role == "washroom":
        # Commercial restroom: multiple toilets + wide stone vanity
        for ti in range(3):
            tx = rect.x + 0.55 + ti * 1.05
            out.append(_mk_fixture(floor_idx, role, "toilet", tx, y0 + 0.38, rect.z + 0.48, 0.46, 0.76, 0.62, "#f7f5ec", "+z"))
        out.append(_mk_fixture(floor_idx, role, "vanity", rect.x2 - 1.35, y0 + 0.44, rect.z + 0.42, min(2.0, rect.w * 0.36), 0.88, 0.54, "#d0c5ad", "+z"))
    elif role == "service":
        # Archive / stockroom / back-of-house: archive cabinets or stock racks & crates
        is_archive = "archive" in label.lower()
        cols = max(1, min(3, int((rect.w - 2.0) / 3.2)))
        for ci in range(cols):
            sx = _lerp(rect.x + 2.2, rect.x2 - 1.6, (float(ci) + 0.5) / float(cols)) if cols > 1 else cx
            if is_archive:
                out.append(_mk_fixture(floor_idx, role, "archive_cabinet", sx, y0 + 0.88, rect.z + 1.35, 1.45, 1.76, 0.72, "#6d7b74", "+z"))
                out.append(_mk_fixture(floor_idx, role, "desk_workstation", sx, y0 + 0.50, rect.cz + 0.85, 1.35, 1.00, 1.10, "#d6be98", "-z"))
            else:
                out.append(_mk_fixture(floor_idx, role, "retail_shelf", sx, y0 + 0.74, rect.z + 1.25, 1.70, 1.48, 0.64, "#9f7b5b", "+z"))
                out.append(_mk_fixture(floor_idx, role, "stock_crates", sx, y0 + 0.48, rect.cz + 0.75, 1.15, 0.96, 0.95, "#b58c5a", "+z"))
    return out


def _fixture_footprint(fx: dict[str, Any]) -> Rect:
    c = fx["center"]
    s = fx["size"]
    return Rect(c[0] - s[0] * 0.5, c[2] - s[2] * 0.5, s[0], s[2])


def _try_place_fixture(
    fixtures: list[dict[str, Any]],
    placed_boxes: list[Rect],
    fx: dict[str, Any],
    valid_zones: list[Rect],
    stair_clear: Rect,
    doors: list[Rect],
    corr: Rect,
    fx_counter: int,
    *,
    wall_margin: float = 0.12,
) -> int:
    fbox = _fixture_footprint(fx)
    if not any(z.grow(-wall_margin).encloses(fbox) for z in valid_zones):
        return fx_counter
    if stair_clear.w > 0.1 and stair_clear.intersects(fbox):
        return fx_counter
    if corr.w > 0.1 and corr.intersects(fbox):
        return fx_counter
    for d in doors:
        if d.intersects(fbox):
            return fx_counter
    for prev in placed_boxes:
        if prev.grow(0.08).intersects(fbox):
            return fx_counter
    fx["id"] = f"fx_{fx_counter}"
    fixtures.append(fx)
    placed_boxes.append(fbox)
    return fx_counter + 1
