"""Unit tests for Building Forge SAT solver, validator, patcher, and kit specs."""

from __future__ import annotations

import copy
import sys
import unittest
from pathlib import Path

# Allow running directly without installing package
MODULES_ROOT = Path(__file__).resolve().parents[2]
if str(MODULES_ROOT) not in sys.path:
    sys.path.insert(0, str(MODULES_ROOT))

from building_forge import (
    KIT_SPECS,
    compute_stair_metrics,
    patch_ir,
    preset_spec,
    solve_building,
    solve_cnf,
    validate_balconies,
    validate_ir,
    validate_ir_schema,
    validate_windows,
)
from building_forge.solver import Rect


class TestBuildingForge(unittest.TestCase):
    def test_commercial_kits_preserve_clear_entrances_and_export_interactive_fitouts(self) -> None:
        for style, needed in (("office", {"lobby_bookcase", "mech_keyboard", "keycard_tray"}),
                              ("shophouse", {"retail_cooler", "bento_box", "coffee_mug"})):
            with self.subTest(style=style):
                spec = next(s for s in KIT_SPECS if s["id"] == style)
                result = solve_building(spec)
                self.assertTrue(result["ok"], result.get("reason"))
                ir = result["ir"]
                entry = ir["floors"][0]["doors"][0]
                self.assertEqual(entry["mechanic"], "double_hinged")
                public_room = next(room for room in ir["floors"][0]["rooms"] if room["id"] == entry["room_id"])
                room_rect = Rect.from_dict(public_room["rect"])
                axle = Rect(entry["at"] - 0.62, room_rect.z, 1.24, room_rect.d)
                for fx in (item for item in ir["fixtures"] if item["floor"] == 0 and item["collides"]):
                    x, _, z = fx["center"]
                    w, _, d = fx["size"]
                    self.assertFalse(axle.intersects(Rect(x - w / 2, z - d / 2, w, d)), fx["id"])
                switch_rooms = {c["room_id"] for c in ir["light_circuits"] if c["kind"] == "ceiling"}
                self.assertIn(public_room["id"], switch_rooms)
                self.assertTrue(needed.issubset(ir["prototype_assets"]), ir["prototype_assets"].keys())

    def test_hotel_clear_entry_and_furnished_guest_rooms(self) -> None:
        hotel = next(spec for spec in KIT_SPECS if spec['id'] == 'hotel')
        ir = solve_building(hotel)['ir']
        entry = ir['floors'][0]['doors'][0]
        self.assertEqual(entry['mechanic'], 'double_hinged')
        self.assertLessEqual(entry['width'], 2.0)
        lobby = next(room for room in ir['floors'][0]['rooms'] if room['role'] == 'lobby')
        lobby_rect = Rect.from_dict(lobby['rect'])
        width = 2.0
        aisle = Rect(entry['at'] - width / 2, lobby_rect.z, width, lobby_rect.d)
        desks = [fx for fx in ir['fixtures'] if fx['kind'] == 'reception_counter']
        self.assertEqual(len(desks), 1)
        for fx in (item for item in ir['fixtures'] if item['floor'] == 0 and item['collides']):
            x, _, z = fx['center']
            w, _, d = fx['size']
            self.assertFalse(aisle.intersects(Rect(x - w / 2, z - d / 2, w, d)), fx['id'])
        circuits = ir['light_circuits']
        for floor in ir['floors'][1:]:
            self.assertTrue(any(room['role'] == 'stair_hall' for room in floor['rooms']))
            for room in (r for r in floor['rooms'] if r['role'] == 'guest'):
                rid = room['id']
                fixtures = [fx for fx in ir['fixtures'] if fx.get('room_id') == rid]
                beds = [fx for fx in fixtures if fx['kind'].startswith('bed_')]
                self.assertEqual(len(beds), 2 if 'Twin' in room['label'] else 1, rid)
                self.assertTrue(any(c['kind'] == 'table' and c['room_id'] == rid for c in circuits), rid)
                self.assertTrue(any(c['kind'] == 'ceiling' and c['room_id'] == rid for c in circuits), rid)
        self.assertTrue({'lobby_bookcase', 'retail_cooler', 'coffee_mug', 'keycard_tray', 'laptop_open'}.issubset(ir['prototype_assets']))

    def test_dpll_sat_and_unsat(self) -> None:
        res_sat = solve_cnf([[1, 2], [-1, 2], [-2, 3]], 3)
        self.assertTrue(res_sat["sat"])
        self.assertEqual(res_sat["assignment"][2], 1)
        self.assertEqual(res_sat["assignment"][3], 1)

        res_unsat = solve_cnf([[1], [-1]], 1)
        self.assertFalse(res_unsat["sat"])

    def test_stair_blondel_metrics(self) -> None:
        m = compute_stair_metrics(3.40, 12.0, 1.4)
        self.assertTrue(m["ok"])
        self.assertGreaterEqual(m["blondel"], 0.57)
        self.assertLessEqual(m["blondel"], 0.67)
        self.assertAlmostEqual(m["step_count"] * m["riser"], 3.40, places=4)

    def test_all_kit_specs_solve_and_validate(self) -> None:
        self.assertEqual(len(KIT_SPECS), 7)
        for spec in KIT_SPECS:
            with self.subTest(building=spec["id"]):
                res = solve_building(spec)
                self.assertTrue(res["ok"], f"{spec['id']} failed: {res.get('reason')}")
                ir = res["ir"]
                self.assertEqual(validate_ir_schema(ir), [])
                val = validate_ir(ir)
                self.assertTrue(val["ok"], f"{spec['id']} validation errors: {val['errors']}")
                self.assertGreaterEqual(val["min_headroom"], 2.05)
                self.assertGreaterEqual(val["blondel"], 0.57)
                self.assertLessEqual(val["blondel"], 0.67)
                self.assertEqual(len(ir["floors"]), spec["stories"])
                self.assertEqual(len(ir["stairs"]), spec["stories"] - 1)
                # Verify veranda columns respect entrance clearance
                if ir["veranda"]:
                    ent_x = ir["entrance"]["x"]
                    ent_w = ir["entrance"]["width"]
                    for col in ir["veranda"]["columns"]:
                        self.assertGreaterEqual(abs(col["x"] - ent_x), ent_w * 0.5 + 0.349)

    def test_rich_interiors_ensuites_and_floor_finishes(self) -> None:
        for style_id in ("hotel", "apartment"):
            spec = next(s for s in KIT_SPECS if s["id"] == style_id)
            res = solve_building(spec)
            self.assertTrue(res["ok"], res.get("reason"))
            ir = res["ir"]
            f1_rooms = ir["floors"][1]["rooms"]
            baths = [r for r in f1_rooms if r["role"] == "bathroom"]
            self.assertGreaterEqual(len(baths), 2, f"{style_id} Floor 1 should have en-suite bathrooms")
            floor_mats = {r.get("floor_material") for r in f1_rooms}
            self.assertIn("floor_bath", floor_mats)
            self.assertIn("floor_corridor", floor_mats)
            kinds = {fx.get("kind") for fx in ir["fixtures"] if fx["floor"] == 1}
            self.assertTrue({"bathtub", "toilet", "vanity"}.issubset(kinds), f"{style_id} missing bath fixtures: {kinds}")
            self.assertTrue(kinds & {"bed_king", "bed_twin"}, f"{style_id} missing beds: {kinds}")
            self.assertIn("wardrobe", kinds)

    def test_patch_ir_valid_and_rejects_bad_fixture(self) -> None:
        res = solve_building(preset_spec("shophouse", {"id": "test_shop"}))
        self.assertTrue(res["ok"])
        ir = res["ir"]

        patched = patch_ir(
            ir,
            {
                "label": "Noodle House",
                "roof_style": "hip_sea",
                "veranda_depth": 2.4,
                "materials": {"exterior": "#f0dfc0", "roof": "#7c3f2e"},
                "rename_rooms": [{"id": "L0:front", "label": "Dining Hall"}],
            },
        )
        self.assertEqual(patched["label"], "Noodle House")
        self.assertEqual(patched["roof_style"], "hip_sea")
        self.assertEqual(patched["veranda"]["depth"], 2.4)
        self.assertEqual(patched["materials"]["exterior"]["color"], "#f0dfc0")
        self.assertEqual(patched["floors"][0]["rooms"][0]["label"], "Dining Hall")
        self.assertTrue(patched["validation"]["ok"])

        # Blocking entrance with a fixture must fail strict validation
        ent_x = ir["entrance"]["x"]
        ent_z = ir["entrance"]["z"]
        with self.assertRaises(ValueError):
            patch_ir(
                ir,
                {
                    "add_fixtures": [
                        {
                            "floor": 0,
                            "role": "blocker",
                            "center": [ent_x, 0.5, ent_z - 0.5],
                            "size": [1.0, 1.0, 1.0],
                            "color": "#ff0000",
                        }
                    ]
                },
                strict=True,
            )

    def test_validator_catches_veranda_column_blocking_door(self) -> None:
        res = solve_building(preset_spec("civic", {"id": "test_civic"}))
        ir = copy.deepcopy(res["ir"])
        ir["veranda"]["columns"].append({"x": ir["entrance"]["x"], "z": ir["entrance"]["z"] + 1.5, "size": 0.26})
        val = validate_ir(ir)
        self.assertFalse(val["ok"])
        self.assertTrue(any("Veranda column" in e for e in val["errors"]))

    def test_floorplan_coupled_windows_across_density_matrix(self) -> None:
        # All 7 kits must have 0 window/partition errors
        for spec in KIT_SPECS:
            res = solve_building(spec)
            self.assertTrue(res["ok"], f"{spec['id']}: {res.get('reason')}")
            ir = res["ir"]
            self.assertEqual(validate_windows(ir), [], f"{spec['id']} window errors")
            self.assertGreater(len(ir["windows"]), 0, f"{spec['id']} should have windows")

        # Test room_density (0.7, 1.0, 1.4 + string labels) x window_density (0.5, 1.0, 1.5)
        for style in ("hotel", "office", "apartment", "civic"):
            for rd in (0.7, 1.0, 1.4, "low", "high"):
                for wd in (0.5, 1.0, 1.5):
                    with self.subTest(style=style, room_density=rd, window_density=wd):
                        spec = preset_spec(style, {"room_density": rd, "window_density": wd})
                        res = solve_building(spec)
                        self.assertTrue(res["ok"], f"{style} rd={rd} wd={wd}: {res.get('reason')}")
                        ir = res["ir"]
                        self.assertEqual(validate_windows(ir), [])
                        val = validate_ir(ir)
                        self.assertTrue(val["ok"], val["errors"])

        # Higher window_density should produce >= windows than lower window_density
        low_w = solve_building(preset_spec("office", {"window_density": 0.5}))["ir"]
        high_w = solve_building(preset_spec("office", {"window_density": 1.5}))["ir"]
        self.assertGreater(len(high_w["windows"]), len(low_w["windows"]))

    def test_validate_windows_rejects_partition_wall_collision(self) -> None:
        res = solve_building(preset_spec("hotel", {"id": "win_collision_test"}))
        self.assertTrue(res["ok"])
        ir = copy.deepcopy(res["ir"])
        # Find an interior z-axis wall on Floor 1 that hits the front or back facade
        f1 = ir["floors"][1]
        z_walls = [w for w in f1["walls"] if w["axis"] == "z"]
        self.assertTrue(z_walls)
        wall = z_walls[0]
        # Inject a bad window centered right on that partition wall T-junction
        bounds = ir["bounds"]
        facade = "front" if wall["end"] > 0 else "back"
        line = bounds["z"] + bounds["d"] - 0.11 if facade == "front" else bounds["z"] + 0.11
        ir["windows"].append({
            "id": "win_bad_partition_hit",
            "floor": 1,
            "facade": facade,
            "axis": "x",
            "line": line,
            "at": wall["line"],
            "width": 1.35,
            "bottom": ir["story_height"] + 0.95,
            "top": ir["story_height"] + 2.45,
        })
        errs = validate_windows(ir)
        self.assertTrue(any("collides with interior wall" in e for e in errs), f"Expected collision error, got: {errs}")

    def test_parametric_balcony_access_modes_and_door_metadata(self) -> None:
        # 1. sliding_door mode (hotel default)
        res_slide = solve_building(preset_spec("hotel", {"balcony_access": "sliding_door"}))
        self.assertTrue(res_slide["ok"], res_slide.get("reason"))
        ir_slide = res_slide["ir"]
        self.assertEqual(ir_slide["balcony_access"], "sliding_door")
        self.assertEqual(validate_balconies(ir_slide), [])
        self.assertEqual(validate_windows(ir_slide), [])
        f1_bal_doors = [d for d in ir_slide["floors"][1]["doors"] if d["kind"] == "balcony"]
        self.assertGreaterEqual(len(f1_bal_doors), 2)
        for d in f1_bal_doors:
            self.assertEqual(d["mechanic"], "sliding")
            self.assertFalse(d["default_open"])
            self.assertGreaterEqual(d["width"], 1.50)
            self.assertAlmostEqual(d["height"], 2.25, places=2)

        # 2. hinged_door mode (shophouse & hotel override)
        for style in ("shophouse", "shophouse_single", "hotel"):
            res_hinge = solve_building(preset_spec(style, {"balcony_access": "hinged_door"}))
            self.assertTrue(res_hinge["ok"], f"{style}: {res_hinge.get('reason')}")
            ir_hinge = res_hinge["ir"]
            self.assertEqual(validate_balconies(ir_hinge), [])
            self.assertEqual(validate_windows(ir_hinge), [])
            bal_doors = [d for d in ir_hinge["floors"][1]["doors"] if d["kind"] == "balcony"]
            self.assertGreaterEqual(len(bal_doors), 1, f"{style} missing hinged balcony door")
            for d in bal_doors:
                self.assertEqual(d["mechanic"], "hinged")
                self.assertFalse(d["default_open"])
                self.assertAlmostEqual(d["width"], 1.05, places=2)
                self.assertAlmostEqual(d["height"], 2.20, places=2)

        # 3. window mode (balcony slab exists, NO balcony doors, standard front windows look out onto balcony)
        res_win = solve_building(preset_spec("hotel", {"balcony_access": "window"}))
        self.assertTrue(res_win["ok"], res_win.get("reason"))
        ir_win = res_win["ir"]
        self.assertGreater(len(ir_win["balconies"]), 0)
        self.assertEqual([d for d in ir_win["floors"][1]["doors"] if d["kind"] == "balcony"], [])
        f1_front_wins = [w for w in ir_win["windows"] if w["floor"] == 1 and w["facade"] == "front"]
        self.assertGreaterEqual(len(f1_front_wins), 2)
        for w in f1_front_wins:
            self.assertGreaterEqual(w["bottom"], ir_win["story_height"] + 0.90)

        # 4. Unified interactive door metadata across ALL doors in all 7 kits
        for spec in KIT_SPECS:
            ir = solve_building(spec)["ir"]
            for fl in ir["floors"]:
                for d in fl["doors"]:
                    for key in ("id", "floor", "kind", "mechanic", "axis", "at", "line", "width", "height", "rect", "default_open"):
                        self.assertIn(key, d, f"{spec['id']} door {d.get('id')} missing {key}")
                    if d["kind"] == "entry" or d["mechanic"] == "arch":
                        self.assertTrue(d["default_open"])
                    else:
                        self.assertFalse(d["default_open"])


if __name__ == "__main__":
    unittest.main()
