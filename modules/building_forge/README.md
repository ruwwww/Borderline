# Building Forge

Standalone, engine-independent **Python + Blender 5.1.2** procedural architectural building generator designed for AI agents, automated content pipelines, and Godot 4 / glTF 2.0 games.

## Features

- **Pure-Python DPLL CNF SAT Layout Solver (`solver.py`)**: Solves non-overlapping multi-story building layouts with verified Blondel stairs (`0.57m–0.67m`), `>= 2.05m` slab headroom, stairwell cutouts, veranda column door clearance, and ground-floor front-wing entrance clearance.
- **Semantic Building IR v1.0 (`schema.py`, `schema/building_ir.schema.json`)**: Human- and AI-agent-readable JSON IR capturing `floors`, `rooms`, `corridors`, `doors`, `walls`, `stairs`, `windows`, `balconies`, `veranda`, `fixtures`, `materials`, and `diagnostics`.
- **Strict Validator & Declarative Patch API (`validator.py`)**: `validate_ir()` checks schema, footprints, Blondel ergonomics, headroom, landing connectivity, and entrance clearance; `patch_ir()` lets scripts/AI agents edit labels, materials, roofs, rooms, openings, and fixtures without touching 3D code.
- **Single-Batch Headless Blender 5.1.2 BMesh Compiler (`blender_compiler.py`)**: Compiles one or many `*.ir.json` / `*_plan.json` files in a **single** Blender invocation (`--background --factory-startup --python`) into:
  - `<id>_shell.glb`: Real BMesh exterior walls with cut doorway & window openings, beveled pilasters/cornices/balustrades/veranda columns, Cambodia x Thailand `gable_sea` / stepped `hip_sea` / parapet `flat` roofs, translucent glass panes, world-space 1m box-projected UVs, Principled BSDF PBR materials, and Godot-native `ShellCol-colonly` collider.
  - `<id>_fitout.glb`: Upper floor slabs with exact stairwell cutouts, interior partition walls with wooden door frames, beveled stair treads + stringers + handrails + posts, detailed fixtures, `FitOutCol-colonly` collider, and dedicated flush sloped `StairRamp_<i>-convcolonly` stair ramp colliders.
  - `<id>.blend` (optional via `--save-blend`): Organized `Shell` & `FitOut` collections ready for hand-polishing in Blender.

## Coordinate Convention

All Building IR JSON coordinates and exported `.glb` meshes use **local metric glTF / Godot space**:

- `+X` = Right
- `+Y` = Up (`floor 0` walkable surface at `y = 0.0`, floor `f` at `y = f * story_height`)
- `+Z` = Front (main entrance & veranda face `+Z`; stairs climb toward `-Z`)
- Rectangles use `{"x": min_x, "z": min_z, "w": width_x, "d": depth_z}`.

## CLI Usage

From the Borderline checkout, run these commands with Python 3.10 or newer. Install Blender 5.1 to bake the geometry. Use `--blender` on the bake command if Blender is installed in a custom location.

```powershell
cd modules

# 1. Solve a preset into a validated Building IR JSON
python -m building_forge solve --style shophouse --id my_shop --size 8.4 14.0 --stories 2 -o out/my_shop_plan.json

# 2. Strictly validate one or more IR JSON files
python -m building_forge validate out/my_shop_plan.json

# 3. Declaratively patch an IR without touching geometry code
python -m building_forge patch out/my_shop_plan.json --patch-json '{"label": "Lotus Bakery", "materials": {"exterior": "#e6d2a2"}}'

# 4. Batch-bake one or more IR files into GLB (+ optional .blend) in one Blender run
python -m building_forge bake out/my_shop_plan.json --save-blend

# 5. Solve, validate, and bake the complete Cambodia x Thailand 7-building kit
python -m building_forge bake-kit -o out

# 6. Test the solver, schemas and building presets
python -m unittest discover -s building_forge/tests
```

## Apartment fit-out

The apartment preset uses a 1.24 m entry, 1.00 m room doors and 1.86 m sliding balcony assemblies. The same metric plan sizes the wall opening, frame and door metadata in both Blender and the exported assets.

The plan exports `light_circuits` with stable circuit and room IDs, default states, emitters and local positions for the switch or the table lamp. `surface_props` stores the supported position, yaw and dimensions of each prop. The independent bake consumes the prototype models referenced by `prototype_assets`. Coastal Apartments uses the Surface CSP models on desks, nightstands, and reception counters. The ground-floor lobby holds the warm oak rack, and Shop Unit holds the glass-door beverage cooler. Rack and cooler stock is packed into the original shelf bounds. Placement checks use the geometry bounds of the exported pieces and continue to reserve room for lamp bases, monitors, doors, and circulation.

The bundled `scatter_assets.json` supplies the geometry and finishes used by the bake. If you have the original HTML prototypes, run the exporter from the repository root to refresh the snapshot when they change.

```powershell
node modules/building_forge/export_scatter_assets.mjs scratchpad/scatter-props
```

Building Forge reads the snapshot with Python. Blender reads the standalone plan export.

Blender bakes the housings, switches and props along with daylight GI and AO. The consumer owns the dynamic lights and their on/off states. Run the following command from the modules directory to rebuild the apartment kit.

```powershell
python -m building_forge bake-kit -o out --only apartment --gi-samples 12 --gi-res 1024 --save-blend
```

## Hotel fit-out

The Gulf Port Hotel preset places a 1.92 m double-leaf entrance on the lobby axis. The solver reserves the path to the stair hall before placing a single reception desk, lounge furniture and displays. Guest rooms reserve their door and balcony approaches before placing beds and lamp stands together. The same prototype catalog stocks the lobby shelving, breakfast cooler and tabletop props. The hotel exports diffuse ceiling circuits, bedside lamp controls and room assignments for the floor map.

```powershell
python -m building_forge bake-kit -o out --only hotel --gi-samples 12 --gi-res 1024
```

## Commerce fit-outs

The office preset reserves the public route through its open reception and waiting area before it places furniture. The upper meeting rooms export glass door leaves with the room IDs used by the lighting system. The shophouse preset reserves a continuous shop-floor route from the glazed entry to the back hall, then places a separate checkout and a stocked drinks cooler. Both plans export switch circuits, daylight bakes, and props from the shared catalog. The civic grocer preset opts out of this fit-out program.

```powershell
python -m building_forge bake-kit -o out --only shophouse office --gi-samples 12 --gi-res 1024
```

## Python API

```python
from building_forge import preset_spec, solve_building, validate_ir, patch_ir
from building_forge.blender_compiler import compile_batch_with_blender

res = solve_building(preset_spec("hotel", {"id": "mekong_inn", "seed": 42}))
assert res["ok"]
ir = patch_ir(res["ir"], {"label": "Mekong Inn", "roof_style": "hip_sea"})
assert validate_ir(ir)["ok"]
```

## Cambodia x Thailand Kit (`KIT_SPECS`)

| ID | Style | Size (m) | Stories | Roof | `.blend` |
|---|---|---|---|---|---|
| `civic_office` | `civic` | `28.0 x 20.0` | 2F | `hip_sea` | Yes |
| `civic_grocer` | `shophouse` | `22.0 x 20.0` | 2F | `gable_sea` | No |
| `shophouse` | `shophouse` | `8.4 x 14.0` | 2F | `gable_sea` | Yes |
| `shophouse_single` | `shophouse_single` | `4.5 x 14.0` | 3F | `gable_sea` | No |
| `office` | `office` | `20.0 x 18.0` | 3F | `flat` | No |
| `hotel` | `hotel` | `22.0 x 16.0` | 3F | `hip_sea` | Yes |
| `apartment` | `apartment` | `18.0 x 15.0` | 3F | `flat` | No |
