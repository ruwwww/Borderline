extends SceneTree

const FloorPlan = preload("res://addons/enterable_buildings/floor_plan.gd")
const EnterableBuilding = preload("res://addons/enterable_buildings/enterable_building.gd")

var _failures := 0


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	_test_all_baked_plans()
	for id in ["civic_office", "civic_grocer", "shophouse", "shophouse_single", "office", "hotel", "apartment"]:
		await _test_baked_building_walk_and_stairs(id, id in ["civic_office", "office", "hotel"])
	print("Baked Building checks · %d failures" % _failures)
	quit(int(_failures > 0))


func _test_all_baked_plans() -> void:
	for id in ["civic_office", "civic_grocer", "shophouse", "shophouse_single", "office", "hotel", "apartment"]:
		var dir := "res://assets/buildings/%s" % id
		var plan_path := dir.path_join("%s_plan.json" % id)
		_check(FileAccess.file_exists(plan_path), "Baked plan exists: %s" % plan_path)
		var plan: FloorPlan = FloorPlan.from_plan_json(plan_path)
		_check(plan.valid(), "Baked plan %s passes FloorPlan.valid(): %s" % [id, plan.validate_stairs().errors])
		_check(plan.stories >= 2, "Baked plan %s is multi-story (%d)" % [id, plan.stories])
		_check(not plan.stairs.is_empty(), "Baked plan %s has stair metadata" % id)


func _test_baked_building_walk_and_stairs(building_id: String, test_stair_climb: bool) -> void:
	var dir := "res://assets/buildings/%s" % building_id
	var b := EnterableBuilding.new()
	b.setup_baked(dir, building_id)
	root.add_child(b)
	await physics_frame

	_check(b.has_node("Shell"), "%s has Shell node" % building_id)
	var uses_window_lights := building_id in ["hotel", "apartment"]
	_check(b.get_node("Shell").has_node("ShellOccluder") != uses_window_lights,
		"%s box occluder policy keeps room window lights visible" % building_id)
	_check(not b.is_content_loaded(), "%s FitOut is initially unloaded" % building_id)
	_check(b.floor_map.has("floors") and b.floor_map.floors.size() == b.plan.stories,
		"%s floor_map exports %d floors" % [building_id, b.plan.stories])

	# Load FitOut via observer proximity
	b.update_observer(Vector3.ZERO)
	await physics_frame
	_check(b.is_content_loaded(), "%s FitOut loads near observer" % building_id)
	_verify_baked_atlas_sampling(b, building_id)
	if building_id in ["civic_office", "hotel"]:
		b.set_gi_exposure(0.5)

	var space := b.get_world_3d().direct_space_state
	# Verify stairwell opening has NO slab covering it, and ramp collider exists along the flight
	if not b.plan.stairs.is_empty():
		var st0: Dictionary = b.plan.stairs[0]
		var open_c: Vector2 = st0.opening.get_center()
		var hole_hit := space.intersect_ray(PhysicsRayQueryParameters3D.create(
			Vector3(open_c.x, b.plan.story_height + 0.3, open_c.y),
			Vector3(open_c.x, b.plan.story_height - 0.5, open_c.y), 1))
		_check(hole_hit.is_empty(), "%s Floor 1 stairwell opening has NO slab blocking it (hit=%s)" % [building_id, hole_hit.get("position", Vector3.ZERO)])

	# Verify physics doorway is open (raycast through front entrance passes, raycast through solid wall hits)
	var front_z := b.plan.bounds().end.y
	var door_x := b.plan.entrance_x
	var door_hit := space.intersect_ray(PhysicsRayQueryParameters3D.create(
		Vector3(door_x, 1.2, front_z + 1.2), Vector3(door_x, 1.2, front_z - 1.2), 1))
	_check(door_hit.is_empty(), "%s front entrance doorway is physically open" % building_id)

	var wall_x := door_x + b.plan.entrance_width * 0.5 + 1.2
	if wall_x < b.plan.bounds().end.x - 0.5:
		var wall_hit := space.intersect_ray(PhysicsRayQueryParameters3D.create(
			Vector3(wall_x, 1.2, front_z + 1.2), Vector3(wall_x, 1.2, front_z - 1.2), 1))
		_check(not wall_hit.is_empty(), "%s exterior wall adjacent to entrance has collider" % building_id)

	# Walk real CharacterBody3D (radius=0.32, height=1.78) through front entrance into building
	var body := CharacterBody3D.new()
	var col := CollisionShape3D.new()
	var cap := CapsuleShape3D.new()
	cap.radius = 0.32
	cap.height = 1.78
	col.shape = cap
	col.position.y = 0.89
	body.add_child(col)
	root.add_child(body)

	body.position = Vector3(door_x, 0.15, front_z + 1.8)
	await _settle(body)
	_check(body.is_on_floor(), "%s walker lands outside entrance (y=%.2f)" % [building_id, body.position.y])

	var inside_z := front_z - 2.0
	await _walk_to(body, Vector2(door_x, inside_z), 160)
	_check(b.contains_player(body.position), "%s walker enters through baked doorway (pos=%s)" % [building_id, body.position])

	if test_stair_climb and not b.plan.stairs.is_empty():
		var stair: Dictionary = b.plan.stairs[0]
		var bl: Rect2 = stair.bottom_landing
		var tl: Rect2 = stair.top_landing
		if building_id == "hotel":
			await _walk_to(body, bl.get_center(), 180)
			_check(Vector2(body.position.x, body.position.z).distance_to(bl.get_center()) < 0.2,
				"Hotel walker reaches the stair flight directly from reception")
		else:
			body.position = Vector3(bl.get_center().x, 0.15, bl.get_center().y)
			await _settle(body)
		_check(body.is_on_floor(), "%s walker lands on baked stair bottom landing" % building_id)

		await _walk_to(body, tl.get_center(), 240)
		var exit_x := tl.end.x + 1.2 if tl.get_center().x <= 0.0 else tl.position.x - 1.2
		await _walk_to(body, Vector2(exit_x, tl.get_center().y), 140)
		_check(body.is_on_floor(), "%s walker stays grounded after climbing baked stairs" % building_id)
		_check(absf(body.position.y - b.plan.story_height) < 0.20,
			"%s walker reaches Floor 1 elevation %.2fm (got %.2fm)" % [building_id, b.plan.story_height, body.position.y])
		_check(b.current_floor(body.position.y) == 1, "%s current_floor() reports Floor 1" % building_id)
		if building_id == "hotel":
			await _walk_to(body, Vector2(exit_x, 0.53), 240)
			await _walk_to(body, Vector2(tl.get_center().x, 0.53), 80)
			await _walk_to(body, Vector2(tl.get_center().x, 2.17), 80)
			_check(body.position.z > 1.9 and b.current_floor(body.position.y) == 1,
				"Hotel walker exits the stair hall into the upstairs corridor")

	# Verify unloading beyond unload_radius
	b.update_observer(Vector3(200.0, 0.0, 200.0))
	await physics_frame
	_check(not b.is_content_loaded(), "%s FitOut unloads beyond unload_radius" % building_id)

	b.queue_free()
	body.queue_free()
	for i in 3:
		await physics_frame


func _settle(body: CharacterBody3D) -> void:
	for i in 12:
		body.velocity = Vector3(0, -2.5, 0)
		body.move_and_slide()
		await physics_frame


func _walk_to(body: CharacterBody3D, target_xz: Vector2, max_frames: int) -> void:
	for i in max_frames:
		var pos_xz := Vector2(body.position.x, body.position.z)
		var delta := target_xz - pos_xz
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


func _verify_baked_atlas_sampling(b: EnterableBuilding, building_id: String) -> void:
	var baked_meshes := 0
	var stack: Array[Node] = [b]
	while not stack.is_empty():
		var n: Node = stack.pop_back()
		if n is MeshInstance3D:
			var mi := n as MeshInstance3D
			if mi.mesh != null and (mi.name == "ShellMesh" or mi.name == "FitOutMesh"):
				baked_meshes += 1
				var ao_surfaces := 0
				var gi_surfaces := 0
				for si in mi.mesh.get_surface_count():
					var raw_mat := mi.get_active_material(si)
					var surface := "%s %s surface %d" % [building_id, mi.name, si]
					if raw_mat is StandardMaterial3D:
						var std_mat := raw_mat as StandardMaterial3D
						var is_opaque := std_mat.transparency == BaseMaterial3D.TRANSPARENCY_DISABLED and std_mat.albedo_color.a >= 0.999
						if is_opaque:
							_check(std_mat.emission_texture == null,
								"%s must not remain StandardMaterial3D with emission_texture" % surface)
						continue
					if raw_mat is ShaderMaterial:
						var sh_mat := raw_mat as ShaderMaterial
						var has_ao := bool(sh_mat.get_shader_parameter("has_ao"))
						var has_gi := bool(sh_mat.get_shader_parameter("has_gi"))
						var ao_uv2 := bool(sh_mat.get_shader_parameter("ao_on_uv2"))
						var gi_uv2 := bool(sh_mat.get_shader_parameter("gi_on_uv2"))
						var arrays := mi.mesh.surface_get_arrays(si)
						if has_ao:
							ao_surfaces += 1
							_check(sh_mat.get_shader_parameter("ao_tex") != null and _uses_atlas_uvs(arrays, ao_uv2),
								"%s AO ShaderMaterial samples atlas UVs" % surface)
						if has_gi:
							gi_surfaces += 1
							_check(sh_mat.get_shader_parameter("gi_tex") != null and _uses_atlas_uvs(arrays, gi_uv2),
								"%s GI ShaderMaterial samples atlas UVs" % surface)
				_check(ao_surfaces > 0 and gi_surfaces > 0, "%s %s has UV2 AO and GI ShaderMaterials" % [building_id, mi.name])
		for c in n.get_children():
			stack.append(c)
	_check(baked_meshes == 2, "%s has ShellMesh and FitOutMesh" % building_id)


func _uses_atlas_uvs(arrays: Array, use_uv2: bool) -> bool:
	var channel := Mesh.ARRAY_TEX_UV2 if use_uv2 else Mesh.ARRAY_TEX_UV
	var uvs: Variant = arrays[channel]
	if uvs == null or uvs.is_empty():
		return false
	for uv: Vector2 in uvs:
		if uv.x < -0.001 or uv.x > 1.001 or uv.y < -0.001 or uv.y > 1.001:
			return false
	return true


func _check(ok: bool, message: String) -> void:
	if not ok:
		_failures += 1
		printerr("FAIL: ", message)
