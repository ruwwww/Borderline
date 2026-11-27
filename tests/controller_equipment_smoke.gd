extends SceneTree

const ControlIntentScript = preload("res://control/control_intent.gd")
const ControlSessionScript = preload("res://control/control_session.gd")
const EquipmentComponentScript = preload("res://control/equipment_component.gd")
const PlayerScene = preload("res://player/player.tscn")

var _errors := 0


class ScriptedIntentSource:
	extends RefCounted
	var next_intent: ControlIntentScript = ControlIntentScript.new()

	func sample_intent(_delta: float) -> ControlIntentScript:
		return next_intent


func _init() -> void:
	call_deferred("_run")


func _run() -> void:
	# 1. ControlSession handoff clears stale intent
	var session := ControlSessionScript.new()
	var source_a := ScriptedIntentSource.new()
	source_a.next_intent.move = Vector2(0.0, -1.0)
	source_a.next_intent.sprint = true
	var dummy_actor := Node.new()
	root.add_child(dummy_actor)
	session.attach(dummy_actor, source_a)
	var sampled := session.step(1.0 / 60.0)
	_check(sampled.sprint and sampled.move.y < -0.5, "session samples active source intent")
	session.detach()
	_check(not session.current_intent.sprint and session.current_intent.move == Vector2.ZERO,
		"session clears stale intent on detach")
	dummy_actor.queue_free()

	# 2. Headless NPC EquipmentComponent (no camera)
	var npc_equip := EquipmentComponentScript.new()
	root.add_child(npc_equip)
	var npc_intent := ControlIntentScript.new()
	npc_equip.equip_preset(&"parcel")
	npc_equip.update_from_intent(npc_intent)
	_check(not npc_equip.can_sprint() and npc_equip.get_pose_tag() == &"carry_box",
		"NPC parcel blocks sprint and sets carry_box pose")
	npc_equip.equip_preset(&"ar_rifle")
	npc_intent.aim = true
	npc_equip.update_from_intent(npc_intent)
	_check(npc_equip.is_aiming and npc_equip.get_pose_tag() == &"rifle_aim",
		"NPC AR aim updates shared equipment state without a camera")
	npc_equip.queue_free()

	# 3. Player driven by ScriptedIntentSource on a flat floor
	var arena := StaticBody3D.new()
	var floor_shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(40.0, 1.0, 40.0)
	floor_shape.shape = box
	floor_shape.position = Vector3(0.0, -0.5, 0.0)
	arena.add_child(floor_shape)
	root.add_child(arena)

	var player := PlayerScene.instantiate()
	arena.add_child(player)
	await process_frame

	var scripted := ScriptedIntentSource.new()
	player.set_intent_source(scripted)
	scripted.next_intent.move = Vector2(0.0, -1.0)
	scripted.next_intent.sprint = true
	await _wait_ticks(45)
	var sprint_speed := Vector2(player.velocity.x, player.velocity.z).length()
	_check(sprint_speed > 3.6, "hands-free scripted sprint reaches sprint speed (got %.2f)" % sprint_speed)

	# Parcel: sprint blocked, slower speed
	player.equip_item(&"parcel")
	await _wait_ticks(45)
	var parcel_speed := Vector2(player.velocity.x, player.velocity.z).length()
	_check(parcel_speed > 1.4 and parcel_speed < 2.1,
		"parcel blocks sprint and lowers speed (got %.2f)" % parcel_speed)

	# AR rifle + aim: FOV narrows toward 50.0, strafe facing, sensitivity scaled
	player.equip_item(&"ar_rifle")
	scripted.next_intent.sprint = false
	scripted.next_intent.aim = true
	await _wait_ticks(35)
	_check(player.equipment.is_aiming and not player.equipment.is_scoped, "AR enters shoulder aim")
	_check(player.camera.fov < 54.0 and player.camera.fov > 48.0,
		"AR aim narrows FOV toward 50 (got %.2f)" % player.camera.fov)
	_check(is_equal_approx(player.equipment.get_sensitivity_scale(), 0.65),
		"AR aim scales look sensitivity")
	var ar_prop := player.equipment_presenter.find_child("AssaultRifleProp", true, false) as Node3D
	_check(ar_prop != null and ar_prop.visible, "AR presenter prop is visible when equipped")

	# Sniper rifle + scope: FOV narrows toward 22.0, sensitivity scaled to 0.28
	player.equip_item(&"sniper_rifle")
	scripted.next_intent.aim = true
	scripted.next_intent.focus_optic = true
	await _wait_ticks(45)
	_check(player.equipment.is_scoped, "sniper enters scoped optic mode")
	_check(player.camera.fov < 28.0,
		"sniper scope narrows FOV toward 22 (got %.2f)" % player.camera.fov)
	_check(is_equal_approx(player.equipment.get_sensitivity_scale(), 0.28),
		"sniper scope scales look sensitivity")
	var scope_layer: Node = player.equipment_presenter.find_child("ScopeReticleLayer", false, false)
	var scope_root := scope_layer.get_child(0) as Control if scope_layer else null
	_check(scope_root != null and scope_root.visible, "sniper scope reticle overlay is visible")

	# Stow back to hands_free: FOV recovers toward 66.0
	player.equip_item(&"hands_free")
	scripted.next_intent.aim = false
	scripted.next_intent.focus_optic = false
	await _wait_ticks(45)
	_check(player.camera.fov > 63.0 and player.equipment.can_sprint(),
		"stowing restores base FOV and sprint (got %.2f)" % player.camera.fov)

	arena.queue_free()
	await process_frame
	print("Controller equipment failures: ", _errors)
	quit(int(_errors > 0))


func _wait_ticks(count: int) -> void:
	for i in count:
		await physics_frame


func _check(ok: bool, label: String) -> void:
	if not ok:
		_errors += 1
		printerr("FAIL: ", label)
