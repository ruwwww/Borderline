extends Node3D

## Playable 3D Gulf Port world scene integrating 320x256 km regional terrain,
## floating-origin district roads & 2-tier enterable buildings, TrafficManager,
## PedestrianManager, VehicleBoarding, heading-up Minimap/GPS/Teleport, and Survey Flight.

const Snapshot = preload("res://world/exploration/region_snapshot.gd")
const Surface = preload("res://world/exploration/region_surface.gd")
const PlayerController = preload("res://player/player.gd")
const CameraRig = preload("res://addons/smart_camera/smart_camera_rig.gd")
const VehicleBoardingScript = preload("res://control/vehicle_boarding.gd")
const GulfPortMapScript = preload("res://world/gulf_port/gulf_port_map.gd")

const GULF_PORT_ORIGIN := Vector2(-56000.0, 28000.0)
const ORIGIN_STEP_M := 6000.0
const MAX_HEIGHT_M := 22000.0
const FLY_SPEEDS_MPS := [45.0, 200.0, 900.0, 3000.0]

const TERRAIN_FOLDER := "res://terrain-v4-88807732-ff07e9a6"
const LAYOUT_JSON_PATH := "res://exports/gulf_port_layout_88807732.json"
const ROADS_SCRIPT_PATH := "res://world/gulf_port/gulf_port_roads.gd"
const BUILDINGS_SCRIPT_PATH := "res://world/gulf_port/gulf_port_buildings.gd"
const RUNNER_SCRIPT_PATH := "res://addons/city_layout/gulf_port_runner.gd"

const LIGHTING_PRESETS := {
	1: {
		"name": "Morning",
		"sun_rot": Vector3(-24.0, -48.0, 0.0),
		"sun_color": Color("#ffe8c8"),
		"sun_energy": 1.0,
		"sky_top": Color("#4a86b4"),
		"sky_horizon": Color("#c9dce3"),
		"ambient_color": Color("#cbdce6"),
		"ambient_energy": 0.56,
		"fog_color": Color("#b7ced8"),
		"gi_exposure": 0.80,
		"night": false,
	},
	2: {
		"name": "Noon",
		"sun_rot": Vector3(-54.0, -34.0, 0.0),
		"sun_color": Color("#fff3dd"),
		"sun_energy": 0.96,
		"sky_top": Color("#3c7eb5"),
		"sky_horizon": Color("#bfd9e6"),
		"ambient_color": Color("#d0e0ec"),
		"ambient_energy": 0.48,
		"fog_color": Color("#b4cedb"),
		"gi_exposure": 0.95,
		"night": false,
	},
	3: {
		"name": "Golden Hour",
		"sun_rot": Vector3(-11.0, -72.0, 0.0),
		"sun_color": Color("#ffb677"),
		"sun_energy": 0.92,
		"sky_top": Color("#385d87"),
		"sky_horizon": Color("#e5a57a"),
		"ambient_color": Color("#c9b0a6"),
		"ambient_energy": 0.46,
		"fog_color": Color("#cf9f82"),
		"gi_exposure": 0.55,
		"night": false,
	},
	4: {
		"name": "Night",
		"sun_rot": Vector3(-35.0, 120.0, 0.0),
		"sun_color": Color("#6d89b8"),
		"sun_energy": 0.22,
		"sky_top": Color("#0b1524"),
		"sky_horizon": Color("#1a2b3d"),
		"ambient_color": Color("#283952"),
		"ambient_energy": 0.24,
		"fog_color": Color("#162333"),
		"gi_exposure": 0.0,
		"night": true,
	},
}

@onready var _surface: Surface = $Region
@onready var _district: Node3D = $GulfPortDistrict
@onready var _player: PlayerController = $Player
@onready var _hud: CanvasLayer = $HUD

var _snapshot := Snapshot.new()
var _layout: Dictionary = {}
var _roads: Node3D = null
var _buildings: Node3D = null
var _traffic_manager: Node = null
var _pedestrian_manager: Node = null
var _vehicle_boarding: VehicleBoardingScript = null
var _map_layer: GulfPortMapScript = null

var _world_env: WorldEnvironment
var _sky_mat: ProceduralSkyMaterial
var _sun: DirectionalLight3D
var _time_preset := 2
var _current_gi_exposure := 0.48

var _origin := GULF_PORT_ORIGIN
var _speed_index := 1
var _guides := true
var _ready_to_play := false
var _last_stand := GULF_PORT_ORIGIN
var _spawn_anchor := {}

var _location_lbl: Label
var _interaction_lbl: Label
var _readout_lbl: Label
var _controls_lbl: Label
var _message_lbl: Label
var _message_timer := 0.0

var _nearest_door: Node3D = null
var _nearest_door_prompt := ""
var _prev_door_interact := false
var _nearby_vehicle_info: Dictionary = {}
var _driving_label := ""
var _last_active_enterable_count := -1

var _capture_street_path := ""
var _capture_aerial_path := ""
var _capture_map_path := ""


func _ready() -> void:
	get_window().title = "Borderline | Gulf Port (Playable 3D)"
	_parse_capture_args()
	var is_capture := _is_capture_mode()

	var err := _snapshot.load_snapshot(TERRAIN_FOLDER)
	if err != OK:
		_fail_startup("Could not load regional snapshot: %s" % error_string(err))
		return

	_layout = _load_layout_fast()
	if _layout.is_empty():
		_fail_startup("Could not load or generate Gulf Port layout.")
		return

	_build_environment()
	_surface.build(_snapshot)
	_origin = GULF_PORT_ORIGIN
	_surface.set_origin(_origin)
	_surface.set_guides_visible(false)

	_district.position = Vector3.ZERO
	_build_district_roads_and_buildings()
	_spawn_player_on_ground(is_capture)
	_setup_traffic_and_boarding()
	_build_hud()
	_setup_map_layer(is_capture)
	_apply_lighting_preset(2, false)

	_ready_to_play = true
	_refresh_interaction_prompt()
	_show_message("Gulf Port ready · %d lots · Press M for GPS/Teleport" % _get_lot_count())

	if is_capture:
		_run_capture_and_quit()


func _parse_capture_args() -> void:
	var args := OS.get_cmdline_user_args()
	for i in args.size():
		var arg := args[i]
		if arg.begins_with("--capture-street="):
			_capture_street_path = arg.substr("--capture-street=".length()).strip_edges()
		elif arg == "--capture-street" and i + 1 < args.size():
			_capture_street_path = args[i + 1].strip_edges()
		elif arg.begins_with("--capture-aerial="):
			_capture_aerial_path = arg.substr("--capture-aerial=".length()).strip_edges()
		elif arg == "--capture-aerial" and i + 1 < args.size():
			_capture_aerial_path = args[i + 1].strip_edges()
		elif arg.begins_with("--capture-map="):
			_capture_map_path = arg.substr("--capture-map=".length()).strip_edges()
		elif arg == "--capture-map" and i + 1 < args.size():
			_capture_map_path = args[i + 1].strip_edges()


func _is_capture_mode() -> bool:
	return not _capture_street_path.is_empty() or not _capture_aerial_path.is_empty() or not _capture_map_path.is_empty()


func _run_capture_and_quit() -> void:
	if not _capture_map_path.is_empty():
		if _map_layer != null:
			_map_layer.toggle_map()
			_map_layer.set_gps_waypoint(Vector2(-1600.0, 400.0))
		for _i in 4:
			await get_tree().process_frame
	elif not _capture_aerial_path.is_empty():
		var spawn_xz: Vector2 = _spawn_anchor.get("player_xz", Vector2.ZERO)
		var aerial_world := GULF_PORT_ORIGIN + spawn_xz + Vector2(-115.0, 165.0)
		_fly_to(aerial_world, 165.0, -0.60, -0.42)
		if _buildings != null and _buildings.has_method("update_streaming"):
			_buildings.call("update_streaming", Vector3(spawn_xz.x, ground_height_local(spawn_xz), spawn_xz.y), true)
		for _i in 10:
			await get_tree().process_frame
	else:
		for _i in 10:
			await get_tree().process_frame
	var out_rel := _capture_map_path if not _capture_map_path.is_empty() else (_capture_aerial_path if not _capture_aerial_path.is_empty() else _capture_street_path)
	var img := get_viewport().get_texture().get_image()
	if img != null and not out_rel.is_empty():
		var out_path := out_rel
		if out_path.begins_with("res://") or out_path.begins_with("user://"):
			out_path = ProjectSettings.globalize_path(out_path)
		elif not out_path.is_absolute_path():
			out_path = ProjectSettings.globalize_path("res://").path_join(out_path)
		DirAccess.make_dir_recursive_absolute(out_path.get_base_dir())
		img.save_png(out_path)
	get_tree().quit(0)


func _load_layout_fast() -> Dictionary:
	var f := FileAccess.open(LAYOUT_JSON_PATH, FileAccess.READ)
	if f == null:
		f = FileAccess.open(ProjectSettings.globalize_path(LAYOUT_JSON_PATH), FileAccess.READ)
	if f != null:
		var parsed: Variant = JSON.parse_string(f.get_as_text())
		f.close()
		if parsed is Dictionary and parsed.has("nodes") and parsed.has("edges"):
			return parsed
	if ResourceLoader.exists(RUNNER_SCRIPT_PATH):
		var runner := load(RUNNER_SCRIPT_PATH) as Script
		if runner != null and runner.has_method("generate_gulf_port"):
			var generated: Variant = runner.call("generate_gulf_port", 88807732, {})
			if generated is Dictionary:
				return generated
	return {}


func _build_district_roads_and_buildings() -> void:
	if ResourceLoader.exists(ROADS_SCRIPT_PATH):
		var roads_script := load(ROADS_SCRIPT_PATH) as Script
		if roads_script != null:
			_roads = roads_script.new() as Node3D
			_roads.name = "GulfPortRoads"
			_district.add_child(_roads)
			if _roads.has_method("build_from_layout"):
				_roads.call("build_from_layout", _layout, Callable(_snapshot, "height_at"))

	if ResourceLoader.exists(BUILDINGS_SCRIPT_PATH):
		var bldg_script := load(BUILDINGS_SCRIPT_PATH) as Script
		if bldg_script != null:
			_buildings = bldg_script.new() as Node3D
			_buildings.name = "GulfPortBuildings"
			_district.add_child(_buildings)
			if _buildings.has_method("build_from_layout"):
				var gh_fn := Callable(self, "ground_height_local")
				var road_fn := Callable(_roads, "is_on_road") if _roads != null and _roads.has_method("is_on_road") else Callable(self, "_fallback_not_on_road")
				_buildings.call("build_from_layout", _layout, gh_fn, road_fn)


func _fallback_not_on_road(_xz: Vector2, _margin: float = 1.5) -> bool:
	return false


func _spawn_player_on_ground(is_capture: bool) -> void:
	if _roads != null and _roads.has_method("get_spawn_anchor"):
		var anchor: Variant = _roads.call("get_spawn_anchor")
		if anchor is Dictionary:
			_spawn_anchor = anchor
	var spawn_local: Vector2 = _spawn_anchor.get("player_xz", Vector2(0.0, 10.0))
	var spawn_yaw: float = float(_spawn_anchor.get("player_yaw", 0.0))
	var spawn_world := GULF_PORT_ORIGIN + spawn_local

	_surface.update_collision(spawn_world)
	if _roads != null and _roads.has_method("update_collision"):
		_roads.call("update_collision", spawn_local)

	var spawn_y := ground_height_local(spawn_local) + 0.12
	if _buildings != null and _buildings.has_method("update_streaming"):
		_buildings.call("update_streaming", Vector3(spawn_local.x, spawn_y, spawn_local.y), true)

	_player.set_developer_flight(false)
	_player.position = Vector3(spawn_local.x, spawn_y, spawn_local.y)
	_player.velocity = Vector3.ZERO
	_player.camera_yaw.rotation.y = spawn_yaw
	_player.arm.rotation.x = -0.14
	_player.set_camera_mode(CameraRig.Mode.THIRD_PERSON_BACK)
	_player.camera_rig.set_look_angles(spawn_yaw, -0.14)
	_snap_camera()
	_last_stand = spawn_world

	if is_capture or DisplayServer.get_name() == "headless":
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
		_player.developer_input_locked = true
	else:
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
		_player.developer_input_locked = false


func _setup_traffic_and_boarding() -> void:
	var tm_script := load("res://addons/traffic_system/traffic_manager.gd") as Script
	if tm_script != null:
		_traffic_manager = tm_script.new()
		_traffic_manager.name = "TrafficManager"
		_district.add_child(_traffic_manager)

		if _roads != null and _roads.has_method("get_traffic_polylines"):
			var polylines: Variant = _roads.call("get_traffic_polylines", 2400.0)
			if polylines is Array:
				for seg in polylines:
					if seg is Dictionary:
						var pts: PackedVector2Array = seg.get("points", PackedVector2Array())
						if pts.size() >= 2:
							_traffic_manager.add_road_polyline(
								StringName(str(seg.get("id", "road"))),
								pts,
								float(seg.get("speed_mps", 10.0)),
								float(seg.get("lane_offset", 2.1)),
								bool(seg.get("bidirectional", true))
							)
		_traffic_manager.rebuild_network()

		var district_obs_fn := func() -> Vector3:
			if is_instance_valid(_player) and is_instance_valid(_district):
				return _district.to_local(_player.global_position)
			return Vector3.ZERO
		var district_gh_fn := Callable(self, "ground_height_local")
		var weather_fn := func(_xz: Vector2) -> Dictionary:
			return {"wetness": 0.0, "rain": 0.0}
		_traffic_manager.setup(district_obs_fn, district_gh_fn, weather_fn, Callable(self, "_is_night_lights"))

		if _traffic_manager.has_method("spawn_parked_vehicle"):
			var spawn_xz: Vector2 = _spawn_anchor.get("player_xz", Vector2(0.0, 10.0))
			var pickup_xz: Vector2 = _spawn_anchor.get("pickup_xz", spawn_xz + Vector2(4.2, -1.5))
			var pickup_yaw: float = float(_spawn_anchor.get("pickup_yaw", float(_spawn_anchor.get("player_yaw", 0.0))))
			var pickup_y := maxf(ground_height_local(pickup_xz), 0.05) + 0.06
			_traffic_manager.spawn_parked_vehicle("pickup", Vector3(pickup_xz.x, pickup_y, pickup_xz.y), pickup_yaw)

		var pm_script := load("res://addons/traffic_system/pedestrian_manager.gd") as Script
		if pm_script != null:
			_pedestrian_manager = pm_script.new()
			_pedestrian_manager.name = "PedestrianManager"
			_district.add_child(_pedestrian_manager)
			var net: Variant = _traffic_manager.get("network")
			if net != null:
				_pedestrian_manager.setup(net, district_obs_fn, district_gh_fn)
				_traffic_manager.set_pedestrian_manager(_pedestrian_manager)

	_vehicle_boarding = VehicleBoardingScript.new()
	_vehicle_boarding.name = "VehicleBoarding"
	add_child(_vehicle_boarding)
	_vehicle_boarding.setup(_player, _traffic_manager, Callable(self, "ground_height_scene"))
	_vehicle_boarding.nearby_vehicle_changed.connect(_on_nearby_vehicle_changed)
	_vehicle_boarding.boarding_changed.connect(_on_boarding_changed)


func _setup_map_layer(is_capture: bool) -> void:
	_map_layer = GulfPortMapScript.new()
	_map_layer.name = "GulfPortMap"
	add_child(_map_layer)
	_map_layer.setup(_layout, _roads, _buildings, _player, _district, is_capture)
	_map_layer.teleport_requested.connect(_on_map_teleport_requested)


func _on_map_teleport_requested(world_xz: Vector2, altitude_m: float) -> void:
	if altitude_m <= 0.1 and _is_in_gulf_port_bounds(world_xz):
		var local_xz := world_xz - GULF_PORT_ORIGIN
		if local_xz.length() < 80.0 and not _spawn_anchor.is_empty():
			local_xz = _spawn_anchor.get("player_xz", local_xz)
		_rebase(GULF_PORT_ORIGIN + local_xz)
		_surface.update_collision(GULF_PORT_ORIGIN + local_xz)
		if _roads != null and _roads.has_method("update_collision"):
			_roads.call("update_collision", local_xz)
		var y := ground_height_local(local_xz) + 0.14
		if _buildings != null and _buildings.has_method("update_streaming"):
			_buildings.call("update_streaming", Vector3(local_xz.x, y, local_xz.y), true)
		_place_world(GULF_PORT_ORIGIN + local_xz, y)
		_player.set_developer_flight(false)
		_surface.set_guides_visible(false)
		_player.camera.near = 0.16
		_player.camera.far = 65000.0
		_player.set_camera_mode(CameraRig.Mode.THIRD_PERSON_BACK)
		_set_fly_speed()
		_snap_camera()
		_last_stand = GULF_PORT_ORIGIN + local_xz
		_show_message("Arrived at Gulf Port street level")
	else:
		_fly_to(world_xz, altitude_m, _player.camera_yaw.rotation.y, -0.25)
		_show_message("Flew to X %.1f / Z %.1f km" % [world_xz.x / 1000.0, world_xz.y / 1000.0])


func ground_height_local(local_xz: Vector2) -> float:
	if _roads != null and _roads.has_method("ground_height"):
		return float(_roads.call("ground_height", local_xz))
	return _snapshot.height_at(GULF_PORT_ORIGIN + local_xz)


func ground_height_scene(scene_xz: Vector2) -> float:
	var world_xz := _origin + scene_xz
	if _is_in_gulf_port_bounds(world_xz):
		return ground_height_local(world_xz - GULF_PORT_ORIGIN)
	return _snapshot.height_at(world_xz)


func _is_in_gulf_port_bounds(world_xz: Vector2) -> bool:
	return world_xz.x >= -64600.0 and world_xz.x <= -52400.0 and world_xz.y >= 23900.0 and world_xz.y <= 36600.0


func _is_night_lights(_xz: Vector2 = Vector2.ZERO) -> bool:
	var preset: Dictionary = LIGHTING_PRESETS.get(_time_preset, LIGHTING_PRESETS[2])
	return bool(preset.get("night", false))


func _physics_process(delta: float) -> void:
	if not _ready_to_play or not is_instance_valid(_player):
		return

	var world_xz := _world_xz()
	var allowed := _snapshot.bounds.grow(-8.0)
	var inside := world_xz.clamp(allowed.position, allowed.end)
	var driving := _vehicle_boarding != null and _vehicle_boarding.is_driving()
	var flying := bool(_player.developer_flying)
	var in_gulf := _is_in_gulf_port_bounds(inside)

	if not flying and not driving:
		if not in_gulf and (_snapshot.is_submerged(inside) or not allowed.has_point(world_xz)):
			_place_world(_last_stand, _snapshot.height_at(_last_stand) + 0.15)
			_player.velocity = Vector3.ZERO
			world_xz = _last_stand
			inside = world_xz
		elif _player.is_on_floor():
			_last_stand = inside
		_surface.update_collision(inside)
		var floor_h := ground_height_local(inside - GULF_PORT_ORIGIN) if in_gulf else _snapshot.height_at(inside)
		if _player.position.y < floor_h - 3.5:
			_place_world(inside, floor_h + 0.2)
			_player.velocity = Vector3.ZERO
	elif flying:
		var floor_y := maxf(ground_height_local(inside - GULF_PORT_ORIGIN) if in_gulf else _snapshot.height_at(inside), 0.0) + 3.0
		var safe_y := clampf(_player.position.y, floor_y, MAX_HEIGHT_M)
		if not inside.is_equal_approx(world_xz) or not is_equal_approx(safe_y, _player.position.y):
			_place_world(inside, safe_y)
			world_xz = inside
	elif driving:
		_surface.update_collision(inside)

	if maxf(absf(_player.position.x), absf(_player.position.z)) > ORIGIN_STEP_M:
		_rebase(world_xz)

	var dist_to_gulf := world_xz.distance_to(GULF_PORT_ORIGIN)
	if dist_to_gulf < 9500.0:
		var district_local_xz := world_xz - GULF_PORT_ORIGIN
		if _roads != null and _roads.has_method("update_collision"):
			_roads.call("update_collision", district_local_xz)
		if _buildings != null and _buildings.has_method("update_streaming"):
			_buildings.call("update_streaming", Vector3(district_local_xz.x, _player.position.y, district_local_xz.y), false)
			var active_cnt := int(_buildings.get("active_enterable_count"))
			if active_cnt != _last_active_enterable_count:
				_last_active_enterable_count = active_cnt
				_sync_building_gi_exposure()

	# Door interaction vs Vehicle Boarding (E priority: Exit Driving > Door > Vehicle)
	var locked := bool(_player.developer_input_locked)
	var next_door: Node3D = null
	if not driving and not flying and _buildings != null and _buildings.has_method("find_nearest_door"):
		next_door = _buildings.call("find_nearest_door", _player.global_position + Vector3.UP * 1.1, 2.4) as Node3D

	var next_prompt := ""
	if next_door != null and is_instance_valid(next_door):
		next_prompt = String(next_door.call("prompt_label")) if next_door.has_method("prompt_label") else "Open Door"

	var door_changed := next_door != _nearest_door or next_prompt != _nearest_door_prompt
	_nearest_door = next_door
	_nearest_door_prompt = next_prompt

	if _vehicle_boarding != null:
		_vehicle_boarding.set_interact_blocked(_nearest_door != null)

	var intent: RefCounted = _player.control_session.current_intent if _player.control_session != null else null
	var interact_now: bool = bool(intent.get("interact")) if intent != null else false
	if not driving and not flying and not locked and _nearest_door != null and interact_now and not _prev_door_interact:
		if _nearest_door.has_method("toggle"):
			_nearest_door.call("toggle", _player.global_position)
		_nearest_door_prompt = String(_nearest_door.call("prompt_label")) if _nearest_door.has_method("prompt_label") else "Open Door"
		door_changed = true
	_prev_door_interact = interact_now

	if door_changed:
		_refresh_interaction_prompt()

	if _map_layer != null:
		_map_layer.update_player_state(world_xz - GULF_PORT_ORIGIN, delta)

	_update_hud(world_xz)
	if _message_timer > 0.0:
		_message_timer -= delta
		if _message_timer <= 0.0 and _message_lbl != null:
			_message_lbl.text = ""


func _input(event: InputEvent) -> void:
	if not _ready_to_play or not is_instance_valid(_player):
		return
	var map_open := _map_layer != null and _map_layer.is_map_open()
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT and event.pressed:
		if not map_open and not _is_capture_mode() and Input.mouse_mode != Input.MOUSE_MODE_CAPTURED:
			Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
			_player.developer_input_locked = false
			get_viewport().set_input_as_handled()
		return
	if not (event is InputEventKey) or not event.pressed or event.echo:
		return
	if map_open:
		return

	match event.physical_keycode:
		KEY_ESCAPE:
			Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
			_player.developer_input_locked = true
		KEY_F:
			_toggle_flight()
		KEY_R:
			_speed_index = (_speed_index + 1) % FLY_SPEEDS_MPS.size()
			_set_fly_speed()
			if _player.developer_flying:
				_show_message("Flight speed: %d m/s" % int(FLY_SPEEDS_MPS[_speed_index]))
		KEY_B:
			_guides = not _guides
			_surface.set_guides_visible(_guides and _player.developer_flying)
			_show_message("Aerial backbone guides enabled" if _guides else "Aerial backbone guides hidden")
		KEY_1:
			_apply_lighting_preset(1, true)
		KEY_2:
			_apply_lighting_preset(2, true)
		KEY_3:
			_apply_lighting_preset(3, true)
		KEY_4:
			_apply_lighting_preset(4, true)
		_:
			return
	get_viewport().set_input_as_handled()


func _toggle_flight() -> void:
	var at := _world_xz()
	if not _player.developer_flying:
		if _vehicle_boarding != null and _vehicle_boarding.is_driving():
			_vehicle_boarding.exit_vehicle()
		_fly_to(at, 28.0, _player.camera_yaw.rotation.y, -0.22)
		_show_message("Survey flight (%d m/s)" % int(FLY_SPEEDS_MPS[_speed_index]))
		return

	var in_gulf := _is_in_gulf_port_bounds(at)
	if not in_gulf and not _snapshot.can_stand(at):
		_show_message("Cannot land here. Fly over dry land or Gulf Port.")
		return
	_surface.update_collision(at)
	if in_gulf and _roads != null and _roads.has_method("update_collision"):
		_roads.call("update_collision", at - GULF_PORT_ORIGIN)
	var ground_y := ground_height_local(at - GULF_PORT_ORIGIN) if in_gulf else _snapshot.height_at(at)
	_place_world(at, ground_y + 0.16)
	_last_stand = at
	_player.set_developer_flight(false)
	_surface.set_guides_visible(false)
	_player.camera.near = 0.16
	_player.camera.far = 65000.0
	_player.set_camera_mode(CameraRig.Mode.THIRD_PERSON_BACK)
	_set_fly_speed()
	_snap_camera()
	_show_message("Ground mode")


func _fly_to(at: Vector2, altitude_above_ground: float, yaw: float = 0.0, pitch: float = -0.22) -> void:
	var allowed := _snapshot.bounds.grow(-8.0)
	var target := at.clamp(allowed.position, allowed.end)
	_rebase(target)
	var in_gulf := _is_in_gulf_port_bounds(target)
	var ground_y := ground_height_local(target - GULF_PORT_ORIGIN) if in_gulf else _snapshot.height_at(target)
	_place_world(target, maxf(ground_y, 0.0) + altitude_above_ground)
	_player.set_developer_flight(true)
	_surface.set_guides_visible(_guides)
	_player.camera.near = 1.0
	_player.camera.far = 200000.0
	_player.set_camera_mode(CameraRig.Mode.FIRST_PERSON)
	_player.camera_yaw.rotation.y = yaw
	_player.arm.rotation.x = pitch
	_player.camera_rig.set_look_angles(yaw, pitch)
	_set_fly_speed()
	_snap_camera()


func _rebase(target: Vector2) -> void:
	var current := _world_xz()
	var height := _player.position.y
	var driving := _vehicle_boarding != null and _vehicle_boarding.is_driving()
	_origin = (target / ORIGIN_STEP_M).round() * ORIGIN_STEP_M
	_surface.set_origin(_origin)
	_district.position = Vector3(GULF_PORT_ORIGIN.x - _origin.x, 0.0, GULF_PORT_ORIGIN.y - _origin.y)
	if not driving:
		_place_world(current, height)
	else:
		var car := _vehicle_boarding.get_active_vehicle()
		if car != null and is_instance_valid(car):
			_player.global_position = car.global_position
	_snap_camera()


func _world_xz() -> Vector2:
	return _origin + Vector2(_player.position.x, _player.position.z)


func _place_world(at: Vector2, height: float) -> void:
	var local := at - _origin
	_player.position = Vector3(local.x, height, local.y)


func _snap_camera() -> void:
	_player.reset_physics_interpolation()
	_player.camera_rig.snap_to_target()
	_player.camera_rig.step(0.0)


func _set_fly_speed() -> void:
	_player.developer_speed_scale = FLY_SPEEDS_MPS[_speed_index] / 12.0 if _player.developer_flying else 1.0


func _build_environment() -> void:
	_world_env = WorldEnvironment.new()
	var env := Environment.new()
	env.background_mode = Environment.BG_SKY
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color("#d4e4f0")
	env.ambient_light_energy = 0.64
	env.fog_enabled = true
	env.fog_light_color = Color("#b4cedb")
	env.fog_density = 0.000016
	var sky := Sky.new()
	_sky_mat = ProceduralSkyMaterial.new()
	sky.sky_material = _sky_mat
	env.sky = sky
	_world_env.environment = env
	add_child(_world_env)

	_sun = DirectionalLight3D.new()
	_sun.shadow_enabled = true
	_sun.directional_shadow_max_distance = 135.0
	add_child(_sun)


func _apply_lighting_preset(preset_id: int, announce: bool) -> void:
	if not LIGHTING_PRESETS.has(preset_id):
		return
	_time_preset = preset_id
	var p: Dictionary = LIGHTING_PRESETS[preset_id]
	if _sun != null:
		_sun.rotation_degrees = p["sun_rot"]
		_sun.light_color = p["sun_color"]
		_sun.light_energy = float(p["sun_energy"])
	if _sky_mat != null:
		_sky_mat.sky_top_color = p["sky_top"]
		_sky_mat.sky_horizon_color = p["sky_horizon"]
		_sky_mat.ground_horizon_color = p["sky_horizon"]
	if _world_env != null and _world_env.environment != null:
		_world_env.environment.ambient_light_color = p["ambient_color"]
		_world_env.environment.ambient_light_energy = float(p["ambient_energy"])
		_world_env.environment.fog_light_color = p["fog_color"]
	_current_gi_exposure = float(p["gi_exposure"])
	_sync_building_gi_exposure()
	if announce:
		_show_message("Time of day: %s" % str(p["name"]))


func _sync_building_gi_exposure() -> void:
	if _buildings == null:
		return
	for child in _buildings.get_children():
		if child.has_method("set_gi_exposure"):
			child.call("set_gi_exposure", _current_gi_exposure)


func _build_hud() -> void:
	var panel := PanelContainer.new()
	panel.position = Vector2(16, 16)
	panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var style := StyleBoxFlat.new()
	style.bg_color = Color("#0c161cc8")
	style.border_color = Color("#2c424d")
	style.set_border_width_all(1)
	style.set_corner_radius_all(6)
	style.set_content_margin_all(10)
	panel.add_theme_stylebox_override("panel", style)
	_hud.add_child(panel)

	var vbox := VBoxContainer.new()
	vbox.add_theme_constant_override("separation", 3)
	vbox.mouse_filter = Control.MOUSE_FILTER_IGNORE
	panel.add_child(vbox)

	_location_lbl = _make_hud_label(vbox, "GULF PORT  /  PORT DOWNTOWN", 16, Color("#e9efeb"))
	_interaction_lbl = _make_hud_label(vbox, "", 14, Color("#ffe082"))
	_readout_lbl = _make_hud_label(vbox, "", 13, Color("#a9c0c8"))
	_controls_lbl = _make_hud_label(
		vbox,
		"WASD Move · E Door/Vehicle · F Fly · R Speed · M Map/Teleport · N Minimap · 1-4 Sky · F5 Cam",
		11,
		Color("#7c96a0")
	)
	_message_lbl = _make_hud_label(vbox, "", 12, Color("#6ce0c7"))


func _make_hud_label(parent: Control, text_val: String, font_size: int, color: Color) -> Label:
	var lbl := Label.new()
	lbl.text = text_val
	lbl.add_theme_font_size_override("font_size", font_size)
	lbl.add_theme_color_override("font_color", color)
	lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	parent.add_child(lbl)
	return lbl


func _update_hud(world_xz: Vector2) -> void:
	if _location_lbl == null:
		return
	var active_int: Node3D = _buildings.get("active_interior") as Node3D if _buildings != null else null
	var next_loc := "GULF PORT  /  PORT DOWNTOWN"
	if active_int != null and active_int.get("plan") != null:
		var flr := int(active_int.call("current_floor", _player.global_position.y)) if active_int.has_method("current_floor") else 0
		var flr_tag := "GROUND FLOOR" if flr == 0 else "FLOOR %d" % (flr + 1)
		next_loc = "%s  /  %s" % [str(active_int.plan.label).to_upper(), flr_tag]
	elif not _is_in_gulf_port_bounds(world_xz):
		next_loc = "REGIONAL TERRAIN  /  320 × 256 KM"
	elif world_xz.x < -59500.0:
		next_loc = "GULF PORT  /  HARBOR QUAY"
	elif world_xz.y > 31800.0:
		next_loc = "GULF PORT  /  SOUTH RIVER EDGE"
	elif world_xz.x > -55000.0:
		next_loc = "GULF PORT  /  CORRIDOR MIDTOWN"

	if _location_lbl.text != next_loc:
		_location_lbl.text = next_loc

	var in_gulf := _is_in_gulf_port_bounds(world_xz)
	var ground_y := ground_height_local(world_xz - GULF_PORT_ORIGIN) if in_gulf else _snapshot.height_at(world_xz)
	var alt := _player.position.y - ground_y
	var mode_str := "Drive" if (_vehicle_boarding != null and _vehicle_boarding.is_driving()) else ("Fly (%d m/s)" % int(FLY_SPEEDS_MPS[_speed_index]) if _player.developer_flying else "On Foot")
	var gps_str := _map_layer.get_gps_status_text() if _map_layer != null else ""
	var gps_part := ("  ·  %s" % gps_str) if not gps_str.is_empty() else ""
	_readout_lbl.text = "%s  ·  X %.1f / Z %.1f km  ·  Alt %.1f m%s" % [
		mode_str, world_xz.x / 1000.0, world_xz.y / 1000.0, alt, gps_part,
	]


func _on_nearby_vehicle_changed(info: Dictionary) -> void:
	_nearby_vehicle_info = info
	_refresh_interaction_prompt()


func _on_boarding_changed(driving: bool, _vehicle: Node3D, label: String) -> void:
	_driving_label = label if driving else ""
	_refresh_interaction_prompt()


func _refresh_interaction_prompt() -> void:
	if _interaction_lbl == null:
		return
	if not _driving_label.is_empty():
		_interaction_lbl.text = "E  Exit %s  ·  WASD Drive  ·  Space Handbrake  ·  L Lights  ·  F5 Cam" % _driving_label
	elif _nearest_door != null and is_instance_valid(_nearest_door):
		_interaction_lbl.text = "E  %s" % (_nearest_door_prompt if not _nearest_door_prompt.is_empty() else "Open Door")
	elif not _nearby_vehicle_info.is_empty():
		var verb := "Steal" if bool(_nearby_vehicle_info.get("occupied", true)) else "Drive"
		var v_label := String(_nearby_vehicle_info.get("label", "Vehicle"))
		_interaction_lbl.text = "E  %s %s" % [verb, v_label]
	else:
		_interaction_lbl.text = "M  Map & Regional Teleport  ·  Approach vehicle or building door"


func _show_message(msg: String) -> void:
	if _message_lbl != null:
		_message_lbl.text = msg
		_message_timer = 5.0


func _get_lot_count() -> int:
	if _buildings != null:
		var v: Variant = _buildings.get("lot_count")
		if v != null:
			return int(v)
	return 0


func _fail_startup(reason: String) -> void:
	push_error(reason)
	if is_instance_valid(_player):
		_player.set_physics_process(false)
		_player.developer_input_locked = true
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	var lbl := Label.new()
	lbl.text = reason
	lbl.position = Vector2(24, 24)
	_hud.add_child(lbl)
