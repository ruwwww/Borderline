# GPS Navigation (`addons/gps_navigation`)

Standalone, reusable 2D road-network routing and live GPS tracker for Godot 4.x with **zero dependencies** on game scenes, world scripts, or UI controls.

## Components

- `nav_graph.gd` (`NavGraph`): Builds a connected 2D road graph from arbitrary polylines:
  - `add_polyline(id: StringName, points: PackedVector2Array, speed_mps := 10.0, bidirectional := true)`
  - Auto-snaps shared endpoints, T-junctions, and interior crossings within `merge_tolerance` (default `1.5 m`).
  - `snap_point(pos: Vector2) -> Dictionary` projects any 2D coordinate onto the nearest road edge.
  - `find_path(from_pos: Vector2, to_pos: Vector2, optimize_time := false) -> Dictionary` runs A* with mid-edge virtual start/goal splits and returns `{found, points, distance, start_snap, goal_snap}`.
- `gps_router.gd` (`GpsRouter`): Stateful live route tracker:
  - `set_destination(pos: Vector2)` / `clear_destination()`
  - `update(player_pos: Vector2, player_heading := Vector2.UP)` projects the player onto the route, trims passed segments behind them into `active_route`, auto-reroutes if off-route (`> off_route_threshold`, default `14.0 m`), detects arrival (`<= arrival_radius`, default `7.5 m`), and computes `remaining_distance_m`, `format_distance()`, `next_turn` (`&"left"`, `&"right"`, `&"straight"`, `&"arrive"`), and `distance_to_turn_m`.

## Usage Example

```gdscript
const NavGraph = preload("res://addons/gps_navigation/nav_graph.gd")
const GpsRouter = preload("res://addons/gps_navigation/gps_router.gd")

var graph := NavGraph.new()
graph.add_polyline(&"main_st", PackedVector2Array([Vector2(0, 0), Vector2(100, 0)]), 12.0, true)
graph.add_polyline(&"oak_ave", PackedVector2Array([Vector2(50, 0), Vector2(50, -80)]), 9.0, true)

var gps := GpsRouter.new(graph)
gps.set_destination(Vector2(50, -75))

# Inside _process():
gps.update(player_xz, player_heading)
if gps.active and not gps.arrived:
    draw_route(gps.active_route, gps.format_distance(), gps.next_turn)
```
