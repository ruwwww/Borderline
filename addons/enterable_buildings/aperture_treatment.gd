extends Node3D
## Lightweight geometry for a window curtain or a blind mounted to a glass leaf.

const SPEED := 3.5
var _pieces: Array[MeshInstance3D] = []
var _span := Vector2.ZERO
var _kind := ""
var _amount := 0.0
var _target := 0.0


func configure(span: Vector2, kind: String, closed: bool) -> void:
	_span = span
	_kind = kind
	var hardware := _material(Color("#55524c"))
	var cloth := _material(Color("#b49a7d") if kind == "curtain" else Color("#a39378"))
	var rail := BoxMesh.new()
	rail.size = Vector3(span.x + 0.035, 0.036, 0.042)
	_geometry(rail, hardware).position.y = span.y * 0.5 + 0.028
	if kind == "curtain":
		var fabric := _pleated_panel()
		for _side in 2:
			_pieces.append(_geometry(fabric, cloth))
	else:
		_pieces.append(_geometry(_slat_stack(), cloth))
	set_closed(closed, true)


func set_closed(closed: bool, instant := false) -> void:
	_target = 1.0 if closed else 0.0
	if instant:
		_amount = _target
		_pose()
	set_process(not is_equal_approx(_amount, _target))


func _process(delta: float) -> void:
	_amount = move_toward(_amount, _target, delta * SPEED)
	_pose()
	if is_equal_approx(_amount, _target):
		set_process(false)


func _pose() -> void:
	var amount := smoothstep(0.0, 1.0, _amount)
	if _kind == "curtain":
		var width := lerpf(_span.x * 0.10, _span.x * 0.50, amount)
		for i in _pieces.size():
			var side := -1.0 if i == 0 else 1.0
			_pieces[i].position.x = side * (_span.x - width) * 0.5
			_pieces[i].scale.x = width
	else:
		var height := lerpf(0.065, _span.y, amount)
		_pieces[0].scale.y = height
		_pieces[0].position.y = _span.y * 0.5 - height * 0.5


func _pleated_panel() -> ArrayMesh:
	var surface := SurfaceTool.new()
	surface.begin(Mesh.PRIMITIVE_TRIANGLES)
	for i in 14:
		var left := float(i) / 14.0 - 0.5
		var right := float(i + 1) / 14.0 - 0.5
		var depth := -0.024 if i % 2 == 0 else 0.024
		var low := -_span.y * 0.5
		var high := _span.y * 0.5
		for v in [Vector3(left, low, depth), Vector3(left, high, depth), Vector3(right, high, -depth),
				Vector3(left, low, depth), Vector3(right, high, -depth), Vector3(right, low, -depth)]:
			surface.add_vertex(v)
	surface.generate_normals()
	return surface.commit()


func _slat_stack() -> ArrayMesh:
	var surface := SurfaceTool.new()
	surface.begin(Mesh.PRIMITIVE_TRIANGLES)
	var slat := BoxMesh.new()
	var count := clampi(roundi(_span.y / 0.057), 12, 36)
	slat.size = Vector3(_span.x, 0.66 / float(count), 0.024)
	for i in count:
		surface.append_from(slat, 0, Transform3D(Basis.IDENTITY, Vector3(0.0, (float(i) + 0.5) / count - 0.5, 0.0)))
	return surface.commit()


func _geometry(mesh: Mesh, material: Material) -> MeshInstance3D:
	var item := MeshInstance3D.new()
	item.mesh = mesh
	item.material_override = material
	item.visibility_range_end = 180.0
	item.visibility_range_end_margin = 8.0
	add_child(item)
	return item


func _material(color: Color) -> StandardMaterial3D:
	var material := StandardMaterial3D.new()
	material.albedo_color = color
	material.roughness = 0.95
	material.cull_mode = BaseMaterial3D.CULL_DISABLED
	return material
