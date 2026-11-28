extends Node3D

var avian := false
var home: Vector2
var phase: float
var _phase_start: float
var _height_at: Callable
var _can_stand: Callable
var _body_parts: Array[Node3D] = []

func setup(is_bird: bool, anchor: Vector2, offset: float, height_at: Callable, can_stand: Callable) -> void:
	avian = is_bird
	home = anchor
	phase = offset
	_phase_start = offset
	_height_at = height_at
	_can_stand = can_stand
	if avian:
		_part(Vector3(0.18, 0.19, 0.50), Vector3.ZERO, Color("#eee6d5"))
		_part(Vector3(0.105, 0.12, 0.15), Vector3(0, 0.025, 0.25), Color("#faf2df"))
		_part(Vector3(0.042, 0.045, 0.15), Vector3(0, 0.015, 0.37), Color("#c87838"))
		for side in [-1.0, 1.0]:
			var pivot := Node3D.new()
			add_child(pivot)
			_part(Vector3(0.63, 0.06, 0.24), Vector3(side * 0.32, 0.0, -0.04), Color("#f5e8d3"), pivot)
			_body_parts.append(pivot)
	else:
		var coat := Color("#90613e").lerp(Color("#b69264"), absf(sin(offset)))
		_part(Vector3(0.44, 0.55, 1.12), Vector3(0, 0.94, 0), coat)
		_part(Vector3(0.23, 0.48, 0.31), Vector3(0, 1.15, 0.43), coat).rotation.x = 0.28
		_part(Vector3(0.23, 0.23, 0.42), Vector3(0, 1.38, 0.56), coat.lightened(0.15))
		for side in [-1.0, 1.0]:
			_part(Vector3(0.12, 0.23, 0.085), Vector3(side * 0.13, 1.52, 0.48), coat).rotation.z = -side * 0.35
			for length in [-1.0, 1.0]:
				var pivot := Node3D.new()
				pivot.position = Vector3(side * 0.14, 0.78, length * 0.32)
				add_child(pivot)
				_part(Vector3(0.095, 0.76, 0.095), Vector3(0, -0.38, 0), coat.darkened(0.33), pivot)
				_body_parts.append(pivot)
	advance(0.0)

func advance(delta: float) -> void:
	phase += delta
	if avian:
		var theta := phase * 0.19
		var point := home + Vector2(cos(theta) * 57.0, sin(theta) * 36.0)
		var direction := Vector2(-sin(theta) * 57.0, cos(theta) * 36.0)
		rotation.y = atan2(direction.x, direction.y)
		var ground: float = _height_at.call(point)
		position = Vector3(point.x, maxf(ground, 0.0) + 19.0 + sin(theta * 2.0) * 3.5, point.y)
		for index in 2:
			_body_parts[index].rotation.z = (-1.0 if index == 0 else 1.0) * (0.13 + sin(phase * 21.0) * 0.52)
	else:
		var theta := phase * 0.069
		var relative := Vector2(cos(theta) - cos(_phase_start * 0.069), sin(theta) - sin(_phase_start * 0.069)) * 24.0
		var point := home + relative
		if not _can_stand.call(point):
			point = home
		var direction := Vector2(-sin(theta), cos(theta))
		rotation.y = atan2(direction.x, direction.y)
		position = Vector3(point.x, _height_at.call(point), point.y)
		for index in 4:
			_body_parts[index].rotation.x = sin(phase * 8.0 + PI * float(index == 1 or index == 2)) * 0.31

func _part(dimensions: Vector3, at: Vector3, color: Color, owner_node: Node3D = null) -> MeshInstance3D:
	var shape := SphereMesh.new()
	shape.radial_segments = 6
	shape.rings = 3
	shape.radius = 0.5
	shape.height = 1.0
	var surface := StandardMaterial3D.new()
	surface.albedo_color = color
	shape.material = surface
	var part := MeshInstance3D.new()
	part.mesh = shape
	part.position = at
	part.scale = dimensions
	part.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var parent := owner_node if owner_node != null else self
	parent.add_child(part)
	return part
