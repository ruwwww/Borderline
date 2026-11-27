class_name VehicleDriverAdapter
extends RefCounted

## Optional adapter bridging Borderline's ControlIntent / ControlSession
## (res://control/control_intent.gd, res://control/control_session.gd) to DrivableCar.
## Safe to use standalone even if ControlSession is not attached.

var session: RefCounted = null
var _owns_session: bool = false
var _last_intent: RefCounted = null


func attach_source(actor: Node, source: RefCounted) -> void:
	if source == null:
		detach()
		return
	if session == null:
		var session_script := load("res://control/control_session.gd") as Script
		if session_script == null:
			push_warning("VehicleDriverAdapter: res://control/control_session.gd not found")
			return
		session = session_script.new()
		_owns_session = true
	session.attach(actor, source)


func bind_session(external_session: RefCounted) -> void:
	session = external_session
	_owns_session = false
	_last_intent = null


func detach() -> void:
	if session != null and session.has_method("detach") and _owns_session:
		session.detach()
	if _owns_session:
		session = null
	_last_intent = null


func has_active_session() -> bool:
	return session != null and session.get("intent_source") != null


func step(delta: float) -> Dictionary:
	if session == null or not session.has_method("step"):
		return {}
	var intent: RefCounted = session.step(delta)
	_last_intent = intent
	return extract_controls(intent)


static func extract_controls(intent: RefCounted) -> Dictionary:
	if intent == null:
		return {
			"throttle": 0.0,
			"brake": 0.0,
			"steer": 0.0,
			"handbrake": false,
			"look_delta": Vector2.ZERO,
			"interact": false,
		}
	var throttle := float(intent.get("throttle")) if intent.get("throttle") != null else 0.0
	var brake := float(intent.get("brake")) if intent.get("brake") != null else 0.0
	var steer := float(intent.get("steer")) if intent.get("steer") != null else 0.0
	var move_val: Variant = intent.get("move")
	if move_val is Vector2:
		var move := move_val as Vector2
		if is_zero_approx(throttle) and not is_zero_approx(move.y):
			throttle = -move.y
		if is_zero_approx(steer) and not is_zero_approx(move.x):
			steer = -move.x
	var look_val: Variant = intent.get("look_delta")
	var look_delta: Vector2 = look_val if look_val is Vector2 else Vector2.ZERO
	var interact := bool(intent.get("interact")) if intent.get("interact") != null else false
	return {
		"throttle": clampf(throttle, -1.0, 1.0),
		"brake": clampf(brake, 0.0, 1.0),
		"steer": clampf(steer, -1.0, 1.0),
		"handbrake": brake >= 0.99,
		"look_delta": look_delta,
		"interact": interact,
	}
