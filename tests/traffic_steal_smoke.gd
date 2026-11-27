extends SceneTree

## Standalone smoke test for addons/traffic_system/ + addons/vehicle_system/:
##   1) Map-wide traffic & pedestrian spawning across multiple distant districts
##      (Freight Yard, Downtown/Civic Plaza, North Terrace)
##   2) Stealing a moving NPC car -> live DrivableCar promotion + ejected NPC driver
##   3) Driving stolen DrivableCar with ControlSession + ControlIntent
##   4) Exiting (release_vehicle) and re-entering the parked stolen car

const TrafficManagerScript := preload("res://addons/traffic_system/traffic_manager.gd")
const PedestrianManagerScript := preload("res://addons/traffic_system/pedestrian_manager.gd")
const ControlIntentScript := preload("res://control/control_intent.gd")
const ControlSessionScript := preload("res://control/control_session.gd")

var _errors := 0
var _observer_pos := Vector3.ZERO


class ScriptedIntentSource:
	extends RefCounted
	var next_intent: ControlIntentScript = ControlIntentScript.new()

	func sample_intent(_delta: float) -> ControlIntentScript:
		return next_intent


func _init() -> void:
	call_deferred("_run")


func _run() -> void:
	# Flat physics floor covering all 3 distant districts (-1200..+1200)
	var floor_body := StaticBody3D.new()
	var f_col := CollisionShape3D.new()
	var f_box := BoxShape3D.new()
	f_box.size = Vector3(2600.0, 2.0, 2600.0)
	f_col.shape = f_box
	f_col.position = Vector3(0.0, -1.0, 0.0)
	floor_body.add_child(f_col)
	root.add_child(floor_body)

	var traffic := TrafficManagerScript.new()
	var peds := PedestrianManagerScript.new()
	root.add_child(traffic)
	root.add_child(peds)

	traffic.setup(
		func() -> Vector3: return _observer_pos,
		func(_xz: Vector2) -> float: return 0.0,
		func(xz: Vector2) -> Dictionary:
			return {"wetness": 0.4 if xz.x > 400.0 else 0.0, "rain": 0.0}
	)
	traffic.set_pedestrian_manager(peds)

	# District 1: Freight Yard (0, 0)
	traffic.add_road_polyline(&"freight_main", [Vector2(-140, 0), Vector2(140, 0)], 11.0, 1.8, true)
	traffic.add_road_polyline(&"freight_cross", [Vector2(0, -120), Vector2(0, 120)], 10.0, 1.8, true)

	# District 2: Downtown / Civic Plaza (600, -400)
	traffic.add_road_polyline(&"downtown_ave", [Vector2(460, -400), Vector2(740, -400)], 12.0, 1.8, true)
	traffic.add_road_polyline(&"civic_plaza", [Vector2(600, -520), Vector2(600, -280)], 9.5, 1.8, true)

	# District 3: North Terrace (-500, -900)
	traffic.add_road_polyline(&"north_terrace", [Vector2(-650, -900), Vector2(-350, -900)], 13.0, 1.8, true)
	traffic.add_road_polyline(&"terrace_loop", [Vector2(-500, -1040), Vector2(-500, -760)], 10.5, 1.8, true)

	traffic.rebuild_network()
	peds.setup(traffic.network, traffic.observer_fn, traffic.ground_height_fn)
	_check(traffic.network.edges.size() >= 12, "TrafficNetwork built directed lane edges across all districts")

	# 1. Verify streaming in all 3 distant districts
	var districts := [
		{"name": "Freight Yard", "pos": Vector3(0, 0, 0)},
		{"name": "Downtown/Civic Plaza", "pos": Vector3(600, 0, -400)},
		{"name": "North Terrace", "pos": Vector3(-500, 0, -900)},
	]
	for d in districts:
		_observer_pos = d["pos"]
		for _t in range(25):
			traffic.step_traffic(0.35)
			peds.step_pedestrians(0.35)
		await process_frame
		_check(traffic.active_cars.size() > 0, "active NPC cars spawned in %s (got %d)" % [d["name"], traffic.active_cars.size()])
		_check(peds.active_peds.size() > 0, "ambient pedestrians spawned in %s (got %d)" % [d["name"], peds.active_peds.size()])

	# 2. Steal a moving NPC car in North Terrace
	var target_npc := traffic.active_cars[0]
	var npc_pos := target_npc.body.global_position
	_observer_pos = npc_pos + Vector3(1.5, 0.0, 0.0)
	var nearest := traffic.find_nearest_stealable(_observer_pos, 4.5)
	_check(not nearest.is_empty() and nearest["kind"] == &"npc_traffic",
		"find_nearest_stealable finds moving NPC traffic car")
	_check(String(nearest.get("label", "")) != "", "find_nearest_stealable provides human-readable vehicle label")

	var ped_count_before := peds.active_peds.size()
	var stolen_car: Node3D = traffic.steal_or_board(nearest)
	_check(stolen_car != null and stolen_car.is_in_group("drivable_car"),
		"steal_or_board promotes NPC car to live DrivableCar")
	_check(traffic.persistent_vehicles.has(stolen_car),
		"stolen DrivableCar is registered in persistent_vehicles")
	_check(peds.active_peds.size() == ped_count_before + 1,
		"steal_or_board ejects NPC driver into PedestrianManager")

	await physics_frame

	# 3. Drive stolen DrivableCar with ControlSession + ControlIntent
	stolen_car.call("set_occupied", true)
	var session := ControlSessionScript.new()
	var intent_src := ScriptedIntentSource.new()
	session.attach(stolen_car, intent_src)
	stolen_car.call("set_control_session", session)
	intent_src.next_intent.throttle = 1.0
	intent_src.next_intent.steer = 0.25

	var start_pos := stolen_car.global_position
	for _f in range(70):
		await physics_frame
		_observer_pos = stolen_car.global_position

	var driven_dist := stolen_car.global_position.distance_to(start_pos)
	_check(driven_dist > 4.0, "stolen DrivableCar drives under ControlIntent (dist=%.2fm)" % driven_dist)

	# 4. Exit (release_vehicle) and re-enter parked stolen car
	session.detach()
	traffic.release_vehicle(stolen_car)
	_check(not bool(stolen_car.get("is_occupied")), "release_vehicle marks DrivableCar unoccupied")

	# Move observer far away and back, verify persistent stolen car did not despawn
	var parked_pos := stolen_car.global_position
	_observer_pos = parked_pos + Vector3(300.0, 0.0, 0.0)
	traffic.step_traffic(0.35)
	_check(traffic.persistent_vehicles.has(stolen_car) and is_instance_valid(stolen_car),
		"persistent stolen DrivableCar does not despawn when observer moves away")

	_observer_pos = parked_pos + Vector3(1.8, 0.0, 0.0)
	var reboard_info := traffic.find_nearest_stealable(_observer_pos, 4.5)
	_check(not reboard_info.is_empty() and reboard_info["kind"] == &"drivable_car" and reboard_info["target"] == stolen_car,
		"find_nearest_stealable locates parked stolen DrivableCar for re-entry")

	var reboarded := traffic.steal_or_board(reboard_info)
	_check(reboarded == stolen_car, "steal_or_board returns same DrivableCar on re-entry")

	# 5. spawn_parked_vehicle("pickup") + crash physics promotion
	var hero_pickup := traffic.spawn_parked_vehicle("pickup", Vector3(0.0, 0.25, 0.0), 0.0)
	_check(hero_pickup != null and String(hero_pickup.get("vehicle_type")) == "pickup" and not bool(hero_pickup.get("controls_enabled")),
		"spawn_parked_vehicle spawns parked pickup with controls disabled")

	# Spawn a fresh NPC car in front of a fast-moving DrivableCar and verify crash promotes & pushes/spins it
	var crash_car := traffic.spawn_parked_vehicle("SEDAN", Vector3(20.0, 0.25, 0.0), PI * 0.5)
	_observer_pos = Vector3(20.0, 0.0, 0.0)
	for _t in range(20):
		traffic.step_traffic(0.35)
	_check(traffic.active_cars.size() > 0, "NPC traffic present for crash physics check")
	var victim_npc := traffic.active_cars[0]
	var victim_pos := victim_npc.body.global_position
	var persistent_before := traffic.persistent_vehicles.size()
	(crash_car as RigidBody3D).global_position = victim_pos - Vector3(2.8, 0.0, 0.0) + Vector3(0.0, 0.25, 0.6)
	(crash_car as RigidBody3D).linear_velocity = Vector3(14.0, 0.0, 0.0)
	traffic.step_traffic(1.0 / 60.0)
	_check(traffic.persistent_vehicles.size() == persistent_before + 1,
		"crashing into NPC traffic car promotes it to physics DrivableCar")
	var promoted_victim := traffic.persistent_vehicles[traffic.persistent_vehicles.size() - 1]
	_check(bool(promoted_victim.get("crashed_free_roll")) and (promoted_victim as RigidBody3D).linear_velocity.length() > 2.0 and absf((promoted_victim as RigidBody3D).angular_velocity.y) > 0.5,
		"crashed NPC DrivableCar receives free-roll, linear push, and angular spin")

	traffic.queue_free()
	peds.queue_free()
	floor_body.queue_free()
	await process_frame
	print("TRAFFIC_STEAL_SMOKE_OK | failures=", _errors)
	quit(int(_errors > 0))


func _check(ok: bool, label: String) -> void:
	if not ok:
		_errors += 1
		printerr("FAIL: ", label)
