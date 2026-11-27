class_name SmartCameraProfile
extends Resource

## Declarative camera framing, collision, and damping profile for SmartCameraRig.
## Standalone and reusable across on-foot perspectives, equipment ADS/scope, and vehicles.

@export var distance: float = 3.40
@export var indoor_distance: float = 2.35
@export var tight_distance: float = 1.85
@export var shoulder_offset: float = 0.40
@export var pivot_height: float = 1.52
@export var tight_pivot_drop: float = 0.16
@export var eye_height: float = 1.62
@export var pitch_min: float = -1.15
@export var pitch_max: float = 0.75
@export var fov: float = 66.0
@export var probe_radius: float = 0.20
@export var lateral_radius: float = 0.16
@export var collision_margin: float = 0.02
@export var damping_in: float = 18.0
@export var damping_out: float = 5.5
@export var shoulder_damping: float = 10.0
@export var occlusion_hold: float = 0.10


static func create_third_person_back() -> Resource:
	var p := new()
	p.distance = 3.40
	p.indoor_distance = 2.35
	p.tight_distance = 1.85
	p.shoulder_offset = 0.40
	p.pivot_height = 1.52
	p.tight_pivot_drop = 0.16
	p.eye_height = 1.62
	p.pitch_min = -1.15
	p.pitch_max = 0.75
	p.fov = 66.0
	p.probe_radius = 0.20
	p.lateral_radius = 0.16
	p.collision_margin = 0.02
	p.damping_in = 18.0
	p.damping_out = 5.5
	p.shoulder_damping = 10.0
	p.occlusion_hold = 0.10
	return p


static func create_third_person_front() -> Resource:
	var p := create_third_person_back()
	p.distance = 3.00
	p.indoor_distance = 2.10
	p.tight_distance = 1.65
	p.shoulder_offset = 0.0
	p.pitch_min = -0.85
	p.pitch_max = 0.95
	return p


static func create_first_person() -> Resource:
	var p := create_third_person_back()
	p.distance = 0.0
	p.indoor_distance = 0.0
	p.tight_distance = 0.0
	p.shoulder_offset = 0.0
	p.pivot_height = 1.62
	p.tight_pivot_drop = 0.0
	p.eye_height = 1.62
	p.pitch_min = -1.48
	p.pitch_max = 1.48
	return p


static func create_aim_over_shoulder() -> Resource:
	var p := create_third_person_back()
	p.distance = 1.75
	p.indoor_distance = 1.55
	p.tight_distance = 1.35
	p.shoulder_offset = 0.46
	p.pivot_height = 1.54
	p.tight_pivot_drop = 0.10
	p.damping_in = 22.0
	p.damping_out = 7.5
	p.occlusion_hold = 0.06
	return p


static func create_vehicle_chase() -> Resource:
	var p := create_third_person_back()
	p.distance = 6.20
	p.indoor_distance = 4.60
	p.tight_distance = 3.80
	p.shoulder_offset = 0.0
	p.pivot_height = 1.45
	p.tight_pivot_drop = 0.10
	p.eye_height = 1.25
	p.pitch_min = deg_to_rad(-50.0)
	p.pitch_max = deg_to_rad(18.0)
	p.probe_radius = 0.28
	p.damping_in = 16.0
	p.damping_out = 4.5
	p.occlusion_hold = 0.12
	return p
