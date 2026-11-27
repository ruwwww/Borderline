# Road Corridor

Reusable Godot 4 module for roads at terrain grade. The package contains a graph, editable cross-section resource, material-mask bake, markings, and a neutral CPU benchmark. Dimensions are in meters. Prepare spline coordinates in the terrain coordinate system used by the caller.

Copy this directory to a Godot project. The scripts use relative paths within the package and need no other project files.

1. Create a node with `road_network.gd`. Set its profile, lane offset and junction trim for the authored corridor.
2. Add junctions, segments with `Curve3D` alignments, and crossings. Call `build()` to generate the paved footprints.
3. Use `closest_road()` and `profile.grade()` to grade the host terrain. The host supplies base elevations, a terrain mesh or heightfield and collision.
4. Bake the road material mask using the same terrain bounds. Red marks pavement and green marks pavement plus shoulder. The caller supplies both materials and weather effects.
5. Pass the final terrain sampler to `build_markings()` and use the same sampler for vehicles. Route through connected lanes with `route_between()`.

## Neutral benchmark

Run from a Godot project containing the module.

```powershell
godot_console --headless --path . --script res://addons/road_corridor/benchmarks/run.gd
```

`rolling_t_junction_v1` builds a straight approach, climbing bend and branch on the same generated terrain each run. The report includes settings, correctness and per-phase CPU p50/p95. Fixture control points, tangent handles and base elevation function live in the script. To compare another tool, reproduce those inputs with the same cross section and grid spacing and measure equivalent stages. Keep runtime FPS, collision traversal, artist time and manual cleanup as separate measurements.
