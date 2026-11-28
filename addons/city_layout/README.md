# City Layout (`addons/city_layout`)

Reusable, self-contained Godot 4 procedural city street-graph generator and schema contract
for Borderline, based on Parish & Müller (2001) / `t-mw/citygen`.

This module is independent of `res://world/`, `res://player/`, and `res://ui/`. Scripts use
explicit `preload("res://addons/city_layout/...")` paths rather than relying on the global
`class_name` cache so headless CLI runs work without editor cache rebuilds.

## Core Modules

- `city_layout_contract.gd` — Frozen Schema v1 (`city_layout.v1`) constants, road class specs,
  canonical node/edge/block/layout builders, structural validator (`validate_layout`), and
  `build_road_corridor_network(layout_dict, height_at)` adapter to `res://addons/road_corridor/road_network.gd`.
- `priority_queue.gd` — Deterministic binary min-heap keyed by `(time_delay: float, seq_id: int)`
  with strict total tie-breaking (`a.t < b.t or (a.t == b.t and a.seq < b.seq)`).
- `city_graph_generator.gd` — `CityGraphGenerator` implementing:
  - Locked pre-insertion of approved `backbone_segments` and fixed `backbone_attachments`
    (`is_backbone = true`, exact X/Z preservation).
  - `global_goals(accepted_edge, ctx)` supporting `grid`, `coastal_grid`, `organic`, and `radial`
    patterns, hierarchy (`arterial` -> `collector` -> `local`), and priority-delay staging.
  - `local_constraints(candidate, graph, query)` with full-segment `screen_segment()` checks
    (including `clip_t` shortening & re-screening), spatial-hash lookup, edge intersection
    splitting, node snapping, T-junction snapping, acute-angle (`>= 28 deg`) & collinearity guards.
  - Deterministic canonical re-indexing (`n_0001..`, `e_0001..`) and `validate_graph()`.
- `LICENSE_ATTRIBUTION.md` — Upstream MIT license attribution for `t-mw/citygen` and `t-mw/citygen-godot`.

## Road Class Specifications (Schema v1)

| Class | Width (m) | Speed (m/s) | Default Max Grade |
| --- | ---: | ---: | ---: |
| `backbone` | 14.0 | 18.0 | 8% |
| `arterial` | 12.0 | 13.9 | 9% |
| `collector` | 10.5 | 11.1 | 11% |
| `local` | 8.0 | 8.3 | 12% |

## Constraint Query Interface

Callers pass a `constraint_query` object implementing:

- `screen_segment(a: Vector2, b: Vector2, road_class: String, max_grade_override: float = -1.0) -> Dictionary`
  returning `{ok, clip_t, reason, max_grade, min_elevation_m, needs_local_data, elevation_a, elevation_b}`
- `height_at(xz: Vector2) -> float`
- `district_at(xz: Vector2) -> Dictionary`

## Quick Usage

```gdscript
const Contract = preload("res://addons/city_layout/city_layout_contract.gd")
const GraphGen = preload("res://addons/city_layout/city_graph_generator.gd")

var graph := GraphGen.generate({
	"seed": 88807732,
	"control_map": control_map,
	"backbone_segments": backbone_segments,
	"backbone_attachments": backbone_attachments,
}, constraint_query)

var check := GraphGen.validate_graph(graph)
assert(check.ok)

var road_net := Contract.build_road_corridor_network(graph, Callable(constraint_query, "height_at"))
```
