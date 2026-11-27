extends SceneTree

const FloorPlan = preload("res://addons/enterable_buildings/floor_plan.gd")
const Interior = preload("res://addons/enterable_buildings/enterable_building.gd")

var _failures := 0
var _level: Node3D
var _player: CharacterBody3D
var _region: Node3D
var _map: CanvasLayer
var _captures := ""


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	_level = load("res://world/ban_klang.tscn").instantiate()
	root.add_child(_level)
	_player = _level.get_node("Player")
	_region = _level.get_node("Region")
	_map = _level.get_node("WorldMap")
	await _wait(8)

	_check(_region.interiors.size() >= 100, "city-wide enterable buildings registered (%d)" % _region.interiors.size())
	var start_loaded: Array = _region.interiors.filter(func(s: Interior) -> bool: return s.is_content_loaded())
	_check(start_loaded.size() > 0 and start_loaded.size() <= 16,
		"spatial streaming loads nearby freight-district fit-outs at start (%d)" % start_loaded.size())
	_check(_region._loaded_interiors.size() == start_loaded.size(),
		"Region._loaded_interiors tracks active fit-outs (%d == %d)" % [_region._loaded_interiors.size(), start_loaded.size()])

	var civic_sites: Array[Interior] = _region.civic_interiors
	_check(civic_sites.size() == 2
		and civic_sites[0].name == &"records_office"
		and civic_sites[1].name == &"civic_grocer",
		"Region.civic_interiors exposes records_office and civic_grocer")
	_check(civic_sites.all(func(site: Interior) -> bool: return not site.is_content_loaded()),
		"start at the freight yard with zero Civic Plaza fit-outs loaded")

	var district_node: Node3D = _level.get_node("DistrictBuildings")
	var district_buildings: Array[Interior] = []
	for child in district_node.get_children():
		if child is Interior:
			district_buildings.append(child)
	_check(district_buildings.size() >= 8, "DistrictBuildings spawned enterable freight-district buildings (%d)" % district_buildings.size())

	var args := OS.get_cmdline_user_args()
	if args.size() == 2 and args[0] == "--capture-folder" and DisplayServer.get_name() != "headless":
		_captures = args[1]
		DirAccess.make_dir_recursive_absolute(_captures)
		_level.get_node("Weather").field.mode = 1
		_level.get_node("Weather").set_clouds_enabled(false)

	var waypoint := Vector2(-315, 19)
	_map._set_waypoint(waypoint)
	var player_id := _player.get_instance_id()

	for i in civic_sites.size():
		var site: Interior = civic_sites[i]
		var door: Vector2 = site.floor_map.exit
		var front := site.plan.bounds().end.y
		var outside_z := front + site.plan.veranda_depth + 2.5
		var start := _world_xz(site, Vector2(door.x, outside_z))
		await _place(start)
		_check(site.is_content_loaded() and _region.active_interior == null,
			"fit-out loads before the doorway and map stays outdoors (%s)" % site.plan.label)
		if i == 0:
			_check(district_buildings.all(func(b: Interior) -> bool: return not b.is_content_loaded()),
				"freight-district fit-outs unload when moving to Civic Plaza")
		_check_entrance_physics(site, door, front)
		var points: Array[Dictionary] = _map._mini.points
		_check(points.any(func(p: Dictionary) -> bool: return p.label == site.plan.label), "world map shows the walkable entrance")
		var lip := absf(site.global_position.y - _region.ground_height(_world_xz(site, Vector2(door.x, front))))
		_check(lip < 0.03, "terrain and the doorway floor join within 30 mm (%s: %.1f mm)" % [site.plan.label, lip * 1000.0])
		print("%s threshold %.1f mm" % [site.plan.label, lip * 1000.0])
		await _capture("entrance-%d" % i)
		await _walk(_world_xz(site, Vector2(door.x, front - 2.2)))
		_check(_region.active_interior == site and _map._mini.indoor, "real controller enters through the door and switches minimap")
		_check(_map._mini.player_position.distance_to(Vector2(door.x, front - 2.2)) < 0.65,
			"minimap tracks player in building-local coordinates")
		_check(not _level.get_node("PlayerWaypoint").visible, "outside waypoint is hidden while inside")
		await _capture("room-%d" % i)
		await _press_map()
		var expected_ground_rooms: int = site.floor_map.floors[0].rooms.size()
		_check(paused and _map._map.indoor
			and _map._map.rooms.size() == expected_ground_rooms
			and _map._map.rooms.size() >= 2
			and _map._map.points[0].id == &"exit",
			"M opens the paused floor plan with %d rooms and exit (%s)" % [expected_ground_rooms, site.plan.label])
		_check(site.floor_map.get("floors", []).size() == site.plan.stories,
			"multi-floor map data matches stories (%s)" % site.plan.label)
		await _capture("floor-plan-%d" % i)
		_map._map_switch.pressed.emit()
		await process_frame
		_check(not _map._map.indoor and _map._map.has_waypoint and _map._map.waypoint == waypoint and _map._mini.indoor,
			"indoor map can show the world while the minimap and waypoint state stay intact")
		await _press_map()
		_check(not paused, "M closes the map and resumes movement")
		if site.plan.stories > 1:
			var saved_pos := _player.position
			var upper_local := Vector3(door.x, site.plan.floor_elevation(1) + 0.15, front - 1.4)
			_player.position = site.to_global(upper_local)
			_player.velocity = Vector3.ZERO
			await _wait(4)
			await process_frame
			await _press_map()
			var expected_f1_rooms: int = site.floor_map.floors[1].rooms.size()
			_check(_map._interior_floor == 1 and _map._mini.rooms.size() == expected_f1_rooms
				and _map._map.indoor and _map._map.rooms.size() == expected_f1_rooms
				and _map._header.text.contains("FLOOR 2"),
				"WorldMap switches to Floor 2 data (%d rooms) when player is on upper floor (%s)" % [expected_f1_rooms, site.plan.label])
			await _press_map()
			_player.position = saved_pos
			_player.velocity = Vector3.ZERO
			await _wait(4)
			await process_frame
		await _walk(start)
		_check(_region.active_interior == null and not _map._mini.indoor and _level.get_node("PlayerWaypoint").visible,
			"walking out restores the outdoor map and waypoint")

	var archetype_samples := _find_archetype_samples(district_node, ["office", "hotel", "apartment", "shophouse"])
	_check(archetype_samples.size() == 4, "found representative office, hotel, apartment, and shophouse buildings (%d)" % archetype_samples.size())
	var saw_district := false
	var saw_region := false
	for site: Interior in archetype_samples:
		if site.get_parent() == district_node:
			saw_district = true
		else:
			saw_region = true
		var door: Vector2 = site.floor_map.exit
		var front := site.plan.bounds().end.y
		var vd := site.plan.veranda_depth
		var start := _world_xz(site, Vector2(door.x, front + vd + 2.5))
		await _place(start)
		_check(site.is_content_loaded(), "archetype sample fit-out loads (%s / %s)" % [site.plan.style, site.plan.label])
		_check_entrance_physics(site, door, front)
		await _walk(_world_xz(site, Vector2(door.x, front - 1.15)))
		var min_rooms := 4 if (site.plan.style in ["office", "hotel", "apartment"] and site.plan.bounds().grow(-FloorPlan.WALL).size.x >= 11.5) else 2
		var f0_rooms: int = site.floor_map.floors[0].rooms.size()
		_check(_region.active_interior == site and _map._mini.indoor
			and _map._map.rooms.size() == f0_rooms and _map._map.rooms.size() >= min_rooms,
			"archetype sample enters and renders floor plan (%s: %d rooms, expected >= %d)" % [site.plan.label, _map._map.rooms.size(), min_rooms])
		_check(site.floor_map.get("floors", []).size() == site.plan.stories,
			"multi-floor map data matches stories (%s)" % site.plan.label)
		await _walk(start)
	_check(saw_district and saw_region,
		"archetype spot-check covered both DistrictBuildings (%s) and RegionBuildings (%s)" % [saw_district, saw_region])

	_check(_player.get_instance_id() == player_id and _player.get_parent() == _level,
		"entry and exit use the same player and world")
	await _place(Vector2(-155.0, 0.0))
	_check(_region._loaded_interiors.is_empty()
		and _region.interiors.all(func(site: Interior) -> bool: return not site.is_content_loaded() and site.has_node("Shell")),
		"leaving to open freight yard unloads all fit-outs and preserves shells")
	var first: Interior = civic_sites[0]
	await _place(_world_xz(first, first.plan.entrance() + Vector2(0, first.plan.veranda_depth + 2.5)))
	_check(first.is_content_loaded() and first.get_child_count() == 2, "return restores one fit-out without duplicates")
	print("Indoor checks · %d failures" % _failures)
	_level.queue_free()
	await _wait(3)
	quit(int(_failures > 0))


func _find_archetype_samples(district_node: Node3D, styles: Array[String]) -> Array[Interior]:
	var found: Array[Interior] = []
	var prefer_district := {"hotel": true, "apartment": true}
	for style in styles:
		var picked: Interior = _pick_style_candidate(district_node, style, prefer_district.has(style), found)
		if picked == null:
			picked = _pick_style_candidate(district_node, style, not prefer_district.has(style), found)
		if picked != null:
			found.append(picked)
	return found


func _pick_style_candidate(district_node: Node3D, style: String, want_district: bool, exclude: Array[Interior]) -> Interior:
	for site: Interior in _region.interiors:
		if site.plan == null or exclude.has(site) or _region.civic_interiors.has(site):
			continue
		if site.plan.style != style:
			continue
		var is_district := site.get_parent() == district_node
		if is_district != want_district:
			continue
		var door: Vector2 = site.floor_map.exit
		var front := site.plan.bounds().end.y
		var vd := site.plan.veranda_depth
		var v_edge_xz := _world_xz(site, Vector2(door.x, front + vd))
		var out_xz := _world_xz(site, Vector2(door.x, front + vd + 0.5))
		var step_up := (site.global_position.y - 0.02) - minf(_region.ground_height(v_edge_xz), _region.ground_height(out_xz))
		if step_up > 0.045:
			continue
		return site
	return null


func _check_entrance_physics(site: Interior, door: Vector2, front: float) -> void:
	var wall_x := door.x + site.plan.entrance_width * 0.5 + 1.2
	if wall_x > site.plan.bounds().end.x - 0.35:
		wall_x = door.x - site.plan.entrance_width * 0.5 - 1.2
	for local_x in [door.x - 0.5, door.x + 0.5, wall_x]:
		var near := site.to_global(Vector3(local_x, 1.25, front + 0.85))
		var far := site.to_global(Vector3(local_x, 1.25, front - 0.75))
		var ray := PhysicsRayQueryParameters3D.create(near, far, 1)
		var blocks := not site.get_world_3d().direct_space_state.intersect_ray(ray).is_empty()
		_check(blocks == (local_x == wall_x), "physics opening matches the authored entrance (%s)" % site.plan.label)


func _press_map() -> void:
	var key := InputEventKey.new()
	key.physical_keycode = KEY_M
	key.pressed = true
	Input.parse_input_event(key)
	await process_frame
	key = key.duplicate()
	key.pressed = false
	Input.parse_input_event(key)
	await process_frame


func _world_xz(site: Interior, local: Vector2) -> Vector2:
	var world := site.to_global(Vector3(local.x, 0, local.y))
	return Vector2(world.x, world.z)


func _place(at: Vector2) -> void:
	_player.position = Vector3(at.x, _region.ground_height(at) + 0.10, at.y)
	_player.velocity = Vector3.ZERO
	await _wait(18)


func _walk(target: Vector2) -> void:
	Input.action_press("move_forward")
	var distance := target.distance_to(Vector2(_player.position.x, _player.position.z))
	for i in ceili(distance * 35.0) + 120:
		var delta := target - Vector2(_player.position.x, _player.position.z)
		if delta.length() < 0.23:
			break
		_player.get_node("CameraYaw").rotation.y = atan2(-delta.x, -delta.y)
		await physics_frame
	Input.action_release("move_forward")
	await _wait(12)
	_check(target.distance_to(Vector2(_player.position.x, _player.position.z)) < 0.55 and _player.is_on_floor(),
		"regular controller reaches %s, actual %s" % [target, _player.position])


func _wait(count: int) -> void:
	for i in count:
		await physics_frame


func _capture(label: String) -> void:
	if not _captures.is_empty():
		for i in 5:
			await process_frame
		await RenderingServer.frame_post_draw
		_check(root.get_texture().get_image().save_png(_captures.path_join(label + ".png")) == OK, "capture " + label)


func _check(ok: bool, message: String) -> void:
	if not ok:
		_failures += 1
		printerr("FAIL: ", message)
