extends SceneTree
## Exercises the hotel kit through the actual Gulf Port streaming and interaction entry points.

const Stage = preload("res://world/gulf_port/gulf_port.tscn")
const Intent = preload("res://control/control_intent.gd")
const Hotel = preload("res://addons/enterable_buildings/enterable_building.gd")
const Door = preload("res://addons/enterable_buildings/interactive_door.gd")
const Player = preload("res://player/player.gd")
const ROOM := "L1:F_0"
const ROOM_SWITCH := ROOM + ":ceiling"
var _failures := 0


class IdleInput:
	extends RefCounted
	func sample_intent(_delta: float) -> Intent:
		return Intent.new()


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var level := Stage.instantiate()
	root.add_child(level)
	await _ticks(8)
	var player: Player = level.get_node("Player")
	var buildings: Node3D = level.get("_buildings")
	var selected: Dictionary = {}
	for lot: Dictionary in buildings.get("_lots"):
		if lot.kit_id == "hotel" and (selected.is_empty() or lot.center.length_squared() < selected.center.length_squared()):
			selected = lot
	if not _check(not selected.is_empty(), "Find a playable Gulf Port hotel lot"):
		quit(1)
		return
	var center: Vector2 = selected.center
	player.set_physics_process(false)
	player.developer_input_locked = false
	player.set_intent_source(IdleInput.new())
	player.global_position = Vector3(center.x, selected.ground_y + 0.04, center.y)
	await _ticks(12)
	var hotel := buildings.get_node_or_null(NodePath(selected.id)) as Hotel
	if not _check(hotel != null and hotel.is_content_loaded() and hotel.interior_lighting != null, "Actual hotel loads the baked fit-out and controllable lighting"):
		quit(1)
		return
	var entry: Door
	for door: Door in hotel.get("_doors"):
		if door.kind == "entry":
			entry = door
			break
	if not _check(entry != null and entry.mechanic == "double_hinged" and entry.width <= 2.0, "Entry is a pair of human-scale glazed leaves"):
		quit(1)
		return
	var front := entry.position
	player.global_position = hotel.to_global(front + Vector3(0.0, 0.04, 1.23))
	await _ticks(4)
	_check(entry.is_open, "Entry starts open for approaching players")
	await _interact(player)
	_check(not entry.is_open, "E closes both entrance leaves")
	var left := _ray(hotel, front + Vector3(-0.42, 1.06, 0.6), front + Vector3(-0.42, 1.06, -0.6))
	var right := _ray(hotel, front + Vector3(0.42, 1.06, 0.6), front + Vector3(0.42, 1.06, -0.6))
	_check(not left.is_empty() and not right.is_empty() and left.collider != right.collider
		and entry.is_ancestor_of(left.collider) and entry.is_ancestor_of(right.collider), "Each closed leaf has its own collider")
	await _interact(player)
	_check(entry.is_open, "E reopens the full entrance")
	for offset in [-0.58, 0.0, 0.58]:
		for height in [0.45, 1.45]:
			_check(_ray(hotel, front + Vector3(offset, height, 0.8), Vector3(front.x + offset, height, 2.1)).is_empty(),
				"Clear, continuous access through the entrance and past reception")
	_check(_ray(hotel, Vector3(0, 1.28, 2.1), Vector3(0, 1.28, 0.45)).is_empty(), "Stair arch stays open from the lobby")
	_check(not _ray(hotel, Vector3(0, 0.62, -0.65), Vector3(0, -0.14, -0.65)).is_empty(),
		"Stair foot has a reachable solid landing")

	var baked: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://assets/buildings/hotel/hotel_plan.json"))
	var lighting := hotel.interior_lighting
	var specs: Dictionary = lighting.get("_circuits")
	var table: Dictionary = {}
	for fixture: Dictionary in baked.fixtures:
		if fixture.kind == "nightstand" and fixture.get("room_id") == ROOM:
			table = specs.get(fixture.id + ":table", {})
			break
	if not _check(not table.is_empty(), "The actual bedside lamp is registered as its own circuit"):
		quit(1)
		return
	var switch: Dictionary = specs[ROOM_SWITCH]
	player.global_position = hotel.to_global(Vector3(switch.control.x, 3.24, switch.control.z + 0.72))
	await _ticks(5)
	var previous := lighting.is_on(ROOM_SWITCH)
	await _interact(player)
	_check(lighting.is_on(ROOM_SWITCH) != previous, "E changes the room's ceiling switch")
	lighting.set_circuit_on(ROOM_SWITCH, false)

	var lamp: Vector3 = table.control
	player.global_position = hotel.to_global(Vector3(lamp.x, 3.24, lamp.z + 0.83))
	var camera := player.camera
	camera.global_position = hotel.to_global(lamp + Vector3(0.29, 0.51, 1.29))
	camera.look_at(hotel.to_global(lamp))
	level.call("_apply_lighting_preset", 4, false)
	await _ticks(6)
	var captures := OS.get_cmdline_user_args()
	var folder := ""
	if not captures.is_empty() and DisplayServer.get_name() != "headless":
		folder = captures[0]
		DirAccess.make_dir_recursive_absolute(folder)
		player.avatar.hide()
		await _capture(folder.path_join("hotel-lamp-off.png"))
	_click(level)
	await _ticks(4)
	_check(lighting.is_on(table.id) and not lighting.is_on(ROOM_SWITCH), "Aimed click turns on the bedside lamp independently")
	var active_lamp := false
	for emitter: Dictionary in lighting.get("_emitters"):
		if emitter.id == table.id and emitter.light.visible:
			active_lamp = true
	_check(active_lamp, "The bedside lamp emits a real runtime light")
	if not folder.is_empty():
		await _capture(folder.path_join("hotel-lamp-on.png"))
	_click(level)
	await _ticks(4)
	_check(not lighting.is_on(table.id), "A second click turns the bedside lamp off")
	await _interact(player)
	_check(lighting.is_on(table.id), "E also toggles the bedside lamp from its prompt")
	lighting.set_circuit_on(table.id, false)
	if not folder.is_empty():
		await _capture_hotel(folder, hotel, level, player, entry)
	print("Gulf Port Hotel checks: %d failures" % _failures)
	quit(int(_failures > 0))


func _capture_hotel(folder: String, hotel: Hotel, level: Node, player: Player, entry: Door) -> void:
	level.call("_apply_lighting_preset", 2, false)
	var lighting := hotel.interior_lighting
	lighting.set_circuit_on(ROOM_SWITCH, true)
	lighting.set_circuit_on("L1:F_1:ceiling", true)
	await _view(folder, "hotel-king-room", hotel, player, Vector3(-6.30, 4.92, 6.82), Vector3(-8.72, 3.93, 4.15))
	await _view(folder, "hotel-twin-room", hotel, player, Vector3(0.0, 5.04, 7.51), Vector3(0.0, 3.7, 3.88))
	await _view(folder, "hotel-corridor", hotel, player, Vector3(8.6, 4.90, 2.29), Vector3(-7.3, 4.57, 2.28))
	await _view(folder, "hotel-reception", hotel, player, Vector3(-2.24, 1.69, 7.45), Vector3(-6.0, 0.96, 4.15))
	await _view(folder, "hotel-lounge", hotel, player, Vector3(2.35, 1.71, 6.96), Vector3(6.56, 0.78, 5.91))
	await _view(folder, "hotel-breakfast", hotel, player, Vector3(-5.05, 1.68, -2.08), Vector3(-7.47, 0.83, -6.57))
	entry.set_open(false, true)
	await _view(folder, "hotel-entrance", hotel, player, Vector3(0.95, 1.6, 11.65), Vector3(0.0, 1.24, 7.88))


func _view(folder: String, filename: String, hotel: Hotel, player: Player, at: Vector3, target: Vector3) -> void:
	player.global_position = hotel.to_global(at - Vector3.UP * 1.60)
	player.camera.global_position = hotel.to_global(at)
	player.camera.look_at(hotel.to_global(target))
	await _capture(folder.path_join(filename + ".png"))


func _click(level: Node) -> void:
	if DisplayServer.get_name() == "headless":
		level.set("_click_light_pending", true)
	else:
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
		var click := InputEventMouseButton.new()
		click.button_index = MOUSE_BUTTON_LEFT
		click.pressed = true
		level.call("_input", click)


func _ray(hotel: Hotel, start: Vector3, end: Vector3) -> Dictionary:
	return hotel.get_world_3d().direct_space_state.intersect_ray(
		PhysicsRayQueryParameters3D.create(hotel.to_global(start), hotel.to_global(end), 1))


func _interact(player: Player) -> void:
	var intent := Intent.new()
	intent.interact = true
	player.control_session.current_intent = intent
	await _ticks(24)
	intent.interact = false
	await _ticks(3)


func _capture(path: String) -> void:
	await _ticks(6)
	await RenderingServer.frame_post_draw
	_check(root.get_texture().get_image().save_png(path) == OK, "Capture " + path.get_file())


func _ticks(count: int) -> void:
	for _tick in count:
		await physics_frame


func _check(ok: bool, message: String) -> bool:
	if not ok:
		_failures += 1
		printerr("FAIL: ", message)
	return ok
