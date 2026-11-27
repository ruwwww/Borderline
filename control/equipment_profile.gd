extends RefCounted

var id: StringName = &"hands_free"
var label: String = "Hands Free"
var move_speed_scale: float = 1.0
var aim_speed_scale: float = 0.65
var allow_sprint: bool = true
var supports_aim: bool = false
var supports_scope: bool = false
var strafe_when_aiming: bool = false
var base_fov: float = 66.0
var aim_fov: float = 66.0
var scope_fov: float = 66.0
var aim_sensitivity_scale: float = 1.0
var scope_sensitivity_scale: float = 1.0
var pose_tag: StringName = &"hands_free"


static func create_preset(preset_id: StringName):
	var profile = load("res://control/equipment_profile.gd").new()
	match preset_id:
		&"parcel":
			profile.id = &"parcel"
			profile.label = "Parcel"
			profile.move_speed_scale = 0.78
			profile.allow_sprint = false
			profile.pose_tag = &"carry_box"
		&"ar_rifle":
			profile.id = &"ar_rifle"
			profile.label = "Assault Rifle"
			profile.move_speed_scale = 0.90
			profile.aim_speed_scale = 0.58
			profile.allow_sprint = true
			profile.supports_aim = true
			profile.strafe_when_aiming = true
			profile.aim_fov = 50.0
			profile.aim_sensitivity_scale = 0.65
			profile.pose_tag = &"rifle_carry"
		&"sniper_rifle":
			profile.id = &"sniper_rifle"
			profile.label = "Sniper Rifle"
			profile.move_speed_scale = 0.82
			profile.aim_speed_scale = 0.44
			profile.allow_sprint = true
			profile.supports_aim = true
			profile.supports_scope = true
			profile.strafe_when_aiming = true
			profile.aim_fov = 48.0
			profile.scope_fov = 22.0
			profile.aim_sensitivity_scale = 0.58
			profile.scope_sensitivity_scale = 0.28
			profile.pose_tag = &"rifle_carry"
		_:
			profile.id = &"hands_free"
			profile.label = "Hands Free"
	return profile
