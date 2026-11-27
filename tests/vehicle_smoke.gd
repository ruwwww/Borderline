extends SceneTree

## Standalone smoke test for addons/vehicle_system/:
##   1) VehicleCatalog specs, bay-fit checks, and pick_type
##   2) VehicleBodyBuilder traffic node & GeoBuffer-compatible emission
##   3) DrivableCar physics (acceleration, camera alignment, turn stability)
##   4) ControlIntent / ControlSession driver adapter integration
##   5) All 7 vehicle types driving + display_mode -> driving transition

const VehCat := preload("res://addons/vehicle_system/vehicle_catalog.gd")
const VehBuilder := preload("res://addons/vehicle_system/vehicle_body_builder.gd")
const DrivableCarScript := preload("res://addons/vehicle_system/drivable_car.gd")
const ControlIntentScript := preload("res://control/control_intent.gd")
const ControlSessionScript := preload("res://control/control_session.gd")

var _errors := 0


class MockGeoBuf:
	extends RefCounted
	var box_count := 0

	func box(_origin: Vector3, _basis: Basis, _size: Vector3, _col: Color, _bottom: bool = false) -> void:
		box_count += 1


class ScriptedVehicleIntentSource:
	extends RefCounted
	var next_intent: ControlIntentScript = ControlIntentScript.new()

	func sample_intent(_delta: float) -> ControlIntentScript:
		return next_intent


func _init() -> void:
	call_deferred("_run")


func _run() -> void:
	# 1. Catalog specs, bay-fit, and pick_type
	var seen_lengths := {}
	for tname in VehCat.TYPE_ORDER:
		var sp := VehCat.spec_for(tname)
		_check(
			float(sp["length"]) > 3.0 and float(sp["width"]) > 1.4 and float(sp["height"]) > 1.2 and float(sp["mass"]) >= 900.0,
			"valid VehicleCatalog dims for %s" % tname
		)
		seen_lengths[tname] = float(sp["length"])
		var fit_big := VehCat.fits_bay(tname, 2.7, 5.6)
		_check(bool(fit_big["fits"]), "oversized bay accepts %s" % tname)
		if tname == "PICKUP_DOUBLE":
			var fit_std := VehCat.fits_bay(tname, 2.5, 5.0)
			_check(not bool(fit_std["fits"]) and bool(fit_std["requires_oversize"]),
				"PICKUP_DOUBLE flags requires_oversize on 5.0m bay")

		var paint_b := MockGeoBuf.new()
		var glass_b := MockGeoBuf.new()
		var tire_b := MockGeoBuf.new()
		VehBuilder.build_into_geobuf(paint_b, glass_b, tire_b, Vector3.ZERO, 0.0, Color("#ef4444"), tname)
		_check(paint_b.box_count > 0 and glass_b.box_count > 0 and tire_b.box_count > 0,
			"build_into_geobuf emits boxes for %s" % tname)

	var rng := RandomNumberGenerator.new()
	rng.seed = 42
	_check(VehCat.TYPE_ORDER.has(VehCat.pick_type(rng, "Industrial")), "pick_type returns valid catalog type")
	print("VEH_CATALOG_OK | types=", VehCat.TYPE_ORDER.size(), " lengths=", seen_lengths)

	# 1b. Iconic "pickup" spec & mesh build
	var pickup_sp := VehCat.spec_for("pickup")
	_check(String(pickup_sp["type"]) == "pickup" and String(pickup_sp["label"]) == "Pickup" and float(pickup_sp["bed_len"]) > 1.5,
		"VehicleCatalog has distinct pickup spec with cargo bed")
	var pickup_dummy := Node3D.new()
	root.add_child(pickup_dummy)
	var pickup_node := VehBuilder.build_traffic_node(pickup_dummy, Color("#f8fafc"), "pickup")
	_check(pickup_node.get("mesh") is MeshInstance3D, "VehicleBodyBuilder builds pickup traffic mesh")
	pickup_dummy.queue_free()

	# 2. Traffic node builder (single merged ArrayMesh, shadow-off, distance-culled)
	var traffic_dummy := Node3D.new()
	root.add_child(traffic_dummy)
	var lamps := VehBuilder.build_traffic_node(traffic_dummy, Color("#3b82f6"), "SUV")
	var traffic_mesh := lamps.get("mesh") as MeshInstance3D
	_check(traffic_mesh != null and traffic_mesh.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_OFF and traffic_mesh.visibility_range_end > 0.0,
		"build_traffic_node creates single batched shadow-off distance-culled MeshInstance3D")
	traffic_dummy.queue_free()

	# 3. Physics floor for driving tests
	var floor_body := StaticBody3D.new()
	var f_col := CollisionShape3D.new()
	var f_box := BoxShape3D.new()
	f_box.size = Vector3(400.0, 2.0, 400.0)
	f_col.shape = f_box
	f_col.position = Vector3(0.0, -1.0, 0.0)
	floor_body.add_child(f_col)
	root.add_child(floor_body)

	# 4. ControlIntent / ControlSession driver adapter test
	var adapter_car := DrivableCarScript.new()
	adapter_car.position = Vector3(0.0, 0.4, 0.0)
	root.add_child(adapter_car)
	await physics_frame

	var exit_hits := [0]
	adapter_car.exit_requested.connect(func(_c) -> void: exit_hits[0] += 1)
	adapter_car.set_occupied(true)

	var session := ControlSessionScript.new()
	var intent_source := ScriptedVehicleIntentSource.new()
	session.attach(adapter_car, intent_source)
	adapter_car.set_control_session(session)

	# 4a. Throttle forward via ControlIntent.throttle
	intent_source.next_intent.throttle = 1.0
	intent_source.next_intent.steer = 0.0
	intent_source.next_intent.brake = 0.0
	await _wait_ticks(80)
	var fwd_speed := adapter_car.linear_velocity.dot(adapter_car.global_transform.basis.z)
	_check(fwd_speed > 5.0, "ControlIntent throttle accelerates car forward (speed=%.2f)" % fwd_speed)

	# Camera alignment behind car
	var cam: Camera3D = adapter_car.cam
	var cam_fwd := -cam.global_transform.basis.z
	var cam_fwd_xz := Vector3(cam_fwd.x, 0.0, cam_fwd.z).normalized()
	var vel_xz := Vector3(adapter_car.linear_velocity.x, 0.0, adapter_car.linear_velocity.z).normalized()
	var align := cam_fwd_xz.dot(vel_xz)
	var behind := (cam.global_position - adapter_car.global_position).dot(vel_xz)
	_check(align >= 0.85, "camera forward aligns with velocity (dot=%.3f)" % align)
	_check(behind <= -2.0, "camera sits behind car (behind=%.2f)" % behind)

	# 4b. Steer left via ControlIntent.steer without flipping
	intent_source.next_intent.steer = 1.0
	for _i in range(60):
		await physics_frame
		if adapter_car.global_transform.basis.y.y < 0.88:
			_check(false, "car rolled during ControlIntent turn (up_y=%.3f)" % adapter_car.global_transform.basis.y.y)
			break
	_check(adapter_car.global_transform.basis.z.x > 0.35,
		"ControlIntent steer=1.0 turns car left (fwd_x=%.3f)" % adapter_car.global_transform.basis.z.x)

	# 4c. Brake via ControlIntent.brake
	var speed_before_brake := adapter_car.linear_velocity.length()
	intent_source.next_intent.throttle = 0.0
	intent_source.next_intent.steer = 0.0
	intent_source.next_intent.brake = 1.0
	await _wait_ticks(50)
	_check(adapter_car.linear_velocity.length() < speed_before_brake * 0.6,
		"ControlIntent brake slows car (before=%.2f after=%.2f)" % [speed_before_brake, adapter_car.linear_velocity.length()])

	# 4d. Interact edge triggers exit_requested
	intent_source.next_intent.interact = true
	await _wait_ticks(2)
	intent_source.next_intent.interact = false
	await _wait_ticks(2)
	_check(exit_hits[0] == 1, "ControlIntent interact edge emits exit_requested once (got %d)" % exit_hits[0])

	# 4e. Detach / clear_intent_source + controls_enabled=false ignores held move_forward
	session.detach()
	adapter_car.clear_intent_source()
	adapter_car.set_occupied(false)
	adapter_car.set_controls_enabled(false)
	await _wait_ticks(15)
	var parked_anchor := adapter_car.global_position
	Input.action_press("move_forward")
	await _wait_ticks(30)
	Input.action_release("move_forward")
	_check(is_zero_approx(adapter_car.engine_force) and adapter_car.global_position.distance_to(parked_anchor) < 0.05,
		"unoccupied DrivableCar (controls_enabled=false) ignores held move_forward (moved=%.3fm)" % adapter_car.global_position.distance_to(parked_anchor))
	_check(not adapter_car.driver_adapter.has_active_session(), "clear_intent_source detaches active session")
	_check(adapter_car.get_exit_position().y > adapter_car.global_position.y, "get_exit_position returns valid offset")

	# 4f. Move fallback (move.y = -1.0 -> forward) via set_intent_source
	var move_source := ScriptedVehicleIntentSource.new()
	move_source.next_intent.move = Vector2(0.0, -1.0)
	adapter_car.set_controls_enabled(true)
	adapter_car.set_intent_source(move_source)
	await _wait_ticks(50)
	_check(adapter_car.linear_velocity.length() > 2.5,
		"ControlIntent.move fallback accelerates car (speed=%.2f)" % adapter_car.linear_velocity.length())
	adapter_car.clear_intent_source()
	adapter_car.queue_free()
	await process_frame

	# 5. All 7 vehicle types with use_test_inputs + display_mode -> driving transition
	var drive_report: Array[String] = []
	var signal_hits := [0]
	for ti in range(VehCat.TYPE_ORDER.size()):
		var tname := String(VehCat.TYPE_ORDER[ti])
		var sp := VehCat.spec_for(tname)
		var car := DrivableCarScript.new()
		car.vehicle_type = tname
		car.display_mode = true
		car.display_slot_id = ti
		car.car_color = (sp["palette"] as Array)[0]
		car.position = Vector3(float(ti) * 4.5 - 12.0, 0.25, 0.0)
		car.driving_started.connect(func(_c) -> void: signal_hits[0] += 1)
		root.add_child(car)
		await physics_frame

		car.freeze = false
		car.set_occupied(true)
		_check(not car.display_mode, "set_occupied(true) clears display_mode for %s" % tname)
		car.use_test_inputs = true
		car.test_throttle = 1.0
		car.test_steer = 0.0
		await _wait_ticks(75)
		car.use_test_inputs = false
		car.set_occupied(false)

		var dist_z := car.global_position.z
		var up_y := car.global_transform.basis.y.y
		_check(dist_z >= 5.0 and up_y >= 0.94,
			"%s drives forward upright (dist_z=%.1f up_y=%.3f)" % [tname, dist_z, up_y])
		drive_report.append("%s:%.1fm" % [tname, dist_z])
		car.queue_free()
		await process_frame

	_check(signal_hits[0] == VehCat.TYPE_ORDER.size(),
		"driving_started emitted for all %d types (got %d)" % [VehCat.TYPE_ORDER.size(), signal_hits[0]])

	floor_body.queue_free()
	await process_frame
	print("VEH_SMOKE_OK | physics=", " ".join(drive_report), " | failures=", _errors)
	quit(int(_errors > 0))


func _wait_ticks(count: int) -> void:
	for _i in range(count):
		await physics_frame


func _check(ok: bool, label: String) -> void:
	if not ok:
		_errors += 1
		printerr("FAIL: ", label)
