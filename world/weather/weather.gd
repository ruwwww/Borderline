extends Node3D

const WeatherField = preload("res://world/weather/weather_field.gd")
const RainEffects = preload("res://world/weather/rain_effects.gd")
const Countryside = preload("res://world/nature/countryside.gd")
const DayNightCycle = preload("res://world/weather/day_night_cycle.gd")
const EnterableBuilding = preload("res://addons/enterable_buildings/enterable_building.gd")
const SKY_UPDATE_INTERVAL := 0.20
const DAY_AMBIENT := Color(0.72, 0.80, 0.85)
const NIGHT_AMBIENT := Color("#839dca")
const DAY_FOG := Color(0.65, 0.69, 0.71)
const NIGHT_FOG := Color("#536b9a")

@export_range(0.0, 23.99, 0.25) var start_hour := 9.5
@export_range(0.5, 180.0, 0.5, "suffix:min") var cycle_duration_minutes := DayNightCycle.DEFAULT_DURATION_MINUTES

var field: WeatherField
var day_night := DayNightCycle.new()
var _visual: RainEffects
var _environment: Environment
var _sun: DirectionalLight3D
var _sun_shadows := false
var _sky_material := ShaderMaterial.new()
var _water_surfaces: Array[ShaderMaterial] = []
var _readout: Label
var _clouds_ready := false
var _clouds_on := true
var _local_rain := 0.0
var _next_sky_update := 0.0


func _ready() -> void:
	var level := get_parent()
	var countryside := level.get_node("Countryside") as Countryside
	var region := level.get_node("Region") as Node3D
	_sun = level.get_node("Daylight")
	_sun_shadows = _sun.shadow_enabled
	var world_environment := level.get_node("WorldEnvironment") as WorldEnvironment
	_environment = world_environment.environment.duplicate()
	world_environment.environment = _environment
	day_night.hour = start_hour
	day_night.duration_minutes = cycle_duration_minutes
	_water_surfaces.assign([countryside.pond_surface, region.water_surface])
	field = WeatherField.new(region.bounds, Vector2i(144, 128))
	var bounds := field.bounds
	var pavement := countryside.pavement_surface
	for receiver: ShaderMaterial in [pavement, countryside.terrain_surface, region.terrain_surface,
			countryside.pond_surface, region.water_surface]:
		receiver.set_shader_parameter("weather_surface", field.surface_texture)
		receiver.set_shader_parameter("weather_rect", Vector4(bounds.position.x, bounds.position.y, bounds.size.x, bounds.size.y))
	for path in ["District/MarketRoad", "District/CrossingRoad", "District/WarehouseServiceRoad"]:
		var road := level.get_node(path) as CSGBox3D
		road.material = pavement
	if DisplayServer.get_name() != "headless":
		_visual = RainEffects.new()
		_visual.name = "RainEffects"
		add_child(_visual)
		_create_sky()
	_create_readout(level.get_node("HUD"))
	_update_lighting()


func is_sheltered(at: Vector3) -> bool:
	var head := at + Vector3.UP * 1.30
	var ray := PhysicsRayQueryParameters3D.create(head, head + Vector3.UP * 12.0, 1)
	return not get_world_3d().direct_space_state.intersect_ray(ray).is_empty()


func vehicle_lights_needed(at: Vector2) -> bool:
	return _sun.global_basis.z.y < 0.10 or field.rain_at(at) >= 0.60


func set_clouds_enabled(enabled: bool) -> void:
	_clouds_on = enabled
	_sky_material.set_shader_parameter("clouds_enabled", _clouds_ready and _clouds_on)


func set_time_of_day(hour: float) -> void:
	day_night.hour = hour
	_update_lighting()
	_next_sky_update = 0.0


func _physics_process(delta: float) -> void:
	field.tick(delta)
	day_night.tick(delta)
	var player := get_tree().get_first_node_in_group("player") as Node3D
	var camera := get_viewport().get_camera_3d()
	if player == null or camera == null:
		return
	var at := player.global_position
	var xz := Vector2(at.x, at.z)
	var rain := field.rain_at(xz)
	_local_rain = lerpf(_local_rain, rain, 1.0 - exp(-delta * 1.8))
	if _visual:
		_visual.tick(delta, camera, field)
		for surface in _water_surfaces:
			surface.set_shader_parameter("water_time", field.elapsed)
	_next_sky_update -= delta
	if _next_sky_update > 0.0:
		return
	_next_sky_update = SKY_UPDATE_INTERVAL
	_update_lighting()
	if _visual:
		_sky_material.set_shader_parameter("storm_center", field.storm_center())
		_sky_material.set_shader_parameter("storm_strength", 0.0 if field.mode == WeatherField.Mode.CLEAR else 1.0)
		_sky_material.set_shader_parameter("cloud_drift", WeatherField.WIND * field.elapsed * 0.52)
		_sky_material.set_shader_parameter("overcast", _local_rain)
		_sky_material.set_shader_parameter("clouds_enabled", _clouds_ready and _clouds_on)
	var names := ["Local weather", "Clear", "Storm"]
	var cover := " · sheltered" if rain > 0.03 and is_sheltered(at) else ""
	_readout.text = "%s  ·  %s  |  rain %d%%  · wet %d%%%s\n1 Local   2 Clear   3 Storm   4 Clouds" % [
		day_night.time_label(), names[field.mode], roundi(rain * 100), roundi(field.wetness_at(xz) * 100), cover]


func _update_lighting() -> void:
	var sun_direction := day_night.sun_direction()
	var elevation := sun_direction.y
	var daylight := smoothstep(-0.19, 0.10, elevation)
	var sunlight := smoothstep(-0.014, 0.25, elevation)
	var twilight := smoothstep(-0.26, -0.05, elevation) * (1.0 - smoothstep(-0.035, 0.23, elevation))
	var up := Vector3.FORWARD if absf(elevation) > 0.999 else Vector3.UP
	_sun.global_basis = Basis.looking_at(-sun_direction, up)
	_sun.light_energy = sunlight * lerpf(0.87, 0.30, _local_rain)
	_sun.light_color = Color("#ffae6d").lerp(Color(1.0, 0.96, 0.87), smoothstep(0.02, 0.49, elevation))
	_sun.shadow_enabled = _sun_shadows and _sun.light_energy > 0.001
	_environment.ambient_light_color = NIGHT_AMBIENT.lerp(DAY_AMBIENT, daylight)
	_environment.ambient_light_energy = lerpf(0.10, lerpf(0.74, 0.53, _local_rain), daylight)
	_environment.fog_light_color = NIGHT_FOG.lerp(DAY_FOG, daylight)
	_environment.fog_light_energy = lerpf(0.12, 1.0, daylight)
	_environment.fog_density = lerpf(0.0019, 0.011, _local_rain)
	EnterableBuilding.set_shared_baked_gi_scale(lerpf(0.06, 1.0, daylight) * lerpf(1.0, 0.70, _local_rain))
	if _visual:
		_sky_material.set_shader_parameter("sun_direction", sun_direction)
		_sky_material.set_shader_parameter("daylight", daylight)
		_sky_material.set_shader_parameter("sunlight", sunlight)
		_sky_material.set_shader_parameter("twilight", twilight)


func _unhandled_key_input(event: InputEvent) -> void:
	if not event.pressed or event.echo:
		return
	match event.physical_keycode:
		KEY_1:
			field.mode = WeatherField.Mode.LOCAL
		KEY_2:
			field.mode = WeatherField.Mode.CLEAR
		KEY_3:
			field.mode = WeatherField.Mode.STORM
		KEY_4:
			set_clouds_enabled(not _clouds_on)


func _create_sky() -> void:
	var noise := FastNoiseLite.new()
	noise.seed = 11372
	noise.frequency = 0.095
	noise.fractal_octaves = 4
	var volume := NoiseTexture3D.new()
	volume.width = 48
	volume.height = 48
	volume.depth = 48
	volume.seamless = true
	volume.changed.connect(func() -> void: _clouds_ready = true)
	volume.noise = noise
	_sky_material.shader = preload("res://world/weather/cloud_sky.gdshader")
	_sky_material.set_shader_parameter("cloud_noise", volume)
	var sky := _environment.sky
	sky.process_mode = Sky.PROCESS_MODE_INCREMENTAL
	sky.sky_material = _sky_material
	_environment.reflected_light_source = Environment.REFLECTION_SOURCE_SKY
	_environment.fog_sky_affect = 0.0


func _create_readout(hud: CanvasLayer) -> void:
	var pad := MarginContainer.new()
	pad.name = "WeatherReadout"
	hud.add_child(pad)
	pad.set_anchors_and_offsets_preset(Control.PRESET_TOP_RIGHT)
	pad.offset_left = -470
	pad.offset_right = -14
	pad.offset_top = 13
	pad.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_readout = Label.new()
	_readout.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_readout.add_theme_constant_override("outline_size", 5)
	_readout.add_theme_color_override("font_outline_color", Color("#151c20"))
	pad.add_child(_readout)
