extends Node3D
## Building Forge circuits, glazed openings and window treatments for streamed fit-outs.

signal circuit_changed(id: String, enabled: bool)

const WINDOW_DISTANCE := 180.0
const LIGHT_DISTANCE_SQUARED := 144.0
const MAX_LOCAL_LIGHTS := 7
const PaneGlow = preload("pane_glow.gdshader")
const Door = preload("interactive_door.gd")
const Treatment = preload("aperture_treatment.gd")
const COVER_TYPES := {"guest": "curtain", "unit": "curtain", "living": "curtain", "bedroom": "curtain",
	"office": "blind", "meeting": "blind", "retail": "blind", "lobby": "blind"}

var _circuits: Dictionary = {}
var _room_circuits: Dictionary = {}
var _state: Dictionary
var _window_meshes: Dictionary = {}
var _window_material := ShaderMaterial.new()
var _lamp_window_material := ShaderMaterial.new()
var _dressed_windows: Dictionary = {}
var _door_faces: Dictionary = {}
var _runtime_doors: Dictionary = {}
var _treatments: Dictionary = {}
var _controls: Array[Dictionary] = []
var _daylight := -1.0
var _emitters: Array[Dictionary] = []
var _fixture_materials: Dictionary = {}
var _fitout: Node3D
var _observer := Vector3.INF


func setup(plan: RefCounted, state: Dictionary) -> void:
	_state = state
	for circuit: Dictionary in plan.light_circuits:
		_circuits[circuit.id] = circuit
		_controls.append(circuit)
		if not _room_circuits.has(circuit.room_id):
			_room_circuits[circuit.room_id] = []
		_room_circuits[circuit.room_id].append(circuit.id)
	for material in [_window_material, _lamp_window_material]:
		material.shader = PaneGlow
		material.render_priority = 2
	set_daylight(1.0)

	var batches: Dictionary = {}
	var covered_rooms: Dictionary = {}
	var covered_floors: Dictionary = {}
	var room_roles: Dictionary = {}
	for floor in plan.stories:
		for room: Dictionary in plan.rooms_for_floor(floor):
			room_roles[room.id] = room.role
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
		var cover: String = win.get("treatment", COVER_TYPES.get(room_roles.get(room_id), ""))
		var floor := int(win.get("floor", 0))
		var floor_count := int(covered_floors.get(floor, 0))
		if cover in ["blind", "curtain"] and win.get("style") != "transom" and width >= 0.62 \
				and not covered_rooms.has(room_id) and _dressed_windows.size() < 4 \
				and floor_count < (1 if floor == 0 else 2):
			var id := "shade:" + str(win.id)
			var frame := Transform3D(orient, pos - orient.z * 0.19)
			var treatment := Treatment.new()
			treatment.transform = frame
			treatment.configure(quad.size, cover, is_treatment_closed(id))
			add_child(treatment)
			var pane := _add_pane(quad, Transform3D(orient, pos), _new_pane_material())
			_dressed_windows[id] = {"pane": pane, "room": room_id, "treatment": treatment}
			var lower: float = maxf(float(win.bottom) + 0.14, y - 0.37)
			var control := frame.origin + orient.x * (width * 0.5 + 0.055) - orient.z * 0.065
			control.y = lower
			_add_treatment_control(id, cover, control, -orient.z)
			covered_rooms[room_id] = true
			covered_floors[floor] = floor_count + 1
			continue
		if not batches.has(room_id):
			var batch := SurfaceTool.new()
			batch.begin(Mesh.PRIMITIVE_TRIANGLES)
			batches[room_id] = batch
		var tool: SurfaceTool = batches[room_id]
		tool.append_from(quad, 0, Transform3D(orient, pos))
	for room_id: String in batches:
		_window_meshes[room_id] = _add_pane(batches[room_id].commit(), Transform3D.IDENTITY, _window_material)
	_build_door_faces(plan)
	for room_id: String in _room_circuits:
		_update_window(room_id)


func set_daylight(amount: float) -> void:
	var daylight := snappedf(clampf(amount, 0.0, 1.0), 0.025)
	if is_equal_approx(_daylight, daylight):
		return
	_daylight = daylight
	_window_material.set_shader_parameter("pane_tint", _pane_color(1.0, 1.0))
	_lamp_window_material.set_shader_parameter("pane_tint", _pane_color(0.36, 1.0))
	for room_id: String in _room_circuits:
		_update_window(room_id)


func _new_pane_material() -> ShaderMaterial:
	var material := ShaderMaterial.new()
	material.shader = PaneGlow
	material.render_priority = 2
	return material


func _add_pane(mesh: Mesh, pose: Transform3D, material: ShaderMaterial) -> MeshInstance3D:
	var pane := MeshInstance3D.new()
	pane.mesh = mesh
	pane.transform = pose
	pane.material_override = material
	pane.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	pane.visibility_range_end = WINDOW_DISTANCE
	pane.visibility_range_end_margin = 8.0
	add_child(pane)
	return pane


func _pane_color(strength: float, transmission: float) -> Color:
	return Color(1.0, 0.72, 0.43, lerpf(0.68, 0.035, _daylight) * strength * transmission)


func _add_treatment_control(id: String, style: String, at: Vector3, normal: Vector3) -> void:
	var control := {"id": id, "style": style, "control": at, "control_normal": normal}
	_treatments[id] = control
	_controls.append(control)
	var grip := BoxMesh.new()
	grip.size = Vector3(0.025, 0.12, 0.025)
	var handle := MeshInstance3D.new()
	handle.mesh = grip
	handle.position = at
	var metal := StandardMaterial3D.new()
	metal.albedo_color = Color("#8d775c")
	handle.material_override = metal
	handle.visibility_range_end = 32.0
	add_child(handle)


func _build_door_faces(plan: RefCounted) -> void:
	var pilot_balcony := false
	for floor in plan.stories:
		for door: Dictionary in plan.doors_for_floor(floor):
			if not Door.has_glass(door.mechanic):
				continue
			var room: String = door.get("room_id", "")
			var x_axis: bool = door.axis == "x"
			var y: float = plan.floor_elevation(floor)
			var point := Vector3(door.at, y, door.line) if x_axis else Vector3(door.line, y, door.at)
			var exterior: bool = door.kind in ["entry", "balcony"]
			if room.is_empty() and exterior:
				for candidate: Dictionary in plan.rooms_for_floor(floor):
					if candidate.rect.has_point(Vector2(point.x, point.z - 0.24)):
						room = candidate.id
						break
			if not _room_circuits.has(room):
				continue
			var view_side := 1.0 if exterior else 0.0
			for candidate: Dictionary in plan.rooms_for_floor(floor):
				if candidate.id != room:
					continue
				var center: Vector2 = candidate.rect.get_center()
				var across: float = door.line - (center.y if x_axis else center.x)
				if not is_zero_approx(across):
					view_side = signf(across)
				break
			var id: String = door.id
			var blind_id := ""
			var cover: String = door.get("treatment", "")
			if cover == "blind" or (cover.is_empty() and door.kind == "balcony" and x_axis and not pilot_balcony):
				blind_id = "shade:" + id
				pilot_balcony = true
				var control := point + (Vector3(door.width * 0.5 + 0.08, 1.38, -0.24) if x_axis
					else Vector3(-0.24, 1.38, door.width * 0.5 + 0.08))
				_add_treatment_control(blind_id, "blind", control, Vector3.FORWARD if x_axis else Vector3.LEFT)
			var panels: Array[MeshInstance3D] = []
			if exterior:
				var split: bool = door.mechanic != "glazed_hinged"
				var basis := Basis.IDENTITY if x_axis else Basis(Vector3.UP, PI * 0.5)
				var facing := basis if view_side > 0.0 else basis.rotated(Vector3.UP, PI)
				for index in (2 if split else 1):
					var quad := QuadMesh.new()
					quad.size = Vector2(door.width * (0.5 if split else 1.0) - 0.15, door.height - 0.15)
					var offset: float = (float(index) - 0.5) * door.width * 0.5 if split else 0.0
					var pose := Transform3D(facing, point + basis * Vector3(offset, (door.height - 0.05) * 0.5, 0.045 * view_side))
					panels.append(_add_pane(quad, pose, _new_pane_material()))
			_door_faces[id] = {"room": room, "panels": panels, "default_open": door.default_open,
				"sliding": door.mechanic == "sliding", "blind": blind_id, "view_side": view_side}


func attach_fitout(parent: Node3D, doors: Array[Door]) -> void:
	_fitout = parent
	for door in doors:
		if not _door_faces.has(door.door_id):
			continue
		var id := door.door_id
		_runtime_doors[id] = door
		door.set_glass_view_side(_door_faces[id].view_side)
		if _state.has("door:" + id):
			door.set_open(bool(_state["door:" + id]), true)
		door.open_changed.connect(_on_door_changed.bind(id))
		var blind: String = _door_faces[id].blind
		if not blind.is_empty():
			door.add_blinds(is_treatment_closed(blind))
	for room_id: String in _room_circuits:
		_update_window(room_id)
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
	_runtime_doors.clear()
	for room_id: String in _room_circuits:
		_update_window(room_id)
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
	if _treatments.has(id):
		_set_treatment_closed(id, not is_treatment_closed(id))
		return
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


func _room_glow(room_id: String) -> float:
	var strength := 0.0
	for id: String in _room_circuits[room_id]:
		if is_on(id):
			if _circuits[id].kind == "ceiling":
				return 1.0
			strength = 0.36
	return strength


func _update_window(room_id: String) -> void:
	var strength := _room_glow(room_id)
	if _window_meshes.has(room_id):
		var panel: MeshInstance3D = _window_meshes[room_id]
		panel.material_override = _window_material if strength >= 1.0 else _lamp_window_material
		panel.visible = strength > 0.0
	for id: String in _dressed_windows:
		var item: Dictionary = _dressed_windows[id]
		if item.room == room_id:
			_tint_pane(item.pane, strength, _transmission(id))
	for id: String in _door_faces:
		var face: Dictionary = _door_faces[id]
		if face.room != room_id:
			continue
		var transmission := _transmission(face.blind)
		var runtime: Door = _runtime_doors.get(id)
		if is_instance_valid(runtime):
			runtime.set_glass_light(strength * transmission * (1.0 - _daylight))
		var open: bool = _state.get("door:" + id, face.default_open)
		for index in face.panels.size():
			var pane: MeshInstance3D = face.panels[index]
			var present: bool = not open or (face.sliding and index == 0)
			_tint_pane(pane, strength if present and runtime == null else 0.0, transmission)


func _tint_pane(pane: MeshInstance3D, strength: float, transmission: float) -> void:
	var material := pane.material_override as ShaderMaterial
	material.set_shader_parameter("pane_tint", _pane_color(strength, transmission))
	pane.visible = strength > 0.0


func _transmission(id: String) -> float:
	if not is_treatment_closed(id):
		return 1.0
	return 0.10 if _treatments[id].style == "curtain" else 0.32


func is_treatment_closed(id: String) -> bool:
	return _treatments.has(id) and bool(_state.get(id, false))


func _set_treatment_closed(id: String, closed: bool) -> void:
	_state[id] = closed
	if _dressed_windows.has(id):
		var item: Dictionary = _dressed_windows[id]
		item.treatment.set_closed(closed)
		_update_window(item.room)
		return
	var door_id := id.trim_prefix("shade:")
	var door: Door = _runtime_doors.get(door_id)
	if is_instance_valid(door):
		door.set_blinds_closed(closed)
	_update_window(_door_faces[door_id].room)


func _on_door_changed(open: bool, door_id: String) -> void:
	_state["door:" + door_id] = open


func find_control(eye: Vector3, space: PhysicsDirectSpaceState3D, camera: Camera3D = null) -> Dictionary:
	if _fitout == null:
		return {}
	var local_eye := to_local(eye)
	var best := {}
	var best_score := 1.85 * 1.85
	var screen_center := camera.get_viewport().get_visible_rect().size * 0.5 if camera else Vector2.ZERO
	for circuit in _controls:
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
		best = {"id": circuit.id, "point": point, "label": _control_label(circuit)}
		best_score = score
	return best


func _control_label(control: Dictionary) -> String:
	if _treatments.has(control.id):
		if control.style == "blind":
			return "Raise blind" if is_treatment_closed(control.id) else "Lower blind"
		return "Open curtains" if is_treatment_closed(control.id) else "Close curtains"
	var name_text := "room light" if control.kind == "ceiling" else "table lamp"
	return ("Turn off " if is_on(control.id) else "Turn on ") + name_text
