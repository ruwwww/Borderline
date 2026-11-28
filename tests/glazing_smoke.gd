extends SceneTree
## Gulf Port integration checks for shades, moving glass and streamed facade proxies.

const Stage = preload("res://world/gulf_port/gulf_port.tscn")
const Building = preload("res://addons/enterable_buildings/enterable_building.gd")
const Door = preload("res://addons/enterable_buildings/interactive_door.gd")
const Intent = preload("res://control/control_intent.gd")
const Player = preload("res://player/player.gd")
var _failures := 0


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var level := Stage.instantiate()
	root.add_child(level)
	await _ticks(8)
	var player := level.get_node("Player") as Player
	player.set_physics_process(false)
	player.developer_input_locked = false
	var buildings := level.get_node("Buildings") if level.has_node("Buildings") else level.get("_buildings") as Node3D
	var apt := await _load_lot(buildings, player, "apartment", "")
	if not _check(apt != null and apt.interior_lighting != null, "Playable apartment has aperture state"):
		quit(1)
		return
	level.call("_apply_lighting_preset", 4, false)
	var lighting := apt.interior_lighting
	var treatments: Dictionary = lighting.get("_treatments")
	var windows: Dictionary = lighting.get("_dressed_windows")
	var curtains := ""
	var balcony := ""
	for id: String in treatments:
		if curtains.is_empty() and windows.has(id) and treatments[id].style == "curtain" and str(windows[id].room).begins_with("L1:F"):
			curtains = id
		if id.begins_with("shade:L1:balcony"):
			balcony = id
	if not _check(not curtains.is_empty() and not balcony.is_empty(), "Pilot includes a fabric curtain and a glazed balcony blind"):
		quit(1)
		return
	_check(treatments.size() < apt.plan.exterior_windows.size(), "The treatments are sparse across the facade")
	var curtain_room: String = windows[curtains].room
	lighting.set_circuit_on(curtain_room + ":ceiling", true)
	var pane := windows[curtains].pane as MeshInstance3D
	var clear_alpha := _pane_alpha(pane)
	await _use_inside(level, player, apt, treatments[curtains], true)
	_check(lighting.is_treatment_closed(curtains), "E closes the fabric curtain from the room side")
	_check(_pane_alpha(pane) < clear_alpha * 0.15, "Closed fabric substantially dims this opening only")
	var side: Vector3 = treatments[curtains].control_normal
	var control: Vector3 = treatments[curtains].control
	var blocked := lighting.find_control(apt.to_global(control - side * 0.66), apt.get_world_3d().direct_space_state)
	_check(blocked.get("id") != curtains, "Curtain control cannot be operated through the wall")

	var balcony_id := balcony.trim_prefix("shade:")
	var door := _find_door(apt, balcony_id)
	if not _check(door != null, "Balcony door loads as an animated glazed leaf"):
		quit(1)
		return
	var faces: Dictionary = lighting.get("_door_faces")
	var room: String = faces[balcony_id].room
	lighting.set_circuit_on(room + ":ceiling", true)
	var glass := door.get("_glass_material") as ShaderMaterial
	var clear_energy := _glass_glow(glass)
	_check(clear_energy > 0.0, "Lit room supplies glow to the transparent door glass")
	await _use_inside(level, player, apt, treatments[balcony], false)
	_check(lighting.is_treatment_closed(balcony), "Aimed click lowers the door blind")
	_check(_glass_glow(glass) < clear_energy * 0.4, "Blind dims the lit glass")
	var blinds: Array = door.get("_blinds")
	_check(blinds.size() == 2, "The blind is made of one stack per glass panel")
	var moving := blinds[1] as Node3D
	var before := moving.global_position
	door.set_open(true, true)
	_check(moving.global_position.distance_to(before) > 0.45, "The blind stays attached as the door slides")
	for proxy: MeshInstance3D in faces[balcony_id].panels:
		_check(not proxy.visible, "The distant glow never sits across an open doorway while the leaves are loaded")
	door.set_open(false, true)
	lighting.set_circuit_on(room + ":ceiling", false)
	_check(is_zero_approx(_glass_glow(glass)), "Unlit room no longer tints its glazed door")
	lighting.set_circuit_on(room + ":ceiling", true)

	var folder := ""
	var args := OS.get_cmdline_user_args()
	if not args.is_empty() and DisplayServer.get_name() != "headless":
		folder = args[0]
		DirAccess.make_dir_recursive_absolute(folder)
		player.avatar.hide()
		await _capture_balcony(folder, apt, player, door, curtains, balcony)
		lighting.toggle(balcony)
		await _ticks(23)
		await _check_glass_view_sides(folder, "balcony", player, door, -door.width * 0.24, 1.0)
		lighting.toggle(balcony)

	var local_return := player.global_position
	door.set_open(true, true)
	player.global_position = apt.to_global(Vector3(0, 82, 0))
	await _ticks(5)
	_check(not apt.is_content_loaded() and faces[balcony_id].panels[0].visible and not faces[balcony_id].panels[1].visible,
		"Only the fixed glass panel glows after an open slider streams out")
	player.global_position = local_return
	await _ticks(7)
	_check(apt.is_content_loaded() and lighting.is_treatment_closed(curtains) and lighting.is_treatment_closed(balcony),
		"Both window treatments survive fit-out streaming")
	var reloaded := _find_door(apt, balcony_id)
	_check(reloaded != null and reloaded.is_open, "The glazed slider keeps its open pose after streaming")
	player.global_position += Vector3(540.0, 65.0, 0.0)
	await _ticks(7)
	_check(not is_instance_valid(apt), "The whole lot can still stream out")
	apt = await _load_lot(buildings, player, "apartment", "")
	_check(apt != null and apt.interior_lighting.is_treatment_closed(curtains), "Curtain state survives lot streaming")

	var office := await _load_lot(buildings, player, "office", "port_downtown")
	if _check(office != null and office.interior_lighting != null, "Port Commerce Office streams its new fit-out"):
		await _check_office(office, player, folder)
	var shop := await _load_lot(buildings, player, "shophouse", "")
	_check(shop != null and shop.interior_lighting != null, "Commerce shophouse streams its new fit-out")
	print("Gulf Port glazing checks: %d failures" % _failures)
	quit(int(_failures > 0))


func _check_office(office: Building, player: Player, folder: String) -> void:
	var meeting: Door
	for door: Door in office.get("_doors"):
		if door.mechanic == "glazed_hinged" and door.position.y > 0.0:
			meeting = door
			break
	if not _check(meeting != null, "Office corridor has a glazed meeting-room door"):
		return
	var lighting := office.interior_lighting
	var faces: Dictionary = lighting.get("_door_faces")
	var circuit: String = faces[meeting.door_id].room + ":ceiling"
	var glass := meeting.get("_glass_material") as ShaderMaterial
	lighting.set_circuit_on(circuit, true)
	_check(_glass_glow(glass) > 0.0 and (meeting.get("_glass_panes") as Array).size() == 1, "Meeting-room light reaches only the glass insert")
	var viewing_normal: Vector3 = glass.get_shader_parameter("viewing_normal")
	_check(viewing_normal.dot(meeting.global_basis.z.normalized()) < -0.99, "Meeting glass faces the corridor opposite the assigned room")
	if not folder.is_empty():
		var center := meeting.position
		player.global_position = office.to_global(center + Vector3(0.35, 0.05, -0.55))
		player.camera.global_position = office.to_global(center + Vector3(0.40, 1.56, -1.0))
		player.camera.look_at(office.to_global(center + Vector3.UP * 1.13))
		await _capture(folder.path_join("commerce-meeting-glass-lit.png"))
	lighting.set_circuit_on(circuit, false)
	_check(is_zero_approx(_glass_glow(glass)), "The glass follows the meeting-room switch")
	if not folder.is_empty():
		await _capture(folder.path_join("commerce-meeting-glass-unlit.png"))
		lighting.set_circuit_on(circuit, true)
		await _check_glass_view_sides(folder, "meeting", player, meeting, 0.0, -1.0)
		var entry := _find_door(office, "L0:entry")
		if _check(entry != null and entry.mechanic == "double_hinged", "Office entry uses two glazed leaves"):
			entry.set_open(false, true)
			await _check_glass_view_sides(folder, "entrance", player, entry, -entry.width * 0.24, 1.0)
			entry.set_open(true, true)


func _capture_balcony(folder: String, apt: Building, player: Player, door: Door, curtain: String, blind: String) -> void:
	var lighting := apt.interior_lighting
	var center := door.position
	player.global_position = apt.to_global(center + Vector3(0.0, 0.04, 0.55))
	player.camera.global_position = apt.to_global(center + Vector3(2.45, 1.62, 4.35))
	player.camera.look_at(apt.to_global(center + Vector3(-0.7, 1.25, 0.0)))
	lighting.toggle(curtain)
	lighting.toggle(blind)
	await _ticks(23)
	await _capture(folder.path_join("balcony-shades-open.png"))
	lighting.toggle(curtain)
	lighting.toggle(blind)
	await _ticks(23)
	await _capture(folder.path_join("balcony-shades-closed.png"))


func _check_glass_view_sides(folder: String, name: String, player: Player, door: Door, panel_x: float, glow_side: float) -> void:
	var material := door.get("_glass_material") as ShaderMaterial
	var original_glow := _glass_glow(material)
	var pane := Vector3(panel_x, 1.46, 0.0)
	for view_side in [-1.0, 1.0]:
		var at := pane + Vector3(0.0, 0.04, view_side * 0.68)
		player.global_position = door.to_global(at - Vector3.UP * 1.46)
		player.camera.global_position = door.to_global(at)
		player.camera.look_at(door.to_global(pane))
		door.set_glass_light(0.0)
		var clear := await _render_frame()
		door.set_glass_light(1.0)
		var lit := await _render_frame()
		var difference := _pane_image_difference(clear, lit)
		if view_side != glow_side:
			_check(difference < 0.012, "%s stays neutral from the lit side (%.4f)" % [name, difference])
			_check(lit.save_png(folder.path_join(name + "-view-from-room.png")) == OK, "Capture room-side glass")
		else:
			_check(difference > 0.022, "%s keeps the glow from the opposite side (%.4f)" % [name, difference])
			_check(lit.save_png(folder.path_join(name + "-view-from-outside.png")) == OK, "Capture glass from the opposite side")
	door.set_glass_light(original_glow)


func _pane_image_difference(clear: Image, lit: Image) -> float:
	var center := clear.get_size() / 2
	var difference := 0.0
	for y in range(center.y - 92, center.y - 55):
		for x in range(center.x - 40, center.x + 40):
			var delta := lit.get_pixel(x, y) - clear.get_pixel(x, y)
			difference += (absf(delta.r) + absf(delta.g) + absf(delta.b)) / 3.0
	return difference / (37.0 * 80.0)


func _use_inside(level: Node, player: Player, building: Building, control: Dictionary, keyboard: bool) -> void:
	var point: Vector3 = control.control
	var normal: Vector3 = control.control_normal
	player.global_position = building.to_global(point + normal * 0.57 - Vector3.UP * (fposmod(point.y, building.plan.story_height) - 0.04))
	player.camera.global_position = building.to_global(point + normal * 0.85 + Vector3.UP * 0.30)
	player.camera.look_at(building.to_global(point))
	await _ticks(5)
	if keyboard:
		var intent := Intent.new()
		intent.interact = true
		player.control_session.current_intent = intent
		await _ticks(4)
		intent.interact = false
	else:
		if DisplayServer.get_name() == "headless":
			level.set("_click_light_pending", true)
		else:
			Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
			var click := InputEventMouseButton.new()
			click.button_index = MOUSE_BUTTON_LEFT
			click.pressed = true
			level.call("_input", click)
	await _ticks(4)


func _find_door(building: Building, id: String) -> Door:
	for door: Door in building.get("_doors"):
		if door.door_id == id:
			return door
	return null


func _load_lot(buildings: Node3D, player: Player, kit: String, district: String) -> Building:
	var selected: Dictionary = {}
	for lot: Dictionary in buildings.get("_lots"):
		if lot.kit_id == kit and (district.is_empty() or lot.get("district_id") == district) and \
				(selected.is_empty() or lot.center.length_squared() < selected.center.length_squared()):
			selected = lot
	if selected.is_empty():
		return null
	var c: Vector2 = selected.center
	player.global_position = Vector3(c.x, selected.ground_y + 0.04, c.y)
	buildings.call("update_streaming", buildings.to_local(player.global_position), true)
	await _ticks(10)
	return buildings.get_node_or_null(NodePath(selected.id)) as Building


func _pane_alpha(pane: MeshInstance3D) -> float:
	var color: Color = (pane.material_override as ShaderMaterial).get_shader_parameter("pane_tint")
	return color.a


func _glass_glow(material: ShaderMaterial) -> float:
	return float(material.get_shader_parameter("glow_amount"))


func _capture(path: String) -> void:
	var frame := await _render_frame()
	_check(frame.save_png(path) == OK, "Capture " + path.get_file())


func _render_frame() -> Image:
	await _ticks(5)
	await RenderingServer.frame_post_draw
	return root.get_texture().get_image()


func _ticks(count: int) -> void:
	for _i in count:
		await physics_frame


func _check(condition: bool, message: String) -> bool:
	if not condition:
		_failures += 1
		printerr("FAIL: ", message)
	return condition
