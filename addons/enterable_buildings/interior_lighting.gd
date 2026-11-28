extends Node3D
## Building Forge circuits and a window-only representation for streamed fit-outs.

signal circuit_changed(id: String, enabled: bool)

const WINDOW_DISTANCE := 180.0
const LIGHT_DISTANCE_SQUARED := 144.0
const MAX_LOCAL_LIGHTS := 7

var _circuits: Dictionary = {}
var _room_circuits: Dictionary = {}
var _state: Dictionary
var _window_meshes: Dictionary = {}
var _window_material := StandardMaterial3D.new()
var _lamp_window_material := StandardMaterial3D.new()
var _emitters: Array[Dictionary] = []
var _fixture_materials: Dictionary = {}
var _fitout: Node3D
var _observer := Vector3.INF


func setup(plan: RefCounted, state: Dictionary) -> void:
	_state = state
	for circuit: Dictionary in plan.light_circuits:
		_circuits[circuit.id] = circuit
		if not _room_circuits.has(circuit.room_id):
			_room_circuits[circuit.room_id] = []
		_room_circuits[circuit.room_id].append(circuit.id)
	for material in [_window_material, _lamp_window_material]:
		material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	set_daylight(1.0)

	var batches: Dictionary = {}
	for win: Dictionary in plan.exterior_windows:
		var room_id: String = win.get("room_id", "")
		if not _room_circuits.has(room_id):
			continue
		var face: String = win.facade
		var yaw: float = {"front": 0.0, "back": PI, "left": -PI * 0.5, "right": PI * 0.5}.get(face, 0.0)
		var x_axis: bool = win.axis == "x"
		var y: float = (win.bottom + win.top) * 0.5
		var line: float = win.line
		var at: float = win.at
		var width: float = win.width - 0.12
		var height: float = win.top - win.bottom - 0.045
		if width <= 0.0 or height <= 0.0:
			continue
		var orient := Basis(Vector3.UP, yaw)
		var pos := Vector3(at, y, line) if x_axis else Vector3(line, y, at)
		pos += orient.z * 0.022
		var quad := QuadMesh.new()
		quad.size = Vector2(width, height)
		if not batches.has(room_id):
			var batch := SurfaceTool.new()
			batch.begin(Mesh.PRIMITIVE_TRIANGLES)
			batches[room_id] = batch
		var tool: SurfaceTool = batches[room_id]
		tool.append_from(quad, 0, Transform3D(orient, pos))
	for room_id: String in batches:
		var panel := MeshInstance3D.new()
		panel.mesh = batches[room_id].commit()
		panel.material_override = _window_material
		panel.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		panel.visibility_range_end = WINDOW_DISTANCE
		panel.visibility_range_end_margin = 8.0
		_window_meshes[room_id] = panel
		add_child(panel)
		_update_window(room_id)


func set_daylight(amount: float) -> void:
	var daylight := clampf(amount, 0.0, 1.0)
	_window_material.albedo_color = Color(1.0, 0.72, 0.40, lerpf(0.80, 0.13, daylight))
	_lamp_window_material.albedo_color = Color(0.94, 0.58, 0.29, lerpf(0.28, 0.06, daylight))


func attach_fitout(parent: Node3D) -> void:
	_fitout = parent
	for circuit: Dictionary in _circuits.values():
		var diffuser := StandardMaterial3D.new()
		diffuser.roughness = 0.76
		diffuser.albedo_color = Color("#d8c9aa")
		diffuser.emission = Color("#ffd698")
		_fixture_materials[circuit.id] = diffuser
		var ceiling: bool = circuit.kind == "ceiling"
		var corridor: bool = circuit.get("room_role", "") == "corridor" or circuit.emitters.size() > 1
		var directional: bool = ceiling and corridor and circuit.get("distribution") != "diffuse"
		for origin: Vector3 in circuit.emitters:
			var light: Light3D
			if directional:
				var spot := SpotLight3D.new()
				spot.rotation_degrees.x = -90.0
				spot.spot_range = circuit.range
				spot.spot_angle = 57.0
				spot.spot_attenuation = 0.7
				light = spot
			else:
				var omni := OmniLight3D.new()
				omni.omni_range = circuit.range
				omni.omni_attenuation = 1.15 if ceiling else 1.5
				light = omni
			light.position = origin
			light.light_energy = circuit.energy * (0.63 if ceiling and not corridor else 1.0)
			light.light_color = Color("#ffe3b4") if ceiling else Color("#ffd194")
			light.light_bake_mode = Light3D.BAKE_DISABLED
			light.shadow_enabled = true
			light.shadow_bias = 0.09
			light.shadow_normal_bias = 0.75
			light.shadow_blur = 1.5
			light.visible = false
			parent.add_child(light)
			_emitters.append({"id": circuit.id, "light": light, "pos": origin})
			var body := MeshInstance3D.new()
			if ceiling:
				var lens := BoxMesh.new()
				lens.size = Vector3(0.45, 0.021, 0.23)
				body.mesh = lens
				body.position = origin + Vector3.UP * 0.152
			else:
				var shade := CylinderMesh.new()
				shade.bottom_radius = 0.093
				shade.top_radius = 0.069
				shade.height = 0.16
				shade.radial_segments = 12
				body.mesh = shade
				body.position = circuit.control - Vector3.UP * 0.018
			body.material_override = diffuser
			body.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			parent.add_child(body)
		if ceiling:
			var switch := MeshInstance3D.new()
			var rocker := BoxMesh.new()
			var normal: Vector3 = circuit.control_normal
			rocker.size = Vector3(0.012, 0.041, 0.029) if normal.x != 0.0 else Vector3(0.029, 0.041, 0.012)
			switch.mesh = rocker
			switch.position = circuit.control + normal * 0.015
			switch.material_override = diffuser
			parent.add_child(switch)
		_update_diffuser(circuit.id)
	update_observer(_observer, true)


func detach_fitout() -> void:
	_fitout = null
	_emitters.clear()
	_fixture_materials.clear()


func update_observer(world_position: Vector3, force := false) -> void:
	if not force and _observer.is_finite() and _observer.distance_squared_to(world_position) < 0.20:
		return
	_observer = world_position
	if _fitout == null or not world_position.is_finite():
		return
	var local := to_local(world_position)
	var active: Array[Dictionary] = []
	for emitter in _emitters:
		var pos: Vector3 = emitter.pos
		var d2 := pos.distance_squared_to(local)
		if d2 <= LIGHT_DISTANCE_SQUARED and absf(pos.y - local.y) <= 3.25 and is_on(emitter.id):
			active.append({"light": emitter.light, "d2": d2})
	active.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a.d2 < b.d2)
	var visible_lights: Dictionary = {}
	for i in mini(active.size(), MAX_LOCAL_LIGHTS):
		visible_lights[active[i].light] = true
	for emitter in _emitters:
		emitter.light.visible = visible_lights.has(emitter.light)


func is_on(id: String) -> bool:
	return _circuits.has(id) and bool(_state.get(id, _circuits[id].default_on))


func toggle(id: String) -> void:
	set_circuit_on(id, not is_on(id))


func set_circuit_on(id: String, enabled: bool) -> void:
	if not _circuits.has(id) or is_on(id) == enabled:
		return
	_state[id] = enabled
	_update_diffuser(id)
	_update_window(_circuits[id].room_id)
	update_observer(_observer, true)
	circuit_changed.emit(id, enabled)


func _update_diffuser(id: String) -> void:
	if _fixture_materials.has(id):
		var mat: StandardMaterial3D = _fixture_materials[id]
		mat.emission_enabled = is_on(id)
		mat.emission_energy_multiplier = 0.65


func _update_window(room_id: String) -> void:
	if not _window_meshes.has(room_id):
		return
	var panel: MeshInstance3D = _window_meshes[room_id]
	var active := false
	panel.material_override = _lamp_window_material
	for id: String in _room_circuits[room_id]:
		if is_on(id):
			active = true
			if _circuits[id].kind == "ceiling":
				panel.material_override = _window_material
				break
	panel.visible = active


func find_control(eye: Vector3, space: PhysicsDirectSpaceState3D, camera: Camera3D = null) -> Dictionary:
	if _fitout == null:
		return {}
	var local_eye := to_local(eye)
	var best := {}
	var best_score := 1.85 * 1.85
	var screen_center := camera.get_viewport().get_visible_rect().size * 0.5 if camera else Vector2.ZERO
	for circuit: Dictionary in _circuits.values():
		var local: Vector3 = circuit.control + circuit.control_normal * 0.025
		if absf(local_eye.y - local.y) > 0.95 or (local_eye - local).dot(circuit.control_normal) < 0.0:
			continue
		var d2 := local_eye.distance_squared_to(local)
		if d2 > 1.85 * 1.85:
			continue
		var point := to_global(local)
		var score := d2
		if camera:
			if camera.is_position_behind(point):
				continue
			var screen_distance := camera.unproject_position(point).distance_to(screen_center)
			if screen_distance > 36.0:
				continue
			score = screen_distance / 36.0
		if score >= best_score:
			continue
		var ray := PhysicsRayQueryParameters3D.create(eye, point, 1)
		if not space.intersect_ray(ray).is_empty():
			continue
		var name_text := "Room light" if circuit.kind == "ceiling" else "Table lamp"
		best = {"id": circuit.id, "point": point, "label": ("Turn off " if is_on(circuit.id) else "Turn on ") + name_text.to_lower()}
		best_score = score
	return best
