extends SceneTree

const Layout = preload("res://world/region/layout.gd")
const Countryside = preload("res://world/nature/countryside.gd")

var _failures := 0


func _initialize() -> void:
	call_deferred("_run")


func _check(ok: bool, label: String) -> void:
	if not ok:
		_failures += 1
		printerr("FAIL: ", label)


func _run() -> void:
	var level = load("res://world/ban_klang.tscn").instantiate()
	root.add_child(level)
	var region = level.get_node_or_null("Region")
	if region == null:
		_check(false, "main game contains the regional world")
		quit(1)
		return
	for i in 20:
		await physics_frame
	var player: CharacterBody3D = level.get_node("Player")
	var map = level.get_node("WorldMap")
	print("Region built %.1f ms · %d tiles · %d active · %d buildings" %
		[region.build_ms, region.cells.size(), region.active_cells.size(), region.buildings.size()])
	_check(region.cells.size() >= 100 and region.bounds.get_area() >= 2500000.0, "regional footprint covers enlarged engineering scale")
	_check(region.buildings.size() >= 40, "downtown and terrace building parcels")
	_check(region.active_cells.size() < region.cells.size() / 2, "colliders load close to the player")
	var start_cells: Array = region.active_cells.keys()
	for id in [&"old_town", &"freight_yard", &"civic_plaza", &"north_terrace", &"ridge_overlook", &"south_fields"]:
		_check(map._map.points.any(func(point: Dictionary) -> bool: return point.id == id), "mapped " + str(id))
	_check(map._map.world_bounds.encloses(region.bounds), "full map covers the region")
	var roads = region.roads
	_check(not roads.route_between(&"market_west", &"ridge_gateway").is_empty(), "regional ring links market and ridge")
	_check(not roads.route_between(&"fields", &"terrace").is_empty(), "fields and terrace are connected by roads")
	_check_edges(region)
	var legacy: Countryside = level.get_node("Countryside")
	var legacy_mask := legacy.bake_road_mask()
	var region_mask: Image = region.bake_road_mask()
	for x in [184.82, 184.99, 185.01, 185.17]:
		var mask := legacy_mask if x < 185.0 else region_mask
		var bounds: Rect2 = Countryside.BOUNDS if x < 185.0 else region.bounds
		for across in range(-9, 10):
			var uv := (Vector2(x, -5.0 + across * 0.5) - bounds.position) / bounds.size
			var pixel := Vector2i(uv * Vector2(mask.get_size()))
			_check(mask.get_pixelv(pixel).r > 0.99, "asphalt is continuous at ridge gate x=%s across=%s" % [x, across * 0.5])
	var args := OS.get_cmdline_user_args()
	if args.size() == 2 and args[0] == "--capture-folder" and DisplayServer.get_name() != "headless":
		await _capture(level, region, args[1])
		level.queue_free()
		for i in 3:
			await process_frame
		quit(0 if _failures == 0 else 1)
		return
	map._set_waypoint(Vector2(-250, -58))
	var waypoint: Label3D = level.get_node("PlayerWaypoint")
	_check(absf(waypoint.position.y - region.ground_height(Vector2(-250, -58)) - 2.65) < 0.002, "waypoint height follows the streamed terrain")
	var original_id := player.get_instance_id()
	level._on_manifest_checked()
	level._arrive_at_customs(player)
	for at: Vector2 in [Vector2(-65, 20.5), Vector2(-155, 20.5), Vector2(-260, 20.5),
			Vector2(-380, 20.5), Vector2(-380, -105), Vector2(-440, -105), Layout.CIVIC_DESK]:
		await _walk_to(player, at)
	_check(level._manifest_delivered and map._mission_id.is_empty(), "arrival at Civic Plaza finishes the delivery")
	_check(player.get_instance_id() == original_id and level.get_parent() == root, "same scene and controller during travel")
	_check(start_cells.any(func(id: Vector2i) -> bool: return not region.active_cells.has(id)), "old tiles release their colliders")
	await _place_player(player, region, Vector2(-155, 9))
	await _walk_to(player, Vector2(-155, 29))
	await _walk_to(player, Vector2(-155, 9))
	await _place_player(player, region, Vector2(179, -2.5))
	await _walk_to(player, Vector2(193, -6.2))
	await _walk_to(player, Vector2(179, -2.5))
	_check(absf(player.position.y - region.ground_height(Vector2(player.position.x, player.position.z))) < 0.03,
		"player feet agree with the sample on the ridge approach")
	await _place_player(player, region, Vector2(-140, -420))
	await _walk_to(player, Vector2(-110, -420))
	await _place_player(player, region, Vector2(-40, 415))
	await _walk_to(player, Vector2(-10, 415))
	print("Regional checks: ", _failures, " failures")
	quit(0 if _failures == 0 else 1)


func _walk_to(player: CharacterBody3D, target: Vector2) -> void:
	Input.action_press("sprint")
	Input.action_press("move_forward")
	for i in 2400:
		var delta := target - Vector2(player.position.x, player.position.z)
		if delta.length() < 0.35:
			break
		player.get_node("CameraYaw").rotation.y = atan2(-delta.x, -delta.y)
		await physics_frame
	Input.action_release("move_forward")
	Input.action_release("sprint")
	for i in 15:
		await physics_frame
	_check(target.distance_to(Vector2(player.position.x, player.position.z)) < 0.7 and player.is_on_floor(),
		"controller reaches %s, actual %s" % [target, player.position])


func _place_player(player: CharacterBody3D, region: Node3D, at: Vector2) -> void:
	player.position = Vector3(at.x, region.ground_height(at) + 0.1, at.y)
	player.velocity = Vector3.ZERO
	for i in 24:
		await physics_frame


func _check_edges(region: Node3D) -> void:
	var max_delta := 0.0
	var cross_sections := 0
	for id: StringName in region.roads.segments:
		var start: Vector3 = region.roads.segments[id].curve.get_point_position(0)
		var finish: Vector3 = region.roads.segments[id].curve.get_point_position(1)
		var width: float = region.roads.profile.pavement_width
		for station in range(15, floori(start.distance_to(finish)) - 15, 8):
			var frame: Transform3D = region.roads.sample(id, float(station))
			for direction in [-1.0, 1.0]:
				var inside: Vector3 = frame.origin + frame.basis.x * direction * (width * 0.5 - 0.08)
				var outside: Vector3 = frame.origin + frame.basis.x * direction * (width * 0.5 + 0.08)
				var a: float = region.ground_height(Vector2(inside.x, inside.z))
				var b: float = region.ground_height(Vector2(outside.x, outside.z))
				max_delta = maxf(max_delta, absf(a - b))
				cross_sections += 1
	print("Regional road edges · %d cross sections · maximum rise %.2f cm over 16 cm" %
		[cross_sections, max_delta * 100.0])
	_check(max_delta < 0.035, "regional pavement edges have no abrupt step")
	var max_tile_gap := 0.0
	var pairs := 0
	for id: Vector2i in region.cells:
		var tile: MeshInstance3D = region.cells[id]
		for side in [Vector2i.RIGHT, Vector2i.DOWN]:
			var neighbor: MeshInstance3D = region.cells.get(id + side)
			if neighbor == null:
				continue
			pairs += 1
			for i in range(17):
				var at := Vector2(tile.area.end.x, lerpf(tile.area.position.y, tile.area.end.y, i / 16.0)) if side.x else +					Vector2(lerpf(tile.area.position.x, tile.area.end.x, i / 16.0), tile.area.end.y)
				var gap := absf(tile.height_at(at) - neighbor.height_at(at))
				max_tile_gap = maxf(max_tile_gap, gap)
	print("Regional terrain · %d shared tile edges · maximum height mismatch %.4f mm" % [pairs, max_tile_gap * 1000.0])
	_check(max_tile_gap < 0.001, "regional terrain tile boundaries match")


func _capture(level: Node3D, region: Node3D, folder: String) -> void:
	var result := DirAccess.make_dir_recursive_absolute(folder)
	_check(result == OK or result == ERR_ALREADY_EXISTS, "capture directory created")
	level.get_node("Weather").field.mode = 1
	level.get_node("Weather").set_clouds_enabled(false)
	level._on_manifest_checked()
	var player: CharacterBody3D = level.get_node("Player")
	level._arrive_at_customs(player)
	level.get_node("WorldMap")._clear_waypoint()
	var camera := Camera3D.new()
	level.add_child(camera)
	camera.current = true
	camera.far = 1600
	for shot in [
		["downtown", Vector3(-203, 6, 19), Vector3(-270, 6, -48)],
		["region", Vector3(55, 315, 439), Vector3(27, 0, -64)],
		["ridge-gate", Vector3(198, region.ground_height(Vector2(198, 1)) + 1.6, 1.0), Vector3(174, 4.2, -3.5)],
	]:
		if shot[0] != "region":
			var at: Vector3 = shot[1]
			var focus: Vector3 = shot[2]
			var direction := Vector2(focus.x - at.x, focus.z - at.z).normalized()
			await _place_player(player, region, Vector2(at.x, at.z) + direction * 4.0 + direction.orthogonal())
		camera.position = shot[1]
		camera.look_at(shot[2])
		for i in 10:
			await process_frame
		await RenderingServer.frame_post_draw
		_check(root.get_texture().get_image().save_png(folder.path_join(shot[0] + ".png")) == OK, "captured " + shot[0])
	var world_map = level.get_node("WorldMap")
	world_map._toggle_map()
	await process_frame
	await RenderingServer.frame_post_draw
	_check(root.get_texture().get_image().save_png(folder.path_join("world-map.png")) == OK, "captured world map")
	world_map._toggle_map()
	camera.queue_free()
