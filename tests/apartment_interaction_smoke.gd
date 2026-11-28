extends SceneTree
## Exercises the baked apartment controls in Gulf Port and optionally captures the rendered scene.

const Stage = preload("res://world/gulf_port/gulf_port.tscn")
const Intent = preload("res://control/control_intent.gd")
const Enterable = preload("res://addons/enterable_buildings/enterable_building.gd")
const Player = preload("res://player/player.gd")
const ROOM := "L1:F_0"
const CEILING := ROOM + ":ceiling"
var _failures := 0


class ScriptedInput:
	extends RefCounted
	var interact := false
	func sample_intent(_delta: float) -> Intent:
		var intent := Intent.new()
		intent.interact = interact
		return intent


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var level := Stage.instantiate()
	root.add_child(level)
	await _ticks(8)
	var player: Player = level.get_node("Player")
	var buildings: Node3D = level.get("_buildings")
	var selected: Dictionary
	for lot: Dictionary in buildings.get("_lots"):
		if lot.kit_id == "apartment" and (selected.is_empty() or lot.center.length_squared() < selected.center.length_squared()):
			selected = lot
	if not _check(not selected.is_empty(), "Find a playable apartment lot"):
		quit(1)
		return
	var center: Vector2 = selected.center
	player.global_position = Vector3(center.x, float(selected.ground_y) + 3.22, center.y)
	player.velocity = Vector3.ZERO
	await _ticks(12)
	var apt := buildings.get_node_or_null(NodePath(selected.id)) as Enterable
	if not _check(apt != null and apt.is_content_loaded() and apt.interior_lighting != null, "Apartment loads shell, fit-out, and controls"):
		quit(1)
		return
	var lighting := apt.interior_lighting
	var specs: Dictionary = lighting.get("_circuits")
	var setup: Dictionary = specs[CEILING]
	var normal: Vector3 = setup.control_normal
	var stand: Vector3 = setup.control + normal * 0.57
	stand.y = apt.plan.floor_elevation(1) + 0.035
	player.set_physics_process(false)
	player.global_position = apt.to_global(stand)
	player.developer_input_locked = false
	level.call("_apply_lighting_preset", 4, false)
	var view := player.camera
	view.global_position = apt.to_global(stand + Vector3(0.78, 1.50, 0.43))
	view.look_at(apt.to_global(setup.control))
	await _ticks(5)
	var control := lighting.find_control(player.global_position + Vector3.UP * 1.42, apt.get_world_3d().direct_space_state)
	_check(control.get("id") == CEILING, "Reachable wall switch is selected from inside the correct room")
	var opposite := apt.to_global(stand - normal * 1.05) + Vector3.UP * 1.42
	var blocked := lighting.find_control(opposite, apt.get_world_3d().direct_space_state)
	_check(blocked.get("id") != CEILING, "Room switch cannot be used from across the corridor wall")

	var prior := lighting.is_on(CEILING)
	player.set_intent_source(ScriptedInput.new())
	var intent := Intent.new()
	intent.interact = true
	player.control_session.current_intent = intent
	await _ticks(4)
	_check(lighting.is_on(CEILING) != prior, "E toggles the selected room switch")
	await _ticks(3)
	_check(lighting.is_on(CEILING) != prior, "Holding E toggles exactly once")
	intent.interact = false
	await _ticks(3)
	_check(level.get_node_or_null("HUD/WorldInteractionPrompt") != null and level.get_node_or_null("HUD").get_child_count() == 2, "HUD retains only an anchored prompt and transient feedback")

	var table: Dictionary
	for circuit: Dictionary in specs.values():
		if circuit.kind == "table" and circuit.room_id == ROOM:
			table = circuit
			break
	var table_pos: Vector3 = table.control
	var table_stand := Vector3(table_pos.x, stand.y, table_pos.z + 0.68)
	player.global_position = apt.to_global(table_stand)
	view.global_position = apt.to_global(table_stand + Vector3(0.44, 1.59, 0.35))
	view.look_at(apt.to_global(table_pos))
	await _ticks(4)
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
	var click := InputEventMouseButton.new()
	click.button_index = MOUSE_BUTTON_LEFT
	click.pressed = true
	if DisplayServer.get_name() == "headless":
		# The dummy display cannot capture a pointer. The windowed run exercises _input.
		level.set("_click_light_pending", true)
	else:
		level.call("_input", click)
	await _ticks(4)
	_check(lighting.is_on(table.id), "Aimed left click toggles the table lamp")
	if lighting.is_on(table.id):
		lighting.toggle(table.id)

	var door: Node3D
	for item: Node3D in apt.get("_doors"):
		if item.kind == "interior" and is_equal_approx(item.position.y, apt.plan.floor_elevation(1)) and absf(item.position.z - setup.control.z) < 0.2 and absf(item.position.x - setup.control.x) < 1.0:
			door = item
			break
	if _check(door != null, "Find the selected room door"):
		_check(is_equal_approx(door.width, 1.0) and is_equal_approx(door.height, 2.14), "Door uses narrower baked plan dimensions")
		var door_from := door.global_position + apt.global_basis.z * 0.68 + Vector3.UP * 1.15
		var door_to := door_from - apt.global_basis.z * 1.36
		var ray := PhysicsRayQueryParameters3D.create(door_from, door_to, 1)
		var space := apt.get_world_3d().direct_space_state
		var hit := space.intersect_ray(ray)
		_check(not hit.is_empty() and door.is_ancestor_of(hit.collider), "Closed leaf fills the rebaked wall opening")
		door.set_open(true, true)
		await _ticks(2)
		_check(space.intersect_ray(ray).is_empty(), "Opened door clears the rebaked wall and collider")
		door.set_open(false, true)

	var baked: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://assets/buildings/apartment/apartment_plan.json"))
	var displays: Dictionary = {}
	for fixture: Dictionary in baked.fixtures:
		if fixture.has("asset"):
			displays[fixture.asset] = Vector3(fixture.center[0], fixture.center[1], fixture.center[2])
	_check(displays.has("lobby_bookcase") and displays.has("retail_cooler"), "Coastal Apartments has both prototype displays")
	var space := apt.get_world_3d().direct_space_state
	for key: String in displays:
		var display_center: Vector3 = displays[key]
		var front := display_center + Vector3(0.0, 0.0, 1.03)
		_check(not space.intersect_ray(PhysicsRayQueryParameters3D.create(apt.to_global(front), apt.to_global(display_center), 1)).is_empty(),
			"Stocked display blocks entry into the cabinet footprint")
		_check(space.intersect_ray(PhysicsRayQueryParameters3D.create(apt.to_global(front - Vector3.RIGHT * 0.45),
			apt.to_global(front + Vector3.RIGHT * 0.45), 1)).is_empty(), "Stocked display leaves its front aisle open")
	var captures := OS.get_cmdline_user_args()
	if not captures.is_empty() and DisplayServer.get_name() != "headless":
		DirAccess.make_dir_recursive_absolute(captures[0])
		await _capture_pair(captures[0], apt, level, player, setup)
		await _capture_props(captures[0], apt, player, baked, displays)
		if lighting.is_on(CEILING):
			lighting.toggle(CEILING)
	var open_before_stream := lighting.is_on(CEILING)
	var window: MeshInstance3D = lighting.get("_window_meshes")[ROOM]
	_check(window.visible == open_before_stream, "Exterior window state reflects the unlit/lit room")
	lighting.toggle(CEILING)
	var before := lighting.is_on(CEILING)
	_check(window.visible == before, "Exterior window updates when the room changes")
	player.global_position = apt.to_global(Vector3(0, 82, 0))
	await _ticks(4)
	_check(not apt.is_content_loaded() and window.visible == before, "Window proxy remains while real light and fit-out unload")
	player.global_position = apt.to_global(stand)
	await _ticks(4)
	_check(apt.is_content_loaded() and lighting.is_on(CEILING) == before, "Circuit survives fit-out reload")
	var return_point := player.global_position
	player.global_position += Vector3(540.0, 65.0, 0.0)
	await _ticks(5)
	_check(not is_instance_valid(apt), "Distant lot releases its detailed shell and lights")
	player.global_position = return_point
	await _ticks(8)
	var rebuilt := buildings.get_node_or_null(NodePath(selected.id)) as Enterable
	_check(rebuilt != null and rebuilt.interior_lighting.is_on(CEILING) == before, "Lot ID keeps its switch state when the whole building streams back")
	print("Apartment interaction checks: %d failures" % _failures)
	quit(int(_failures > 0))


func _capture_pair(folder: String, apt: Enterable, level: Node, player: Player, cfg: Dictionary) -> void:
	var lighting := apt.interior_lighting
	var room: Dictionary
	for item in apt.plan.rooms_for_floor(1):
		if item.id == ROOM:
			room = item
	var rc: Vector2 = room.rect.get_center()
	player.global_position = apt.to_global(cfg.control + Vector3(0.0, -1.13, 0.52))
	var cam := player.camera
	cam.global_position = apt.to_global(Vector3(rc.x - 0.55, 4.81, room.rect.position.y + 0.52))
	cam.look_at(apt.to_global(Vector3(rc.x + 0.15, 4.00, room.rect.end.y - 0.68)))
	if lighting.is_on(CEILING):
		lighting.toggle(CEILING)
	await _capture(folder.path_join("apartment-room-off.png"))
	lighting.toggle("L1:corridor:ceiling")
	await _capture(folder.path_join("apartment-room-corridor-off.png"))
	lighting.toggle("L1:corridor:ceiling")
	lighting.toggle(CEILING)
	await _capture(folder.path_join("apartment-room-on.png"))
	cam.global_position = apt.to_global(Vector3(rc.x + 8.5, 7.7, 37.5))
	cam.look_at(apt.to_global(Vector3(rc.x + 3.2, 4.7, 7.39)))
	player.global_position = apt.to_global(Vector3(rc.x, 27.0, 63.0))
	await _ticks(4)
	await _capture(folder.path_join("apartment-exterior-on.png"))
	lighting.toggle(CEILING)
	await _capture(folder.path_join("apartment-exterior-off.png"))
	level.call("_apply_lighting_preset", 2, false)
	player.global_position = apt.to_global(cfg.control + Vector3(0.0, -1.13, 0.52))
	cam.global_position = apt.to_global(cfg.control + Vector3(0.74, 0.45, 1.16))
	cam.look_at(apt.to_global(cfg.control - Vector3.UP * 0.05))
	await _capture(folder.path_join("apartment-switch.png"))


func _capture_props(folder: String, apt: Enterable, player: Player, baked: Dictionary, displays: Dictionary) -> void:
	var cam := player.camera
	var lighting := apt.interior_lighting
	lighting.set_circuit_on(CEILING, true)
	for fixture: Dictionary in baked.fixtures:
		if fixture.floor != 1 or fixture.kind != "desk_workstation" or fixture.center[0] > -6.0 or fixture.center[2] < 4.0:
			continue
		var point := Vector3(fixture.center[0], 4.02, fixture.center[2])
		player.global_position = apt.to_global(point + Vector3(0.6, -0.89, -1.65))
		cam.global_position = apt.to_global(point + Vector3(0.44, 0.69, -1.25))
		cam.look_at(apt.to_global(point + Vector3.UP * 0.025))
		await _capture(folder.path_join("coastal-apartment-desk.png"))
		break
	for asset: String in displays:
		var center: Vector3 = displays[asset]
		var is_rack := asset == "lobby_bookcase"
		lighting.set_circuit_on("L0:F_0:ceiling" if is_rack else "L0:F_1:ceiling", true)
		player.global_position = apt.to_global(Vector3(center.x, 0.04, center.z + 2.4))
		cam.global_position = apt.to_global(center + Vector3(0.65, 0.83 if is_rack else 0.69, 1.9))
		cam.look_at(apt.to_global(center))
		await _capture(folder.path_join("coastal-apartment-%s.png" % asset))


func _capture(path: String) -> void:
	await _ticks(6)
	await RenderingServer.frame_post_draw
	_check(root.get_texture().get_image().save_png(path) == OK, "Capture " + path.get_file())


func _ticks(n: int) -> void:
	for _i in n:
		await physics_frame


func _check(ok: bool, message: String) -> bool:
	if not ok:
		_failures += 1
		printerr("FAIL: ", message)
	return ok
