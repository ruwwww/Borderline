"""Strict architectural validator and declarative AI-agent IR patcher for Building Forge.

Checks:
1. Schema integrity (`validate_ir_schema`).
2. Footprint, story height, entrance & passage bounds.
3. Ergonomic stairs: Blondel rule (0.57m - 0.67m), riser/tread limits, exact vertical rise match,
   `>= 2.05m` headroom under upper floor slabs, landing enclosure & connectivity, multi-floor stack alignment.
4. Unobstructed entrances: veranda column door clearance AND ground-floor interior wall clearance.
5. Safe fixtures: positive dimensions, within total height, never blocking stair landings or main entrance.
"""

from __future__ import annotations

import copy
from typing import Any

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
    SLAB_THICKNESS,
    WALL_THICKNESS,
    merge_materials,
    validate_ir_schema,
)
from .solver import Rect, compute_slab_rects_for_floor, compute_veranda


def wall_segments_for_floor(ir: dict[str, Any], floor_index: int) -> list[Rect]:
    """Compute solid interior partition wall rectangles for a floor (split around openings & stairs)."""
    floors = ir.get("floors", [])
    if floor_index < 0 or floor_index >= len(floors):
        return []
    part_t = float(ir.get("partition_thickness", PARTITION_THICKNESS))
    segments: list[Rect] = []
    for w in floors[floor_index].get("walls", []):
        axis = w["axis"]
        line = float(w["line"])
        w_start = float(w["start"])
        w_end = float(w["end"])
        thick = float(w.get("thickness", part_t))
        openings = sorted(w.get("openings", []), key=lambda o: float(o["at"]))
        cursor = w_start
        for o in openings:
            o_start = float(o["at"]) - float(o["width"]) * 0.5
            o_end = float(o["at"]) + float(o["width"]) * 0.5
            if o_start > cursor + 0.02:
                segments.append(_wall_rect(axis, line, cursor, o_start, thick))
            cursor = max(cursor, o_end)
        if w_end > cursor + 0.02:
            segments.append(_wall_rect(axis, line, cursor, w_end, thick))

    for st in ir.get("stairs", []):
        s_rect = Rect.from_dict(st["rect"]).grow(0.05)
        next_segs: list[Rect] = []
        for seg in segments:
            if seg.intersects(s_rect):
                next_segs.extend(seg.subtract(s_rect))
            else:
                next_segs.append(seg)
        segments = next_segs
    return segments


def _wall_rect(axis: str, line: float, start_pos: float, end_pos: float, thick: float) -> Rect:
    if axis == "x":
        return Rect(start_pos, line - thick * 0.5, end_pos - start_pos, thick)
    return Rect(line - thick * 0.5, start_pos, thick, end_pos - start_pos)


def validate_ir(ir: dict[str, Any]) -> dict[str, Any]:
    """Run full schema + architectural geometry + stair + clearance validation on a Building IR."""
    errors = validate_ir_schema(ir)
    if errors:
        return {"ok": False, "errors": errors, "min_headroom": 0.0, "blondel": 0.0}

    wall_t = float(ir.get("wall_thickness", WALL_THICKNESS))
    part_t = float(ir.get("partition_thickness", PARTITION_THICKNESS))
    slab_t = float(ir.get("slab_thickness", SLAB_THICKNESS))
    stories = int(ir["stories"])
    story_h = float(ir["story_height"])
    total_h = float(stories) * story_h
    bounds = Rect.from_dict(ir["bounds"])
    usable = bounds.grow(-wall_t)

    ent = ir["entrance"]
    ent_x = float(ent["x"])
    ent_w = float(ent["width"])
    ent_rect = Rect.from_dict(ent["rect"])

    pas = ir["passage"]
    pass_x = float(pas["x"])
    pass_w = float(pas["width"])
    part_z = float(ir["partition_z"])

    if usable.w <= 0.0 or usable.d <= 0.0:
        errors.append("Usable interior footprint has non-positive dimension.")
    if abs(ent_x) + ent_w * 0.5 >= usable.w * 0.5:
        errors.append("Entrance exceeds usable interior width.")
    if abs(pass_x) + pass_w * 0.5 >= usable.w * 0.5:
        errors.append("Passage exceeds usable interior width.")
    if abs(part_z) + part_t * 0.5 >= usable.d * 0.5:
        errors.append("Partition Z exceeds usable interior depth.")

    # Veranda-column door clearance check
    veranda = ir.get("veranda")
    if veranda:
        for ci, col in enumerate(veranda.get("columns", [])):
            cx = float(col["x"])
            if abs(cx - ent_x) < ent_w * 0.5 + 0.349:
                errors.append(
                    f"Veranda column {ci} at x={cx:.2f} violates main entrance clearance "
                    f"(ent_x={ent_x:.2f}, ent_w={ent_w:.2f})."
                )

    # Ground-floor interior wall entrance clearance check
    entry_clear = ent_rect.grow_individual(0.15, 1.05, 0.15, 0.0)
    for seg in wall_segments_for_floor(ir, 0):
        if seg.intersects(entry_clear):
            errors.append(f"Ground-floor interior wall {seg.to_dict()} obstructs main entrance clearance.")

    # Stair checks
    stairs = ir.get("stairs", [])
    min_headroom_seen = 999.0
    blondel_seen = 0.0
    if stories > 1 and len(stairs) < stories - 1:
        errors.append(f"Missing stair flights for {stories} stories (found {len(stairs)}).")

    first_rect: Rect | None = None
    for idx, st in enumerate(stairs):
        s_rect = Rect.from_dict(st["rect"])
        bottom_l = Rect.from_dict(st["bottom_landing"])
        top_l = Rect.from_dict(st["top_landing"])
        opening = Rect.from_dict(st["opening"])
        steps = int(st["step_count"])
        riser = float(st["riser"])
        tread = float(st["tread"])
        from_f = int(st["from_floor"])
        to_f = int(st["to_floor"])
        direction = st.get("direction", [0.0, -1.0])
        dir_z = float(direction[1])

        if not usable.grow(0.002).encloses(s_rect):
            errors.append(f"Stair {idx} footprint outside usable interior.")
        if s_rect.w < MIN_STAIR_WIDTH - 0.001 or s_rect.d < MIN_LANDING_DEPTH * 2.0 + float(steps) * tread - 0.01:
            errors.append(f"Stair {idx} footprint too small for landings + run.")
        if not s_rect.grow(0.002).encloses(bottom_l) or not s_rect.grow(0.002).encloses(top_l):
            errors.append(f"Stair {idx} landings not enclosed by stair rect.")
        if bottom_l.d < MIN_LANDING_DEPTH - 0.001 or top_l.d < MIN_LANDING_DEPTH - 0.001:
            errors.append(f"Stair {idx} landing depth below minimum {MIN_LANDING_DEPTH:.2f}m.")

        if riser < MIN_RISER - 1e-4 or riser > MAX_RISER + 1e-4:
            errors.append(f"Stair {idx} riser {riser:.3f}m out of range [{MIN_RISER}, {MAX_RISER}].")
        if tread < MIN_TREAD - 1e-4:
            errors.append(f"Stair {idx} tread {tread:.3f}m below minimum {MIN_TREAD}m.")
        if abs(float(steps) * riser - story_h) > 0.01:
            errors.append(f"Stair {idx} total rise {steps * riser:.3f}m != story_height {story_h:.3f}m.")
        blondel = 2.0 * riser + tread
        blondel_seen = blondel
        if blondel < BLONDEL_MIN - 1e-4 or blondel > BLONDEL_MAX + 1e-4:
            errors.append(f"Stair {idx} Blondel {blondel:.3f}m out of range [{BLONDEL_MIN}, {BLONDEL_MAX}].")

        # Headroom under upper floor slab
        slab_underside = story_h - slab_t
        flight_start_z = bottom_l.z if dir_z < 0.0 else bottom_l.z2
        for step_i in range(steps):
            step_top_y = float(step_i + 1) * riser
            step_z = flight_start_z + dir_z * (float(step_i) + 0.5) * tread
            if not opening.has_point(s_rect.cx, step_z):
                headroom = slab_underside - step_top_y
                min_headroom_seen = min(min_headroom_seen, headroom)
                if headroom < MIN_HEADROOM - 0.001:
                    errors.append(
                        f"Stair {idx} step {step_i} headroom {headroom:.2f}m < {MIN_HEADROOM:.2f}m."
                    )

        # Landing clearance & upper slab connectivity
        if ent_rect.grow_individual(0.0, 0.95, 0.0, 0.0).intersects(bottom_l):
            errors.append(f"Stair {idx} bottom landing blocks main entrance clearance.")

        for fx in ir.get("fixtures", []):
            fy = float(fx["center"][1])
            fbox = Rect(
                float(fx["center"][0]) - float(fx["size"][0]) * 0.5,
                float(fx["center"][2]) - float(fx["size"][2]) * 0.5,
                float(fx["size"][0]),
                float(fx["size"][2]),
            )
            if abs(fy - float(from_f) * story_h) < story_h * 0.8 and bottom_l.intersects(fbox):
                errors.append(f"Stair {idx} bottom landing blocked by fixture '{fx.get('id')}'.")

        if 0 <= to_f < len(ir["floors"]):
            upper_slabs = [Rect.from_dict(r) for r in ir["floors"][to_f].get("slab_rects", [])]
            if not any(r.grow(0.05).intersects(top_l) for r in upper_slabs):
                errors.append(f"Stair {idx} top landing has no connected upper floor slab.")

        # Multi-floor alignment
        if first_rect is None:
            first_rect = s_rect
        else:
            if abs(s_rect.x - first_rect.x) > 0.01 or abs(s_rect.z - first_rect.z) > 0.01:
                errors.append(f"Stair {idx} misaligned with ground stair stack.")

    # Fixture checks (bounds, door clearances across all floors, and non-overlap)
    entry_clearance_fx = ent_rect.grow_individual(0.0, 0.95, 0.0, 0.0)
    floor_door_clears: dict[int, list[Rect]] = {}
    for fl in ir.get("floors", []):
        fl_idx = int(fl["floor"])
        clears: list[Rect] = []
        for door in fl.get("doors", []):
            dr = Rect.from_dict(door["rect"])
            if door.get("kind") in ("entry", "balcony"):
                clears.append(dr.grow_individual(0.0, 0.95, 0.0, 0.0))
            elif door.get("axis", "x") == "x":
                clears.append(dr.grow_individual(0.0, 0.65, 0.0, 0.65))
            else:
                clears.append(dr.grow_individual(0.65, 0.0, 0.65, 0.0))
        floor_door_clears[fl_idx] = clears

    placed_by_floor: dict[int, list[tuple[str, Rect]]] = {}
    for fx in ir.get("fixtures", []):
        cx, cy, cz = (float(v) for v in fx["center"])
        sx, sy, sz = (float(v) for v in fx["size"])
        fx_id = str(fx.get("id", "?"))
        fx_floor = int(fx.get("floor", max(0, int(cy // story_h))))
        fbox = Rect(cx - sx * 0.5, cz - sz * 0.5, sx, sz)
        if sx <= 0.0 or sy <= 0.0 or sz <= 0.0:
            errors.append(f"Fixture '{fx_id}' has non-positive size.")
        if cy - sy * 0.5 < -0.001 or cy + sy * 0.5 > total_h + 0.001:
            errors.append(f"Fixture '{fx_id}' outside vertical building bounds.")
        if not usable.grow(0.005).encloses(fbox):
            errors.append(f"Fixture '{fx_id}' outside usable interior footprint.")
        if cy < story_h and entry_clearance_fx.intersects(fbox):
            errors.append(f"Fixture '{fx_id}' blocks main entrance clearance.")
        for dclear in floor_door_clears.get(fx_floor, []):
            if dclear.intersects(fbox):
                errors.append(f"Fixture '{fx_id}' on floor {fx_floor} blocks a doorway clearance.")
        for other_id, other_box in placed_by_floor.get(fx_floor, []):
            if other_box.intersects(fbox):
                errors.append(f"Fixture '{fx_id}' overlaps fixture '{other_id}' on floor {fx_floor}.")
        placed_by_floor.setdefault(fx_floor, []).append((fx_id, fbox))

    # Strict architectural window & balcony door validation
    errors.extend(validate_windows(ir))
    errors.extend(validate_balconies(ir))

    return {
        "ok": len(errors) == 0,
        "errors": errors,
        "min_headroom": round(min_headroom_seen if min_headroom_seen < 900.0 else story_h - slab_t, 4),
        "blondel": round(blondel_seen, 4),
    }


def validate_windows(ir: dict[str, Any]) -> list[str]:
    """Strictly validate every exterior window against partition walls, corners, entrances, stairs, and room ownership."""
    errors: list[str] = []
    wall_t = float(ir.get("wall_thickness", WALL_THICKNESS))
    part_t = float(ir.get("partition_thickness", PARTITION_THICKNESS))
    story_h = float(ir["story_height"])
    bounds = Rect.from_dict(ir["bounds"])
    usable = bounds.grow(-wall_t)
    ent = ir["entrance"]
    ent_x = float(ent["x"])
    ent_w = float(ent["width"])
    floors = ir.get("floors", [])
    stairs = ir.get("stairs", [])

    # Minimum required solid pier clearance (hard validator floor)
    min_pier = 0.25

    placed_by_ff: dict[tuple[int, str], list[tuple[str, float, float]]] = {}

    for win in ir.get("windows", []):
        wid = str(win.get("id", "?"))
        f = int(win["floor"])
        fname = str(win["facade"])
        axis = str(win["axis"])
        at = float(win["at"])
        w_width = float(win["width"])
        wb = float(win["bottom"])
        wt = float(win["top"])
        w0, w1 = at - w_width * 0.5, at + w_width * 0.5

        if f < 0 or f >= len(floors):
            errors.append(f"Window '{wid}' references invalid floor {f}.")
            continue

        y0 = float(f) * story_h
        y1 = y0 + story_h
        if wb < y0 + 0.35 or wt > y1 - 0.20 or wt <= wb + 0.20:
            errors.append(f"Window '{wid}' vertical bounds [{wb:.2f}, {wt:.2f}] invalid for floor {f} [{y0:.2f}, {y1:.2f}].")
        if win.get("style") == "transom":
            if wb < y0 + 1.54 or (wt - wb) > 0.66 or w_width > 0.76:
                errors.append(f"Transom window '{wid}' violates bathroom transom dimensions.")

        if fname == "front":
            face_c, u_min, u_max = usable.z2, usable.x, usable.x2
        elif fname == "back":
            face_c, u_min, u_max = usable.z, usable.x, usable.x2
        elif fname == "left":
            face_c, u_min, u_max = usable.x, usable.z, usable.z2
        elif fname == "right":
            face_c, u_min, u_max = usable.x2, usable.z, usable.z2
        else:
            errors.append(f"Window '{wid}' has unknown facade '{fname}'.")
            continue

        # 1. Corner pilaster clearance
        if w0 < u_min + min_pier - 1e-4 or w1 > u_max - min_pier + 1e-4:
            errors.append(f"Window '{wid}' on {fname} F{f} violates corner clearance ([{w0:.2f},{w1:.2f}] vs [{u_min:.2f},{u_max:.2f}]).")

        # 2. Ground entrance & upper-floor balcony door clearance
        if f == 0 and fname == "front":
            e0, e1 = ent_x - ent_w * 0.5 - min_pier, ent_x + ent_w * 0.5 + min_pier
            if w0 < e1 and w1 > e0:
                errors.append(f"Window '{wid}' overlaps main entrance clearance.")

        fl = floors[f]
        if fname == "front":
            for d in fl.get("doors", []):
                if d.get("kind") == "balcony":
                    dat = float(d["at"])
                    dw = float(d["width"])
                    if w0 < dat + dw * 0.5 + min_pier - 1e-4 and w1 > dat - dw * 0.5 - min_pier + 1e-4:
                        errors.append(f"Window '{wid}' overlaps balcony door '{d.get('id')}' clearance.")

        # 3. Interior partition wall T-junction clearance (including en-suite bathroom walls!)
        for w in fl.get("walls", []):
            w_axis = w["axis"]
            w_line = float(w["line"])
            w_start = float(w["start"])
            w_end = float(w["end"])
            w_half = float(w.get("thickness", part_t)) * 0.5
            if w_axis != axis:
                touches = (
                    (fname in ("front", "right") and w_end >= face_c - 0.40)
                    or (fname in ("back", "left") and w_start <= face_c + 0.40)
                )
                if touches:
                    p0, p1 = w_line - w_half - min_pier, w_line + w_half + min_pier
                    if w0 < p1 - 1e-4 and w1 > p0 + 1e-4:
                        errors.append(
                            f"Window '{wid}' [{w0:.2f},{w1:.2f}] on {fname} F{f} collides with interior wall "
                            f"'{w.get('id')}' at {w_line:.2f} (pier margin {min_pier}m)."
                        )
            else:
                if abs(w_line - face_c) < 0.40:
                    if w0 < w_end + min_pier - 1e-4 and w1 > w_start - min_pier + 1e-4:
                        errors.append(f"Window '{wid}' collides with parallel interior wall '{w.get('id')}'.")

        # 4. Stair core clearance
        for st in stairs:
            if int(st["from_floor"]) != f and int(st["to_floor"]) != f:
                continue
            sr = Rect.from_dict(st["rect"])
            if axis == "x":
                near = (fname == "front" and sr.z2 >= face_c - 0.45) or (fname == "back" and sr.z <= face_c + 0.45)
                if near and w0 < sr.x2 + min_pier - 1e-4 and w1 > sr.x - min_pier + 1e-4:
                    errors.append(f"Window '{wid}' on {fname} F{f} collides with stair core.")
            else:
                near = (fname == "right" and sr.x2 >= face_c - 0.45) or (fname == "left" and sr.x <= face_c + 0.45)
                if near and w0 < sr.z2 + min_pier - 1e-4 and w1 > sr.z - min_pier + 1e-4:
                    errors.append(f"Window '{wid}' on {fname} F{f} collides with stair core.")

        # 5. Single-room ownership: window must belong strictly to ONE room span (never straddling two rooms!)
        owning_rooms: set[str] = set()
        straddled_rooms: set[str] = set()
        for rm in fl.get("rooms", []):
            rm_id = str(rm.get("id", "?"))
            for r_dict in (rm.get("floor_rects") or [rm["rect"]]):
                rr = Rect.from_dict(r_dict)
                if fname == "front" and rr.z2 >= face_c - 0.12:
                    ru0, ru1 = rr.x, rr.x2
                elif fname == "back" and rr.z <= face_c + 0.12:
                    ru0, ru1 = rr.x, rr.x2
                elif fname == "left" and rr.x <= face_c + 0.12:
                    ru0, ru1 = rr.z, rr.z2
                elif fname == "right" and rr.x2 >= face_c - 0.12:
                    ru0, ru1 = rr.z, rr.z2
                else:
                    continue
                if w0 >= ru0 - 0.01 and w1 <= ru1 + 0.01:
                    owning_rooms.add(rm_id)
                elif w0 < ru1 - 0.01 and w1 > ru0 + 0.01:
                    straddled_rooms.add(rm_id)

        if len(owning_rooms) != 1 or straddled_rooms:
            errors.append(
                f"Window '{wid}' [{w0:.2f},{w1:.2f}] on {fname} F{f} must belong strictly to 1 room "
                f"(owners={sorted(owning_rooms)}, straddled={sorted(straddled_rooms)})."
            )

        # 6. No overlapping windows on same (floor, facade)
        key = (f, fname)
        for other_id, o0, o1 in placed_by_ff.get(key, []):
            if w0 < o1 - 1e-4 and w1 > o0 + 1e-4:
                errors.append(f"Window '{wid}' overlaps window '{other_id}' on {fname} F{f}.")
        placed_by_ff.setdefault(key, []).append((wid, w0, w1))

    return errors


def validate_balconies(ir: dict[str, Any]) -> list[str]:
    """Validate balcony slabs, safety railings, and balcony doors (pier clearance, deck alignment, metadata)."""
    errors: list[str] = []
    wall_t = float(ir.get("wall_thickness", WALL_THICKNESS))
    part_t = float(ir.get("partition_thickness", PARTITION_THICKNESS))
    bounds = Rect.from_dict(ir["bounds"])
    usable = bounds.grow(-wall_t)
    floors = ir.get("floors", [])
    min_pier = 0.25

    balconies_by_floor: dict[int, list[dict[str, Any]]] = {}
    for bal in ir.get("balconies", []):
        bf = int(bal["floor"])
        br = Rect.from_dict(bal["rect"])
        rh = float(bal.get("railing_height", 0.0))
        if bf < 1 or bf >= len(floors):
            errors.append(f"Balcony '{bal.get('id')}' on invalid floor {bf}.")
        if br.w < 1.2 or br.d < 0.5:
            errors.append(f"Balcony '{bal.get('id')}' dimensions too small ({br.w:.2f}x{br.d:.2f}m).")
        if rh < 0.85:
            errors.append(f"Balcony '{bal.get('id')}' railing height {rh:.2f}m < 0.85m.")
        balconies_by_floor.setdefault(bf, []).append(bal)

    for fl in floors:
        f = int(fl["floor"])
        for d in fl.get("doors", []):
            # Verify unified interactive door metadata contract on all doors
            for req_k in ("id", "floor", "kind", "mechanic", "axis", "at", "line", "width", "height", "rect", "default_open"):
                if req_k not in d:
                    errors.append(f"Door '{d.get('id', '?')}' on floor {f} missing required metadata key '{req_k}'.")
            if d.get("kind") != "balcony":
                continue
            did = str(d.get("id", "?"))
            at = float(d["at"])
            dw = float(d["width"])
            dh = float(d["height"])
            d0, d1 = at - dw * 0.5, at + dw * 0.5
            if d.get("mechanic") not in ("sliding", "hinged"):
                errors.append(f"Balcony door '{did}' has invalid mechanic {d.get('mechanic')!r}.")
            if dw < 0.90 or dh < 2.05:
                errors.append(f"Balcony door '{did}' size {dw:.2f}x{dh:.2f}m too small for walkable access.")
            # Corner clearance
            if d0 < usable.x + min_pier - 1e-4 or d1 > usable.x2 - min_pier + 1e-4:
                errors.append(f"Balcony door '{did}' violates exterior corner clearance.")
            # Partition wall T-junction clearance
            for w in fl.get("walls", []):
                if w["axis"] == "z" and float(w["end"]) >= usable.z2 - 0.40:
                    wl = float(w["line"])
                    wh = float(w.get("thickness", part_t)) * 0.5
                    if d0 < wl + wh + min_pier - 1e-4 and d1 > wl - wh - min_pier + 1e-4:
                        errors.append(f"Balcony door '{did}' collides with partition wall '{w.get('id')}' at x={wl:.2f}.")
            # Must open onto a walkable balcony slab on this floor
            matched_bal = False
            for bal in balconies_by_floor.get(f, []):
                br = Rect.from_dict(bal["rect"])
                if d0 >= br.x - 0.01 and d1 <= br.x2 + 0.01:
                    matched_bal = True
                    break
            if not matched_bal:
                errors.append(f"Balcony door '{did}' on floor {f} does not open onto a balcony slab.")

    return errors


def patch_ir(
    ir: dict[str, Any],
    patch: dict[str, Any],
    *,
    strict: bool = True,
) -> dict[str, Any]:
    """Apply declarative AI-agent/script edits to a Building IR without touching geometry code.

    Supported keys in `patch`:
    - `label`: str
    - `roof_style`: "flat" | "gable_sea" | "hip_sea"
    - `veranda_depth`: float (recomputes veranda & door-safe columns)
    - `materials`: dict of material overrides (hex string or {color, roughness, metallic, alpha})
    - `rename_rooms`: list[{"id": str, "label": str, "role": optional str}]
    - `add_fixtures`: list[{"id": optional, "floor": int, "role": str, "center": [x,y,z], "size": [sx,sy,sz], "color": str}]
    - `remove_fixtures`: list[str] (fixture IDs)
    - `add_windows`: list[dict]
    - `remove_windows`: list[str] (window IDs)
    - `add_openings`: list[{"wall_id": str, "at": float, "width": float, "height": optional float, "kind": optional str}]
    - `save_blend`: bool

    Returns a new deep-copied IR with updated `validation` field. Raises ValueError if `strict=True` and invalid.
    """
    out = copy.deepcopy(ir)

    if "label" in patch:
        out["label"] = str(patch["label"])
    if "roof_style" in patch:
        out["roof_style"] = str(patch["roof_style"])
    if "materials" in patch:
        merged = merge_materials(out.get("materials"))
        for k, v in patch["materials"].items():
            if isinstance(v, str):
                merged.setdefault(k, {"roughness": 0.85, "metallic": 0.0})["color"] = v
            elif isinstance(v, dict):
                merged.setdefault(k, {"color": "#cccccc", "roughness": 0.85, "metallic": 0.0}).update(v)
        out["materials"] = merged
    if "veranda_depth" in patch:
        vd = float(patch["veranda_depth"])
        out["veranda_depth"] = round(vd, 4)
        bounds = Rect.from_dict(out["bounds"])
        out["veranda"] = compute_veranda(
            bounds,
            vd,
            float(out["story_height"]),
            float(out["entrance"]["x"]),
            float(out["entrance"]["width"]),
        )
    if "save_blend" in patch:
        out.setdefault("assets", {})["blend"] = f"{out['id']}.blend" if patch["save_blend"] else None

    for item in patch.get("rename_rooms", []):
        target_id = item["id"]
        for fl in out.get("floors", []):
            for rm in fl.get("rooms", []):
                if rm["id"] == target_id:
                    if "label" in item:
                        rm["label"] = str(item["label"])
                    if "role" in item:
                        rm["role"] = str(item["role"])
            fl["corridors"] = [r for r in fl.get("rooms", []) if r.get("role") == "corridor"]

    remove_fx = set(patch.get("remove_fixtures", []))
    if remove_fx:
        out["fixtures"] = [fx for fx in out.get("fixtures", []) if fx.get("id") not in remove_fx]

    for idx, fx in enumerate(patch.get("add_fixtures", [])):
        new_fx = copy.deepcopy(fx)
        new_fx.setdefault("id", f"fx_patch_{len(out['fixtures']) + idx}")
        new_fx.setdefault("floor", 0)
        new_fx.setdefault("role", "custom")
        new_fx.setdefault("collides", True)
        out.setdefault("fixtures", []).append(new_fx)

    remove_win = set(patch.get("remove_windows", []))
    if remove_win:
        out["windows"] = [w for w in out.get("windows", []) if w.get("id") not in remove_win]

    for idx, win in enumerate(patch.get("add_windows", [])):
        new_w = copy.deepcopy(win)
        new_w.setdefault("id", f"win_patch_{len(out['windows']) + idx}")
        out.setdefault("windows", []).append(new_w)

    for op in patch.get("add_openings", []):
        wall_id = op["wall_id"]
        opening = {
            "at": round(float(op["at"]), 4),
            "width": round(float(op["width"]), 4),
            "height": round(float(op.get("height", DOOR_HEIGHT)), 4),
            "kind": str(op.get("kind", "door")),
        }
        for fl in out.get("floors", []):
            for w in fl.get("walls", []):
                if w["id"] == wall_id:
                    w.setdefault("openings", []).append(opening)
                    thick = float(w.get("thickness", out.get("partition_thickness", PARTITION_THICKNESS)))
                    if w["axis"] == "x":
                        d_rect = Rect(opening["at"] - opening["width"] * 0.5, float(w["line"]) - thick * 0.5, opening["width"], thick)
                    else:
                        d_rect = Rect(float(w["line"]) - thick * 0.5, opening["at"] - opening["width"] * 0.5, thick, opening["width"])
                    fl.setdefault("doors", []).append({
                        "id": f"L{fl['floor']}:door_patch_{len(fl.get('doors', []))}",
                        "floor": int(fl["floor"]),
                        "kind": "interior" if opening["kind"] == "door" else opening["kind"],
                        "mechanic": str(op.get("mechanic", "hinged")),
                        "axis": w["axis"],
                        "at": opening["at"],
                        "line": float(w["line"]),
                        "width": opening["width"],
                        "height": opening["height"],
                        "rect": d_rect.to_dict(),
                        "default_open": bool(op.get("default_open", False)),
                    })

    # Recompute upper slabs in case anything shifted
    bounds = Rect.from_dict(out["bounds"])
    wall_t = float(out.get("wall_thickness", WALL_THICKNESS))
    for fl in out.get("floors", []):
        fl["slab_rects"] = compute_slab_rects_for_floor(bounds, wall_t, int(fl["floor"]), out.get("stairs", []))

    val = validate_ir(out)
    out["validation"] = val
    if strict and not val["ok"]:
        raise ValueError("Patched IR failed strict validation: " + "; ".join(val["errors"]))
    return out
