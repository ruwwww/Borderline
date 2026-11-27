extends SceneTree

const Countryside = preload("res://world/nature/countryside.gd")
const RoadNetwork = preload("res://addons/road_corridor/road_network.gd")
const Level = preload("res://world/ban_klang.tscn")
const HALF_WIDTH := RoadNetwork.WIDTH * 0.5

var _failures := 0
var _player: CharacterBody3D


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var level := Level.instantiate()
	root.add_child(level)
	_player = level.get_node("Player")
	for traffic_name in ["RoadUsers", "TrafficManager", "PedestrianManager"]:
		var node := level.get_node_or_null(traffic_name)
		if node != null:
			node.process_mode = Node.PROCESS_MODE_DISABLED
	var country := level.get_node("Countryside") as Countryside
	var roads := country.roads
	var ground := country.get_node("Ground")
	for i in 6:
		await physics_frame
	var options := OS.get_cmdline_user_args()
	if options.size() == 2 and options[0] == "--capture":
		await _capture(level, roads, options[1])
		quit(0 if _failures == 0 else 1)
		return

	var worst_edge_step := 0.0
	var worst_edge := ""
	var bad_profiles := 0
	var profile_count := 0
	for id: StringName in roads.segments:
		for station in range(3, floori(roads.length(id)) - 2, 2):
			for side in [-1.0, 1.0]:
				var frame := roads.sample(id, station)
				var inner := _surface_at(frame.origin + frame.basis.x * side * (HALF_WIDTH - 0.055))
				var outer := _surface_at(frame.origin + frame.basis.x * side * (HALF_WIDTH + 0.055))
				var step := absf(inner.y - outer.y)
				if step > worst_edge_step:
					worst_edge_step = step
					worst_edge = "%s at %d m, side %+.0f" % [id, station, side]
				if not is_finite(step) or step > 0.035:
					bad_profiles += 1
				profile_count += 1
	_check(bad_profiles == 0, "%d / %d lateral road-edge profiles exceed the 3.5 cm tolerance" % [bad_profiles, profile_count])
	print("Largest change across the marked edge over 11 cm: %.3f m (%s)" % [worst_edge_step, worst_edge])
	var section := roads.sample(&"market_approach", 31.0)
	var crest_height := _surface_at(section.origin).y
	for side: float in [-1.0, 1.0]:
		var edge := section.origin + section.basis.x * side * HALF_WIDTH
		var hinge := edge + section.basis.x * side * roads.profile.shoulder_width
		var edge_height := _surface_at(edge).y
		var hinge_height := _surface_at(hinge).y
		_check(absf(crest_height - edge_height - HALF_WIDTH * 0.02) < 0.012, "rural pavement has a 2% crown")
		_check(absf(edge_height - hinge_height - roads.profile.shoulder_width * 0.04) < 0.013, "shoulder has a 4% crossfall")
		_check(absf(country.ground_height(Vector2(hinge.x, hinge.z)) - hinge_height) < 0.002,
			"the sampler used by vehicles and markings agrees with collision")

	var routes := [[&"market_approach", 5.0], [&"market_approach", 23.0], [&"market_approach", 47.0],
		[&"ridge_road", 18.0], [&"ridge_road", 42.0], [&"canal_road", 13.0], [&"canal_road", 39.0]]
	var failures_before_walks := _failures
	var worst_walk_step := 0.0
	for route in routes:
		var frame := roads.sample(route[0], route[1])
		for side: float in [-1.0, 1.0]:
			var outward := frame.basis.x * side
			var outside := frame.origin + outward * (HALF_WIDTH + 2.1)
			var inside := frame.origin + outward * (HALF_WIDTH - 1.6)
			var uphill := await _walk(outside, inside, "%s %.0f side %+.0f onto asphalt" % [route[0], route[1], side])
			var downhill := await _walk(inside, outside, "%s %.0f side %+.0f onto verge" % [route[0], route[1], side])
			worst_walk_step = maxf(worst_walk_step, maxf(uphill, downhill))
	print("Walks passed: %d / %d. Largest vertical change per tick: %.3f m." %
		[routes.size() * 4 - (_failures - failures_before_walks), routes.size() * 4, worst_walk_step])

	var junction: Vector3 = roads.junctions[&"canal_junction"].position
	for angle in [0.52, 1.57, 2.56, 3.82, 5.55]:
		var outward := Vector3(cos(angle), 0.0, sin(angle))
		var last := _surface_at(junction)
		for step in range(1, 121):
			var point := junction + outward * float(step) * 0.10
			var hit := _surface_hit(point)
			if hit.is_empty() or hit.collider.get_parent() != ground or absf(hit.position.y - last.y) > 0.036:
				_check(false, "junction radial profile %.2f crosses a second collider, gap or abrupt edge" % angle)
				break
			last = hit.position
		await _walk(junction + outward * 8.2, junction + outward * 4.5, "walk into junction at %.2f rad" % angle)
	for z in [14.25, 19.0, 23.75, 26.0]:
		var district := Vector3(56.0, 0.0, z)
		var countryside := Vector3(60.0, 0.0, z)
		await _walk(district, countryside, "district to countryside at Z %.2f" % z)
		await _walk(countryside, district, "countryside to district at Z %.2f" % z)
	print("Road verge failures: ", _failures)
	quit(0 if _failures == 0 else 1)


func _walk(from: Vector3, to: Vector3, description: String) -> float:
	var ground := _surface_at(from)
	_player.position = ground + Vector3.UP * 0.28
	_player.velocity = Vector3.ZERO
	var direction := (to - from).normalized()
	_player.get_node("CameraYaw").rotation.y = atan2(direction.x, direction.z)
	for i in 24:
		await physics_frame
	Input.action_press("move_back")
	Input.action_press("walk")
	var last_y := _player.position.y
	var largest_step := 0.0
	var grounded_ticks := 0
	for i in 240:
		await physics_frame
		largest_step = maxf(largest_step, absf(_player.position.y - last_y))
		last_y = _player.position.y
		grounded_ticks += int(_player.is_on_floor())
		if direction.dot(_player.position - to) >= 0.0:
			break
	Input.action_release("move_back")
	Input.action_release("walk")
	var reached := direction.dot(_player.position - to) >= -0.12
	_check(reached and grounded_ticks > 85 and _player.is_on_floor() and largest_step <= 0.055,
		"%s. Reached=%s, grounded ticks=%d, largest jump=%.3f m" % [description, reached, grounded_ticks, largest_step])
	return largest_step


func _surface_hit(at: Vector3) -> Dictionary:
	var ray := PhysicsRayQueryParameters3D.create(at + Vector3.UP * 7.0, at - Vector3.UP * 9.0, 1)
	return _player.get_world_3d().direct_space_state.intersect_ray(ray)


func _surface_at(at: Vector3) -> Vector3:
	var hit := _surface_hit(at)
	return hit.get("position", Vector3(at.x, INF, at.z))


func _check(condition: bool, message: String) -> void:
	if not condition:
		_failures += 1
		printerr("FAIL: ", message)


func _capture(level: Node3D, roads: RoadNetwork, path: String) -> void:
	level.get_node("HUD").hide()
	level.get_node("WorldMap").hide()
	var weather := level.get_node("Weather")
	weather.field.mode = 1
	weather.field.tick(150.0)
	var frame := roads.sample(&"market_approach", 31.0)
	var outside := frame.origin - frame.basis.x * 7.5
	var under_player := frame.origin - frame.basis.x * 6.2
	_player.position = _surface_at(under_player) + Vector3.UP * 0.06
	var camera := Camera3D.new()
	level.add_child(camera)
	camera.position = _surface_at(outside) + Vector3.UP * 0.68 + frame.basis.z * 2.8
	camera.look_at(frame.origin - frame.basis.z * 15.0)
	camera.fov = 69.0
	camera.make_current()
	for i in 70:
		await RenderingServer.frame_post_draw
	_check(root.get_texture().get_image().save_png(path) == OK, "save road-edge comparison image")
