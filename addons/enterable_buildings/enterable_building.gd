extends Node3D
## Enterable multi-story building with batched SurfaceTool exterior Shell (1-2 draw calls),
## BoxOccluder3D occlusion, and proximity-streamed FitOut (interior walls, rooms, stairs, fixtures).

const FloorPlan = preload("floor_plan.gd")
const InteractiveDoor = preload("interactive_door.gd")
const InteriorLighting = preload("interior_lighting.gd")
const BakedGiShader = preload("baked_gi_material.gdshader")

var plan: FloorPlan
var exterior_color := Color("#b8ab95")
var roof_color := Color("#526a68")
var trim_color := Color("#dfd6c3")
var load_radius := 36.0
var unload_radius := 54.0
var shell_cull_distance := 460.0
var baked_shell_path := ""
var baked_fitout_path := ""
var baked_plan_path := ""
var floor_map: Dictionary
var light_state: Dictionary = {}
var interior_lighting: InteriorLighting
var _daylight_factor := 1.0
var _content: Node3D
var _doors: Array[InteractiveDoor] = []
var _unit_box := BoxMesh.new()
var _materials: Dictionary = {}

static var _scene_cache: Dictionary = {}
static var _baked_gi_materials: Dictionary = {}
static var _baked_gi_scale := 1.0


func setup_baked(asset_dir: String, building_id: String) -> void:
	baked_shell_path = asset_dir.path_join("%s_shell.glb" % building_id)
	baked_fitout_path = asset_dir.path_join("%s_fitout.glb" % building_id)
	baked_plan_path = asset_dir.path_join("%s_plan.json" % building_id)
	if plan == null and FileAccess.file_exists(baked_plan_path):
		plan = FloorPlan.from_plan_json(baked_plan_path)


func _ready() -> void:
	if plan == null and not baked_plan_path.is_empty():
		plan = FloorPlan.from_plan_json(baked_plan_path)
	assert(plan != null and plan.valid())
	assert(load_radius > 0.0 and unload_radius > load_radius)
	if not baked_shell_path.is_empty():
		_build_baked_shell()
		if not plan.light_circuits.is_empty():
			interior_lighting = InteriorLighting.new()
			interior_lighting.name = "InteriorLighting"
			add_child(interior_lighting)
			interior_lighting.setup(plan, light_state)
		_build_map()
		return
	var shell := StaticBody3D.new()
	shell.name = "Shell"
	add_child(shell)

	var st_opaque := SurfaceTool.new()
	st_opaque.begin(Mesh.PRIMITIVE_TRIANGLES)
	var st_glass := SurfaceTool.new()
	st_glass.begin(Mesh.PRIMITIVE_TRIANGLES)
	var has_glass := false

	var footprint := plan.bounds()
	var total_h := plan.total_height()
	_emit_slab(shell, st_opaque, footprint, -0.23, 0.0, Color("#a59d8a"), true)

	# Ground floor perimeter with entrance opening
	for rect in plan.perimeter():
		_emit_slab(shell, st_opaque, rect, 0.0, plan.story_height, exterior_color, true)
	var door := plan.entrance()
	_emit_slab(shell, st_opaque, plan.entrance_rect(), FloorPlan.DOOR_HEIGHT, plan.story_height, exterior_color, true)
	_emit_slab(shell, st_opaque, Rect2(door.x - plan.entrance_width * 0.5, footprint.end.y,
		plan.entrance_width, 0.08), 2.52, 2.76, roof_color, false)

	# Upper story shells & hollow exterior tropical cornice bands (never cover interior stairwell openings)
	for f in range(1, plan.stories):
		var y0 := plan.floor_elevation(f)
		var y1 := y0 + plan.story_height
		var outer := footprint.grow(0.06)
		var inner := footprint.grow(-0.02)
		_emit_slab(shell, st_opaque, Rect2(outer.position.x, outer.position.y, outer.size.x, inner.position.y - outer.position.y), y0 - 0.08, y0 + 0.06, trim_color, false)
		_emit_slab(shell, st_opaque, Rect2(outer.position.x, inner.end.y, outer.size.x, outer.end.y - inner.end.y), y0 - 0.08, y0 + 0.06, trim_color, false)
		_emit_slab(shell, st_opaque, Rect2(outer.position.x, inner.position.y, inner.position.x - outer.position.x, inner.size.y), y0 - 0.08, y0 + 0.06, trim_color, false)
		_emit_slab(shell, st_opaque, Rect2(inner.end.x, inner.position.y, outer.end.x - inner.end.x, inner.size.y), y0 - 0.08, y0 + 0.06, trim_color, false)
		for rect in plan.upper_perimeter():
			_emit_slab(shell, st_opaque, rect, y0, y1, exterior_color, true)

	# Exterior window frames & glass panes
	for win in plan.exterior_windows:
		var wx: float = float(win.at)
		var ww: float = float(win.width)
		var wz: float = float(win.line)
		var wb: float = float(win.bottom)
		var wt: float = float(win.top)
		var frame_r := Rect2(wx - ww * 0.5, wz - 0.13, ww, 0.26)
		_emit_slab(shell, st_opaque, frame_r, wb - 0.06, wb, trim_color, false)
		_emit_slab(shell, st_opaque, frame_r, wt, wt + 0.06, trim_color, false)
		_emit_box_geom(st_glass, Vector3(wx, (wb + wt) * 0.5, wz), Vector3(ww - 0.08, wt - wb, 0.04), Color(0.58, 0.76, 0.80, 0.45))
		has_glass = true

	# Upper-floor balconies (apartment / hotel)
	for bal in plan.balconies:
		var by := plan.floor_elevation(int(bal.floor))
		var br: Rect2 = bal.rect
		var rh: float = float(bal.get("railing_height", 1.0))
		_emit_slab(shell, st_opaque, br, by - 0.14, by, trim_color, false)
		_emit_slab(shell, st_opaque, Rect2(br.position.x, br.end.y - 0.08, br.size.x, 0.08), by, by + rh, roof_color, false)

	# Cambodia x Thailand covered five-foot-way veranda / arcade porch
	if plan.veranda_depth > 0.0:
		var v_rect := Rect2(footprint.position.x, footprint.end.y, footprint.size.x, plan.veranda_depth)
		_emit_slab(shell, st_opaque, v_rect, -0.23, -0.02, Color("#9c9482"), true)
		var canopy_y := minf(plan.story_height - 0.12, 3.05)
		_emit_slab(shell, st_opaque, v_rect.grow_individual(0.18, 0.0, 0.18, 0.18), canopy_y, canopy_y + 0.16, roof_color, false)
		var col_count := maxi(2, int(round(footprint.size.x / 4.2)) + 1)
		for ci in col_count:
			var cx := lerpf(footprint.position.x + 0.16, footprint.end.x - 0.16, float(ci) / float(col_count - 1))
			if absf(cx - door.x) < plan.entrance_width * 0.5 + 0.35:
				continue
			var col_rect := Rect2(cx - 0.13, footprint.end.y + plan.veranda_depth - 0.26, 0.26, 0.26)
			_emit_slab(shell, st_opaque, col_rect, -0.02, canopy_y, trim_color, true)

	# Roof mesh (flat parapet or Cambodia x Thailand pitched overhang roof)
	_emit_roof(shell, st_opaque, footprint, total_h)

	# Commit batched ShellMesh (1 draw call for all opaque shell geometry!)
	var shell_mesh := MeshInstance3D.new()
	shell_mesh.name = "ShellMesh"
	shell_mesh.mesh = st_opaque.commit()
	shell_mesh.material_override = _material(Color.WHITE, true)
	shell_mesh.visibility_range_end = shell_cull_distance
	shell_mesh.visibility_range_end_margin = 20.0
	shell.add_child(shell_mesh)

	if has_glass:
		var glass_mesh := MeshInstance3D.new()
		glass_mesh.name = "GlassMesh"
		glass_mesh.mesh = st_glass.commit()
		glass_mesh.material_override = _glass_material()
		glass_mesh.visibility_range_end = minf(shell_cull_distance, 180.0)
		glass_mesh.visibility_range_end_margin = 12.0
		shell.add_child(glass_mesh)

	# Hardware/software occlusion culling via BoxOccluder3D
	var occ := OccluderInstance3D.new()
	occ.name = "ShellOccluder"
	var box_occ := BoxOccluder3D.new()
	box_occ.size = Vector3(maxf(1.0, footprint.size.x - 0.4), maxf(1.5, total_h - 0.3), maxf(1.0, footprint.size.y - 0.4))
	occ.occluder = box_occ
	occ.position = Vector3(footprint.get_center().x, total_h * 0.5, footprint.get_center().y)
	shell.add_child(occ)

	var sign_node := Label3D.new()
	sign_node.text = plan.label
	sign_node.font_size = 48
	sign_node.pixel_size = minf(0.004, 2.2 / maxf(1.0, float(plan.label.length()) * 27.0))
	sign_node.visibility_range_end = 48.0
	sign_node.visibility_range_end_margin = 4.0
	sign_node.position = Vector3(door.x, 2.64, footprint.end.y + 0.086)
	shell.add_child(sign_node)
	_build_map()


func _emit_roof(shell: StaticBody3D, st: SurfaceTool, footprint: Rect2, total_h: float) -> void:
	_emit_slab(shell, st, footprint, total_h, total_h + 0.18, roof_color, true)
	if plan.roof_style == "gable_sea" or plan.roof_style == "hip_sea":
		var eave := 0.55
		var over := footprint.grow(eave)
		var tiers := 4
		var peak := 1.15
		for t in tiers:
			var inset := float(t) / float(tiers) * (minf(over.size.x, over.size.y) * 0.38)
			var tier_rect := over.grow(-inset)
			if tier_rect.size.x > 0.2 and tier_rect.size.y > 0.2:
				var y0 := total_h + 0.18 + float(t) * (peak / float(tiers))
				var y1 := y0 + (peak / float(tiers)) + 0.04
				_emit_slab(shell, st, tier_rect, y0, y1, roof_color, false)


func contains_player(world_position: Vector3) -> bool:
	var point := to_local(world_position)
	return (point.y >= -0.06 and point.y < plan.total_height()
		and plan.bounds().grow(-FloorPlan.WALL).has_point(Vector2(point.x, point.z)))


func current_floor(world_y: float) -> int:
	return plan.floor_for_height(world_y - global_position.y)


func is_content_loaded() -> bool:
	return _content != null


func update_observer(world_position: Vector3) -> void:
	var point := to_local(world_position)
	var at := Vector2(point.x, point.z)
	var box := plan.bounds()
	var nearest := at.clamp(box.position, box.end)
	var vertical := point.y - clampf(point.y, 0.0, plan.total_height())
	var distance_squared := at.distance_squared_to(nearest) + vertical * vertical
	if _content == null and distance_squared <= load_radius * load_radius:
		_load_content()
	elif _content != null and distance_squared > unload_radius * unload_radius:
		if interior_lighting:
			interior_lighting.detach_fitout()
		remove_child(_content)
		_content.queue_free()
		_content = null
		_doors.clear()
	if interior_lighting:
		interior_lighting.update_observer(world_position)


func find_nearest_door(world_pos: Vector3, max_dist: float = 2.4) -> InteractiveDoor:
	if _content == null or _doors.is_empty():
		return null
	var best: InteractiveDoor = null
	var best_d2 := max_dist * max_dist
	for door in _doors:
		if not is_instance_valid(door):
			continue
		var ip := door.interaction_point()
		if absf(ip.y - (world_pos.y + 1.0)) > 1.8:
			continue
		var d2 := Vector2(ip.x - world_pos.x, ip.z - world_pos.z).length_squared()
		if d2 <= best_d2:
			best_d2 = d2
			best = door
	return best


func _load_content() -> void:
	if not baked_fitout_path.is_empty():
		var fit_scene := _load_glb_scene(baked_fitout_path)
		if fit_scene != null:
			var inst := fit_scene.instantiate()
			_tune_baked_gi_materials(inst)
			_content = inst if inst is Node3D else Node3D.new()
			if not (inst is Node3D):
				_content.add_child(inst)
			_content.name = "FitOut"
			if not interior_lighting:
				for f in plan.stories:
					var y1 := plan.floor_elevation(f) + plan.story_height
					var rooms_f := plan.rooms_for_floor(f)
					for ri in mini(3, rooms_f.size()):
						var rc: Vector2 = rooms_f[ri].rect.get_center()
						var light := OmniLight3D.new()
						light.position = Vector3(rc.x, y1 - 0.27, rc.y)
						light.omni_range = clampf(maxf(rooms_f[ri].rect.size.x, rooms_f[ri].rect.size.y) * 0.9, 5.0, 12.0)
						light.light_color = Color("#fff2d7")
						light.light_energy = 0.60
						_content.add_child(light)
			_spawn_interactive_doors()
			add_child(_content)
			if interior_lighting:
				interior_lighting.attach_fitout(_content, _doors)
				_apply_gi_exposure_recursive(_content, lerpf(0.04, 1.0, _daylight_factor))
			return
	var body := StaticBody3D.new()
	_content = body
	_content.name = "FitOut"
	var st_fit := SurfaceTool.new()
	st_fit.begin(Mesh.PRIMITIVE_TRIANGLES)

	for f in plan.stories:
		var y0 := plan.floor_elevation(f)
		var y1 := y0 + plan.story_height
		if f > 0:
			for slab_rect in plan.slab_rects_for_floor(f):
				_emit_slab(body, st_fit, slab_rect, y0 - FloorPlan.SLAB_THICKNESS, y0, Color("#b5ad98"), true)
		for rect in plan.walls_for_floor(f):
			_emit_slab(body, st_fit, rect, y0, y1, Color("#c2baa6"), true)
		for door in plan.doors_for_floor(f):
			if door.get("kind", "door") != "entry":
				_emit_slab(body, st_fit, door.rect, y0 + FloorPlan.DOOR_HEIGHT, y1, Color("#c2baa6"), true)
		_fit_floor_lights_and_fixtures(f)

	for stair in plan.stairs:
		_emit_stair_flight(body, st_fit, stair)

	var fit_mesh := MeshInstance3D.new()
	fit_mesh.name = "FitOutMesh"
	fit_mesh.mesh = st_fit.commit()
	fit_mesh.material_override = _material(Color.WHITE, true)
	_content.add_child(fit_mesh)
	_spawn_interactive_doors()
	add_child(_content)


func _spawn_interactive_doors() -> void:
	_doors.clear()
	if _content == null or plan == null:
		return
	for f in plan.stories:
		var y0 := plan.floor_elevation(f)
		for d in plan.doors_for_floor(f):
			if d.get("mechanic") == "arch":
				continue
			var door := InteractiveDoor.new()
			var d_at := float(d.get("at", 0.0))
			var d_line := float(d.get("line", 0.0))
			var d_axis := str(d.get("axis", "x"))
			door.position = Vector3(d_at, y0, d_line) if d_axis == "x" else Vector3(d_line, y0, d_at)
			door.name = str(d.get("id", "Door_%d_%d" % [f, _doors.size()]))
			door.setup(d)
			_content.add_child(door)
			_doors.append(door)


func _build_baked_shell() -> void:
	var shell := Node3D.new()
	shell.name = "Shell"
	add_child(shell)
	var scene := _load_glb_scene(baked_shell_path)
	if scene != null:
		var inst := scene.instantiate()
		_tune_baked_gi_materials(inst)
		_apply_cull_recursive(inst, shell_cull_distance)
		shell.add_child(inst)
	var footprint := plan.bounds()
	var total_h := plan.total_height()
	if plan.light_circuits.is_empty():
		var occ := OccluderInstance3D.new()
		occ.name = "ShellOccluder"
		var box_occ := BoxOccluder3D.new()
		box_occ.size = Vector3(maxf(1.0, footprint.size.x - 0.4), maxf(1.5, total_h - 0.3), maxf(1.0, footprint.size.y - 0.4))
		occ.occluder = box_occ
		occ.position = Vector3(footprint.get_center().x, total_h * 0.5, footprint.get_center().y)
		shell.add_child(occ)
	var door := plan.entrance()
	var sign_node := Label3D.new()
	sign_node.text = plan.label
	sign_node.font_size = 48
	sign_node.pixel_size = minf(0.004, 2.2 / maxf(1.0, float(plan.label.length()) * 27.0))
	sign_node.visibility_range_end = 48.0
	sign_node.visibility_range_end_margin = 4.0
	var sign_y := 2.64
	for opening in plan.doors_for_floor(0):
		if opening.get("mechanic") == "double_hinged" and opening.get("kind") == "entry":
			sign_y = float(opening.height) + 0.26
	sign_node.position = Vector3(door.x, sign_y, footprint.end.y + 0.096)
	shell.add_child(sign_node)


func _apply_cull_recursive(node: Node, cull_dist: float) -> void:
	if node is MeshInstance3D:
		var mi := node as MeshInstance3D
		mi.visibility_range_end = cull_dist
		mi.visibility_range_end_margin = 20.0
	for child in node.get_children():
		_apply_cull_recursive(child, cull_dist)


static func _load_glb_scene(path: String) -> PackedScene:
	if _scene_cache.has(path):
		return _scene_cache[path]
	if ResourceLoader.exists(path):
		var res := ResourceLoader.load(path)
		if res is PackedScene:
			_scene_cache[path] = res
			return res
	var abs_path := ProjectSettings.globalize_path(path)
	if FileAccess.file_exists(abs_path):
		var doc := GLTFDocument.new()
		var state := GLTFState.new()
		if doc.append_from_file(abs_path, state) == OK:
			var root_node := doc.generate_scene(state)
			if root_node != null:
				_convert_gltf_colliders(root_node, root_node)
				var packed := PackedScene.new()
				packed.pack(root_node)
				root_node.free()
				_scene_cache[path] = packed
				return packed
	push_error("EnterableBuilding: failed to load baked GLB %s" % path)
	return null


static func _tune_baked_gi_materials(node: Node) -> void:
	if node is MeshInstance3D:
		var mi := node as MeshInstance3D
		if mi.mesh != null and not mi.name.contains("Glass"):
			for si in mi.mesh.get_surface_count():
				var mat := mi.mesh.surface_get_material(si)
				if mat is StandardMaterial3D:
					var sm := mat as StandardMaterial3D
					if sm.transparency != BaseMaterial3D.TRANSPARENCY_DISABLED or sm.albedo_color.a < 0.999:
						continue
					# Solid-color light_fixture keeps its own emissive StandardMaterial3D.
					if sm.emission_enabled and sm.emission_texture == null:
						continue
					var has_ao := sm.ao_texture != null
					var has_gi := sm.emission_texture != null
					if not has_ao and not has_gi:
						continue
					var shader_mat := ShaderMaterial.new()
					shader_mat.shader = BakedGiShader
					shader_mat.set_shader_parameter("albedo_color", sm.albedo_color)
					shader_mat.set_shader_parameter("roughness_val", sm.roughness)
					shader_mat.set_shader_parameter("metallic_val", sm.metallic)
					shader_mat.set_shader_parameter("ao_light_affect", 0.62)
					shader_mat.set_shader_parameter("has_ao", has_ao)
					shader_mat.set_shader_parameter("ao_on_uv2", sm.ao_on_uv2)
					if has_ao:
						shader_mat.set_shader_parameter("ao_tex", sm.ao_texture)
					shader_mat.set_shader_parameter("has_gi", has_gi)
					shader_mat.set_shader_parameter("gi_on_uv2", sm.emission_on_uv2)
					var base_exposure := 0.0
					if has_gi:
						shader_mat.set_shader_parameter("gi_tex", sm.emission_texture)
						var em_peak := maxf(sm.emission.r, maxf(sm.emission.g, sm.emission.b))
						base_exposure = em_peak * sm.emission_energy_multiplier if em_peak > 0.001 else sm.emission_energy_multiplier
						if base_exposure <= 0.001:
							base_exposure = 0.42
					shader_mat.set_shader_parameter("gi_exposure", base_exposure * _baked_gi_scale)
					shader_mat.set_meta(&"base_gi_exposure", base_exposure)
					_baked_gi_materials[shader_mat] = base_exposure
					mi.mesh.surface_set_material(si, shader_mat)
	for child in node.get_children():
		_tune_baked_gi_materials(child)


static func set_shared_baked_gi_scale(scale: float) -> void:
	if is_equal_approx(scale, _baked_gi_scale):
		return
	_baked_gi_scale = scale
	# Kit instances share their GLB surface materials, including streamed fit-outs.
	for material_key in _baked_gi_materials:
		if material_key is ShaderMaterial:
			var shader_mat := material_key as ShaderMaterial
			shader_mat.set_shader_parameter("gi_exposure", float(_baked_gi_materials[material_key]) * scale)


func set_gi_exposure(daylight_factor: float) -> void:
	_daylight_factor = daylight_factor
	var scale := clampf(lerpf(0.75, 1.0, daylight_factor), 0.4, 1.25)
	if interior_lighting:
		interior_lighting.set_daylight(daylight_factor)
		scale = lerpf(0.04, 1.0, daylight_factor)
	_apply_gi_exposure_recursive(self, scale)


func _apply_gi_exposure_recursive(node: Node, scale: float) -> void:
	if node is MeshInstance3D:
		var mi := node as MeshInstance3D
		if mi.mesh != null:
			for si in mi.mesh.get_surface_count():
				var mat := mi.mesh.surface_get_material(si)
				if mat is ShaderMaterial and mat.has_meta(&"base_gi_exposure"):
					var shader_mat := mat as ShaderMaterial
					shader_mat.set_shader_parameter("gi_exposure", float(shader_mat.get_meta(&"base_gi_exposure")) * scale)
				elif mat is StandardMaterial3D and mat.has_meta(&"base_emission_energy"):
					var sm := mat as StandardMaterial3D
					sm.emission_energy_multiplier = float(sm.get_meta(&"base_emission_energy")) * scale
	for child in node.get_children():
		_apply_gi_exposure_recursive(child, scale)


static func _convert_gltf_colliders(node: Node, owner_root: Node) -> void:
	var children := node.get_children()
	for child in children:
		if child is MeshInstance3D and (child.name.ends_with("-colonly") or child.name.ends_with("-convcolonly")):
			var mi := child as MeshInstance3D
			if mi.mesh != null:
				var body := StaticBody3D.new()
				body.name = mi.name
				body.transform = mi.transform
				var col := CollisionShape3D.new()
				col.name = mi.name + "_Shape"
				col.shape = mi.mesh.create_convex_shape() if mi.name.ends_with("-convcolonly") else mi.mesh.create_trimesh_shape()
				body.add_child(col)
				node.add_child(body)
				body.owner = owner_root
				col.owner = owner_root
			node.remove_child(mi)
			mi.free()
		else:
			_convert_gltf_colliders(child, owner_root)


func _emit_stair_flight(body: StaticBody3D, st: SurfaceTool, stair: Dictionary) -> void:
	var from_y := plan.floor_elevation(int(stair.from_floor))
	var to_y := plan.floor_elevation(int(stair.to_floor))
	var s_rect: Rect2 = stair.rect
	var bottom_l: Rect2 = stair.bottom_landing
	var top_l: Rect2 = stair.top_landing
	var steps: int = int(stair.step_count)
	var riser: float = float(stair.riser)
	var tread: float = float(stair.tread)
	var dir: Vector2 = stair.get("direction", Vector2(0, -1))
	var step_color := Color("#9ea69c")
	var rail_color := Color("#4e5f5a")

	_emit_slab(body, st, bottom_l, from_y - 0.04, from_y + 0.01, step_color, true)
	_emit_slab(body, st, top_l, to_y - FloorPlan.SLAB_THICKNESS, to_y, step_color, true)

	var flight_start_z := bottom_l.position.y if dir.y < 0.0 else bottom_l.end.y
	for i in steps:
		var step_z := flight_start_z + dir.y * (float(i) + 0.5) * tread
		var step_rect := Rect2(s_rect.position.x + 0.06, step_z - tread * 0.5, s_rect.size.x - 0.12, tread + 0.02)
		var step_top := from_y + float(i + 1) * riser
		_emit_slab(body, st, step_rect, step_top - riser, step_top, step_color, false)

	var run_len := float(steps) * tread
	var rise_len := to_y - from_y
	var slope_len := sqrt(run_len * run_len + rise_len * rise_len)
	var angle := atan2(rise_len, run_len)
	var rot_x := angle if dir.y < 0.0 else -angle
	var mid_z := flight_start_z + dir.y * (run_len * 0.5)
	var mid_y := (from_y + to_y) * 0.5

	# Smooth sloped collision ramp whose top surface sits flush with the step noses
	var ramp_thick := 0.14
	var half_t := ramp_thick * 0.5
	var ramp_shape := BoxShape3D.new()
	ramp_shape.size = Vector3(s_rect.size.x - 0.08, ramp_thick, slope_len)
	var ramp_node := CollisionShape3D.new()
	ramp_node.shape = ramp_shape
	var z_off := -half_t * sin(angle) if dir.y < 0.0 else half_t * sin(angle)
	ramp_node.position = Vector3(s_rect.get_center().x, mid_y - half_t * cos(angle), mid_z + z_off)
	ramp_node.rotation.x = rot_x
	body.add_child(ramp_node)

	# Sloped side stringers + handrails + slim vertical posts along the flight only
	for sx in [s_rect.position.x + 0.03, s_rect.end.x - 0.03]:
		# Stringer beam beneath step edges
		_emit_sloped_box(st, Vector3(sx, mid_y - 0.08, mid_z), Vector3(0.05, 0.14, slope_len), rot_x, rail_color)
		# Sloped handrail 0.88m above the step noses
		_emit_sloped_box(st, Vector3(sx, mid_y + 0.88, mid_z), Vector3(0.05, 0.05, slope_len), rot_x, rail_color)
		# Slim vertical posts along the flight
		for pi in [0, int(steps / 2), steps]:
			var pz := flight_start_z + dir.y * float(pi) * tread
			var py := from_y + float(pi) * riser
			_emit_box_geom(st, Vector3(sx, py + 0.44, pz), Vector3(0.04, 0.88, 0.04), rail_color)


func _fit_floor_lights_and_fixtures(floor_index: int) -> void:
	var y0 := plan.floor_elevation(floor_index)
	var y1 := y0 + plan.story_height
	var furnishings: Array[Dictionary] = []
	for fixture in plan.fixtures:
		var center: Vector3 = fixture.center
		if center.y >= y0 - 0.05 and center.y < y1:
			furnishings.append(fixture)
	var rooms_f := plan.rooms_for_floor(floor_index)
	var light_count := 0
	for room in rooms_f:
		var rc: Vector2 = room.rect.get_center()
		furnishings.append({"center": Vector3(rc.x, y1 - 0.04, rc.y),
			"size": Vector3(minf(1.25, room.rect.size.x * 0.45), 0.06, 0.22), "color": Color("#f6efd0"), "fixture": false})
		if light_count < 3:
			var light := OmniLight3D.new()
			light.position = Vector3(rc.x, y1 - 0.27, rc.y)
			light.omni_range = clampf(maxf(room.rect.size.x, room.rect.size.y) * 0.9, 5.0, 12.0)
			light.light_color = Color("#fff2d7")
			light.light_energy = 0.60
			_content.add_child(light)
			light_count += 1
	if furnishings.is_empty():
		return
	var batch := MultiMesh.new()
	batch.transform_format = MultiMesh.TRANSFORM_3D
	batch.use_colors = true
	batch.mesh = _unit_box
	batch.instance_count = furnishings.size()
	for i in furnishings.size():
		var piece := furnishings[i]
		batch.set_instance_transform(i, Transform3D(Basis.from_scale(piece.size), piece.center))
		batch.set_instance_color(i, piece.color)
		if piece.get("fixture", true):
			_add_shape(_content, piece.center, piece.size)
	var model := MultiMeshInstance3D.new()
	model.multimesh = batch
	model.material_override = _material(Color.WHITE, true)
	_content.add_child(model)


func _build_map() -> void:
	var floors_data: Array[Dictionary] = []
	for f in plan.stories:
		var f_rooms := plan.rooms_for_floor(f)
		var f_corridors := plan.corridors_for_floor(f)
		var f_doors := plan.doors_for_floor(f)
		var f_stairs: Array[Dictionary] = []
		for s in plan.stairs:
			if int(s.from_floor) == f or int(s.to_floor) == f:
				f_stairs.append(s)
		var f_areas := _build_floor_areas(f, f_rooms, f_doors, f_stairs)
		floors_data.append({
			"floor": f,
			"elevation": plan.floor_elevation(f),
			"rooms": f_rooms,
			"corridors": f_corridors,
			"doors": f_doors,
			"stairs": f_stairs,
			"areas": f_areas,
		})

	var ground_rooms: Array[Dictionary] = floors_data[0].rooms
	var ground_areas: Array[Dictionary] = floors_data[0].areas
	floor_map = {
		"bounds": plan.bounds(),
		"areas": ground_areas,
		"rooms": ground_rooms,
		"corridors": floors_data[0].corridors,
		"doors": floors_data[0].doors,
		"exit": plan.entrance(),
		"stories": plan.stories,
		"story_height": plan.story_height,
		"stairs": plan.stairs,
		"floors": floors_data,
	}


func _build_floor_areas(floor_index: int, f_rooms: Array[Dictionary], f_doors: Array[Dictionary], f_stairs: Array[Dictionary]) -> Array[Dictionary]:
	var areas: Array[Dictionary] = []
	for room in f_rooms:
		areas.append({"kind": "room", "role": room.get("role", "room"), "polygon": _polygon(room.rect)})
	for d in f_doors:
		areas.append({"kind": "room", "polygon": _polygon(d.rect)})
	var walls := plan.perimeter() if floor_index == 0 else plan.upper_perimeter()
	walls.append_array(plan.walls_for_floor(floor_index))
	for rect in walls:
		areas.append({"kind": "wall", "polygon": _polygon(rect)})
	var y0 := plan.floor_elevation(floor_index)
	var y1 := y0 + plan.story_height
	for fixture in plan.fixtures:
		if fixture.center.y >= y0 - 0.05 and fixture.center.y < y1:
			areas.append({"kind": "fixture", "polygon": _polygon(FloorPlan.fixture_footprint(fixture))})
	for s in f_stairs:
		areas.append({"kind": "stair", "polygon": _polygon(s.rect)})
	return areas


func _polygon(rect: Rect2) -> PackedVector2Array:
	return PackedVector2Array([rect.position, Vector2(rect.end.x, rect.position.y),
		rect.end, Vector2(rect.position.x, rect.end.y)])


func _emit_slab(body: StaticBody3D, st: SurfaceTool, rect: Rect2, bottom: float, top: float, color: Color, collides := true) -> void:
	if rect.size.x <= 0.001 or rect.size.y <= 0.001 or top <= bottom + 0.001:
		return
	var at := rect.get_center()
	var center := Vector3(at.x, (bottom + top) * 0.5, at.y)
	var dimensions := Vector3(rect.size.x, top - bottom, rect.size.y)
	_emit_box_geom(st, center, dimensions, color)
	if collides:
		_add_shape(body, center, dimensions)


func _emit_box_geom(st: SurfaceTool, center: Vector3, dimensions: Vector3, color: Color) -> void:
	_emit_sloped_box(st, center, dimensions, 0.0, color)


func _emit_sloped_box(st: SurfaceTool, center: Vector3, dimensions: Vector3, rot_x: float, color: Color) -> void:
	var h := dimensions * 0.5
	var basis := Basis(Vector3.RIGHT, rot_x)
	var p := [
		center + basis * Vector3(-h.x, -h.y, -h.z), center + basis * Vector3(h.x, -h.y, -h.z),
		center + basis * Vector3(h.x, -h.y, h.z), center + basis * Vector3(-h.x, -h.y, h.z),
		center + basis * Vector3(-h.x, h.y, -h.z), center + basis * Vector3(h.x, h.y, -h.z),
		center + basis * Vector3(h.x, h.y, h.z), center + basis * Vector3(-h.x, h.y, h.z),
	]
	var faces := [
		[4, 5, 6, 7, Vector3.UP],
		[3, 2, 1, 0, Vector3.DOWN],
		[7, 6, 2, 3, Vector3.BACK],
		[5, 4, 0, 1, Vector3.FORWARD],
		[4, 7, 3, 0, Vector3.LEFT],
		[6, 5, 1, 2, Vector3.RIGHT],
	]
	st.set_color(color)
	for f in faces:
		st.set_normal(basis * f[4])
		st.add_vertex(p[f[0]])
		st.add_vertex(p[f[1]])
		st.add_vertex(p[f[2]])
		st.add_vertex(p[f[0]])
		st.add_vertex(p[f[2]])
		st.add_vertex(p[f[3]])


func _add_shape(body: StaticBody3D, center: Vector3, dimensions: Vector3) -> void:
	var box := BoxShape3D.new()
	box.size = dimensions
	var shape_node := CollisionShape3D.new()
	shape_node.position = center
	shape_node.shape = box
	body.add_child(shape_node)


func _material(color: Color, instanced: bool) -> StandardMaterial3D:
	var key := Vector2i(color.to_rgba32(), int(instanced))
	if not _materials.has(key):
		var material := StandardMaterial3D.new()
		material.albedo_color = color
		material.roughness = 0.9
		material.vertex_color_use_as_albedo = instanced
		_materials[key] = material
	return _materials[key]


func _glass_material() -> StandardMaterial3D:
	var key := Vector2i(0x5599aa77, 2)
	if not _materials.has(key):
		var material := StandardMaterial3D.new()
		material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		material.roughness = 0.15
		material.metallic = 0.1
		material.vertex_color_use_as_albedo = true
		_materials[key] = material
	return _materials[key]
