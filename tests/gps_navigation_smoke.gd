extends SceneTree

const NavGraph = preload("res://addons/gps_navigation/nav_graph.gd")
const GpsRouter = preload("res://addons/gps_navigation/gps_router.gd")

var _failures := 0


func _initialize() -> void:
	call_deferred("_run")


func _check(ok: bool, message: String) -> void:
	if not ok:
		_failures += 1
		printerr("FAIL: ", message)


func _run() -> void:
	_test_standalone_nav_graph()
	_test_standalone_gps_router()
	await _test_world_map_integration()
	print("GPS navigation checks · %d failures" % _failures)
	quit(int(_failures > 0))


func _test_standalone_nav_graph() -> void:
	# Build a 2-block city grid with a T-junction and verify A* follows roads (never cutting across blocks).
	var g := NavGraph.new()
	g.add_polyline(&"south_ave", PackedVector2Array([Vector2(0, 0), Vector2(100, 0)]), 10.0, true)
	g.add_polyline(&"north_ave", PackedVector2Array([Vector2(0, -100), Vector2(100, -100)]), 10.0, true)
	g.add_polyline(&"west_st", PackedVector2Array([Vector2(0, 0), Vector2(0, -100)]), 10.0, true)
	g.add_polyline(&"east_st", PackedVector2Array([Vector2(100, 0), Vector2(100, -100)]), 10.0, true)
	# T-junction spur meeting north_ave at (50, -100)
	g.add_polyline(&"spur", PackedVector2Array([Vector2(50, -100), Vector2(50, -160)]), 8.0, true)
	g.build()

	_check(g.nodes.size() >= 6, "NavGraph auto-snapped corners and T-junction (%d nodes)" % g.nodes.size())

	# Mid-edge snap test
	var snap := g.snap_point(Vector2(30.0, 2.0))
	_check(snap.valid and snap.point.distance_to(Vector2(30.0, 0.0)) < 0.05,
		"snap_point projects mid-edge cleanly, got %s" % snap.point)

	# A* route from (20, 0) on south_ave to (50, -150) on spur:
	# Shortest path via west_st: 20 (west) + 100 (north) + 50 (east) + 50 (north on spur) = 220 m
	# vs via east_st: 80 + 100 + 50 + 50 = 280 m (diagonal straight-line is ~153 m, must NOT shortcut!)
	var path := g.find_path(Vector2(20, 0), Vector2(50, -150))
	_check(path.found, "NavGraph A* finds multi-junction route across grid + T-junction")
	_check(absf(path.distance - 220.0) < 1.0,
		"A* picks optimal 220 m road path rather than 280 m detour or 153 m straight-line shortcut (got %.1f m)" % path.distance)
	var passed_origin_corner := false
	for pt in path.points:
		if pt.distance_to(Vector2(0, 0)) < 1.0:
			passed_origin_corner = true
			break
	_check(passed_origin_corner, "route follows actual street corner (0,0) around city block")


func _test_standalone_gps_router() -> void:
	# L-shaped road: heading East along (0,0) -> (100,0), then turning LEFT (North) to (100,-100),
	# plus an alternate parallel road (0,-100) -> (100,-100) for off-route rerouting.
	var g := NavGraph.new()
	g.add_polyline(&"south", PackedVector2Array([Vector2(0, 0), Vector2(100, 0)]), 10.0, true)
	g.add_polyline(&"east", PackedVector2Array([Vector2(100, 0), Vector2(100, -100)]), 10.0, true)
	g.add_polyline(&"north", PackedVector2Array([Vector2(0, -100), Vector2(100, -100)]), 10.0, true)
	g.add_polyline(&"west", PackedVector2Array([Vector2(0, 0), Vector2(0, -100)]), 10.0, true)

	var gps := GpsRouter.new(g)
	gps.set_destination(Vector2(100, -90))
	gps.update(Vector2(20, 0), Vector2.RIGHT)
	_check(gps.active and not gps.arrived, "GPS active before reaching destination")
	_check(absf(gps.remaining_distance_m - 170.0) < 1.5,
		"remaining distance equals 170 m along road (got %.1f m)" % gps.remaining_distance_m)
	_check(gps.format_distance() == "170 m", "format_distance renders metres cleanly (%s)" % gps.format_distance())
	_check(gps.format_distance(1620.0) == "1.62 km", "format_distance renders km cleanly (%s)" % gps.format_distance(1620.0))
	_check(gps.next_turn == &"left" and absf(gps.distance_to_turn_m - 80.0) < 2.0,
		"upcoming East->North turn detected as &'left' at ~80 m (got %s @ %.1f m)" % [gps.next_turn, gps.distance_to_turn_m])

	# Move player forward along route to (65, 0): passed segment behind player must be trimmed!
	gps.update(Vector2(65, 0), Vector2.RIGHT)
	_check(gps.active_route.size() >= 2 and gps.active_route[0].distance_to(Vector2(65, 0)) < 1.0,
		"active_route trims passed segments behind player (starts at %s)" % gps.active_route[0])
	_check(absf(gps.remaining_distance_m - 125.0) < 1.5,
		"remaining distance decreases cleanly to 125 m (got %.1f m)" % gps.remaining_distance_m)
	_check(gps.reroute_count == 0, "staying on route does not trigger unnecessary reroute")

	# Right-turn test: heading North on west road (0, -20) -> destination (90, -100) turns RIGHT at (0, -100)
	var gps_right := GpsRouter.new(g)
	gps_right.set_destination(Vector2(90, -100))
	gps_right.update(Vector2(0, -20), Vector2.UP)
	_check(gps_right.next_turn == &"right",
		"upcoming North->East turn detected as &'right' (got %s)" % gps_right.next_turn)

	# Off-route reroute test: jump player to west road (0, -80), >14m off the south->east route
	gps.update(Vector2(0, -80), Vector2.UP)
	_check(gps.reroute_count >= 1, "deviating >14 m triggers automatic reroute (count=%d)" % gps.reroute_count)
	_check(gps.active_route.size() >= 2 and gps.active_route[0].distance_to(Vector2(0, -80)) < 1.5,
		"rerouted ribbon starts cleanly at new player position")

	# Arrival detection (< 7.5 m)
	gps.update(Vector2(100, -86), Vector2.UP)
	_check(gps.arrived and gps.next_turn == &"arrive" and gps.remaining_distance_m == 0.0 and gps.active_route.is_empty(),
		"arrival within 7.5 m marks arrived and clears active ribbon")


func _test_world_map_integration() -> void:
	var level: Node3D = load("res://world/ban_klang.tscn").instantiate()
	root.add_child(level)
	for i in 12:
		await physics_frame
	var world_map: CanvasLayer = level.get_node("WorldMap")
	var nav: NavGraph = world_map.get_nav_graph()
	var gps: GpsRouter = world_map.get_gps_router()
	_check(nav != null and nav.nodes.size() >= 20 and nav.edges.size() >= 25,
		"WorldMap built unified road NavGraph (%d nodes, %d edges)" % [nav.nodes.size(), nav.edges.size()])

	# Mission route to Civic Plaza across District -> Region roads
	world_map.set_mission_marker(&"civic_plaza")
	await process_frame
	await process_frame
	_check(gps.active and not gps.arrived and gps.active_route.size() >= 3,
		"mission marker automatically builds multi-segment road GPS route to Civic Plaza (%d pts, %s)" % [gps.active_route.size(), gps.format_distance()])
	_check(world_map._mini.gps_active and world_map._mini.gps_route.size() >= 3 and not world_map._mini.gps_distance_text.is_empty(),
		"minimap receives active GPS route ribbon and formatted distance (%s)" % world_map._mini.gps_distance_text)

	# Custom waypoint overrides mission route and routes into Countryside ridge road
	var ridge_pin := Vector2(160.0, 9.0)
	world_map._set_waypoint(ridge_pin)
	await process_frame
	await process_frame
	_check(gps.destination.distance_to(ridge_pin) < 0.1 and gps.active_route.size() >= 4,
		"custom GPS pin overrides mission route and connects District -> Countryside roads (%d pts, %s)" % [gps.active_route.size(), gps.format_distance()])

	# Clearing custom waypoint falls back to active mission marker
	world_map._clear_waypoint()
	await process_frame
	_check(gps.active and gps.destination.distance_to(ridge_pin) > 50.0,
		"clearing custom waypoint restores active mission GPS route")

	# Clearing mission marker clears GPS route cleanly
	world_map.set_mission_marker(&"")
	await process_frame
	_check(not gps.active and not world_map._mini.gps_active,
		"clearing mission marker and waypoint disables GPS route cleanly")

	level.queue_free()
	for i in 3:
		await process_frame
