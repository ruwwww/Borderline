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
const InteractionPrompt = preload("res://ui/world_interaction_prompt.gd")
const InteriorLighting = preload("res://addons/enterable_buildings/interior_lighting.gd")
const Weather = preload("res://world/weather/weather.gd")
const WeatherField = preload("res://world/weather/weather_field.gd")
const RegionalHighwaysScript = preload("res://world/gulf_port/regional_highways.gd")
const RegionalCitiesScript = preload("res://world/gulf_port/regional_cities.gd")
const Habitats = preload("res://addons/regional_population/habitats.gd")

const GULF_PORT_ORIGIN := Vector2(-56000.0, 28000.0)
const ORIGIN_STEP_M := 6000.0
const MAX_HEIGHT_M := 22000.0
const FLY_SPEEDS_MPS := [45.0, 200.0, 900.0, 3000.0]
const GULF_PORT_HIGHWAY_CAPTURE_XZ := Vector2(-51800.0, 28000.0)
const REGION_GPS_CAPTURE_XZ := Vector2(64000.0, 64000.0)
const RIVER_HUB_XZ := Vector2(64000.0, 64000.0)

const TERRAIN_FOLDER := "res://terrain-v4-88807732-ff07e9a6"
const LAYOUT_JSON_PATH := "res://exports/gulf_port_layout_88807732.json"
const ROADS_SCRIPT_PATH := "res://world/gulf_port/gulf_port_roads.gd"
const BUILDINGS_SCRIPT_PATH := "res://world/gulf_port/gulf_port_buildings.gd"
const RUNNER_SCRIPT_PATH := "res://addons/city_layout/gulf_port_runner.gd"

const LIGHTING_PRESETS := [
	[8.0, "Morning"], [12.0, "Noon"], [17.3, "Golden hour"], [0.0, "Night"],
]

@onready var _surface: Surface = $Region
@onready var _district: Node3D = $GulfPortDistrict
@onready var _player: PlayerController = $Player
@onready var _hud: CanvasLayer = $HUD

var _snapshot := Snapshot.new()
var _layout: Dictionary = {}
var _roads: Node3D = null
var _buildings: Node3D = null
var _regional_highways: Node3D = null
var _regional_cities: Node3D = null
var _settlements: Node3D = null
var _habitats: Node3D = null
var _settlement_sites: Array = []
var _traffic_manager: Node = null
var _pedestrian_manager: Node = null
var _vehicle_boarding: VehicleBoardingScript = null
var _map_layer: GulfPortMapScript = null

var _world_env: WorldEnvironment
var _sun: DirectionalLight3D
var _weather: Weather

var _origin := GULF_PORT_ORIGIN
var _speed_index := 1
var _guides := true
var _ready_to_play := false
var _last_stand := GULF_PORT_ORIGIN
var _spawn_anchor := {}

var _interaction_prompt: InteractionPrompt
var _location_lbl: Label
var _message_lbl: Label
var _message_timer := 0.0
var _prev_interact := false
var _click_light_pending := false

var _capture_street_path := ""
var _capture_aerial_path := ""
var _capture_map_path := ""
var _capture_region_map_path := ""
var _capture_highway_path := ""
var _capture_city_zoom_path := ""
var _capture_river_hub_path := ""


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
	_setup_regional_content()

	_district.position = Vector3.ZERO
	_build_district_roads_and_buildings()
	_spawn_player_on_ground(is_capture)
	_setup_weather()
	_setup_traffic_and_boarding()
	_build_hud()
	_setup_map_layer(is_capture)
	_update_hud(_world_xz())
	if OS.is_debug_build() and not is_capture:
		var developer := preload("res://developer/tools.gd").new()
		developer.name = "DeveloperTools"
		add_child(developer)

	_ready_to_play = true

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
		elif arg.begins_with("--capture-region-map="):
			_capture_region_map_path = arg.substr("--capture-region-map=".length()).strip_edges()
		elif arg == "--capture-region-map" and i + 1 < args.size():
			_capture_region_map_path = args[i + 1].strip_edges()
		elif arg.begins_with("--capture-highway="):
			_capture_highway_path = arg.substr("--capture-highway=".length()).strip_edges()
		elif arg == "--capture-highway" and i + 1 < args.size():
			_capture_highway_path = args[i + 1].strip_edges()
		elif arg.begins_with("--capture-city-zoom="):
			_capture_city_zoom_path = arg.substr("--capture-city-zoom=".length()).strip_edges()
		elif arg == "--capture-city-zoom" and i + 1 < args.size():
			_capture_city_zoom_path = args[i + 1].strip_edges()
		elif arg.begins_with("--capture-river-hub="):
			_capture_river_hub_path = arg.substr("--capture-river-hub=".length()).strip_edges()
		elif arg == "--capture-river-hub" and i + 1 < args.size():
			_capture_river_hub_path = args[i + 1].strip_edges()


func _is_capture_mode() -> bool:
	return (not _capture_street_path.is_empty()
		or not _capture_aerial_path.is_empty()
		or not _capture_map_path.is_empty()
		or not _capture_region_map_path.is_empty()
		or not _capture_highway_path.is_empty()
		or not _capture_city_zoom_path.is_empty()
		or not _capture_river_hub_path.is_empty())


func _run_capture_and_quit() -> void:
	if not _capture_city_zoom_path.is_empty():
		if _map_layer != null:
			if _map_layer.has_method("set_region_map_mode"):
				_map_layer.call("set_region_map_mode", true)
			if not _map_layer.is_map_open():
				_map_layer.toggle_map()
			if _map_layer.has_method("focus_region_world"):
				_map_layer.call("focus_region_world", GULF_PORT_ORIGIN, 14.0)
			else:
				var rc: Variant = _map_layer.get("_region_canvas")
				if rc is Control:
					rc.set("zoom", 14.0)
					rc.set("center_world", GULF_PORT_ORIGIN)
					rc.call("queue_redraw")
		for _i in 4:
			await get_tree().process_frame
	elif not _capture_region_map_path.is_empty():
		if _map_layer != null:
			if _map_layer.has_method("set_region_map_mode"):
				_map_layer.call("set_region_map_mode", true)
			if not _map_layer.is_map_open():
				_map_layer.toggle_map()
			if _map_layer.has_method("set_gps_waypoint_world"):
				_map_layer.call("set_gps_waypoint_world", REGION_GPS_CAPTURE_XZ)
			else:
				_map_layer.set_gps_waypoint(REGION_GPS_CAPTURE_XZ - GULF_PORT_ORIGIN)
		for _i in 4:
			await get_tree().process_frame
	elif not _capture_map_path.is_empty():
		if _map_layer != null:
			if _map_layer.has_method("set_region_map_mode"):
				_map_layer.call("set_region_map_mode", false)
			if not _map_layer.is_map_open():
				_map_layer.toggle_map()
			_map_layer.set_gps_waypoint(Vector2(-1600.0, 400.0))
		for _i in 4:
			await get_tree().process_frame
	elif not _capture_river_hub_path.is_empty():
		var target_rh := RIVER_HUB_XZ
		if _regional_cities != null and _regional_cities.has_method("find_street_spawn_near"):
			target_rh = _regional_cities.call("find_street_spawn_near", RIVER_HUB_XZ)
		_on_map_teleport_requested(target_rh, 0.0)
		var cam_xz := target_rh
		var cam_y := ground_height_world(cam_xz) + 0.16
		_place_world(cam_xz, cam_y)
		if _regional_cities != null and _regional_cities.has_method("update_observer_buildings"):
			_regional_cities.call("update_observer_buildings", cam_xz, _player.global_position, true)
		_player.camera_yaw.rotation.y = -PI * 0.42
		_player.arm.rotation.x = -0.14
		_player.camera_rig.set_look_angles(-PI * 0.42, -0.14)
		_snap_camera()
		if _map_layer != null:
			_map_layer.update_player_state(cam_xz - GULF_PORT_ORIGIN, 0.016)
		_update_hud(cam_xz)
		for _i in 10:
			await get_tree().physics_frame
			await get_tree().process_frame
	elif not _capture_highway_path.is_empty():
		_on_map_teleport_requested(GULF_PORT_HIGHWAY_CAPTURE_XZ, 0.0)
		var cam_xz := GULF_PORT_HIGHWAY_CAPTURE_XZ + Vector2(-7.0, 1.5)
		var cam_y := ground_height_world(cam_xz) + 0.20
		_place_world(cam_xz, cam_y)
		_player.camera_yaw.rotation.y = -PI * 0.5
		_player.arm.rotation.x = -0.14
		_player.camera_rig.set_look_angles(-PI * 0.5, -0.14)
		_snap_camera()
		if _map_layer != null:
			_map_layer.update_player_state(cam_xz - GULF_PORT_ORIGIN, 0.016)
		_update_hud(cam_xz)
		for _i in 8:
			await get_tree().physics_frame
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
	var out_rel := _capture_city_zoom_path if not _capture_city_zoom_path.is_empty() else (
		_capture_river_hub_path if not _capture_river_hub_path.is_empty() else (
			_capture_region_map_path if not _capture_region_map_path.is_empty() else (
				_capture_highway_path if not _capture_highway_path.is_empty() else (
					_capture_map_path if not _capture_map_path.is_empty() else (
						_capture_aerial_path if not _capture_aerial_path.is_empty() else _capture_street_path
					)
				)
			)
		)
	)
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


func _setup_regional_content() -> void:
	_regional_highways = RegionalHighwaysScript.new()
	_regional_highways.name = "RegionalHighways"
	_surface.add_child(_regional_highways)
	_regional_highways.call("build_from_snapshot", _snapshot)

	_settlement_sites = []
	for site_var in _snapshot.settlements:
		if site_var is Dictionary:
			var sid := str(site_var.get("id", ""))
			if sid == "port_104_156" or sid == "coast_dock_98_156":
				continue
			_settlement_sites.append(site_var)

	var hw_polys: Array = _regional_highways.call("get_all_highway_polylines_world") if _regional_highways.has_method("get_all_highway_polylines_world") else []
	_regional_cities = RegionalCitiesScript.new()
	_regional_cities.name = "RegionalCities"
	_surface.add_child(_regional_cities)
	_regional_cities.call("build_from_snapshot", _snapshot, _settlement_sites, hw_polys, _snapshot.seed)
	_settlements = _regional_cities

	_habitats = Habitats.new()
	_habitats.name = "Habitats"
	_surface.add_child(_habitats)
	_habitats.call("setup", _snapshot.seed, _snapshot.bounds, _snapshot.height_at, _snapshot.can_stand, _snapshot.is_submerged, Callable(_regional_cities, "is_developed"))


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
				var rect_road_fn := Callable(_roads, "is_rect_on_road") if _roads != null and _roads.has_method("is_rect_on_road") else Callable()
				if _buildings.get_method_argument_count(&"build_from_layout") >= 4:
					_buildings.call("build_from_layout", _layout, gh_fn, road_fn, rect_road_fn)
				else:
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
	if _regional_highways != null and _regional_highways.has_method("update_streaming"):
		_regional_highways.call("update_streaming", spawn_world, true)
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
		_traffic_manager.setup(district_obs_fn, district_gh_fn, _traffic_weather, _traffic_lights_needed)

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
	_vehicle_boarding.process_physics_priority = process_physics_priority + 1
	_vehicle_boarding.require_clear_access = true
	add_child(_vehicle_boarding)
	_vehicle_boarding.setup(_player, _traffic_manager, Callable(self, "ground_height_scene"))


func _setup_map_layer(is_capture: bool) -> void:
	_map_layer = GulfPortMapScript.new()
	_map_layer.name = "GulfPortMap"
	add_child(_map_layer)
	var argc := _map_layer.get_method_argument_count(&"setup")
	if argc >= 9:
		_map_layer.call("setup", _layout, _roads, _buildings, _player, _district, is_capture, _snapshot, _regional_highways, _regional_cities)
	elif argc >= 8:
		_map_layer.call("setup", _layout, _roads, _buildings, _player, _district, is_capture, _snapshot, _regional_highways)
	else:
		_map_layer.setup(_layout, _roads, _buildings, _player, _district, is_capture)
	_map_layer.teleport_requested.connect(_on_map_teleport_requested)


func _on_map_teleport_requested(world_xz: Vector2, altitude_m: float) -> void:
	var allowed := _snapshot.bounds.grow(-16.0)
	var target_world := world_xz.clamp(allowed.position, allowed.end)
	if altitude_m <= 0.1:
		if _vehicle_boarding != null and _vehicle_boarding.is_driving():
			_vehicle_boarding.exit_vehicle()
		if _is_in_gulf_port_bounds(target_world):
			var local_xz := target_world - GULF_PORT_ORIGIN
			if local_xz.length() < 80.0 and not _spawn_anchor.is_empty():
				local_xz = _spawn_anchor.get("player_xz", local_xz)
			target_world = GULF_PORT_ORIGIN + local_xz
			_rebase(target_world)
			_surface.update_collision(target_world)
			if _regional_highways != null and _regional_highways.has_method("update_streaming"):
				_regional_highways.call("update_streaming", target_world, true)
			if _roads != null and _roads.has_method("update_collision"):
				_roads.call("update_collision", local_xz)
			var y := ground_height_local(local_xz) + 0.14
			if _buildings != null and _buildings.has_method("update_streaming"):
				_buildings.call("update_streaming", Vector3(local_xz.x, y, local_xz.y), true)
			_clear_player_platform_state()
			_place_world(target_world, y)
			_player.reset_physics_interpolation()
			_player.velocity = Vector3.ZERO
			_player.set_developer_flight(false)
			_surface.set_guides_visible(false)
			_player.camera.near = 0.16
			_player.camera.far = 65000.0
			_player.set_camera_mode(CameraRig.Mode.THIRD_PERSON_BACK)
			_set_fly_speed()
			_snap_camera()
			_last_stand = target_world
			_ensure_pickup_near_world(target_world)
			_update_hud(target_world)
			_show_message("Arrived at Gulf Port street level")
		else:
			if _snapshot.is_submerged(target_world) and absf(ground_height_world(target_world) - _snapshot.height_at(target_world)) < 0.02:
				_fly_to(target_world, 120.0, _player.camera_yaw.rotation.y, -0.25)
				_show_message("Water below — arrived in flight at X %.1f / Z %.1f km" % [target_world.x / 1000.0, target_world.y / 1000.0])
				return
			_rebase(target_world)
			_surface.update_collision(target_world)
			if _regional_highways != null and _regional_highways.has_method("update_streaming"):
				_regional_highways.call("update_streaming", target_world, true)
			if _regional_cities != null and _regional_cities.has_method("update_streaming"):
				_regional_cities.call("update_streaming", target_world, true, true)
			var y := ground_height_world(target_world) + 0.14
			_clear_player_platform_state()
			_place_world(target_world, y)
			_player.reset_physics_interpolation()
			if _regional_cities != null and _regional_cities.has_method("update_observer_buildings"):
				_regional_cities.call("update_observer_buildings", target_world, _player.global_position, true)
			_player.velocity = Vector3.ZERO
			_player.set_developer_flight(false)
			_surface.set_guides_visible(false)
			_player.camera.near = 0.16
			_player.camera.far = 65000.0
			_player.set_camera_mode(CameraRig.Mode.THIRD_PERSON_BACK)
			_set_fly_speed()
			_snap_camera()
			_last_stand = target_world
			_ensure_pickup_near_world(target_world)
			_update_hud(target_world)
			_show_message("Ground arrival · %s" % get_location_label(target_world))
	else:
		_fly_to(target_world, altitude_m, _player.camera_yaw.rotation.y, -0.25)
		if _regional_highways != null and _regional_highways.has_method("update_streaming"):
			_regional_highways.call("update_streaming", target_world, true)
		_update_hud(target_world)
		_show_message("Flew to X %.1f / Z %.1f km" % [target_world.x / 1000.0, target_world.y / 1000.0])


func _ensure_pickup_near_world(world_xz: Vector2) -> void:
	if _traffic_manager == null or not _traffic_manager.has_method("spawn_parked_vehicle"):
		return
	var scene_pos := Vector3(world_xz.x - _origin.x, ground_height_world(world_xz), world_xz.y - _origin.y)
	var persistent: Variant = _traffic_manager.get("persistent_vehicles")
	if persistent is Array:
		for v in persistent:
			if v is Node3D and is_instance_valid(v):
				var v_xz := Vector2((v as Node3D).global_position.x, (v as Node3D).global_position.z)
				if v_xz.distance_to(Vector2(scene_pos.x, scene_pos.z)) <= 40.0:
					return
	var pickup_world := world_xz + Vector2(5.5, 0.0)
	var pickup_y := maxf(ground_height_world(pickup_world), 0.05) + 0.08
	var district_local := pickup_world - GULF_PORT_ORIGIN
	_traffic_manager.spawn_parked_vehicle("pickup", Vector3(district_local.x, pickup_y, district_local.y), PI * 0.5)


func ground_height_local(local_xz: Vector2) -> float:
	if _roads != null and _roads.has_method("ground_height"):
		return float(_roads.call("ground_height", local_xz))
	return _snapshot.height_at(GULF_PORT_ORIGIN + local_xz)


func ground_height_world(world_xz: Vector2) -> float:
	if _is_in_gulf_port_bounds(world_xz):
		return ground_height_local(world_xz - GULF_PORT_ORIGIN)
	var nat_y := _snapshot.height_at(world_xz)
	if _regional_cities != null and _regional_cities.has_method("ground_height_world"):
		var city_y := float(_regional_cities.call("ground_height_world", world_xz))
		if absf(city_y - nat_y) > 0.001:
			return city_y
	if _regional_highways != null and _regional_highways.has_method("ground_height_world"):
		return float(_regional_highways.call("ground_height_world", world_xz))
	return nat_y


func ground_height_scene(scene_xz: Vector2) -> float:
	return ground_height_world(_origin + scene_xz)


func _is_in_gulf_port_bounds(world_xz: Vector2) -> bool:
	return world_xz.x >= -64600.0 and world_xz.x <= -52400.0 and world_xz.y >= 23900.0 and world_xz.y <= 36600.0


func _traffic_weather(district_xz: Vector2) -> Dictionary:
	var at := GULF_PORT_ORIGIN + district_xz
	return {"wetness": _weather.field.wetness_at(at), "rain": _weather.field.rain_at(at)}


func _traffic_lights_needed(district_xz: Vector2) -> bool:
	return _weather.vehicle_lights_needed(GULF_PORT_ORIGIN + district_xz)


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
			_place_world(_last_stand, ground_height_world(_last_stand) + 0.15)
			_player.velocity = Vector3.ZERO
			world_xz = _last_stand
			inside = world_xz
		elif _player.is_on_floor():
			_last_stand = inside
		_surface.update_collision(inside)
		var floor_h := ground_height_world(inside)
		if _player.position.y < floor_h - 3.5:
			_place_world(inside, floor_h + 0.2)
			_player.velocity = Vector3.ZERO
	elif flying:
		var floor_y := maxf(ground_height_world(inside), 0.0) + 3.0
		var safe_y := clampf(_player.position.y, floor_y, MAX_HEIGHT_M)
		if not inside.is_equal_approx(world_xz) or not is_equal_approx(safe_y, _player.position.y):
			_place_world(inside, safe_y)
			world_xz = inside
	elif driving:
		_surface.update_collision(inside)

	if maxf(absf(_player.position.x), absf(_player.position.z)) > ORIGIN_STEP_M:
		_rebase(world_xz)
		world_xz = _world_xz()
		inside = world_xz.clamp(allowed.position, allowed.end)

	if _regional_highways != null and _regional_highways.has_method("update_streaming"):
		_regional_highways.call("update_streaming", inside, false)
	if _regional_cities != null and _regional_cities.has_method("update_streaming"):
		_regional_cities.call("update_streaming", inside, not flying, false)
	if _regional_cities != null and _regional_cities.has_method("update_observer_buildings"):
		var alt_above := _player.position.y - maxf(ground_height_world(inside), 0.0)
		if not flying or alt_above < 280.0:
			_regional_cities.call("update_observer_buildings", inside, _player.global_position)
	if _habitats != null and _habitats.has_method("update_observer"):
		_habitats.call("update_observer", inside, _player.position.y - maxf(ground_height_world(inside), 0.0))

	var dist_to_gulf := world_xz.distance_to(GULF_PORT_ORIGIN)
	if dist_to_gulf < 9500.0:
		var district_local_xz := world_xz - GULF_PORT_ORIGIN
		if _roads != null and _roads.has_method("update_collision"):
			_roads.call("update_collision", district_local_xz)
		if _buildings != null and _buildings.has_method("update_streaming"):
			_buildings.call("update_streaming", Vector3(district_local_xz.x, _player.position.y, district_local_xz.y), false)

	_update_interaction(driving, flying)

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
		if not map_open and not _is_capture_mode():
			if Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
				_click_light_pending = true
			else:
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
		KEY_T:
			if _map_layer == null or not _map_layer.has_method("teleport_to_pin") or not bool(_map_layer.call("teleport_to_pin")):
				_show_message("Drop a GPS pin on Map [M] first (or Double-Click / Shift+Click to teleport)")
		KEY_R:
			_speed_index = (_speed_index + 1) % FLY_SPEEDS_MPS.size()
			_set_fly_speed()
			if _player.developer_flying:
				_show_message("Flight speed: %d m/s" % int(FLY_SPEEDS_MPS[_speed_index]))
		KEY_B:
			_guides = not _guides
			_surface.set_guides_visible(_guides and _player.developer_flying)
			_show_message("Aerial backbone guides enabled" if _guides else "Aerial backbone guides hidden")
		KEY_H:
			var env := _world_env.environment
			env.fog_enabled = not env.fog_enabled
			_show_message("Distance haze %s" % ("on" if env.fog_enabled else "off"))
		KEY_1, KEY_2, KEY_3, KEY_4:
			var preset: int = event.physical_keycode - KEY_1
			if event.shift_pressed:
				_apply_weather_preset(preset)
			else:
				_apply_lighting_preset(preset + 1, true)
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
	if _regional_highways != null and _regional_highways.has_method("update_streaming"):
		_regional_highways.call("update_streaming", at, true)
	if in_gulf and _roads != null and _roads.has_method("update_collision"):
		_roads.call("update_collision", at - GULF_PORT_ORIGIN)
	var ground_y := ground_height_world(at)
	_clear_player_platform_state()
	_place_world(at, ground_y + 0.16)
	_player.reset_physics_interpolation()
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
	var ground_y := ground_height_world(target)
	_clear_player_platform_state()
	_place_world(target, maxf(ground_y, 0.0) + altitude_above_ground)
	_player.reset_physics_interpolation()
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
	var car: Node3D = _vehicle_boarding.get_active_vehicle() if driving else null
	var car_vel := Vector3.ZERO
	var car_ang := Vector3.ZERO
	if car != null and is_instance_valid(car) and car is RigidBody3D:
		car_vel = (car as RigidBody3D).linear_velocity
		car_ang = (car as RigidBody3D).angular_velocity

	var old_origin := _origin
	var new_origin := (target / ORIGIN_STEP_M).round() * ORIGIN_STEP_M
	var shift := new_origin - old_origin
	_origin = new_origin
	_surface.set_origin(_origin)
	_district.position = Vector3(GULF_PORT_ORIGIN.x - _origin.x, 0.0, GULF_PORT_ORIGIN.y - _origin.y)
	if _weather != null:
		_weather.set_scene_origin(_origin)
	if _roads != null:
		_roads.set_weather_origin(_origin)
	if _regional_highways != null and _regional_highways.has_method("set_weather_origin"):
		_regional_highways.call("set_weather_origin", _origin)
	if _regional_cities != null and _regional_cities.has_method("set_weather_origin"):
		_regional_cities.call("set_weather_origin", _origin)

	_surface.update_collision(target)
	if _regional_highways != null and _regional_highways.has_method("update_streaming"):
		_regional_highways.call("update_streaming", target, true)
	if _regional_cities != null and _regional_cities.has_method("update_streaming"):
		_regional_cities.call("update_streaming", target, true, true)
	if _is_in_gulf_port_bounds(target) and _roads != null and _roads.has_method("update_collision"):
		_roads.call("update_collision", target - GULF_PORT_ORIGIN)

	var shifted_car := false
	if _traffic_manager != null and shift != Vector2.ZERO:
		var persistent: Variant = _traffic_manager.get("persistent_vehicles")
		if persistent is Array:
			for v in persistent:
				if v is Node3D and is_instance_valid(v) and (v as Node3D).get_parent() == self:
					(v as Node3D).position -= Vector3(shift.x, 0.0, shift.y)
					if (v as Node3D).has_method("reset_physics_interpolation"):
						(v as Node3D).reset_physics_interpolation()
					if v == car:
						shifted_car = true

	if not driving:
		_place_world(current, height)
	elif car != null and is_instance_valid(car):
		if not shifted_car and car.get_parent() == self and shift != Vector2.ZERO:
			car.position -= Vector3(shift.x, 0.0, shift.y)
		car.reset_physics_interpolation()
		if car is RigidBody3D:
			(car as RigidBody3D).linear_velocity = car_vel
			(car as RigidBody3D).angular_velocity = car_ang
		_player.global_position = car.global_position
	_snap_camera()


func _world_xz() -> Vector2:
	return _origin + Vector2(_player.position.x, _player.position.z)


func _place_world(at: Vector2, height: float) -> void:
	var local := at - _origin
	_player.position = Vector3(local.x, height, local.y)


## Clears cached CharacterBody3D floor/platform tracking before relocating across origins.
func _clear_player_platform_state() -> void:
	if not is_instance_valid(_player):
		return
	var saved_mask: int = _player.collision_mask
	var saved_on_leave: CharacterBody3D.PlatformOnLeave = _player.platform_on_leave
	_player.collision_mask = 0
	_player.platform_on_leave = CharacterBody3D.PLATFORM_ON_LEAVE_DO_NOTHING
	_player.velocity = Vector3.ZERO
	_player.move_and_slide()
	_player.velocity = Vector3.ZERO
	_player.collision_mask = saved_mask
	_player.platform_on_leave = saved_on_leave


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
	env.fog_mode = Environment.FOG_MODE_DEPTH
	env.fog_density = 0.79
	env.sky = Sky.new()
	_world_env.environment = env
	add_child(_world_env)

	_sun = DirectionalLight3D.new()
	_sun.shadow_enabled = true
	_sun.directional_shadow_max_distance = 135.0
	add_child(_sun)


func _setup_weather() -> void:
	_weather = Weather.new()
	_weather.name = "Weather"
	_weather.process_physics_priority = process_physics_priority + 2
	_weather.start_hour = 12.0
	_weather.day_night.paused = true
	var cell := WeatherField.new(_snapshot.bounds, Vector2i(144, 128),
		GULF_PORT_ORIGIN + Vector2(11000.0, -7800.0), Vector2(14500.0, 12000.0), Vector2(1800.0, 1150.0))
	_weather.configure(_world_env, _sun, cell, 9.0)
	_weather.set_scene_origin(_origin)
	if _buildings != null:
		_weather.building_daylight_changed.connect(_buildings.set_gi_exposure)
	if _roads != null:
		_roads.set_weather_surface(cell)
		_roads.set_weather_origin(_origin)
	if _regional_highways != null and _regional_highways.has_method("set_weather_surface"):
		_regional_highways.call("set_weather_surface", cell)
		_regional_highways.call("set_weather_origin", _origin)
	if _regional_cities != null and _regional_cities.has_method("set_weather_surface"):
		_regional_cities.call("set_weather_surface", cell)
		_regional_cities.call("set_weather_origin", _origin)
		if _regional_cities.has_method("set_gi_exposure"):
			_weather.building_daylight_changed.connect(Callable(_regional_cities, "set_gi_exposure"))
	add_child(_weather)


func _apply_lighting_preset(preset_id: int, announce: bool) -> void:
	if preset_id < 1 or preset_id > LIGHTING_PRESETS.size():
		return
	var preset: Array = LIGHTING_PRESETS[preset_id - 1]
	_weather.set_time_of_day(preset[0])
	if announce:
		_show_message("Time of day: %s" % preset[1])


func _apply_weather_preset(preset: int) -> void:
	if preset == 3:
		var show_clouds := not _weather.clouds_enabled
		_weather.set_clouds_enabled(show_clouds)
		_show_message("Volumetric clouds %s" % ("on" if show_clouds else "off"))
	else:
		_weather.field.mode = preset as WeatherField.Mode
		_show_message(["Local weather", "Clear weather", "Storm"][preset])


func _build_hud() -> void:
	_interaction_prompt = InteractionPrompt.new()
	_interaction_prompt.name = "WorldInteractionPrompt"
	_hud.add_child(_interaction_prompt)

	var loc_panel := PanelContainer.new()
	loc_panel.position = Vector2(16, 16)
	loc_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var loc_style := StyleBoxFlat.new()
	loc_style.bg_color = Color("#0c161cc8")
	loc_style.border_color = Color("#2c424d")
	loc_style.set_border_width_all(1)
	loc_style.set_corner_radius_all(6)
	loc_style.set_content_margin_all(8)
	loc_panel.add_theme_stylebox_override("panel", loc_style)
	_hud.add_child(loc_panel)

	_location_lbl = Label.new()
	_location_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_location_lbl.add_theme_font_size_override("font_size", 14)
	_location_lbl.add_theme_color_override("font_color", Color("#e9efeb"))
	_location_lbl.text = "GULF PORT  ·  PORT DOWNTOWN"
	loc_panel.add_child(_location_lbl)

	_message_lbl = Label.new()
	_message_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_message_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_message_lbl.add_theme_color_override("font_shadow_color", Color.BLACK)
	_message_lbl.add_theme_constant_override("shadow_offset_y", 2)
	_hud.add_child(_message_lbl)
	_message_lbl.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_WIDE)
	_message_lbl.offset_top = -48.0
	_message_lbl.offset_bottom = -22.0


func get_location_label(world_xz: Vector2) -> String:
	var active_int: Node3D = _buildings.get("active_interior") as Node3D if _buildings != null else null
	if active_int == null and _regional_cities != null:
		active_int = _regional_cities.get("active_interior") as Node3D
	if active_int != null and active_int.get("plan") != null:
		var flr := int(active_int.call("current_floor", _player.global_position.y)) if active_int.has_method("current_floor") else 0
		var flr_tag := "GROUND FLOOR" if flr == 0 else "FLOOR %d" % (flr + 1)
		return "%s  ·  %s" % [str(active_int.plan.label).to_upper(), flr_tag]
	if _is_in_gulf_port_bounds(world_xz):
		if world_xz.x < -59500.0:
			return "GULF PORT  ·  HARBOR QUAY"
		if world_xz.y > 31800.0:
			return "GULF PORT  ·  SOUTH RIVER EDGE"
		if world_xz.x > -55000.0:
			return "GULF PORT  ·  CORRIDOR MIDTOWN"
		return "GULF PORT  ·  PORT DOWNTOWN"

	var best_name := ""
	var best_d2 := 5000.0 * 5000.0
	for site_var in _settlement_sites:
		if site_var is Dictionary:
			var pair: Array = site_var.get("position_xz_m", [])
			if pair.size() >= 2:
				var d2 := world_xz.distance_squared_to(Vector2(float(pair[0]), float(pair[1])))
				if d2 < best_d2:
					best_d2 = d2
					best_name = str(site_var.get("name", "")).to_upper()
	if _snapshot.plan != null:
		for site_var in _snapshot.plan.sites:
			if site_var is Dictionary:
				var sid := str(site_var.get("id", ""))
				if sid == "gulf_harbor":
					continue
				var d2 := world_xz.distance_squared_to(site_var.get("position", Vector2.ZERO))
				if d2 < best_d2:
					best_d2 = d2
					best_name = str(site_var.get("name", "")).to_upper()
	if not best_name.is_empty():
		return "%s  ·  320 × 256 KM" % best_name

	if _regional_highways != null and _regional_highways.has_method("ground_height_world"):
		var hw_y := float(_regional_highways.call("ground_height_world", world_xz))
		var nat_y := _snapshot.height_at(world_xz)
		if absf(hw_y - nat_y) > 0.008:
			return "REGIONAL HIGHWAY  ·  320 × 256 KM"
	return "WILDERNESS  ·  320 × 256 KM"


func _update_hud(world_xz: Vector2) -> void:
	if _location_lbl == null:
		return
	var next_loc := get_location_label(world_xz)
	if _location_lbl.text != next_loc:
		_location_lbl.text = next_loc


func _update_interaction(driving: bool, flying: bool) -> void:
	var intent := _player.control_session.current_intent
	var interact_now: bool = intent != null and intent.interact
	var pressed := interact_now and not _prev_interact
	_prev_interact = interact_now
	var clicked := _click_light_pending
	_click_light_pending = false
	_interaction_prompt.clear_target()

	if _player.developer_input_locked or flying or (_map_layer != null and _map_layer.is_map_open()):
		if _vehicle_boarding != null:
			_vehicle_boarding.set_interact_blocked(true)
		return
	if driving:
		var vehicle := _vehicle_boarding.get_active_vehicle()
		_interaction_prompt.set_target(vehicle.global_position + Vector3.UP * 1.65, "Exit vehicle")
		return

	var eye := _player.global_position + Vector3.UP * 1.42
	var space := get_world_3d().direct_space_state
	var door: Node3D = _buildings.call("find_nearest_door", eye, 2.15) if _buildings != null else null
	if door == null and _regional_cities != null and _regional_cities.has_method("find_nearest_door"):
		door = _regional_cities.call("find_nearest_door", eye, 2.15) as Node3D
	if door != null:
		var point: Vector3 = door.interaction_point()
		var hit := space.intersect_ray(PhysicsRayQueryParameters3D.create(eye, point, 1))
		if absf(point.y - eye.y) > 0.85 or (not hit.is_empty() and not door.is_ancestor_of(hit.collider)):
			door = null
	# Only controls from the occupied building are eligible. Physics checks the side of the wall.
	var lighting: InteriorLighting
	var active_bldg: Node3D = _buildings.get("active_interior") as Node3D if _buildings != null else null
	if active_bldg == null and _regional_cities != null:
		active_bldg = _regional_cities.get("active_interior") as Node3D
	if is_instance_valid(active_bldg):
		lighting = active_bldg.interior_lighting
	var light_action := lighting.find_control(eye, space) if lighting else {}
	var aimed := lighting.find_control(eye, space, _player.camera) if clicked and lighting else {}
	if not aimed.is_empty():
		lighting.toggle(aimed.id)
		light_action = lighting.find_control(eye, space)
		pressed = false

	var prefer_light := not light_action.is_empty() and (door == null
		or eye.distance_squared_to(light_action.point) < eye.distance_squared_to(door.interaction_point()))
	if _vehicle_boarding != null:
		_vehicle_boarding.set_interact_blocked(door != null or prefer_light)
	if prefer_light:
		if pressed:
			lighting.toggle(light_action.id)
			light_action = lighting.find_control(eye, space)
		_interaction_prompt.set_target(light_action.point, light_action.label)
	elif door != null:
		if pressed:
			door.toggle(_player.global_position)
		_interaction_prompt.set_target(door.interaction_point() + Vector3.UP * 0.17, door.prompt_label())
	elif _vehicle_boarding != null:
		var info := _vehicle_boarding.get_nearby_vehicle()
		if not info.is_empty():
			var verb := "Take" if info.occupied else "Enter"
			_interaction_prompt.set_target(info.position + Vector3.UP * 1.5, "%s %s" % [verb, info.label])


func _show_message(msg: String) -> void:
	if _message_lbl != null:
		_message_lbl.text = msg
		_message_timer = 5.0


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
