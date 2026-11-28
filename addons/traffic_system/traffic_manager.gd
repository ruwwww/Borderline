class_name TrafficManager
extends Node3D

## Standalone map-wide live traffic + parked car streamer with smooth lookahead steering,
## realistic crash-to-physics promotion, and seamless car-stealing.
## Zero hard dependencies on world/, ban_klang, Region, or Countryside.

const TrafficNetScript := preload("res://addons/traffic_system/traffic_network.gd")
const VehCat := preload("res://addons/vehicle_system/vehicle_catalog.gd")
const VehBuilder := preload("res://addons/vehicle_system/vehicle_body_builder.gd")
const DrivableCarScript := preload("res://addons/vehicle_system/drivable_car.gd")
const VehicleLights := preload("res://addons/vehicle_system/vehicle_lights.gd")

const BRAKE_DECEL := 6.5
const FOLLOW_GAP_M := 6.5
const STOP_BEHIND_OBS_M := 5.0
const FAR_COLLIDER_DIST_SQ := 45.0 * 45.0
const FAR_AI_DIST_SQ := 55.0 * 55.0
const NPC_BEAM_RANGE_SQ := 42.0 * 42.0
const NPC_BEAM_BUDGET := 4

class TrafficCar:
	extends RefCounted
	var body: AnimatableBody3D
	var lights: VehicleLights
	var vehicle_type: String = "SEDAN"
	var car_color: Color = Color("#ef4444")
	var edge_idx: int = -1
	var next_edge_idx: int = -1
	var s: float = 0.0
	var speed: float = 0.0
	var yaw: float = 0.0
	var pitch_tilt: float = 0.0
	var roll_tilt: float = 0.0
	var pos_xz: Vector2 = Vector2.ZERO
	var is_parked: bool = false
	var colliding: bool = true
	var accum_delta: float = 0.0

var network: TrafficNetScript = TrafficNetScript.new()
var observer_fn: Callable = Callable()
var ground_height_fn: Callable = Callable()
var weather_fn: Callable = Callable()
var lights_needed_fn: Callable = Callable()
var pedestrian_manager: Node = null

var max_active_cars: int = 10
var max_parked_cars: int = 8
var spawn_min_dist: float = 35.0
var spawn_max_dist: float = 115.0
var despawn_dist: float = 145.0

var active_cars: Array[TrafficCar] = []
var parked_cars: Array[TrafficCar] = []
var persistent_vehicles: Array[Node3D] = []

var _rng := RandomNumberGenerator.new()
var _spawn_timer: float = 0.0
var _tick_counter: int = 0
var _lights_timer := 0.0
var lights_update_count := 0
var enabled_npc_light_count := 0
var active_npc_light_beams := 0
var light_checks_this_second := 0
var light_checks_per_second := 0
var vehicle_crash_checks := 0
var _stats_timer := 0.0
var _traffic_enabled := true
var _lights_enabled := true


func _ready() -> void:
	_rng.seed = 424242


func setup(
	obs_fn: Callable,
	ground_fn: Callable = Callable(),
	w_fn: Callable = Callable(),
	lighting_fn: Callable = Callable()
) -> void:
	observer_fn = obs_fn
	ground_height_fn = ground_fn
	weather_fn = w_fn
	lights_needed_fn = lighting_fn


func set_pedestrian_manager(pm: Node) -> void:
	pedestrian_manager = pm


func add_road_polyline(
	id: StringName,
	points: Variant,
	speed_mps: float = 10.0,
	lane_offset: float = 1.8,
	bidirectional: bool = true
) -> void:
	network.add_road_polyline(id, points, speed_mps, lane_offset, bidirectional)


func rebuild_network() -> void:
	network.rebuild()


func _physics_process(delta: float) -> void:
	step_traffic(delta)


func step_traffic(delta: float) -> void:
	if not _traffic_enabled:
		return
	if not observer_fn.is_valid():
		return
	network.ensure_built()
	_tick_counter += 1
	var obs_pos: Vector3 = observer_fn.call()
	var obs_xz := Vector2(obs_pos.x, obs_pos.z)

	# 1. Clean up invalid persistent vehicles
	for i in range(persistent_vehicles.size() - 1, -1, -1):
		if not is_instance_valid(persistent_vehicles[i]):
			persistent_vehicles.remove_at(i)

	# 2. Check realistic crash impacts from moving persistent/player DrivableCars
	_check_vehicle_crashes()

	# 3. Recycle out-of-range active & parked NPC cars, and toggle far colliders
	_recycle_and_cull_pool(active_cars, obs_pos, obs_xz)
	_recycle_and_cull_pool(parked_cars, obs_pos, obs_xz)

	# 4. Drive active NPC cars with smooth lookahead steering (staggered 1/4 rate beyond 55m)
	for idx in range(active_cars.size()):
		var car := active_cars[idx]
		var dist_sq := car.body.position.distance_squared_to(obs_pos)
		if dist_sq > FAR_AI_DIST_SQ:
			car.accum_delta += delta
			if (_tick_counter + idx) % 4 == 0:
				var dt := car.accum_delta
				car.accum_delta = 0.0
				_drive_npc_car(car, obs_pos, dt)
		else:
			var dt := delta + car.accum_delta
			car.accum_delta = 0.0
			_drive_npc_car(car, obs_pos, dt)

	# 5. Stream new cars up to pool caps
	_spawn_timer -= delta
	if _spawn_timer <= 0.0:
		_spawn_timer = 0.30
		if active_cars.size() < max_active_cars:
			_try_spawn_active_car(obs_xz)
		if parked_cars.size() < max_parked_cars:
			_try_spawn_parked_car(obs_xz)

	_lights_timer -= delta
	_stats_timer += delta
	vehicle_crash_checks = persistent_vehicles.size()
	if _stats_timer >= 1.0:
		light_checks_per_second = roundi(light_checks_this_second / _stats_timer)
		light_checks_this_second = 0
		_stats_timer = 0.0
	if _lights_timer <= 0.0:
		_lights_timer = 0.20
		_update_vehicle_lights(obs_pos)


func _update_vehicle_lights(observer: Vector3) -> void:
	var nearby_lights: Array[TrafficCar] = []
	lights_update_count += 1
	enabled_npc_light_count = 0
	active_npc_light_beams = 0
	light_checks_this_second += active_cars.size() + persistent_vehicles.size()
	for car in active_cars:
		var enabled := _lights_enabled and _lights_needed(car.pos_xz)
		car.lights.set_enabled(enabled)
		if enabled and car.body.position.distance_squared_to(observer) < NPC_BEAM_RANGE_SQ:
			nearby_lights.append(car)
		else:
			car.lights.set_beam_enabled(false)
		if enabled:
			enabled_npc_light_count += 1
	nearby_lights.sort_custom(func(a: TrafficCar, b: TrafficCar) -> bool:
		return a.body.position.distance_squared_to(observer) < b.body.position.distance_squared_to(observer))
	for i in nearby_lights.size():
		var beam_enabled := _lights_enabled and i < NPC_BEAM_BUDGET
		nearby_lights[i].lights.set_beam_enabled(beam_enabled)
		if beam_enabled:
			active_npc_light_beams += 1

	for vehicle in persistent_vehicles:
		var drivable := vehicle as DrivableCarScript
		if drivable != null and drivable.is_occupied:
			drivable.set_automatic_lights(_lights_enabled and _lights_needed_at_vehicle(drivable))


func set_traffic_enabled(enabled: bool) -> void:
	_traffic_enabled = enabled
	set_physics_process(enabled)
	for car in active_cars + parked_cars:
		if is_instance_valid(car.body):
			car.body.visible = enabled
	if is_instance_valid(pedestrian_manager):
		if pedestrian_manager.has_method("set_npcs_enabled"):
			pedestrian_manager.call("set_npcs_enabled", enabled)
		else:
			pedestrian_manager.visible = enabled
	for pedestrian in get_tree().get_nodes_in_group("ambient_pedestrian_batch"):
		pedestrian.visible = enabled


func set_npcs_enabled(enabled: bool) -> void:
	## Toggle ambient NPC traffic and pedestrians without affecting player vehicles.
	set_traffic_enabled(enabled)


func set_lights_enabled(enabled: bool) -> void:
	_lights_enabled = enabled
	for car in active_cars + parked_cars:
		if is_instance_valid(car.body):
			car.lights.set_enabled(enabled and not car.is_parked and _lights_needed(car.pos_xz))
	for vehicle in persistent_vehicles:
		if vehicle is DrivableCarScript:
			vehicle.lights.set_enabled(enabled and vehicle.is_occupied and _lights_needed_at_vehicle(vehicle))


func _lights_needed(xz: Vector2) -> bool:
	return lights_needed_fn.is_valid() and bool(lights_needed_fn.call(xz))


func _lights_needed_at_vehicle(vehicle: Node3D) -> bool:
	var at := to_local(vehicle.global_position)
	return _lights_needed(Vector2(at.x, at.z))


## Spawns a guaranteed persistent parked DrivableCar at world_pos facing yaw_rad (+Z forward).
func spawn_parked_vehicle(vehicle_type: String, world_pos: Vector3, yaw_rad: float = 0.0) -> Node3D:
	var sp := VehCat.spec_for(vehicle_type)
	var palette: Array = sp.get("palette", [Color("#f8fafc")])
	var col: Color = palette[0] if not palette.is_empty() else Color("#f8fafc")

	var drivable: Node3D = DrivableCarScript.new()
	drivable.set("vehicle_type", String(sp.get("type", vehicle_type)))
	drivable.set("car_color", col)
	drivable.position = world_pos
	drivable.rotation = Vector3(0.0, yaw_rad, 0.0)
	var host := get_parent() if get_parent() != null else self
	host.add_child(drivable)
	if drivable.has_method("set_controls_enabled"):
		drivable.call("set_controls_enabled", false)
	persistent_vehicles.append(drivable)
	return drivable


## Finds the nearest stealable or boardable vehicle (NPC traffic, parked NPC, or persistent DrivableCar).
func find_nearest_stealable(pos: Vector3, max_dist: float = 4.5) -> Dictionary:
	var best := {}
	var best_dist := max_dist

	for car in active_cars:
		if not is_instance_valid(car.body):
			continue
		var d := pos.distance_to(car.body.global_position)
		if d <= best_dist:
			best_dist = d
			best = {
				"target": car,
				"kind": &"npc_traffic",
				"position": car.body.global_position,
				"distance": d,
				"vehicle_type": car.vehicle_type,
				"label": get_vehicle_label(car),
				"occupied": true,
			}

	for car in parked_cars:
		if not is_instance_valid(car.body):
			continue
		var d := pos.distance_to(car.body.global_position)
		if d <= best_dist:
			best_dist = d
			best = {
				"target": car,
				"kind": &"parked_npc",
				"position": car.body.global_position,
				"distance": d,
				"vehicle_type": car.vehicle_type,
				"label": get_vehicle_label(car),
				"occupied": false,
			}

	for v in persistent_vehicles:
		if not is_instance_valid(v):
			continue
		var d := pos.distance_to(v.global_position)
		if d <= best_dist:
			best_dist = d
			var vtype := String(v.get("vehicle_type")) if v.get("vehicle_type") != null else "SEDAN"
			var occ := bool(v.get("is_occupied")) if v.get("is_occupied") != null else false
			best = {
				"target": v,
				"kind": &"drivable_car",
				"position": v.global_position,
				"distance": d,
				"vehicle_type": vtype,
				"label": get_vehicle_label(v),
				"occupied": occ,
			}

	return best


## Promotes an NPC traffic/parked car to a live DrivableCar (or returns an existing DrivableCar).
func steal_or_board(target: Variant, driver_eject_parent: Node = null) -> Node3D:
	var resolved: Variant = target
	if target is Dictionary:
		resolved = (target as Dictionary).get("target", null)
	if resolved == null:
		return null

	if resolved is Node3D and (resolved as Node3D).is_in_group("drivable_car"):
		var drivable := resolved as DrivableCarScript
		if drivable != null:
			drivable.set_automatic_lights(_lights_needed_at_vehicle(drivable))
		return resolved as Node3D

	if resolved is TrafficCar:
		return _promote_npc_to_drivable(resolved as TrafficCar, driver_eject_parent, false)

	return null


func release_vehicle(car: Node3D) -> void:
	if not is_instance_valid(car):
		return
	if car.has_method("clear_intent_source"):
		car.call("clear_intent_source")
	if car.has_method("set_occupied"):
		car.call("set_occupied", false)
	if car.has_method("set_controls_enabled"):
		car.call("set_controls_enabled", false)
	if not persistent_vehicles.has(car):
		persistent_vehicles.append(car)


func get_vehicle_label(target: Variant) -> String:
	var vtype := "SEDAN"
	if target is Dictionary:
		vtype = String((target as Dictionary).get("vehicle_type", "SEDAN"))
	elif target is TrafficCar:
		vtype = (target as TrafficCar).vehicle_type
	elif target is Object and target.get("vehicle_type") != null:
		vtype = String(target.get("vehicle_type"))
	var sp := VehCat.spec_for(vtype)
	return String(sp.get("label", "Vehicle"))


func _promote_npc_to_drivable(npc: TrafficCar, eject_parent: Node, free_roll: bool) -> Node3D:
	if not is_instance_valid(npc.body):
		return null
	var xf := npc.body.global_transform
	var vel := xf.basis.z * npc.speed
	var was_moving := not npc.is_parked
	var vtype := npc.vehicle_type
	var vcol := npc.car_color

	active_cars.erase(npc)
	parked_cars.erase(npc)
	npc.body.queue_free()

	var drivable := DrivableCarScript.new()
	drivable.set("vehicle_type", vtype)
	drivable.set("car_color", vcol)
	drivable.set_automatic_lights(_lights_needed(npc.pos_xz))
	drivable.transform = xf
	var host := get_parent() if get_parent() != null else self
	host.add_child(drivable)
	if drivable.has_method("set_controls_enabled"):
		drivable.call("set_controls_enabled", false)
	if free_roll and drivable.has_method("set_crashed_free_roll"):
		drivable.call("set_crashed_free_roll", true, 2.5)
	if drivable is RigidBody3D:
		(drivable as RigidBody3D).linear_velocity = vel
	persistent_vehicles.append(drivable)

	if was_moving:
		var curb_pos := xf.origin + xf.basis.x * 2.2
		var flee_dir := xf.basis.x * 0.8 - xf.basis.z * 0.6
		_eject_driver(curb_pos, flee_dir, eject_parent)

	return drivable


func _check_vehicle_crashes() -> void:
	for pv in persistent_vehicles:
		if not is_instance_valid(pv) or not (pv is RigidBody3D):
			continue
		var player_rb := pv as RigidBody3D
		var p_vel := player_rb.linear_velocity
		if p_vel.length_squared() < (1.8 * 1.8):
			continue
		var p_pos := player_rb.global_position
		var p_mass := maxf(player_rb.mass, 800.0)

		var hit_car: TrafficCar = null
		for pool_v in [active_cars, parked_cars]:
			var pool: Array = pool_v
			for npc_v in pool:
				var npc: TrafficCar = npc_v
				if not is_instance_valid(npc.body):
					continue
				var n_pos: Vector3 = npc.body.global_position
				if absf(p_pos.y - n_pos.y) > 2.0:
					continue
				if p_pos.distance_squared_to(n_pos) <= (3.6 * 3.6):
					hit_car = npc
					break
			if hit_car != null:
				break

		if hit_car != null:
			var n_pos := hit_car.body.global_position
			var n_vel := hit_car.body.global_transform.basis.z * hit_car.speed
			var sp := VehCat.spec_for(hit_car.vehicle_type)
			var n_mass := maxf(float(sp.get("mass", 1250.0)), 800.0)
			var mass_ratio := clampf(p_mass / n_mass, 0.5, 2.0)

			var promoted := _promote_npc_to_drivable(hit_car, null, true)
			if promoted is RigidBody3D:
				var hit_rb := promoted as RigidBody3D
				var rel_vel := p_vel - n_vel
				var push_dir := Vector3(rel_vel.x, 0.0, rel_vel.z)
				if push_dir.length_squared() < 0.05:
					push_dir = Vector3(n_pos.x - p_pos.x, 0.0, n_pos.z - p_pos.z)
				push_dir = push_dir.normalized()
				var impact_speed := clampf(rel_vel.length() * 0.72 * mass_ratio, 3.0, 18.0)
				hit_rb.linear_velocity = n_vel * 0.4 + push_dir * impact_speed + Vector3.UP * 0.6

				# Off-center spin torque from impact offset
				var offset := Vector3(n_pos.x - p_pos.x, 0.0, n_pos.z - p_pos.z)
				var cross_y := offset.x * push_dir.z - offset.z * push_dir.x
				var spin := clampf(cross_y * impact_speed * 0.35, -4.5, 4.5)
				if absf(spin) < 0.8:
					spin = 1.6 if cross_y >= 0.0 else -1.6
				hit_rb.angular_velocity = Vector3(0.0, spin, 0.0)


func _eject_driver(curb_pos: Vector3, flee_dir: Vector3, eject_parent: Node) -> void:
	if pedestrian_manager != null and pedestrian_manager.has_method("spawn_ejected_driver"):
		pedestrian_manager.call("spawn_ejected_driver", curb_pos, flee_dir, eject_parent)
		return
	var fallback_ped := Node3D.new()
	fallback_ped.name = "EjectedDriver"
	fallback_ped.position = Vector3(curb_pos.x, _sample_ground(Vector2(curb_pos.x, curb_pos.z), curb_pos.y), curb_pos.z)
	var host := eject_parent if eject_parent != null else self
	host.add_child(fallback_ped)


func _recycle_and_cull_pool(pool: Array[TrafficCar], obs_pos: Vector3, obs_xz: Vector2) -> void:
	for i in range(pool.size() - 1, -1, -1):
		var car := pool[i]
		if not is_instance_valid(car.body):
			pool.remove_at(i)
			continue
		var p_xz := Vector2(car.body.position.x, car.body.position.z)
		if p_xz.distance_to(obs_xz) > despawn_dist:
			car.body.queue_free()
			pool.remove_at(i)
			continue
		var should_collide := car.body.position.distance_squared_to(obs_pos) <= FAR_COLLIDER_DIST_SQ
		if should_collide != car.colliding:
			car.colliding = should_collide
			car.body.collision_layer = 1 if should_collide else 0


func _try_spawn_active_car(obs_xz: Vector2) -> void:
	var lanes := network.query_lanes_near(obs_xz, spawn_min_dist, spawn_max_dist, 28.0)
	if lanes.is_empty():
		return
	var cand: Dictionary = lanes[_rng.randi() % lanes.size()]
	var pos_xz: Vector2 = cand["pos_xz"]
	if _is_too_close_to_any_car(pos_xz, 14.0):
		return

	var car := _build_npc_car(cand, false)
	car.speed = float(cand["speed_mps"]) * _rng.randf_range(0.65, 0.95)
	active_cars.append(car)


func _try_spawn_parked_car(obs_xz: Vector2) -> void:
	var slots := network.get_shoulder_slots_near(obs_xz, spawn_min_dist, spawn_max_dist, 1.9, 44.0)
	if slots.is_empty():
		return
	var cand: Dictionary = slots[_rng.randi() % slots.size()]
	var pos_xz: Vector2 = cand["pos_xz"]
	if _is_too_close_to_any_car(pos_xz, 10.0):
		return

	var car := _build_npc_car(cand, true)
	car.speed = 0.0
	parked_cars.append(car)


func _build_npc_car(cand: Dictionary, parked: bool) -> TrafficCar:
	var vtype := VehCat.pick_type(_rng, "Commercial")
	var sp := VehCat.spec_for(vtype)
	var palette: Array = sp.get("palette", [Color("#ef4444")])
	var col: Color = palette[_rng.randi() % palette.size()]

	var car := TrafficCar.new()
	car.vehicle_type = vtype
	car.car_color = col
	car.edge_idx = int(cand["edge_idx"])
	car.next_edge_idx = network.pick_next_edge(car.edge_idx, _rng)
	car.s = float(cand["s"])
	car.is_parked = parked

	var pos_xz: Vector2 = cand["pos_xz"]
	var dir_xz: Vector2 = cand["dir_xz"]
	car.pos_xz = pos_xz
	car.yaw = atan2(dir_xz.x, dir_xz.y)

	var body := AnimatableBody3D.new()
	body.name = "ParkedNpcCar" if parked else "TrafficNpcCar"
	body.sync_to_physics = false

	var shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(float(sp["body_w"]), 1.35, float(sp["body_len"]))
	shape.shape = box
	shape.position.y = 0.77
	body.add_child(shape)

	car.lights = VehBuilder.build_traffic_node(body, col, vtype)["lights"]
	car.lights.set_enabled(not parked and _lights_needed(pos_xz))
	add_child(body)
	car.body = body
	body.transform = _make_car_transform(car.pos_xz, car.yaw, 0.0, 0.0)

	if observer_fn.is_valid():
		var obs_pos: Vector3 = observer_fn.call()
		car.colliding = body.position.distance_squared_to(obs_pos) <= FAR_COLLIDER_DIST_SQ
		body.collision_layer = 1 if car.colliding else 0
	return car


func _drive_npc_car(car: TrafficCar, obs_pos: Vector3, delta: float) -> void:
	if car.edge_idx < 0 or car.edge_idx >= network.edges.size():
		return
	var edge := network.edges[car.edge_idx]
	var cur_pos := car.body.position
	var cur_xz := Vector2(cur_pos.x, cur_pos.z)

	# Weather speed reduction
	var weather_factor := _sample_weather_slowdown(cur_xz)
	var target_speed := edge.speed_mps * (1.0 - 0.23 * weather_factor)

	# Following-distance check against observer & other cars ahead
	var clearance := INF
	var fwd := car.body.transform.basis.z
	var right := car.body.transform.basis.x

	var rel_obs := obs_pos - cur_pos
	var ahead_obs := rel_obs.dot(fwd)
	if ahead_obs > 0.0 and ahead_obs < 18.0 and absf(rel_obs.dot(right)) < 1.35 and absf(rel_obs.y) < 2.5:
		clearance = minf(clearance, maxf(0.0, ahead_obs - STOP_BEHIND_OBS_M))

	for other in active_cars:
		if other == car or not is_instance_valid(other.body):
			continue
		var rel := other.body.position - cur_pos
		var ahead := rel.dot(fwd)
		if ahead > 0.0 and ahead < 18.0 and absf(rel.dot(right)) < 1.9:
			clearance = minf(clearance, maxf(0.0, ahead - FOLLOW_GAP_M))

	if clearance < INF:
		target_speed = minf(target_speed, sqrt(2.0 * BRAKE_DECEL * clearance))

	var prev_speed := car.speed
	var accel := 2.8 if target_speed > car.speed else BRAKE_DECEL
	car.speed = move_toward(car.speed, target_speed, accel * delta)
	car.s += car.speed * delta

	if car.s >= edge.total_length - 0.5:
		var nxt := car.next_edge_idx if car.next_edge_idx >= 0 else network.pick_next_edge(car.edge_idx, _rng)
		if nxt >= 0:
			car.edge_idx = nxt
			car.next_edge_idx = network.pick_next_edge(nxt, _rng)
			car.s = 0.5
			edge = network.edges[car.edge_idx]
		else:
			car.s = 0.5

	# Lookahead Pure-Pursuit target point (smoothly anticipates turns into next_edge)
	var lookahead := clampf(car.speed * 0.65, 3.5, 9.0)
	var target_sample: Dictionary
	if car.s + lookahead <= edge.total_length:
		target_sample = network.sample_edge(car.edge_idx, car.s + lookahead)
	elif car.next_edge_idx >= 0:
		var overflow := (car.s + lookahead) - edge.total_length
		target_sample = network.sample_edge(car.next_edge_idx, overflow)
	else:
		target_sample = network.sample_edge(car.edge_idx, edge.total_length)

	var lane_sample := network.sample_edge(car.edge_idx, car.s)
	if not lane_sample.is_empty():
		var lane_pos: Vector2 = lane_sample["pos_xz"]
		var target_pos: Vector2 = target_sample.get("pos_xz", lane_pos)
		var to_target := target_pos - car.pos_xz
		var prev_yaw := car.yaw
		if to_target.length_squared() > 0.25:
			var desired_yaw := atan2(to_target.x, to_target.y)
			car.yaw = lerp_angle(car.yaw, desired_yaw, clampf(delta * 5.2, 0.0, 1.0))

		# Advance smoothly along heading while staying anchored to lane track
		var move_dir := Vector2(sin(car.yaw), cos(car.yaw))
		car.pos_xz = (car.pos_xz + move_dir * (car.speed * delta)).lerp(lane_pos, clampf(delta * 3.5, 0.0, 1.0))

		# Subtle suspension pitch/roll tilt
		var safe_dt := maxf(delta, 0.001)
		var accel_rate := (car.speed - prev_speed) / safe_dt
		var yaw_rate := angle_difference(prev_yaw, car.yaw) / safe_dt
		car.pitch_tilt = lerpf(car.pitch_tilt, clampf(-accel_rate * 0.006, -0.045, 0.045), clampf(delta * 6.0, 0.0, 1.0))
		car.roll_tilt = lerpf(car.roll_tilt, clampf(yaw_rate * car.speed * 0.006, -0.055, 0.055), clampf(delta * 6.0, 0.0, 1.0))
		car.body.transform = _make_car_transform(car.pos_xz, car.yaw, car.pitch_tilt, car.roll_tilt)


func _make_car_transform(pos_xz: Vector2, yaw: float, pitch_tilt: float, roll_tilt: float) -> Transform3D:
	var gy := _sample_ground(pos_xz, 0.0)
	var basis := Basis.from_euler(Vector3(pitch_tilt, yaw, roll_tilt), EULER_ORDER_YXZ)
	return Transform3D(basis, Vector3(pos_xz.x, gy, pos_xz.y))


func _sample_ground(xz: Vector2, fallback: float) -> float:
	if ground_height_fn.is_valid():
		return float(ground_height_fn.call(xz))
	return fallback


func _sample_weather_slowdown(xz: Vector2) -> float:
	if not weather_fn.is_valid():
		return 0.0
	var res: Variant = weather_fn.call(xz)
	if res is Dictionary:
		var d := res as Dictionary
		return clampf(maxf(float(d.get("wetness", 0.0)), float(d.get("rain", 0.0))), 0.0, 1.0)
	if res is float or res is int:
		return clampf(float(res), 0.0, 1.0)
	return 0.0


func _is_too_close_to_any_car(pos_xz: Vector2, min_dist: float) -> bool:
	var min_sq := min_dist * min_dist
	for car in active_cars:
		if is_instance_valid(car.body) and Vector2(car.body.position.x, car.body.position.z).distance_squared_to(pos_xz) < min_sq:
			return true
	for car in parked_cars:
		if is_instance_valid(car.body) and Vector2(car.body.position.x, car.body.position.z).distance_squared_to(pos_xz) < min_sq:
			return true
	for v in persistent_vehicles:
		if is_instance_valid(v) and Vector2(v.position.x, v.position.z).distance_squared_to(pos_xz) < min_sq:
			return true
	return false
