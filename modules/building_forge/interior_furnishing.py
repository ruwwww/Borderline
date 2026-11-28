"""Engine-independent interior circuits and constraint-packed tabletop props."""

import json
import math
import random
from functools import lru_cache
from pathlib import Path


def _inside(rect, x, z, inset=0.0):
    return (rect["x"] + inset < x < rect["x"] + rect["w"] - inset
            and rect["z"] + inset < z < rect["z"] + rect["d"] - inset)


@lru_cache(maxsize=1)
def _prototype_assets():
    return json.loads(Path(__file__).with_name("scatter_assets.json").read_text(encoding="utf-8"))


def _scatter(surface, asset_ids, reserved, rng, *, yaw_base=0.0, jitter=0.20, height_limit=math.inf):
    # Conservative rotated bounds come from all exported model pieces.
    x0, z0, width, depth, y = surface
    occupied = list(reserved)
    catalog = _prototype_assets()
    for asset_id in asset_ids:
        w, h, d = catalog[asset_id]["size"]
        if h > height_limit:
            continue
        yaw = yaw_base + rng.uniform(-jitter, jitter)
        c, s = abs(math.cos(yaw)), abs(math.sin(yaw))
        hw, hd = (w * c + d * s) / 2, (d * c + w * s) / 2
        if width < 2 * hw + 0.04 or depth < 2 * hd + 0.04:
            continue
        for _ in range(24):
            x = rng.uniform(x0 + hw + 0.02, x0 + width - hw - 0.02)
            z = rng.uniform(z0 + hd + 0.02, z0 + depth - hd - 0.02)
            if any(abs(x - ax) < hw + aw + 0.025 and abs(z - az) < hd + ad + 0.025
                   for ax, az, aw, ad in occupied):
                continue
            occupied.append((x, z, hw, hd))
            yield {"asset": asset_id, "center": [round(x, 4), y, round(z, 4)],
                   "size": [w, h, d], "yaw": round(yaw, 4)}
            break


def _mount_displays(ir, rng, decor, *, commerce=False):
    assets = _prototype_assets()
    floor = ir["floors"][0]
    fixtures = ir["fixtures"]
    reserved = []
    for fx in fixtures:
        if fx["floor"] == 0:
            x, _, z = fx["center"]
            w, _, d = fx["size"]
            reserved.append((x, z, w / 2 + 0.14, d / 2 + 0.14))
    for door in floor["doors"]:
        r = door["rect"]
        sx, sz = (0.18, 1.0) if door["axis"] == "x" else (1.0, 0.18)
        reserved.append((r["x"] + r["w"] / 2, r["z"] + r["d"] / 2,
                         r["w"] / 2 + sx, r["d"] / 2 + sz))
    for stair in ir["stairs"]:
        if stair["from_floor"] == 0:
            r = stair["rect"]
            reserved.append((r["x"] + r["w"] / 2, r["z"] + r["d"] / 2,
                             r["w"] / 2 + 0.22, r["d"] / 2 + 0.22))
    hotel = ir["style"] == "hotel"
    if hotel:
        entry = ir["entrance"]
        lobby = next((r["rect"] for r in floor["rooms"] if r["id"] == "L0:lobby"), None)
        if lobby:
            reserved.append((entry["x"], lobby["z"] + lobby["d"] / 2, entry["width"] / 2 + 0.35, lobby["d"] / 2))
    displays = (("Hotel Lobby", "lobby_bookcase"), ("Breakfast Room", "retail_cooler")) if hotel else (
        ("Mail & Lobby", "lobby_bookcase"), ("Shop Unit", "retail_cooler"),
    )
    if commerce:
        if ir["style"] == "office":
            displays = (("Commerce Lobby", "lobby_bookcase"),)
        else:
            displays = ((ir["front_label"], "retail_cooler"),)
    for label, asset_id in displays:
        room = next((room for room in floor["rooms"] if room["label"] == label), None)
        if room is None:
            continue
        r = room["rect"]
        if commerce:
            entry, passage = ir["entrance"], ir["passage"]
            passage_x = passage["x"] if room["role"] == "retail" else entry["x"]
            half_width = abs(entry["x"] - passage_x) / 2 + max(entry["width"] / 2, 0.73) + 0.1
            reserved.append(((entry["x"] + passage_x) / 2, r["z"] + r["d"] / 2, half_width, r["d"] / 2))
        asset = assets[asset_id]
        w, h, d = asset["size"]
        if h >= ir["story_height"] - 0.15:
            continue
        near_z = r["z"] + d / 2 + 0.14
        candidates = [(r["x"] + r["w"] * u, near_z) for u in (0.20, 0.80, 0.33, 0.67, 0.50)]
        if commerce:
            candidates += [(r["x"] + r["w"] * u, near_z + r["d"] * v)
                           for v in (0.25, 0.48, 0.66) for u in (0.15, 0.86, 0.25, 0.5, 0.63)]
        for x, z in candidates:
            if not _inside(r, x - w / 2, z - d / 2, 0.10) or not _inside(r, x + w / 2, z + d / 2, 0.10):
                continue
            # Leave an approachable apron in front of each display.
            if any(abs(x - ax) < w / 2 + aw and abs(z + 0.35 - az) < d / 2 + 0.35 + ad
                   for ax, az, aw, ad in reserved):
                continue
            break
        else:
            continue
        fixture_id = f'{room["id"]}:{asset_id}'
        fixtures.append({"id": fixture_id, "room_id": room["id"], "floor": 0, "role": room["role"],
                         "kind": "prototype_display", "asset": asset_id, "facing": "+z",
                         "center": [round(x, 4), h / 2, round(z, 4)], "size": [w, h, d],
                         "color": asset["parts"][0]["material"]["color"], "collides": True})
        reserved.append((x, z, w / 2, d / 2))
        for index, slot in enumerate(asset["slots"]):
            if asset_id == "lobby_bookcase":
                stock = (
                    ("cardboard_md", "plastic_tote"),
                    ("hardcover_book_set", "tall_binder", "cardboard_md", "hardcover_book_set"),
                    ("hardcover_book_set", "tall_binder", "hardcover_book_set"),
                )[index]
                near_edge = slot["minZ"]
            else:
                pool = ("pet_soda_500", "sports_drink", "iced_coffee", "dairy_drink")
                stock = (("bento_box", "bento_box", "sports_drink") if index == 0 else
                         (pool[index % len(pool)],) * 5 + (pool[(index + 1) % len(pool)],) * 3)
                near_edge = max(slot["minZ"], slot["maxZ"] - 0.25)
            # Use the rounded export origins, shared with the cabinet geometry.
            surface = (round(x, 4) + slot["minX"], round(z, 4) + near_edge,
                       slot["maxX"] - slot["minX"], slot["maxZ"] - near_edge, slot["topY"])
            for prop in _scatter(surface, stock, [], rng, jitter=0.04, height_limit=slot["clearHeight"] - 0.01):
                prop["surface_id"] = f'{fixture_id}/{slot["id"]}'
                decor.append(prop)


def furnish_interactive_interior(ir, seed, *, commerce=False):
    rng = random.Random(seed)
    decor_rng = random.Random(seed ^ 0x3DBA)
    circuits = []
    decor = []
    fixtures = ir["fixtures"]
    top = ir["story_height"]
    hotel = ir["style"] == "hotel"
    for floor in ir["floors"]:
        f, y = floor["floor"], floor["elevation"]
        rooms = sorted(floor["rooms"], key=lambda room: room["rect"]["w"] * room["rect"]["d"])
        doors = floor["doors"]
        stair_openings = [s["opening"] for s in ir["stairs"] if s["to_floor"] in (f, f + 1)]
        for room in rooms:
            rid, rect, role = room["id"], room["rect"], room["role"]
            corridor = role == "corridor"
            door = next((d for d in doors if d.get("room_id") == rid and d["kind"] != "balcony"), None)
            if corridor:
                door = next((d for d in doors if d["kind"] == "interior"), None)
                if hotel or commerce:
                    door = next((d for d in doors if d["mechanic"] == "arch"), door)
            elif door is None:
                # Compact two-room plans share a passage door between front and back.
                door = next((d for d in doors if d["id"] == f"L{f}:passage"), None)
            if door is None:
                continue
            offset = door["width"] / 2 + 0.17
            axis_x = door["axis"] == "x"
            side = 1 if (rect["z"] + rect["d"] / 2 if axis_x else rect["x"] + rect["w"] / 2) > door["line"] else -1
            face = door["line"] + side * (door["rect"]["d" if axis_x else "w"] / 2 + 0.032)
            for along in (door["at"] + offset, door["at"] - offset):
                sx, sz = (along, face) if axis_x else (face, along)
                if _inside(rect, sx, sz):
                    break
            else:
                raise ValueError(f"No wall switch position for {rid}")
            emitters = []
            lobby = (hotel or commerce) and room["id"] == "L0:lobby"
            fractions = (0.14, 0.37, 0.63, 0.86) if (hotel or commerce) and (corridor or lobby) else (
                (0.18, 0.5, 0.82) if corridor else (0.5,)
            )
            if commerce and rect["w"] >= 6.0 and role in ("meeting", "office", "retail"):
                fractions = (0.28, 0.72)
            for tx in fractions:
                for u, v in ((tx, 0.5), (tx, 0.7), (tx, 0.3), (0.72, 0.7), (0.28, 0.7)):
                    x, z = rect["x"] + rect["w"] * u, rect["z"] + rect["d"] * v
                    if any(_inside(r, x, z, -0.12) for r in stair_openings):
                        continue
                    if next((r for r in rooms if _inside(r["rect"], x, z)), None) == room:
                        emitters.append([round(x, 4), round(y + top - 0.22, 4), round(z, 4)])
                        break
            if not emitters:
                raise ValueError(f"No ceiling fixture position for {rid}")
            distance = 3.5 if corridor else 5.2
            energy = 1.1 if corridor else 2.15
            if hotel:
                distance, energy = (4.8, 0.45) if corridor else ((6.0, 0.95) if lobby else (5.5, 1.45))
            if commerce:
                distance, energy = (5.5, 0.55) if corridor else (6.0, 0.80 if len(emitters) > 1 else 1.35)
            circuits.append({
                "id": f"{rid}:ceiling", "room_id": rid, "floor": f, "kind": "ceiling", "room_role": role,
                "control": [round(sx, 4), round(y + 1.16, 4), round(sz, 4)],
                "control_normal": [0, 0, side] if axis_x else [side, 0, 0],
                "emitters": emitters, "range": distance, "energy": energy,
                "default_on": corridor or (hotel and role in ("lobby", "lounge", "stair_hall")) or
                (commerce and role in ("lobby", "retail", "meeting", "stair_hall")) or rng.random() < 0.72,
            })
            if hotel or commerce:
                circuits[-1]["distribution"] = "diffuse"
        for fx in fixtures:
            kinds = {"nightstand", "desk_workstation", "coffee_table", "reception_counter"}
            if commerce:
                kinds.add("conference_table")
            if fx["floor"] != f or fx["kind"] not in kinds:
                continue
            x, cy, z = fx["center"]
            w, h, d = fx["size"]
            room = next((r for r in rooms if _inside(r["rect"], x, z)), None)
            if room is None:
                continue
            rect = room["rect"]
            y1 = round(cy + h / 2, 4)
            sw, sd = w, d
            reserved = []
            if fx["kind"] == "conference_table":
                y1 = round(cy - h / 2 + 0.74, 4)
                sw, sd = w - 0.10, min(1.15, d * 0.56)
            if fx["kind"] == "desk_workstation":
                y1 = round(cy - h / 2 + 0.74, 4)
                facing = fx["facing"]
                if facing.endswith("z"):
                    sd = min(0.64, d * 0.58)
                    sign = 1 if facing == "+z" else -1
                    z -= sign * (d - sd) / 2
                    reserved = [(x, z + sign * (0.16 - sd / 2), 0.26, 0.07)]
                else:
                    sw = min(0.64, w * 0.58)
                    sign = 1 if facing == "+x" else -1
                    x -= sign * (w - sw) / 2
                    reserved = [(x + sign * (0.16 - sw / 2), z, 0.07, 0.26)]
            if fx["kind"] == "nightstand" or (fx["kind"] == "desk_workstation" and not (commerce and room["role"] == "office")):
                lx, lz = x, z
                if fx["kind"] == "desk_workstation":
                    if fx["facing"].endswith("z"):
                        lx -= sw * 0.34
                    else:
                        lz -= sd * 0.34
                reserved.append((lx, lz, 0.10, 0.10))
                circuits.append({
                    "id": f'{fx["id"]}:table', "room_id": room["id"], "floor": f,
                    "kind": "table", "control": [round(lx, 4), round(y1 + 0.20, 4), round(lz, 4)],
                    "emitters": [[round(lx, 4), round(y1 + 0.105, 4), round(lz, 4)]],
                    "range": 2.25, "energy": 1.0, "default_on": False,
                })
            catalog = {
                "nightstand": ("potted_succulent", "coffee_mug", "notebook_stack"),
                "desk_workstation": ("mech_keyboard", "wireless_mouse", "notebook_stack", "pen_holder", "coffee_mug"),
                "coffee_table": ("notebook_stack", "coffee_mug", "potted_succulent"),
                "reception_counter": ("keycard_tray", "floral_vase", "sanitizer_dispenser", "notebook_stack"),
                "conference_table": ("laptop_open", "coffee_mug", "notebook_stack", "coffee_mug", "pen_holder"),
            }[fx["kind"]]
            if commerce and fx["kind"] == "reception_counter" and room["role"] == "retail":
                catalog = ("sanitizer_dispenser", "bento_box", "coffee_mug", "notebook_stack")
            if fx["kind"] == "coffee_table" and room["role"] == "unit":
                catalog = ("laptop_open", "coffee_mug", "notebook_stack")
            if hotel and fx["kind"] == "coffee_table":
                if room["role"] == "lounge":
                    catalog = (("coffee_mug", "coffee_mug", "floral_vase") if x < rect["x"] + rect["w"] / 2 else
                               ("iced_coffee", "bento_box", "coffee_mug"))
                else:
                    catalog = ("laptop_open", "coffee_mug", "notebook_stack", "potted_succulent")
            if hotel and fx["kind"] == "nightstand":
                catalog = (("keycard_tray", "notebook_stack") if x < rect["x"] + rect["w"] * 0.5 else
                           ("coffee_mug", "potted_succulent"))
            if fx["kind"] == "reception_counter":
                reserved.append((x, z, 0.24, 0.06))
            yaw = {"+z": 0.0, "-z": math.pi, "+x": math.pi / 2, "-x": -math.pi / 2}[fx["facing"]]
            for prop in _scatter((x - sw / 2, z - sd / 2, sw, sd, y1), catalog, reserved, decor_rng, yaw_base=yaw):
                prop["surface_id"] = fx["id"]
                decor.append(prop)
    _mount_displays(ir, decor_rng, decor, commerce=commerce)
    names = {f["asset"] for f in fixtures if "asset" in f} | {p["asset"] for p in decor}
    ir["prototype_assets"] = {key: _prototype_assets()[key] for key in sorted(names)}
    ir["light_circuits"] = circuits
    ir["surface_props"] = decor
