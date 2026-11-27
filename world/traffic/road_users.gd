extends Node3D

const Countryside = preload("res://world/nature/countryside.gd")
const Weather = preload("res://world/weather/weather.gd")
const RoadNetwork = preload("res://addons/road_corridor/road_network.gd")
const VehicleBodyBuilder = preload("res://addons/vehicle_system/vehicle_body_builder.gd")
const VehicleLights = preload("res://addons/vehicle_system/vehicle_lights.gd")
const ControlIntentScript = preload("res://control/control_intent.gd")
const EquipmentComponentScript = preload("res://control/equipment_component.gd")
const EquipmentPresenterScript = preload("res://control/equipment_presenter.gd")

const STOP_DISTANCE := 6.8
const CROSSWALK_CLEARANCE := 5.2
const WALK_SPEED := 1.85
const BRAKE := 5.4

enum PedestrianState { WAIT_AT_DESTINATION, APPROACH, WAIT_FOR_TRAFFIC, CROSS, LEAVE_ROAD }

class TrafficVehicle:
	var body: AnimatableBody3D
	var lights: VehicleLights
	var curve: Curve3D
	var crossing: float
	var limit: float
	var station: float
	var speed := 0.0
	var target_speed := 0.0
	var yielding := false

var cars: Array[TrafficVehicle] = []
var pedestrian_state := PedestrianState.WAIT_AT_DESTINATION
var intent: StringName = &"wait_at_roadside"
var _country: Countryside
var _roads: RoadNetwork
var _weather: Weather
var _player: Node3D
var _pedestrian: Node3D
var pedestrian_equipment: EquipmentComponentScript
var pedestrian_presenter: EquipmentPresenterScript
var pedestrian_intent: ControlIntentScript = ControlIntentScript.new()
var _legs: Array[MeshInstance3D] = []
var _stride := 0.0
var _across := -8.5
var _side := -1.0
var _dwell := 1.5


func _ready() -> void:
	var level := get_parent()
	_country = level.get_node("Countryside")
	_roads = _country.roads
	_weather = level.get_node("Weather")
	_player = level.get_node("Player")
	_spawn_vehicle(&"market_east", &"ridge_end", 11.0, Color("#9e3b32"))
	_spawn_vehicle(&"ridge_end", &"market_east", 16.0, Color("#496d78"))
	_pedestrian = Node3D.new()
	_pedestrian.name = "Pedestrian"
	_pedestrian.rotation.y = PI
	add_child(_pedestrian)
	pedestrian_equipment = EquipmentComponentScript.new()
	pedestrian_equipment.name = "Equipment"
	_pedestrian.add_child(pedestrian_equipment)
	pedestrian_presenter = EquipmentPresenterScript.new()
	pedestrian_presenter.name = "EquipmentPresenter"
	_pedestrian.add_child(pedestrian_presenter)
	pedestrian_presenter.setup(pedestrian_equipment, false)
	_build_pedestrian()
	_place_pedestrian()


func _physics_process(delta: float) -> void:
	_move_pedestrian(delta)
	for car in cars:
		_drive(car, delta)


func _move_pedestrian(delta: float) -> void:
	var before := _across
	var position := _pedestrian.position
	var rain := _weather.field.rain_at(Vector2(position.x, position.z))
	pedestrian_intent.reset()
	var step_speed := WALK_SPEED * (pedestrian_equipment.get_speed_scale() if pedestrian_equipment else 1.0)
	match pedestrian_state:
		PedestrianState.WAIT_AT_DESTINATION:
			_dwell -= delta
			if rain > 0.58 and _side > 0.0:
				intent = &"wait_under_shelter"
			elif _dwell <= 0.0 or (rain > 0.58 and _side < 0.0):
				intent = &"seek_shelter" if rain > 0.58 else &"walk_to_other_side"
				pedestrian_state = PedestrianState.APPROACH
		PedestrianState.APPROACH:
			pedestrian_intent.move = Vector2(_side, 0.0)
			_across = move_toward(_across, _side * 5.7, step_speed * delta)
			if is_equal_approx(_across, _side * 5.7):
				pedestrian_state = PedestrianState.WAIT_FOR_TRAFFIC
		PedestrianState.WAIT_FOR_TRAFFIC:
			if _crossing_clear():
				pedestrian_state = PedestrianState.CROSS
		PedestrianState.CROSS:
			pedestrian_intent.move = Vector2(-_side, 0.0)
			_across = move_toward(_across, -_side * 5.7, step_speed * delta)
			if is_equal_approx(_across, -_side * 5.7):
				_side = -_side
				pedestrian_state = PedestrianState.LEAVE_ROAD
		PedestrianState.LEAVE_ROAD:
			pedestrian_intent.move = Vector2(_side, 0.0)
			_across = move_toward(_across, _side * 8.5, step_speed * delta)
			if is_equal_approx(_across, _side * 8.5):
				_dwell = 6.0
				pedestrian_state = PedestrianState.WAIT_AT_DESTINATION
	if pedestrian_equipment:
		pedestrian_equipment.update_from_intent(pedestrian_intent)
	_place_pedestrian()
	var walking := not is_equal_approx(before, _across)
	if walking:
		_pedestrian.rotation.y = PI if _across > before else 0.0
		_stride = fmod(_stride + delta * 9.4, TAU)
	for i in _legs.size():
		var swing := sin(_stride + i * PI) if walking else 0.0
		_legs[i].rotation.x = swing * 0.32
		_legs[i].position.y = 0.43 + maxf(0.0, swing) * 0.09
		_legs[i].position.z = swing * 0.13


func _crossing_clear() -> bool:
	for car in cars:
		var distance := car.crossing - car.station
		if absf(distance) < CROSSWALK_CLEARANCE:
			return false
		if distance > 0.0 and distance < STOP_DISTANCE + 0.7 and car.speed > 1.0:
			return false
	return true


func _drive(car: TrafficVehicle, delta: float) -> void:
	var at := car.body.position
	var xz := Vector2(at.x, at.z)
	var wet := _weather.field.wetness_at(xz)
	var rain := _weather.field.rain_at(xz)
	car.lights.set_enabled(_weather.vehicle_lights_needed(xz))
	var speed_limit := car.limit * (1.0 - 0.23 * maxf(wet, rain))
	var clearance := INF
	var distance := car.crossing - car.station
	var crossing_requested := pedestrian_state in [PedestrianState.WAIT_FOR_TRAFFIC, PedestrianState.CROSS]
	if crossing_requested and (distance >= STOP_DISTANCE - 0.05 or (pedestrian_state == PedestrianState.CROSS and distance > 0.0)):
		var stop_line := car.crossing - STOP_DISTANCE
		clearance = maxf(0.0, stop_line - car.station)
	car.yielding = clearance < INF

	var look := _grounded_pose(car.curve, car.station)
	var relative := _player.position - look.origin
	var ahead := relative.dot(-look.basis.z)
	if ahead > 0.0 and ahead < 13.0 and absf(relative.dot(look.basis.x)) < 1.60 and absf(relative.y) < 2.15:
		clearance = minf(clearance, maxf(0.0, ahead - 3.7))
	var endpoint := car.curve.get_baked_length() - 1.7
	clearance = minf(clearance, maxf(0.0, endpoint - car.station))
	car.target_speed = minf(speed_limit, sqrt(2.0 * BRAKE * clearance))
	car.speed = move_toward(car.speed, car.target_speed, (2.4 if car.target_speed > car.speed else BRAKE) * delta)
	if clearance <= car.speed * delta:
		car.station += clearance
		car.speed = 0.0
	else:
		car.station += car.speed * delta
	if endpoint - car.station < 0.02 and _can_recycle(car):
		car.station = 1.7
	car.body.transform = _grounded_pose(car.curve, car.station)


func _grounded_pose(curve: Curve3D, station: float) -> Transform3D:
	var frame := _roads.curve_frame(curve, station)
	frame.origin.y = _country.ground_height(Vector2(frame.origin.x, frame.origin.z))
	return frame


func _can_recycle(car: TrafficVehicle) -> bool:
	var entry := car.curve.sample_baked(1.7)
	return car.body.position.distance_to(_player.position) > 32.0 and entry.distance_to(_player.position) > 32.0


func _place_pedestrian() -> void:
	var frame := _roads.crosswalk(Countryside.CROSSING, _across)
	var at := frame.origin
	at.y = _country.ground_height(Vector2(at.x, at.z))
	if _across > 6.9:
		at.y = maxf(at.y, _country.shelter_position.y + 0.01)
	_pedestrian.position = at + Vector3.UP * 0.035


func _spawn_vehicle(origin: StringName, destination: StringName, start: float, color: Color) -> void:
	var route := _roads.route_between(origin, destination)
	var car := TrafficVehicle.new()
	car.curve = route.curve
	car.crossing = route.crossings.get(Countryside.CROSSING, -INF)
	car.limit = route.speed_mps
	car.station = start
	car.body = AnimatableBody3D.new()
	car.body.name = "Vehicle"
	car.body.sync_to_physics = false
	add_child(car.body)
	car.body.transform = _grounded_pose(car.curve, start)
	var shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(1.82, 1.35, 4.2)
	shape.shape = box
	shape.position.y = 0.77
	car.body.add_child(shape)
	_box(car.body, Vector3(0, 0.57, 0), Vector3(1.82, 0.65, 4.2), color)
	_box(car.body, Vector3(0, 1.08, 0.25), Vector3(1.58, 0.59, 2.0), Color("#21353e"))
	_box(car.body, Vector3(0, 1.39, 0.27), Vector3(1.55, 0.10, 1.66), color)
	for x in [-0.86, 0.86]:
		for z in [-1.27, 1.27]:
			var tire := CylinderMesh.new()
			tire.height = 0.25
			tire.top_radius = 0.31
			tire.bottom_radius = 0.31
			tire.radial_segments = 12
			_mesh(car.body, tire, Vector3(x, 0.32, z), Color("#222831")).rotation.z = PI * 0.5
		_box(car.body, Vector3(x * 0.82, 0.62, -2.105), Vector3(0.29, 0.16, 0.035), Color("#f5edbc"))
		_box(car.body, Vector3(x * 0.82, 0.62, 2.105), Vector3(0.29, 0.16, 0.035), Color("#b8342c"))
	car.lights = VehicleBodyBuilder.build_lights(car.body, Vector3(0.86 * 0.82, 0.62, 2.13),
		Vector2(0.29, 0.16), -1.0, false, 110.0)
	car.lights.set_beam_enabled(true)
	cars.append(car)


func _build_pedestrian() -> void:
	var head := SphereMesh.new()
	head.radius = 0.15
	head.height = 0.30
	_mesh(_pedestrian, head, Vector3(0, 1.64, 0), Color("#92624c"))
	_box(_pedestrian, Vector3(0, 1.15, 0), Vector3(0.44, 0.71, 0.27), Color("#d0a155"))
	for x in [-0.11, 0.11]:
		_legs.append(_box(_pedestrian, Vector3(x, 0.43, 0), Vector3(0.17, 0.80, 0.18), Color("#303944")))


func _box(parent: Node3D, at: Vector3, size: Vector3, color: Color) -> MeshInstance3D:
	var box := BoxMesh.new()
	box.size = size
	return _mesh(parent, box, at, color)


func _mesh(parent: Node3D, mesh: Mesh, at: Vector3, color: Color) -> MeshInstance3D:
	var material := StandardMaterial3D.new()
	material.albedo_color = color
	material.roughness = 0.64
	var node := MeshInstance3D.new()
	node.mesh = mesh
	node.material_override = material
	node.position = at
	parent.add_child(node)
	return node
