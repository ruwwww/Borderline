extends Node3D
## Emissive head/tail lenses and a low beam that can be culled independently.

var _beam: SpotLight3D


func setup(lens_mesh: Mesh, beam_origin: Vector3, forward_sign: float, player_beam: bool, visibility_end: float) -> void:
	var lenses := MeshInstance3D.new()
	lenses.name = "LitLenses"
	lenses.mesh = lens_mesh
	lenses.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	lenses.visibility_range_end = visibility_end
	add_child(lenses)

	_beam = SpotLight3D.new()
	_beam.name = "LowBeam"
	_beam.position = beam_origin
	_beam.basis = Basis.looking_at(Vector3(0.0, -0.08, forward_sign).normalized())
	_beam.light_color = Color("#fff2d9")
	_beam.light_energy = 12.0 if player_beam else 4.2
	_beam.light_specular = 0.35
	_beam.spot_range = 42.0 if player_beam else 28.0
	_beam.spot_angle = 24.0 if player_beam else 27.0
	_beam.spot_angle_attenuation = 0.65
	_beam.spot_attenuation = 0.33 if player_beam else 0.58
	_beam.shadow_enabled = player_beam
	_beam.distance_fade_enabled = true
	_beam.distance_fade_begin = 28.0
	_beam.distance_fade_length = 14.0
	_beam.visible = player_beam
	add_child(_beam)
	visible = false


func set_enabled(enabled: bool) -> void:
	visible = enabled


func set_beam_enabled(enabled: bool) -> void:
	_beam.visible = enabled
