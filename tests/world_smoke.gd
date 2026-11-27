extends SceneTree

var failures := 0


func _initialize() -> void:
	call_deferred("_run")


func check(value: bool, what: String) -> void:
	if not value:
		failures += 1
		printerr("FAIL: ", what)


func frames(count: int) -> void:
	for i in count:
		await process_frame


func press(code: Key) -> void:
	var event := InputEventKey.new()
	event.physical_keycode = code
	event.pressed = true
	Input.parse_input_event(event)
	await process_frame
	event = InputEventKey.new()
	event.physical_keycode = code
	Input.parse_input_event(event)
	await process_frame


func mouse_button(code: MouseButton, at: Vector2, down: bool) -> void:
	var event := InputEventMouseButton.new()
	event.position = at
	event.global_position = at
	event.button_index = code
	event.pressed = down
	root.push_input(event, true)
	await process_frame


func travel(player: CharacterBody3D, action: StringName, axis: int, target: float) -> void:
	var before := player.position[axis]
	var moving_toward := signf(target - before)
	Input.action_press("sprint")
	Input.action_press(action)
	for i in 1050:
		if (target - player.position[axis]) * moving_toward <= 0.0:
			break
		await physics_frame
	Input.action_release(action)
	Input.action_release("sprint")
	await frames(32)
	print(action, " -> ", player.position)
	check(absf(target - player.position[axis]) < 1.1, str(action) + " reaches " + str(target))


func _run() -> void:
	var level = load("res://world/ban_klang.tscn").instantiate()
	root.add_child(level)
	await frames(30)
	var player: CharacterBody3D = level.get_node("Player")
	var map_layer = level.get_node("WorldMap")
	var objective: Label = level.get_node("HUD/Margin/Guide/Stack/Objective")
	var prompt: Label = level.get_node("HUD/Margin/Guide/Stack/Interaction")
	var desk: Area3D = level.get_node("FreightWarehouse/DispatchDesk")
	var player_id := player.get_instance_id()
	check(player.get_node("Avatar").find_child("AnimationPlayer", true, false) != null, "imported avatar animation present")
	check(player.is_on_floor(), "player is grounded")
	check(map_layer._map.points.any(func(point: Dictionary) -> bool: return point.id == &"dispatch") and
		map_layer._map.points.any(func(point: Dictionary) -> bool: return point.id == &"shelter"),
		"district and countryside POIs registered")
	check(map_layer._mini.areas.size() >= 10, "real world map footprints registered")
	check(map_layer._mini.size.x > 150, "minimap has a viewport")
	await press(KEY_E)
	check(objective.text == "Find the dispatch desk", "E cannot interact outside")
	await travel(player,"move_forward",2,-5.9)
	check(prompt.text == "E  Check manifest", "walked through bay to dispatch prompt")
	check(desk.has_overlapping_bodies(), "player is in the desk area")
	await press(KEY_Q)
	check(player._shoulder == -1.0, "Q swaps camera shoulder")
	await press(KEY_M)
	check(paused and map_layer._overlay.visible, "M opens full map and pauses world")
	var view = map_layer._map
	var middle: Vector2 = view.get_global_rect().get_center()
	await mouse_button(MOUSE_BUTTON_WHEEL_UP, middle, true)
	check(view._zoom > 1.0, "mouse wheel zooms the map")
	var old_pan: Vector2 = view._pan
	await mouse_button(MOUSE_BUTTON_LEFT, middle, true)
	var drag := InputEventMouseMotion.new()
	drag.position = middle + Vector2(34,0)
	drag.global_position = drag.position
	drag.relative = Vector2(34,0)
	drag.button_mask = MOUSE_BUTTON_MASK_LEFT
	root.push_input(drag, true)
	await process_frame
	await mouse_button(MOUSE_BUTTON_LEFT, drag.position, false)
	check(view._pan.distance_to(old_pan) > 1.0 and not map_layer._has_waypoint, "drag pans and is distinguished from a click")
	var screen: Vector2 = view.get_global_rect().position + view._to_screen(Vector2(27,-21.75))
	await mouse_button(MOUSE_BUTTON_LEFT,screen,true)
	await mouse_button(MOUSE_BUTTON_LEFT,screen,false)
	check(map_layer._has_waypoint and map_layer._waypoint.distance_to(Vector2(27,-21.75)) < .8, "map click sets exact world waypoint")
	await press(KEY_M)
	check(not paused and not map_layer._overlay.visible, "M resumes world")
	await press(KEY_E)
	check(objective.text == "Continue to customs", "reading the manifest changes mission")
	check(map_layer._mission_id == &"customs", "customs replaces dispatch mission marker")
	await travel(player,"move_back",2,14.0)
	await travel(player,"move_right",0,27.0)
	await travel(player,"move_forward",2,-20.4)
	check(objective.text == "Deliver the cleared manifest to Civic Plaza" and map_layer._mission_id == &"civic_plaza",
		"customs advances the mission to downtown")
	check(level.get_node("Player").get_instance_id() == player_id and root.get_child(0) == level, "same level and player throughout")
	check(level.get_node("PlayerWaypoint").visible and map_layer._has_waypoint, "waypoint persists through traversal")
	await press(KEY_M)
	check(paused,"map opens again at customs")
	await mouse_button(MOUSE_BUTTON_RIGHT, view.get_global_rect().get_center(),true)
	await mouse_button(MOUSE_BUTTON_RIGHT, view.get_global_rect().get_center(),false)
	check(not map_layer._has_waypoint and not level.get_node("PlayerWaypoint").visible, "right click clears waypoint")
	check(failures == 0, "all checks passed")
	print("End-to-end failures: ",failures)
	quit(0 if failures == 0 else 1)
