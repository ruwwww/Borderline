extends Node3D

const Snapshot = preload("region_snapshot.gd")
const Surface = preload("region_surface.gd")
const MapCanvas = preload("res://tools/terrain_lab/network_canvas.gd")
const PlayerController = preload("res://player/player.gd")
const CameraRig = preload("res://addons/smart_camera/smart_camera_rig.gd")
const Settlements = preload("res://addons/regional_population/settlements.gd")
const Habitats = preload("res://addons/regional_population/habitats.gd")
const FLY_SPEEDS_MPS := [45.0, 200.0, 900.0, 3000.0]
const ORIGIN_STEP_M := 8000.0
const START := Vector2(-54400.0, 29600.0)
const MAX_HEIGHT_M := 22000.0

@export_dir var terrain_folder := "res://terrain-v4-88807732-ff07e9a6"
@onready var _player: PlayerController = $Player
@onready var _surface: Surface = $Region
@onready var _hud: CanvasLayer = $HUD

var _data := Snapshot.new()
var _origin := Vector2.ZERO
var _speed_index := 1
var _map: Control
var _map_canvas: MapCanvas
var _location_list: OptionButton
var _locations: Array[Vector3] = []
var _settlements := Settlements.new()
var _habitats := Habitats.new()
var _readout: Label
var _hud_card: PanelContainer
var _message: Label
var _map_detail: Label
var _ready_to_explore := false
var _last_stand := Vector2.ZERO
var _guides := true
var _message_time := 0.0

func _ready() -> void:
	get_window().title = "Borderline | Populated Region"
	var error := _data.load_snapshot(terrain_folder)
	if error != OK:
		_player.set_physics_process(false)
		_player.developer_input_locked = true
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
		var message := Label.new()
		message.text = "Could not open the regional snapshot: " + error_string(error)
		_hud.add_child(message)
		return
	_build_environment()
	_surface.build(_data)
	_settlements.name = "Settlements"
	_surface.add_child(_settlements)
	_settlements.populate(_data.settlements, _data.plan.links, _data.seed, _data.height_at, _data.can_stand)
	_habitats.name = "Habitats"
	_surface.add_child(_habitats)
	_habitats.setup(_data.seed, _data.bounds, _data.height_at, _data.can_stand, _data.is_submerged, _settlements.is_developed)
	_build_hud()
	_build_map()
	_ready_to_explore = true
	_fly_to(START, 900.0, 0.78, -0.39)
	_show_message("%d populated places · Press M for settlements and wildlife stops" % _settlements.settlement_count)

func _physics_process(delta: float) -> void:
	if not _ready_to_explore:
		return
	var position_m := _world_xz()
	var allowed := _data.bounds.grow(-8.0)
	var inside := position_m.clamp(allowed.position, allowed.end)
	var flying := _player.developer_flying
	if not flying:
		if _data.is_submerged(inside) or not allowed.has_point(position_m):
			_place(_last_stand, _data.height_at(_last_stand) + 0.15)
			_player.velocity = Vector3.ZERO
			position_m = _last_stand
		elif _player.is_on_floor():
			_last_stand = inside
		_surface.update_collision(inside)
		if _player.position.y < _data.height_at(inside) - 3.0:
			_place(inside, _data.height_at(inside) + 0.2)
			_player.velocity = Vector3.ZERO
	else:
		var floor_y := maxf(_data.height_at(inside), 0.0) + 3.0
		var safe_y := clampf(_player.position.y, floor_y, MAX_HEIGHT_M)
		if not inside.is_equal_approx(position_m) or not is_equal_approx(safe_y, _player.position.y):
			_place(inside, safe_y)
			position_m = inside
	if maxf(absf(_player.position.x), absf(_player.position.z)) > ORIGIN_STEP_M:
		_rebase(position_m)
	_settlements.update_collision(position_m, not flying)
	_habitats.update_observer(position_m, _player.position.y - maxf(_data.height_at(position_m), 0.0))
	if _map.visible:
		_map_canvas.position_marker_m = position_m
		_map_canvas.queue_redraw()
	_update_hud(position_m)
	if _message_time > 0.0:
		_message_time -= delta
		if _message_time <= 0.0:
			_message.text = ""

func _input(event: InputEvent) -> void:
	if not _ready_to_explore:
		return
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT and event.pressed:
		if not _map.visible and Input.mouse_mode != Input.MOUSE_MODE_CAPTURED:
			Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
			_player.developer_input_locked = false
			get_viewport().set_input_as_handled()
		return
	if not (event is InputEventKey) or not event.pressed or event.echo:
		return
	match event.physical_keycode:
		KEY_M:
			_show_map(not _map.visible)
		KEY_ESCAPE:
			if _map.visible:
				_show_map(false)
			else:
				Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
				_player.developer_input_locked = true
		KEY_F:
			if _map.visible:
				return
			_toggle_flight()
		KEY_R:
			if _map.visible:
				return
			_speed_index = (_speed_index + 1) % FLY_SPEEDS_MPS.size()
			_set_speed()
		KEY_B:
			_guides = not _guides
			_surface.set_guides_visible(_guides and _player.developer_flying)
			_show_message("Aerial backbone guides enabled" if _guides else "Aerial backbone guides hidden")
		_:
			return
	get_viewport().set_input_as_handled()

func _toggle_flight() -> void:
	var at := _world_xz()
	if not _player.developer_flying:
		_fly_to(at, 20.0, _player.camera_yaw.rotation.y)
		_show_message("Survey flight")
		return
	if not _data.can_stand(at) or _settlements.footprint_blocks(at):
		_show_message("Cannot land here. Fly over open, dry ground.")
		return
	_surface.update_collision(at)
	_settlements.update_collision(at, true)
	_place(at, _data.height_at(at) + 0.20)
	_last_stand = at
	_player.set_developer_flight(false)
	_surface.set_guides_visible(false)
	_player.camera.near = 0.16
	_player.camera.far = 65000.0
	_player.set_camera_mode(CameraRig.Mode.THIRD_PERSON_BACK)
	_set_speed()
	_snap_camera()
	_show_message("Ground exploration")

func _fly_to(at: Vector2, altitude_above_ground: float, yaw: float = 0.0, pitch: float = -0.22) -> void:
	var allowed := _data.bounds.grow(-8.0)
	var target := at.clamp(allowed.position, allowed.end)
	_rebase(target)
	_place(target, maxf(_data.height_at(target), 0.0) + altitude_above_ground)
	_player.set_developer_flight(true)
	_surface.set_guides_visible(_guides)
	_player.camera.near = 2.0
	_player.camera.far = 200000.0
	_player.set_camera_mode(CameraRig.Mode.FIRST_PERSON)
	_player.camera_yaw.rotation.y = yaw
	_player.arm.rotation.x = pitch
	_player.camera_rig.set_look_angles(yaw, pitch)
	_set_speed()
	_snap_camera()
	_habitats.update_observer(target, altitude_above_ground)

func _rebase(target: Vector2) -> void:
	var current := _world_xz()
	var height := _player.position.y
	_origin = (target / ORIGIN_STEP_M).round() * ORIGIN_STEP_M
	_surface.set_origin(_origin)
	_place(current, height)
	_snap_camera()

func _world_xz() -> Vector2:
	return _origin + Vector2(_player.position.x, _player.position.z)

func _place(at: Vector2, height: float) -> void:
	var local := at - _origin
	_player.position = Vector3(local.x, height, local.y)

func _snap_camera() -> void:
	_player.reset_physics_interpolation()
	_player.camera_rig.snap_to_target()
	_player.camera_rig.step(0.0)

func _set_speed() -> void:
	_player.developer_speed_scale = FLY_SPEEDS_MPS[_speed_index] / 12.0 if _player.developer_flying else 1.0

func _build_environment() -> void:
	var world := WorldEnvironment.new()
	var environment := Environment.new()
	environment.background_mode = Environment.BG_SKY
	environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	environment.ambient_light_color = Color("#cfdfec")
	environment.ambient_light_energy = 0.58
	environment.fog_enabled = true
	environment.fog_light_color = Color("#adc6d2")
	environment.fog_density = 0.000018
	var sky := Sky.new()
	var material := ProceduralSkyMaterial.new()
	material.sky_top_color = Color("#4c8cb6")
	material.sky_horizon_color = Color("#bed4df")
	material.ground_horizon_color = Color("#bed4df")
	sky.sky_material = material
	environment.sky = sky
	world.environment = environment
	add_child(world)
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-33.0, -58.0, 0.0)
	sun.light_color = Color("#fff2da")
	sun.light_energy = 1.05
	add_child(sun)

func _build_hud() -> void:
	var panel := PanelContainer.new()
	panel.position = Vector2(14, 14)
	panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_hud.add_child(panel)
	_hud_card = panel
	var content := VBoxContainer.new()
	panel.add_child(content)
	_label(content, "Borderline · %.0f × %.0f km" % [_data.bounds.size.x / 1000.0, _data.bounds.size.y / 1000.0], 19)
	_readout = _label(content, "", 15)
	_label(content, "WASD / mouse · Space / Ctrl up/down · F land/fly · R speed · M map · B guides", 14)
	_message = _label(content, "", 14)

func _build_map() -> void:
	var panel := PanelContainer.new()
	_hud.add_child(panel)
	var backing := StyleBoxFlat.new()
	backing.bg_color = Color("#142229")
	backing.set_content_margin_all(14.0)
	panel.add_theme_stylebox_override("panel", backing)
	panel.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	panel.offset_left = 28
	panel.offset_top = 28
	panel.offset_right = -28
	panel.offset_bottom = -28
	var content := VBoxContainer.new()
	panel.add_child(content)
	var row := HBoxContainer.new()
	content.add_child(row)
	var title := _label(row, "Regional map", 22)
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_location_list = OptionButton.new()
	row.add_child(_location_list)
	for site: Dictionary in _data.settlements:
		var point: Array = site.position_xz_m
		_add_destination(site.name, Vector2(point[0], point[1]), 360.0)
	for site in _data.plan.sites:
		if not site.show_label:
			continue
		_add_destination(site.name, site.position, 650.0)
	_add_destination("Wildlife · Coast", _habitats.find_habitat(Vector2(-62000, 28000), true), 48.0)
	_add_destination("Wildlife · Woodland", _habitats.find_habitat(Vector2(64000, 64000), false), 42.0)
	var go := Button.new()
	go.text = "Fly to"
	go.pressed.connect(func() -> void:
		if _location_list.selected >= 0:
			var destination := _locations[_location_list.selected]
			_jump_from_map(Vector2(destination.x, destination.z), destination.y)
	)
	row.add_child(go)
	var close := Button.new()
	close.text = "Close · M"
	close.pressed.connect(_show_map.bind(false))
	row.add_child(close)
	_map_canvas = MapCanvas.new()
	_map_canvas.scale_km = 40
	_map_canvas.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_map_canvas.show_position_marker = true
	_map_canvas.allow_waypoint_jump = true
	_map_canvas.waypoint_requested.connect(_jump_from_map)
	content.add_child(_map_canvas)
	_map_canvas.update_map(ImageTexture.create_from_image(_data.map_image), _data.settlement_overlay(), _data.bounds)
	_map_detail = _label(content, "", 15)
	_map_canvas.inspected.connect(_describe_map)
	_describe_map("")
	_map = panel
	_map.hide()

func _add_destination(title: String, at: Vector2, altitude: float) -> void:
	if not at.is_finite():
		return
	for index in _location_list.item_count:
		if _location_list.get_item_text(index) == title:
			return
	_locations.append(Vector3(at.x, altitude, at.y))
	_location_list.add_item(title)

func _jump_from_map(at: Vector2, altitude: float = 650.0) -> void:
	_show_map(false)
	_fly_to(at, altitude, _player.camera_yaw.rotation.y)
	_show_message("Arrived above map destination")

func _show_map(open: bool) -> void:
	_map.visible = open
	_hud_card.visible = not open
	_player.developer_input_locked = open
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE if open else Input.MOUSE_MODE_CAPTURED

func _describe_map(text: String) -> void:
	_map_detail.text = "Shift + click to fly to a point · Scroll to zoom · Right drag to pan" if text.is_empty() else text

func _update_hud(at: Vector2) -> void:
	var altitude := _player.position.y - maxf(_data.height_at(at), 0.0)
	var speed: String = "%d m/s" % FLY_SPEEDS_MPS[_speed_index] if _player.developer_flying else "%.1f m/s" % _player.get_real_velocity().length()
	_readout.text = "%s · %s · %.0f m above ground · X %.1f / Z %.1f km" % [
		"Fly" if _player.developer_flying else "Walk", speed, altitude, at.x / 1000.0, at.y / 1000.0,
	]
	if altitude < 280.0:
		var animals := _habitats.wildlife_counts()
		_readout.text += " · %d birds / %d deer nearby" % [animals.x, animals.y]

func _show_message(text: String) -> void:
	_message.text = text
	_message_time = 5.0

func _label(parent: Control, text: String, font_size: int) -> Label:
	var label := Label.new()
	label.text = text
	label.add_theme_font_size_override("font_size", font_size)
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	parent.add_child(label)
	return label
