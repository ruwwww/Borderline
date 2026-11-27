extends SceneTree

const LayoutSolver = preload("res://addons/enterable_buildings/layout_solver.gd")
const FloorPlan = preload("res://addons/enterable_buildings/floor_plan.gd")
const EnterableBuilding = preload("res://addons/enterable_buildings/enterable_building.gd")

var _failures := 0


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	_test_dpll_cnf()
	_test_all_archetypes()
	_test_stair_failure_modes()
	await _test_3d_walkable_stairs_and_shell_batching()
	print("SAT & Stairs checks · %d failures" % _failures)
	quit(int(_failures > 0))


func _test_dpll_cnf() -> void:
	var sat := LayoutSolver.solve_cnf([[1, 2], [-1, 3], [-2, -3]], 3)
	_check(sat.sat, "DPLL solves satisfiable 3-var CNF")
	var unsat := LayoutSolver.solve_cnf([[1], [-1, 2], [-2]], 2)
	_check(not unsat.sat, "DPLL detects unsatisfiable CNF")
	var tiny := LayoutSolver.solve_building({"size": Vector2(2.5, 4.0), "stories": 2})
	_check(not tiny.ok, "Solver rejects footprint too small for stairs")


func _test_all_archetypes() -> void:
	var office: FloorPlan = FloorPlan.create_office({"seed": 4})
	_check(office.valid(), "Office archetype is valid")
	_check(office.stories == 3, "Office has 3 stories")
	_check(office.rooms_for_floor(0).size() >= 4, "Office ground floor has multi-room layout (got %d)" % office.rooms_for_floor(0).size())
	_check(office.corridors_for_floor(1).size() == 1, "Office upper floor has corridor spine")
	_check(office.doors_for_floor(1).size() >= 3, "Office upper floor has walkable doorways")
	_check(office.validate_stairs().ok, "Office stairs pass all checks")
	_check(office.validate_windows().ok, "Office windows pass pier/corner/room checks: %s" % [office.validate_windows().errors])

	var hotel: FloorPlan = FloorPlan.create_hotel({"seed": 9})
	_check(hotel.valid(), "Hotel archetype is valid")
	_check(hotel.roof_style == "hip_sea", "Hotel uses hip_sea roof")
	_check(hotel.rooms_for_floor(1).size() >= 5, "Hotel upper floor has corridor + guest rooms")
	_check(hotel.balconies.size() >= 2, "Hotel has upper-floor balconies")
	_check(hotel.validate_stairs().ok, "Hotel stairs pass all checks")
	_check(hotel.validate_windows().ok, "Hotel windows pass pier/corner/room checks: %s" % [hotel.validate_windows().errors])

	var apt: FloorPlan = FloorPlan.create_apartment({"seed": 12})
	_check(apt.valid(), "Apartment archetype is valid")
	_check(apt.rooms_for_floor(1).size() >= 4, "Apartment upper floor has residential units + corridor")
	_check(apt.balconies.size() >= 2, "Apartment has upper-floor balconies")
	_check(apt.validate_stairs().ok, "Apartment stairs pass all checks")
	_check(apt.validate_windows().ok, "Apartment windows pass pier/corner/room checks: %s" % [apt.validate_windows().errors])

	var shophouse: FloorPlan = FloorPlan.create_shophouse({"seed": 7})
	_check(shophouse.valid(), "Shophouse archetype is valid")
	_check(shophouse.veranda_depth >= 1.8, "Shophouse has five-foot-way veranda")
	var st_shop := shophouse.validate_stairs()
	_check(st_shop.ok, "Shophouse stairs pass all checks: %s" % [st_shop.errors])
	_check(shophouse.validate_windows().ok, "Shophouse windows pass pier/corner/room checks: %s" % [shophouse.validate_windows().errors])
	_check(st_shop.min_headroom >= FloorPlan.MIN_HEADROOM, "Headroom >= %.2fm" % FloorPlan.MIN_HEADROOM)

	var narrow: FloorPlan = FloorPlan.from_solver(LayoutSolver.preset_config("shophouse_single", {"seed": 3}))
	_check(narrow.valid() and narrow.stairs.size() == 2 and narrow.validate_stairs().ok, "3-story narrow shophouse is valid")
	_check(narrow.validate_windows().ok, "Narrow shophouse windows pass pier/corner/room checks: %s" % [narrow.validate_windows().errors])

	var civic: FloorPlan = FloorPlan.create_civic({"seed": 11})
	_check(civic.valid() and civic.validate_stairs().ok, "Civic hall is valid")
	_check(civic.validate_windows().ok, "Civic hall windows pass pier/corner/room checks: %s" % [civic.validate_windows().errors])

	var big_civic: FloorPlan = FloorPlan.create_civic({"size": Vector2(28, 20), "stories": 2, "story_height": 3.4})
	_check(big_civic.valid(), "Enlarged 28x20 civic hall @ 3.4m is valid")
	var big_shop: FloorPlan = FloorPlan.create_shophouse({"size": Vector2(22, 20), "stories": 2, "story_height": 3.4})
	_check(big_shop.valid(), "Enlarged 22x20 shophouse @ 3.4m is valid")

	var upper_slabs := office.slab_rects_for_floor(1)
	var openings := office.stair_openings_for_floor(1)
	_check(openings.size() == 1, "Upper floor has 1 stairwell opening")
	for r in upper_slabs:
		_check(not r.intersects(openings[0]), "Upper floor slab does not overlap stairwell opening")


func _test_stair_failure_modes() -> void:
	var bad_headroom: FloorPlan = FloorPlan.create_shophouse({"seed": 5})
	bad_headroom.stairs[0].opening = Rect2(bad_headroom.stairs[0].rect.position, Vector2(0.1, 0.1))
	_check(not bad_headroom.validate_stairs().ok, "validate_stairs catches insufficient headroom")

	var bad_align: FloorPlan = FloorPlan.from_solver(LayoutSolver.preset_config("shophouse_single", {"seed": 2}))
	bad_align.stairs[1].rect = bad_align.stairs[1].rect.grow_individual(0.5, 0, -0.5, 0)
	_check(not bad_align.validate_stairs().ok, "validate_stairs catches multi-floor stair misalignment")

	var bad_landing: FloorPlan = FloorPlan.create_shophouse({"seed": 5})
	var bl: Rect2 = bad_landing.stairs[0].bottom_landing
	bad_landing.add_fixture(Vector3(bl.get_center().x, 0.5, bl.get_center().y), Vector3(0.8, 1.0, 0.8), Color.RED)
	_check(not bad_landing.validate_stairs().ok, "validate_stairs catches fixture blocking bottom landing")

	# Window straddling a partition wall T-junction
	var bad_win: FloorPlan = FloorPlan.create_office({"seed": 4})
	for w in bad_win.interior_walls[1]:
		if w.axis == "z":
			bad_win.exterior_windows.append({"floor": 1, "axis": "x", "line": bad_win.bounds().end.y - 0.11, "at": float(w.line), "width": 1.35, "bottom": 4.35, "top": 5.85})
			break
	_check(not bad_win.validate_windows().ok, "validate_windows catches window intersecting partition pier")


func _test_3d_walkable_stairs_and_shell_batching() -> void:
	var plan: FloorPlan = FloorPlan.create_civic({"size": Vector2(28, 20), "stories": 2, "story_height": 3.4, "seed": 1})
	var building := EnterableBuilding.new()
	building.plan = plan
	root.add_child(building)
	await physics_frame

	# Verify batched Shell (ShellMesh + optional GlassMesh + ShellOccluder)
	var shell := building.get_node("Shell")
	_check(shell.has_node("ShellMesh"), "Exterior Shell uses batched SurfaceTool ShellMesh")
	_check(shell.has_node("ShellOccluder"), "Exterior Shell includes BoxOccluder3D ShellOccluder")
	var mesh_count := 0
	for c in shell.get_children():
		if c is MeshInstance3D:
			mesh_count += 1
	_check(mesh_count <= 2, "Batched Shell has <= 2 MeshInstance3D draw calls (got %d)" % mesh_count)
	_check(building.floor_map.has("floors") and building.floor_map.floors.size() == plan.stories,
		"floor_map exports multi-floor data for world_map")
	_check(building.current_floor(0.5) == 0 and building.current_floor(plan.story_height + 0.5) == 1,
		"current_floor(y) tracks player floor elevation")

	building.update_observer(Vector3.ZERO)
	await physics_frame
	_check(building.is_content_loaded(), "EnterableBuilding loads multi-story FitOut near observer")
	_check(building.contains_player(Vector3(0, 1.0, 1.0)), "contains_player true on ground floor")
	_check(building.contains_player(Vector3(0, plan.story_height + 1.0, 1.0)), "contains_player true on 2nd floor")

	var body := CharacterBody3D.new()
	var col := CollisionShape3D.new()
	var cap := CapsuleShape3D.new()
	cap.radius = 0.32
	cap.height = 1.78
	col.shape = cap
	col.position.y = 0.89
	body.add_child(col)
	root.add_child(body)

	var stair: Dictionary = plan.stairs[0]
	var bl: Rect2 = stair.bottom_landing
	var tl: Rect2 = stair.top_landing
	body.position = Vector3(bl.get_center().x, 0.15, bl.get_center().y)
	for i in 10:
		body.velocity = Vector3(0, -2.0, 0)
		body.move_and_slide()
		await physics_frame
	_check(body.is_on_floor(), "Walker lands on stair bottom landing (y=%.2f)" % body.position.y)

	# Walk up the flight to top_landing, then step off onto Floor 1 slab
	var exit_x := tl.end.x + 1.2 if tl.get_center().x <= 0.0 else tl.position.x - 1.2
	for waypoint in [tl.get_center(), Vector2(exit_x, tl.get_center().y)]:
		for i in 220:
			var pos_xz := Vector2(body.position.x, body.position.z)
			var delta: Vector2 = waypoint - pos_xz
			if delta.length() < 0.18:
				break
			var dir := delta.normalized()
			body.velocity.x = dir.x * 3.2
			body.velocity.z = dir.y * 3.2
			if not body.is_on_floor():
				body.velocity.y -= 9.8 * (1.0 / 60.0)
			else:
				body.velocity.y = -0.1
			body.move_and_slide()
			await physics_frame

	_check(body.is_on_floor(), "Walker stays grounded on Floor 1 slab after exiting stairs")
	_check(absf(body.position.y - plan.story_height) < 0.15,
		"Walker reaches Floor 1 elevation %.2fm (got %.2fm)" % [plan.story_height, body.position.y])
	_check(Vector2(body.position.x, body.position.z).distance_to(Vector2(exit_x, tl.get_center().y)) < 0.45,
		"Walker exits top landing onto Floor 1 slab (got %.2f, %.2f)" % [body.position.x, body.position.z])

	building.queue_free()
	body.queue_free()
	await _step_frames(3)


func _step_frames(n: int) -> void:
	for i in n:
		await physics_frame


func _check(ok: bool, message: String) -> void:
	if not ok:
		_failures += 1
		printerr("FAIL: ", message)
