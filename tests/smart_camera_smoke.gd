extends SceneTree

const ControlIntentScript = preload("res://control/control_intent.gd")
const SmartCameraRigScript = preload("res://addons/smart_camera/smart_camera_rig.gd")
const PlayerScene = preload("res://player/player.tscn")

var _errors := 0


class ScriptedIntentSource:
	extends RefCounted
	var next_intent: ControlIntentScript = ControlIntentScript.new()

	func sample_intent(_delta: float) -> ControlIntentScript:
		var out: ControlIntentScript = next_intent.duplicate_intent()
		# Clear one-shot triggers automatically after sampling
		next_intent.swap_shoulder = false
		next_intent.cycle_camera_mode = false
		next_intent.equip_preset_request = &""
		next_intent.look_delta = Vector2.ZERO
		return out


func _init() -> void:
	call_deferred("_run")


func _run() -> void:
	var arena := Node3D.new()
	root.add_child(arena)
	_add_static_box(arena, "Floor", Vector3(0.0, -0.5, 0.0), Vector3(60.0, 1.0, 60.0))

	var player := PlayerScene.instantiate()
	arena.add_child(player)
	await _wait_ticks(4)

	var scripted := ScriptedIntentSource.new()
	player.set_intent_source(scripted)
	var rig: SmartCameraRigScript = player.camera_rig
	var cam: Camera3D = player.camera

	# 1. Verify GL Compatibility-safe avatar setup (Layer 2 + pixel dither fade; props on Layer 1)
	var avatar_mesh := player.avatar.find_child("casual-walker", true, false) as MeshInstance3D
	_check(avatar_mesh != null, "CasualWalker mesh found on Avatar")
	if avatar_mesh != null:
		var layer2_bit := 1 << (rig.avatar_render_layer - 1)
		_check(avatar_mesh.layers == layer2_bit, "Avatar mesh assigned to render Layer 2 (got %d)" % avatar_mesh.layers)
		var mat := avatar_mesh.get_active_material(0) as BaseMaterial3D
		_check(mat != null and mat.distance_fade_mode == BaseMaterial3D.DISTANCE_FADE_PIXEL_DITHER,
			"Avatar material configured with GL Compatibility-safe DISTANCE_FADE_PIXEL_DITHER")
	var ar_prop := player.equipment_presenter.find_child("AssaultRifleProp", true, false) as Node3D
	var prop_mesh := ar_prop.get_child(0) as MeshInstance3D if ar_prop and ar_prop.get_child_count() > 0 else null
	_check(prop_mesh != null and prop_mesh.layers == 1, "Equipment presenter props stay on render Layer 1")

	# 2. Mode 1: 3P-Back baseline
	await _wait_ticks(15)
	_check(rig.mode == SmartCameraRigScript.Mode.THIRD_PERSON_BACK, "Starts in THIRD_PERSON_BACK")
	_check(is_zero_approx(cam.h_offset) and is_zero_approx(cam.v_offset), "Camera3D h_offset/v_offset remain 0.0")
	_check(cam.global_position.z > player.global_position.z + 2.0,
		"3P-Back camera sits behind player (z=%.2f)" % cam.global_position.z)
	_check((-cam.global_basis.z).z < -0.7, "3P-Back camera looks forward (-Z)")
	_check(not rig.is_avatar_hidden(), "Avatar visible in open 3P-Back")

	# 3. Mode 2: Cycle to 3P-Front (Minecraft F5 style)
	scripted.next_intent.cycle_camera_mode = true
	await _wait_ticks(45)
	_check(rig.mode == SmartCameraRigScript.Mode.THIRD_PERSON_FRONT, "First cycle enters THIRD_PERSON_FRONT")
	_check(cam.global_position.z < player.global_position.z - 1.8,
		"3P-Front camera orbits in front of player (z=%.2f)" % cam.global_position.z)
	_check((-cam.global_basis.z).z > 0.7, "3P-Front camera faces back toward character (+Z)")
	_check(not rig.is_avatar_hidden(), "Avatar visible in open 3P-Front")

	# 4. ADS & Scope override from 3P-Front, then restore
	player.equip_item(&"ar_rifle")
	scripted.next_intent.aim = true
	await _wait_ticks(35)
	_check(rig.get_effective_mode() == SmartCameraRigScript.Mode.THIRD_PERSON_BACK,
		"Aiming in 3P-Front temporarily yields to 3P-Back")
	_check(cam.global_position.z > player.global_position.z + 0.8 and cam.fov < 54.0,
		"ADS from 3P-Front moves camera behind shoulder and narrows FOV (z=%.2f, fov=%.1f)" % [cam.global_position.z, cam.fov])

	player.equip_item(&"sniper_rifle")
	scripted.next_intent.aim = true
	scripted.next_intent.focus_optic = true
	await _wait_ticks(40)
	_check(rig.get_effective_mode() == SmartCameraRigScript.Mode.FIRST_PERSON,
		"Scoped optic forces FIRST_PERSON effective mode")
	_check(rig.is_avatar_hidden() and cam.fov < 28.0,
		"Scoped optic hides avatar and narrows FOV toward 22 (fov=%.1f)" % cam.fov)

	player.equip_item(&"hands_free")
	scripted.next_intent.aim = false
	scripted.next_intent.focus_optic = false
	await _wait_ticks(45)
	_check(rig.mode == SmartCameraRigScript.Mode.THIRD_PERSON_FRONT and rig.get_effective_mode() == SmartCameraRigScript.Mode.THIRD_PERSON_FRONT,
		"Releasing aim/scope restores THIRD_PERSON_FRONT")
	_check(cam.global_position.z < player.global_position.z - 1.5,
		"Camera returns in front of player after releasing ADS/scope (z=%.2f)" % cam.global_position.z)

	# 5. Mode 3: Cycle to 1P (eye height, wide ±85° pitch, avatar masked on Layer 2)
	scripted.next_intent.cycle_camera_mode = true
	await _wait_ticks(20)
	_check(rig.mode == SmartCameraRigScript.Mode.FIRST_PERSON, "Second cycle enters FIRST_PERSON")
	_check(rig.is_avatar_hidden(), "1P masks avatar Layer 2 out of camera cull_mask")
	_check((cam.cull_mask & (1 << (rig.avatar_render_layer - 1))) == 0, "Camera3D.cull_mask clears Layer 2 in 1P")
	_check(absf(cam.global_position.y - (player.global_position.y + 1.62)) < 0.05,
		"1P camera sits at eye height 1.62m (got %.2f)" % (cam.global_position.y - player.global_position.y))
	rig.set_look_angles(0.0, 1.35)
	await _wait_ticks(3)
	_check(rig.pitch > 1.25, "1P supports wide upward pitch up to ±85 deg (got %.2f)" % rig.pitch)

	# Cycle back to 3P-Back and verify pitch re-clamps cleanly
	scripted.next_intent.cycle_camera_mode = true
	await _wait_ticks(30)
	_check(rig.mode == SmartCameraRigScript.Mode.THIRD_PERSON_BACK, "Third cycle wraps back to THIRD_PERSON_BACK")
	_check(rig.pitch <= rig.profile_back.pitch_max + 0.05, "Leaving 1P re-clamps pitch into 3P envelope (got %.2f)" % rig.pitch)
	_check(not rig.is_avatar_hidden(), "Avatar visible again after returning to 3P-Back")
	rig.set_look_angles(0.0, -0.24)
	await _wait_ticks(10)

	# 6. Narrow 1.25m stairwell corridor + 2.45m lintel: wall-aware shoulder bias & ZERO wall penetration
	var corridor := Node3D.new()
	arena.add_child(corridor)
	# 1.25m clear interior width: left wall inner face x = -0.625, right wall inner face x = +0.625
	_add_static_box(corridor, "LeftWall", Vector3(-0.775, 1.7, 0.0), Vector3(0.30, 3.4, 12.0))
	_add_static_box(corridor, "RightWall", Vector3(0.775, 1.7, 0.0), Vector3(0.30, 3.4, 12.0))
	# Doorway lintel at z = +1.0, bottom face y = 2.45m
	_add_static_box(corridor, "DoorLintel", Vector3(0.0, 2.95, 1.0), Vector3(1.50, 1.0, 0.22))

	# Hug right wall (player center x = +0.28 -> only 0.345m from right wall, valid for 0.32m capsule)
	player.global_position = Vector3(0.28, 0.0, 0.0)
	player.reset_physics_interpolation()
	rig.snap_to_target()
	await _wait_ticks(20)

	var corridor_solve := rig.get_last_solve()
	_check(is_zero_approx(cam.h_offset), "Narrow corridor keeps Camera3D.h_offset == 0.0")
	_check(cam.global_position.x <= 0.625 - 0.14 and cam.global_position.x >= -0.625 + 0.14,
		"Camera stays clear of 1.25m corridor walls (cam.x=%.3f)" % cam.global_position.x)
	_check(float(corridor_solve["shoulder_offset"]) < 0.25 and player._shoulder == 1.0,
		"Right-wall proximity biases shoulder inward (%.3f) without mutating user _shoulder (%.1f)" % [float(corridor_solve["shoulder_offset"]), player._shoulder])
	_check(_near_plane_clear(arena, corridor_solve["anchor"], cam, [player.get_rid()]),
		"All 4 near-plane corners clear of 1.25m corridor walls & lintel")

	# Swap shoulder to left (Q) inside corridor: should shift toward open left side safely
	scripted.next_intent.swap_shoulder = true
	await _wait_ticks(25)
	_check(player._shoulder == -1.0, "Q swaps user shoulder preference to -1.0")
	_check(cam.global_position.x < 0.20 and cam.global_position.x >= -0.625 + 0.14,
		"Left shoulder moves cleanly into open left space without clipping (cam.x=%.3f)" % cam.global_position.x)
	_check(_near_plane_clear(arena, rig.get_last_solve()["anchor"], cam, [player.get_rid()]),
		"All 4 near-plane corners clear after shoulder swap")

	corridor.queue_free()
	await _wait_ticks(4)

	# 7. Low 2.08m stair soffit headroom adaptation (shophouse_single min_headroom)
	player.global_position = Vector3(0.0, 0.0, 0.0)
	player.reset_physics_interpolation()
	var soffit := _add_static_box(arena, "LowSoffit", Vector3(0.0, 2.28, 0.0), Vector3(8.0, 0.40, 10.0)) # bottom face y = 2.08m
	rig.snap_to_target()
	await _wait_ticks(25)
	var soffit_solve := rig.get_last_solve()
	_check(float(soffit_solve["enclosure"]) > 0.70,
		"Low 2.08m soffit drives enclosure adaptation (got %.2f)" % float(soffit_solve["enclosure"]))
	_check(float(soffit_solve["pivot_height"]) < 1.48,
		"Low soffit drops adaptive pivot below 1.48m (got %.2f)" % float(soffit_solve["pivot_height"]))
	_check(cam.global_position.y <= 2.08 - 0.14,
		"Camera stays safely below 2.08m stair soffit (cam.y=%.3f)" % cam.global_position.y)
	_check(_near_plane_clear(arena, soffit_solve["anchor"], cam, [player.get_rid()]),
		"All 4 near-plane corners clear under 2.08m soffit")
	soffit.queue_free()
	await _wait_ticks(20)

	# 8. Anti-jitter asymmetric damping (instant clamp on thin column/wall, held & smooth pull-out)
	var back_blocker := _add_static_box(arena, "ColumnBlocker", Vector3(0.0, 1.5, 1.05), Vector3(1.5, 3.0, 0.26))
	await _wait_ticks(2)
	var clamped_dist := float(rig.get_last_solve()["distance"])
	_check(clamped_dist <= 0.95, "Obstacle clamps camera immediately within 2 ticks (dist=%.2f)" % clamped_dist)
	back_blocker.queue_free()
	await _wait_ticks(2)
	var dist_after_2_ticks := float(rig.get_last_solve()["distance"])
	_check(dist_after_2_ticks < clamped_dist + 0.35,
		"Occlusion hold prevents instant pull-out snap jitter (clamped=%.2f, +2ticks=%.2f)" % [clamped_dist, dist_after_2_ticks])
	await _wait_ticks(45)
	var recovered_dist := float(rig.get_last_solve()["distance"])
	_check(recovered_dist > 2.8, "Camera smoothly recovers toward full outdoor arm length (dist=%.2f)" % recovered_dist)

	# 9. Near-avatar auto-1P collapse & hysteresis recovery
	var tight_back_wall := _add_static_box(arena, "TightCornerWall", Vector3(0.0, 1.5, 0.42), Vector3(4.0, 3.0, 0.20))
	await _wait_ticks(6)
	_check(rig.is_avatar_hidden() and rig.is_first_person_view(),
		"Tight corner (<0.42m) auto-collapses to 1P and hides avatar")
	_check(absf(cam.global_position.y - 1.62) < 0.05,
		"Auto-1P collapse places camera at eye height 1.62m (got %.2f)" % cam.global_position.y)
	tight_back_wall.queue_free()
	await _wait_ticks(25)
	_check(not rig.is_avatar_hidden() and not rig.is_first_person_view(),
		"Clearing tight corner exits auto-1P and restores avatar visibility")

	# 10. Developer flight collision bypass
	player.set_developer_flight(true)
	await _wait_ticks(3)
	_check(not rig.collision_enabled, "Developer flight disables camera wall collision")
	player.set_developer_flight(false)
	await _wait_ticks(3)
	_check(rig.collision_enabled, "Ending developer flight re-enables camera wall collision")

	arena.queue_free()
	await process_frame
	print("Smart camera failures: ", _errors)
	quit(int(_errors > 0))


func _add_static_box(parent: Node3D, node_name: String, center: Vector3, size: Vector3) -> StaticBody3D:
	var body := StaticBody3D.new()
	body.name = node_name
	body.collision_layer = 1
	body.collision_mask = 0
	var shape_node := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = size
	shape_node.shape = box
	body.position = center
	body.add_child(shape_node)
	parent.add_child(body)
	return body


func _near_plane_clear(ref_node: Node3D, anchor: Vector3, cam: Camera3D, exclude: Array) -> bool:
	var space := ref_node.get_world_3d().direct_space_state
	var half_h := cam.near * tan(deg_to_rad(cam.fov * 0.5))
	var half_w := half_h * (16.0 / 9.0)
	var xform := cam.global_transform
	var center := xform.origin - xform.basis.z * cam.near
	var corners := [
		center + xform.basis.x * half_w + xform.basis.y * half_h,
		center - xform.basis.x * half_w + xform.basis.y * half_h,
		center + xform.basis.x * half_w - xform.basis.y * half_h,
		center - xform.basis.x * half_w - xform.basis.y * half_h,
	]
	for corner: Vector3 in corners:
		var q := PhysicsRayQueryParameters3D.create(anchor, corner, 1, exclude)
		var hit := space.intersect_ray(q)
		if not hit.is_empty():
			return false
	return true


func _wait_ticks(count: int) -> void:
	for i in count:
		await physics_frame


func _check(ok: bool, label: String) -> void:
	if not ok:
		_errors += 1
		printerr("FAIL: ", label)
