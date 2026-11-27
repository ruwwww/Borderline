extends Node3D

const RegionLayout = preload("res://world/region/layout.gd")
const VehicleBoardingScript = preload("res://control/vehicle_boarding.gd")
const ROAD_LANE_OFFSET := 2.95

@onready var objective: Label = $HUD/Margin/Guide/Stack/Objective
@onready var interaction: Label = $HUD/Margin/Guide/Stack/Interaction
@onready var location: Label = $HUD/Margin/Guide/Stack/Location
@onready var map_layer: CanvasLayer = $WorldMap
@onready var player: CharacterBody3D = $Player
@onready var region: Node3D = $Region
@onready var countryside: Node3D = $Countryside
@onready var weather: Node3D = $Weather

var traffic_manager: Node = null
var pedestrian_manager: Node = null
var vehicle_boarding: VehicleBoardingScript = null
var freight_yard_pickup: Node3D = null

var _manifest_checked := false
var _manifest_cleared := false
var _manifest_delivered := false
var _near_dispatch_desk := false
var _base_interaction_text := "M  World map  ·  Follow the freight yard entrance"
var _nearby_vehicle_info: Dictionary = {}
var _driving_label := ""
var _nearest_door: Node3D = null
var _nearest_door_prompt := ""
var _prev_door_interact := false


func _ready() -> void:
	$FreightWarehouse/DispatchDesk.proximity_changed.connect(_on_proximity_changed)
	$FreightWarehouse/DispatchDesk.manifest_checked.connect(_on_manifest_checked)
	$CustomsArrival.body_entered.connect(_arrive_at_customs)
	region.civic_arrival.body_entered.connect(_arrive_at_civic_plaza)
	if OS.is_debug_build():
		var developer := preload("res://developer/tools.gd").new()
		developer.name = "DeveloperTools"
		add_child(developer)
	_setup_map_wide_traffic()
	_refresh_interaction_prompt()


func _setup_map_wide_traffic() -> void:
	var tm_script := load("res://addons/traffic_system/traffic_manager.gd") as Script
	if tm_script == null:
		return
	traffic_manager = tm_script.new()
	traffic_manager.name = "TrafficManager"
	add_child(traffic_manager)

	_feed_road_network(region.roads, "region_")
	_feed_road_network(countryside.roads, "country_")
	_feed_freight_district_roads()
	traffic_manager.rebuild_network()

	var observer_fn := func() -> Vector3:
		return player.global_position if is_instance_valid(player) else Vector3.ZERO
	var ground_fn := Callable(region, "ground_height")
	var weather_fn := func(xz: Vector2) -> Dictionary:
		if is_instance_valid(weather) and weather.field != null:
			return {"wetness": weather.field.wetness_at(xz), "rain": weather.field.rain_at(xz)}
		return {"wetness": 0.0, "rain": 0.0}

	traffic_manager.setup(observer_fn, ground_fn, weather_fn, weather.vehicle_lights_needed)
	if traffic_manager.has_method("spawn_parked_vehicle"):
		var pickup_xz := Vector2(-8.5, 9.2)
		var pickup_y := maxf(float(region.ground_height(pickup_xz)), 0.055)
		freight_yard_pickup = traffic_manager.spawn_parked_vehicle("pickup", Vector3(pickup_xz.x, pickup_y, pickup_xz.y), PI * 0.5) as Node3D

	var pm_script := load("res://addons/traffic_system/pedestrian_manager.gd") as Script
	if pm_script != null:
		pedestrian_manager = pm_script.new()
		pedestrian_manager.name = "PedestrianManager"
		add_child(pedestrian_manager)
		var net: Variant = traffic_manager.get("network")
		if net != null:
			pedestrian_manager.setup(net, observer_fn, ground_fn)
			traffic_manager.set_pedestrian_manager(pedestrian_manager)

	vehicle_boarding = VehicleBoardingScript.new()
	vehicle_boarding.name = "VehicleBoarding"
	add_child(vehicle_boarding)
	vehicle_boarding.setup(player, traffic_manager, ground_fn)
	vehicle_boarding.nearby_vehicle_changed.connect(_on_nearby_vehicle_changed)
	vehicle_boarding.boarding_changed.connect(_on_boarding_changed)


func _feed_road_network(road_net: Node, prefix: String) -> void:
	if road_net == null or traffic_manager == null:
		return
	var segs: Variant = road_net.get("segments")
	if not (segs is Dictionary):
		return
	for id: StringName in segs:
		var seg: Dictionary = segs[id]
		var curve: Curve3D = seg.get("plan", seg.get("curve"))
		if curve == null:
			continue
		var baked := curve.get_baked_points()
		var pts: Array = []
		for p3 in baked:
			var p2 := Vector2(p3.x, p3.z)
			if pts.is_empty() or (pts[pts.size() - 1] as Vector2).distance_squared_to(p2) > 0.25:
				pts.append(p2)
		if not baked.is_empty():
			var last3 := baked[baked.size() - 1]
			var last2 := Vector2(last3.x, last3.z)
			if pts.is_empty() or (pts[pts.size() - 1] as Vector2).distance_squared_to(last2) > 0.01:
				pts.append(last2)
		if pts.size() >= 2:
			traffic_manager.add_road_polyline(StringName(prefix + String(id)), pts, float(seg.get("speed_mps", 10.0)), ROAD_LANE_OFFSET, true)


func _feed_freight_district_roads() -> void:
	if traffic_manager == null:
		return
	# Market Road spans the Freight District east-west and joins region market_west (-59, 19) to countryside market_east (58, 19)
	traffic_manager.add_road_polyline(&"district_market_road", [Vector2(-59.0, 19.0), Vector2(27.0, 19.0), Vector2(58.0, 19.0)], 9.5, ROAD_LANE_OFFSET, true)
	# Crossing Road runs north from Market Road through the Customs gate
	traffic_manager.add_road_polyline(&"district_crossing_road", [Vector2(27.0, 19.0), Vector2(27.0, -45.0)], 8.5, ROAD_LANE_OFFSET, true)


func _physics_process(_delta: float) -> void:
	if not is_instance_valid(player):
		return
	var driving := vehicle_boarding != null and vehicle_boarding.is_driving()
	var flying := bool(player.get("developer_flying"))
	var locked := bool(player.get("developer_input_locked"))
	var desk_priority := _near_dispatch_desk and not _manifest_checked
	var next_door: Node3D = null
	if not driving and not flying and not desk_priority and is_instance_valid(region) and region.has_method("find_nearest_door"):
		next_door = region.find_nearest_door(player.global_position + Vector3.UP * 1.1, 2.4)

	var next_prompt := ""
	if next_door != null and is_instance_valid(next_door):
		next_prompt = String(next_door.prompt_label()) if next_door.has_method("prompt_label") else "Open Door"

	var door_changed := next_door != _nearest_door or next_prompt != _nearest_door_prompt
	_nearest_door = next_door
	_nearest_door_prompt = next_prompt

	if vehicle_boarding != null:
		vehicle_boarding.set_interact_blocked(desk_priority or _nearest_door != null)

	var intent: RefCounted = player.control_session.current_intent if player.control_session != null else null
	var interact_now: bool = bool(intent.get("interact")) if intent != null else false
	if not driving and not flying and not locked and not desk_priority and _nearest_door != null and interact_now and not _prev_door_interact:
		if _nearest_door.has_method("toggle"):
			_nearest_door.toggle(player.global_position)
		_nearest_door_prompt = String(_nearest_door.prompt_label()) if _nearest_door.has_method("prompt_label") else "Open Door"
		door_changed = true
	_prev_door_interact = interact_now

	if door_changed:
		_refresh_interaction_prompt()


func _process(_delta: float) -> void:
	var at := Vector2(player.position.x, player.position.z)
	var district := "BAN KLANG  /  FREIGHT DISTRICT"
	if region.active_interior:
		district = "%s  /  GROUND FLOOR" % region.active_interior.plan.label.to_upper()
	elif at.x < -180.0 and at.y > -135.0 and at.y < 105.0:
		district = "BAN KLANG  /  DOWNTOWN"
	elif at.x < -100.0 and at.y > -135.0 and at.y < 105.0:
		district = "BAN KLANG  /  OLD TOWN"
	elif at.y < -160.0 and at.x < 160.0:
		district = "BAN KLANG  /  NORTH TERRACE"
	elif at.y > 132.0:
		district = "BAN KLANG  /  SOUTH FIELDS"
	elif at.x >= RegionLayout.INLAY.end.x:
		district = "BAN KLANG  /  EASTERN RIDGE"
	elif at.x > 58.0:
		district = "BAN KLANG  /  CANAL ROAD"
	if location.text != district:
		location.text = district


func _on_proximity_changed(near_desk: bool) -> void:
	_near_dispatch_desk = near_desk
	if vehicle_boarding != null:
		vehicle_boarding.set_interact_blocked(near_desk and not _manifest_checked)
	_refresh_interaction_prompt()


func _on_manifest_checked() -> void:
	_manifest_checked = true
	if vehicle_boarding != null:
		vehicle_boarding.set_interact_blocked(false)
	objective.text = "Continue to customs"
	_base_interaction_text = "M  World map  ·  Customs gate marked"
	map_layer.set_mission_marker(&"customs")
	_refresh_interaction_prompt()


func _arrive_at_customs(body: Node3D) -> void:
	if _manifest_checked and not _manifest_cleared and body.is_in_group("player"):
		_manifest_cleared = true
		objective.text = "Deliver the cleared manifest to Civic Plaza"
		_base_interaction_text = "M  World map  ·  Civic Plaza marked"
		map_layer.set_mission_marker(&"civic_plaza")
		_refresh_interaction_prompt()


func _arrive_at_civic_plaza(body: Node3D) -> void:
	if _manifest_cleared and not _manifest_delivered and body.is_in_group("player"):
		_manifest_delivered = true
		objective.text = "Manifest delivered"
		_base_interaction_text = "M  World map  ·  Explore the district"
		map_layer.set_mission_marker(&"")
		_refresh_interaction_prompt()


func _on_nearby_vehicle_changed(info: Dictionary) -> void:
	_nearby_vehicle_info = info
	_refresh_interaction_prompt()


func _on_boarding_changed(driving: bool, _vehicle: Node3D, label: String) -> void:
	_driving_label = label if driving else ""
	_refresh_interaction_prompt()


func _refresh_interaction_prompt() -> void:
	if not _driving_label.is_empty():
		interaction.text = "E  Exit %s  ·  WASD Drive  ·  Space Handbrake  ·  L Lights  ·  F5 Camera" % _driving_label
	elif _near_dispatch_desk and not _manifest_checked:
		interaction.text = "E  Check manifest"
	elif _nearest_door != null and is_instance_valid(_nearest_door):
		interaction.text = "E  %s" % (_nearest_door_prompt if not _nearest_door_prompt.is_empty() else "Open Door")
	elif not _nearby_vehicle_info.is_empty():
		var verb := "Steal" if bool(_nearby_vehicle_info.get("occupied", true)) else "Drive"
		var label := String(_nearby_vehicle_info.get("label", "Vehicle"))
		interaction.text = "E  %s %s" % [verb, label]
	else:
		interaction.text = _base_interaction_text
