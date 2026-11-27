extends Node

const ControlIntentScript = preload("res://control/control_intent.gd")
const EquipmentProfileScript = preload("res://control/equipment_profile.gd")

signal equipment_changed(profile: EquipmentProfileScript)

var active_profile: EquipmentProfileScript = EquipmentProfileScript.create_preset(&"hands_free")
var is_aiming: bool = false
var is_scoped: bool = false


func equip(profile: EquipmentProfileScript) -> void:
	active_profile = profile if profile else EquipmentProfileScript.create_preset(&"hands_free")
	is_aiming = false
	is_scoped = false
	equipment_changed.emit(active_profile)


func equip_preset(preset_id: StringName) -> void:
	equip(EquipmentProfileScript.create_preset(preset_id))


func update_from_intent(intent: ControlIntentScript) -> void:
	if intent == null:
		is_aiming = false
		is_scoped = false
		return
	is_aiming = active_profile.supports_aim and (intent.aim or (active_profile.supports_scope and intent.focus_optic))
	is_scoped = active_profile.supports_scope and is_aiming and intent.focus_optic


func get_speed_scale() -> float:
	if is_aiming:
		return active_profile.move_speed_scale * active_profile.aim_speed_scale
	return active_profile.move_speed_scale


func can_sprint() -> bool:
	return active_profile.allow_sprint and not is_aiming and not is_scoped


func should_strafe_facing() -> bool:
	return is_aiming and active_profile.strafe_when_aiming


func get_target_fov() -> float:
	if is_scoped:
		return active_profile.scope_fov
	if is_aiming:
		return active_profile.aim_fov
	return active_profile.base_fov


func get_sensitivity_scale() -> float:
	if is_scoped:
		return active_profile.scope_sensitivity_scale
	if is_aiming:
		return active_profile.aim_sensitivity_scale
	return 1.0


func get_pose_tag() -> StringName:
	if is_aiming:
		return &"rifle_aim"
	return active_profile.pose_tag
