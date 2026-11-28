extends SceneTree

const FloorPlan = preload("res://addons/enterable_buildings/floor_plan.gd")
const EnterableBuilding = preload("res://addons/enterable_buildings/enterable_building.gd")
const InteractiveDoor = preload("res://addons/enterable_buildings/interactive_door.gd")

var _failures := 0


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	await _test_doors_and_balcony("hotel")
	await _test_doors_and_balcony("apartment")
	print("Balcony & Door checks · %d failures" % _failures)
	quit(int(_failures > 0))


func _test_doors_and_balcony(kit: String) -> void:
	var b := EnterableBuilding.new()
	b.setup_baked("res://assets/buildings/" + kit, kit)
	root.add_child(b)
	await physics_frame

	b.update_observer(Vector3.ZERO)
	await physics_frame
	_check(b.is_content_loaded(), "%s FitOut loads near observer" % kit)

	var f1_doors: Array[Dictionary] = b.plan.doors_for_floor(1)
	var interior_cfg := {}
	var balcony_cfg := {}
	for d in f1_doors:
		if interior_cfg.is_empty() and str(d.get("kind", "")) == "interior" and str(d.get("mechanic", "")) == "hinged":
			interior_cfg = d
		if balcony_cfg.is_empty() and str(d.get("kind", "")) == "balcony" and str(d.get("mechanic", "")) == "sliding":
			balcony_cfg = d
	_check(not interior_cfg.is_empty(), "%s Floor 1 has hinged interior door" % kit)
	_check(not balcony_cfg.is_empty(), "%s Floor 1 has sliding balcony door" % kit)
	if interior_cfg.is_empty() or balcony_cfg.is_empty():
		b.queue_free()
		await process_frame
		return

	var body := CharacterBody3D.new()
	var col := CollisionShape3D.new()
	var cap := CapsuleShape3D.new()
	cap.radius = 0.32
	cap.height = 1.78
	col.shape = cap
	col.position.y = 0.89
	body.add_child(col)
	root.add_child(body)

	var y1 := b.plan.floor_elevation(1)

	# 1. Test closed hinged interior door blocks -> toggle() -> walk through
	var i_at := float(interior_cfg.at)
	var i_line := float(interior_cfg.line)
	var i_axis := str(interior_cfg.axis)
	var start_pos := Vector3(i_at, y1 + 0.12, i_line - 1.1) if i_axis == "x" else Vector3(i_line - 1.1, y1 + 0.12, i_at)
	var target_xz := Vector2(i_at, i_line + 1.1) if i_axis == "x" else Vector2(i_line + 1.1, i_at)
	body.position = start_pos
	await _settle(body)
	_check(body.is_on_floor(), "Walker lands on Floor 1 near hinged door")

	var int_door: InteractiveDoor = b.find_nearest_door(body.position, 2.4)
	_check(int_door != null and int_door.mechanic == "hinged" and not int_door.is_open, "Nearest hinged door found closed")
	_check(int_door != null and int_door.prompt_label() == "Open Door", "Hinged door prompt is 'Open Door'")

	await _walk_to(body, target_xz, 60)
	var crossed_while_closed := (body.position.z > i_line + 0.15) if i_axis == "x" else (body.position.x > i_line + 0.15)
	_check(not crossed_while_closed, "Closed hinged door blocks CharacterBody3D")

	int_door.toggle(body.position)
	await _wait_seconds(0.45)
	_check(int_door.is_open and int_door.prompt_label() == "Close Door", "Hinged door opens on toggle")
	await _walk_to(body, target_xz, 110)
	var crossed_while_open := (body.position.z > i_line + 0.5) if i_axis == "x" else (body.position.x > i_line + 0.5)
	_check(crossed_while_open and body.is_on_floor(), "Walker passes cleanly through opened hinged door")

	# 2. Test closed sliding balcony door blocks -> toggle() -> walk onto balcony -> balustrade stops
	var b_at := float(balcony_cfg.at)
	var b_line := float(balcony_cfg.line)
	var b_width := float(balcony_cfg.width)
	# Stand on the sliding-panel side (+X half) inside the room just before the wall
	var slide_pass_x := b_at + b_width * 0.24
	body.position = Vector3(slide_pass_x, y1 + 0.12, b_line - 1.0)
	await _settle(body)

	var bal_door: InteractiveDoor = b.find_nearest_door(body.position, 2.4)
	_check(bal_door != null and bal_door.mechanic == "sliding" and not bal_door.is_open, "Nearest sliding balcony door found closed")
	_check(bal_door != null and bal_door.prompt_label() == "Slide Balcony Door", "Sliding door prompt is 'Slide Balcony Door'")

	var balcony_z := b_line + 0.65
	await _walk_to(body, Vector2(slide_pass_x, balcony_z), 60)
	_check(body.position.z < b_line + 0.1, "Closed sliding balcony door blocks exit onto balcony (z=%.2f)" % body.position.z)

	bal_door.toggle(body.position)
	await _wait_seconds(0.45)
	_check(bal_door.is_open and bal_door.prompt_label() == "Close Balcony Door", "Sliding balcony door opens on toggle")

	await _walk_to(body, Vector2(slide_pass_x, balcony_z), 100)
	_check(body.is_on_floor() and absf(body.position.y - y1) < 0.15, "Walker stays grounded on Floor 1 balcony deck")
	_check(body.position.z > b_line + 0.35, "Walker steps out onto balcony (z=%.2f > %.2f)" % [body.position.z, b_line])

	# Keep walking outward toward the balcony edge -> balustrade must stop walker safely
	var beyond_balcony_z := b_line + b.plan.balcony_depth + 2.0
	await _walk_to(body, Vector2(slide_pass_x, beyond_balcony_z), 90)
	_check(body.is_on_floor() and absf(body.position.y - y1) < 0.15, "Balcony balustrade prevents falling off Floor 1")
	_check(body.position.z < b_line + b.plan.balcony_depth + 0.15, "Walker stopped inside balcony balustrade (z=%.2f)" % body.position.z)

	b.queue_free()
	body.queue_free()
	for i in 3:
		await physics_frame


func _settle(body: CharacterBody3D) -> void:
	for i in 12:
		body.velocity = Vector3(0, -2.5, 0)
		body.move_and_slide()
		await physics_frame


func _wait_seconds(sec: float) -> void:
	var frames := ceili(sec * 60.0)
	for i in frames:
		await process_frame
		await physics_frame


func _walk_to(body: CharacterBody3D, target_xz: Vector2, max_frames: int) -> void:
	for i in max_frames:
		var pos_xz := Vector2(body.position.x, body.position.z)
		var delta := target_xz - pos_xz
		if delta.length() < 0.15:
			break
		var dir := delta.normalized()
		body.velocity.x = dir.x * 3.0
		body.velocity.z = dir.y * 3.0
		if not body.is_on_floor():
			body.velocity.y -= 9.8 * (1.0 / 60.0)
		else:
			body.velocity.y = -0.1
		body.move_and_slide()
		await physics_frame


func _check(ok: bool, message: String) -> void:
	if not ok:
		_failures += 1
		printerr("FAIL: ", message)
