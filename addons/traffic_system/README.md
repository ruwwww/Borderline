# Traffic & Pedestrian System (`addons/traffic_system`)

Standalone, reusable map-wide traffic, roadside parking, pedestrian streaming, and car-stealing module for Godot 4.x.
Zero hard dependencies on `world/`, `ban_klang`, `Region`, or `Countryside` — integrates via road polylines and `Callable` hooks.

## Components

- `traffic_network.gd` (`TrafficNetwork`): Directed road-lane graph built from 2D/3D polylines (`add_road_polyline(id, points, speed_mps, lane_offset, bidirectional)`), with automatic T-junction splitting, node merging, and spatial lane/shoulder queries.
- `traffic_manager.gd` (`TrafficManager`): Streams active NPC traffic cars (`180 m` spawn / `240 m` recycle) and parked roadside cars using `VehicleCatalog` + `VehicleBodyBuilder`, with curve following, junction turns, following-distance braking, wet-road slowdown, terrain grounding, and seamless car-stealing:
  - `setup(observer_fn, ground_height_fn, weather_fn)`
  - `find_nearest_stealable(pos, max_dist := 4.5) -> Dictionary`
  - `steal_or_board(target, driver_eject_parent := null) -> DrivableCar`
  - `release_vehicle(car)`
  - `get_vehicle_label(target) -> String`
- `pedestrian_manager.gd` (`PedestrianManager`): Streams ambient road-shoulder NPCs (`110 m` spawn / `150 m` recycle) with animated legs and optional `EquipmentComponent` (e.g. carrying parcels), plus handles ejected drivers fleeing on foot.

## Usage Example

```gdscript
const TrafficManager = preload("res://addons/traffic_system/traffic_manager.gd")
const PedestrianManager = preload("res://addons/traffic_system/pedestrian_manager.gd")

var traffic := TrafficManager.new()
var peds := PedestrianManager.new()
add_child(traffic)
add_child(peds)

traffic.setup(
	func() -> Vector3: return player.global_position,
	func(xz: Vector2) -> float: return terrain.ground_height(xz),
	func(xz: Vector2) -> Dictionary: return {"wetness": weather.wetness_at(xz), "rain": weather.rain_at(xz)}
)
traffic.add_road_polyline(&"highway_1", road_points, 12.0, 1.8, true)
traffic.rebuild_network()
traffic.set_pedestrian_manager(peds)
peds.setup(traffic.network, traffic.observer_fn, traffic.ground_height_fn)
```
