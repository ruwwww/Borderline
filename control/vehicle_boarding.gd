class_name VehicleBoarding
extends Node

## Car-stealing & vehicle boarding controller.
## Coordinates Player, ControlSession, SmartCameraRig, and TrafficManager so the player
## can press E near any NPC traffic car or parked DrivableCar to hijack/drive it and
## press E again to exit onto a physics-validated curb/ground position.

signal nearby_vehicle_changed(info: Dictionary)
signal boarding_changed(driving: bool, vehicle: Node3D, label: String)

@export var board_radius: float = 4.5
@export var exit_cooldown_seconds: float = 0.35
@export var require_clear_access := false

var _player: CharacterBody3D
var _traffic_manager: Node
var _ground_height_fn: Callable = Callable()
var _active_vehicle: Node3D = null
var _active_label: String = ""
var _nearby: Dictionary = {}
var _interact_blocked: bool = false
var _prev_interact: bool = false
var _exit_cooldown: float = 0.0
var _wait_interact_release: bool = false
var _capsule_shape: CapsuleShape3D = CapsuleShape3D.new()


func _init() -> void:
	_capsule_shape.radius = 0.32
	_capsule_shape.height = 1.78


func setup(player_node: CharacterBody3D, traffic_mgr: Node, ground_height_fn: Callable = Callable()) -> void:
	_player = player_node
	_traffic_manager = traffic_mgr
	_ground_height_fn = ground_height_fn
	_nearby = {}
	_prev_interact = false


func set_interact_blocked(blocked: bool) -> void:
	_interact_blocked = blocked


func is_driving() -> bool:
	return _active_vehicle != null and is_instance_valid(_active_vehicle)


func get_active_vehicle() -> Node3D:
	return _active_vehicle


func get_nearby_vehicle() -> Dictionary:
	return _nearby


func _unhandled_key_input(event: InputEvent) -> void:
	if (is_driving() and not bool(_player.get("developer_input_locked"))
			and event.is_action_pressed("vehicle_lights") and _active_vehicle.has_method("toggle_lights")):
		_active_vehicle.toggle_lights()
		get_viewport().set_input_as_handled()


func _physics_process(delta: float) -> void:
	if _player == null or not is_instance_valid(_player) or _traffic_manager == null or not is_instance_valid(_traffic_manager):
		return

	if _exit_cooldown > 0.0:
		_exit_cooldown = maxf(_exit_cooldown - delta, 0.0)

	var intent: RefCounted = _player.control_session.current_intent if _player.control_session != null else null
	var interact_now: bool = bool(intent.get("interact")) if intent != null else false
	var input_locked: bool = bool(_player.get("developer_input_locked"))

	if _wait_interact_release and not interact_now:
		_wait_interact_release = false

	if is_driving():
		if not _nearby.is_empty():
			_nearby = {}
			nearby_vehicle_changed.emit(_nearby)
		# If developer flight was toggled while driving, cleanly exit the vehicle first
		if bool(_player.get("developer_flying")):
			exit_vehicle()
			_prev_interact = interact_now
			return
		# Allow E exit via intent edge even if car didn't emit exit_requested yet
		if not input_locked and interact_now and not _prev_interact and not _wait_interact_release and _exit_cooldown <= 0.0:
			exit_vehicle()
		_prev_interact = interact_now
		return

	# On foot: poll nearest stealable vehicle
	var found: Dictionary = {}
	if not _interact_blocked and not bool(_player.get("developer_flying")):
		found = _traffic_manager.find_nearest_stealable(_player.global_position, board_radius)
	if require_clear_access and not found.is_empty():
		var eye := _player.global_position + Vector3.UP * 1.25
		var point: Vector3 = found.position + Vector3.UP
		var ray := PhysicsRayQueryParameters3D.create(eye, point, 1)
		var hit := _player.get_world_3d().direct_space_state.intersect_ray(ray)
		var vehicle: Node = found.target if found.target is Node else found.target.body
		if not hit.is_empty() and hit.collider != vehicle and not vehicle.is_ancestor_of(hit.collider):
			found = {}
	var changed := not _same_nearby(_nearby, found)
	_nearby = found
	if changed:
		nearby_vehicle_changed.emit(_nearby)

	if not input_locked and not _interact_blocked and not bool(_player.get("developer_flying")):
		if interact_now and not _prev_interact and not _wait_interact_release and not _nearby.is_empty():
			board_target(_nearby.get("target"))

	_prev_interact = interact_now


func try_board_nearest() -> Node3D:
	if is_driving() or _player == null or _traffic_manager == null:
		return null
	var found: Dictionary = _traffic_manager.find_nearest_stealable(_player.global_position, board_radius)
	if found.is_empty():
		return null
	return board_target(found.get("target"))


func board_target(target: Variant) -> Node3D:
	if is_driving() or target == null or _player == null or _traffic_manager == null:
		return null
	var eject_parent: Node = _player.get_parent() if _player.get_parent() != null else self
	var car: Node3D = _traffic_manager.steal_or_board(target, eject_parent) as Node3D
	if car == null or not is_instance_valid(car):
		return null

	_active_vehicle = car
	_active_label = String(_traffic_manager.get_vehicle_label(car))
	if _active_label.is_empty():
		_active_label = "Vehicle"

	# Occupy vehicle, enable controls, and bind shared ControlSession so W/S/A/D/Space/Mouse/E/F5 flow seamlessly
	if car.has_method("set_occupied"):
		car.set_occupied(true)
	if car.has_method("set_controls_enabled"):
		car.set_controls_enabled(true)
	if "_prev_intent_interact" in car:
		car._prev_intent_interact = true
	if car.has_method("set_control_session") and _player.control_session != null:
		car.set_control_session(_player.control_session)
	if car.has_signal("exit_requested") and not car.exit_requested.is_connected(_on_vehicle_exit_requested):
		car.exit_requested.connect(_on_vehicle_exit_requested)

	# Hide player body & hand SmartCameraRig over to vehicle (disabling car.cam.current)
	_player.enter_vehicle_state(car)
	_exit_cooldown = exit_cooldown_seconds
	_wait_interact_release = true
	_nearby = {}
	nearby_vehicle_changed.emit(_nearby)
	boarding_changed.emit(true, car, _active_label)
	return car


func exit_vehicle() -> bool:
	if not is_driving() or _player == null:
		return false
	var car := _active_vehicle
	var exit_pos := _find_safe_exit_position(car)

	if car.has_signal("exit_requested") and car.exit_requested.is_connected(_on_vehicle_exit_requested):
		car.exit_requested.disconnect(_on_vehicle_exit_requested)
	if car.has_method("set_control_session"):
		car.set_control_session(null)
	if car.has_method("set_intent_source"):
		car.set_intent_source(null)
	if car.has_method("clear_intent_source"):
		car.clear_intent_source()
	if car.has_method("set_controls_enabled"):
		car.set_controls_enabled(false)
	if car.has_method("set_occupied"):
		car.set_occupied(false)

	_active_vehicle = null
	_active_label = ""
	_wait_interact_release = true
	_exit_cooldown = exit_cooldown_seconds

	_player.exit_vehicle_state(exit_pos)
	if _traffic_manager != null and is_instance_valid(_traffic_manager) and _traffic_manager.has_method("release_vehicle"):
		_traffic_manager.release_vehicle(car)

	boarding_changed.emit(false, null, "")
	return true


func _on_vehicle_exit_requested(car: Node3D) -> void:
	if car != _active_vehicle:
		return
	if _exit_cooldown > 0.0 or _wait_interact_release:
		return
	exit_vehicle()


func _find_safe_exit_position(car: Node3D) -> Vector3:
	var spec: Dictionary = car.get("spec") if "spec" in car and car.get("spec") is Dictionary else {}
	var half_w := float(spec.get("body_w", 1.90)) * 0.5 + 0.90
	var half_l := float(spec.get("body_len", 4.40)) * 0.5 + 1.15
	var body_h := float(spec.get("body_h", 1.45))

	var basis := car.global_transform.basis
	var origin := car.global_position
	var right_flat := Vector3(basis.x.x, 0.0, basis.x.z)
	if right_flat.length_squared() < 0.001:
		right_flat = Vector3.RIGHT
	else:
		right_flat = right_flat.normalized()
	var fwd_flat := Vector3(basis.z.x, 0.0, basis.z.z)
	if fwd_flat.length_squared() < 0.001:
		fwd_flat = Vector3.BACK
	else:
		fwd_flat = fwd_flat.normalized()

	# Candidate order: left door (+X in +Z forward frame), right door (-X), rear (-Z), front (+Z)
	var candidates: Array[Vector3] = [
		origin + right_flat * half_w,
		origin - right_flat * half_w,
		origin - fwd_flat * half_l,
		origin + fwd_flat * half_l,
	]

	var world := _player.get_world_3d()
	var space := world.direct_space_state if world != null else null
	var exclude_rids: Array[RID] = []
	if _player is CollisionObject3D:
		exclude_rids.append(_player.get_rid())
	var floor_exclude: Array[RID] = exclude_rids.duplicate()
	if car is CollisionObject3D:
		floor_exclude.append(car.get_rid())

	for cand in candidates:
		var ground_y := origin.y
		var floor_ok := true
		if space != null:
			var ray := PhysicsRayQueryParameters3D.create(
				Vector3(cand.x, origin.y + 2.4, cand.z),
				Vector3(cand.x, origin.y - 4.0, cand.z),
				1,
				floor_exclude
			)
			var hit := space.intersect_ray(ray)
			if not hit.is_empty():
				ground_y = float(hit["position"].y)
				floor_ok = float(hit["normal"].y) >= 0.65
			elif _ground_height_fn.is_valid():
				ground_y = float(_ground_height_fn.call(Vector2(cand.x, cand.z)))
		elif _ground_height_fn.is_valid():
			ground_y = float(_ground_height_fn.call(Vector2(cand.x, cand.z)))

		if not floor_ok:
			continue

		var spawn_pos := Vector3(cand.x, ground_y + 0.06, cand.z)
		if space != null:
			var shape_q := PhysicsShapeQueryParameters3D.new()
			shape_q.shape = _capsule_shape
			shape_q.transform = Transform3D(Basis.IDENTITY, spawn_pos + Vector3(0.0, 0.92, 0.0))
			shape_q.collision_mask = 1
			shape_q.exclude = exclude_rids
			shape_q.collide_with_areas = false
			if not space.intersect_shape(shape_q, 1).is_empty():
				continue
		return spawn_pos

	# Roof fallback if completely boxed in on all 4 sides
	var fallback_y := origin.y + body_h + 0.55
	if _ground_height_fn.is_valid():
		fallback_y = maxf(fallback_y, float(_ground_height_fn.call(Vector2(origin.x, origin.z))) + body_h + 0.55)
	return Vector3(origin.x, fallback_y, origin.z)


static func _same_nearby(a: Dictionary, b: Dictionary) -> bool:
	if a.is_empty() and b.is_empty():
		return true
	if a.is_empty() != b.is_empty():
		return false
	return a.get("target") == b.get("target") and a.get("label") == b.get("label") and a.get("occupied") == b.get("occupied")
