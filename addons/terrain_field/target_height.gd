extends RefCounted

var bounds: Rect2
var size: Vector2i
var samples: PackedFloat32Array
var fallback: float


static func from_mesh(mesh: Mesh, local_to_world: Transform3D, area: Rect2,
		divisions: Vector2i, uncovered_height: float) -> RefCounted:
	assert(area.has_area() and divisions.x > 0 and divisions.y > 0)
	var field = new()
	field.bounds = area
	field.size = divisions + Vector2i.ONE
	field.fallback = uncovered_height
	field.samples.resize(field.size.x * field.size.y)
	field.samples.fill(-INF)
	var scale := Vector2(divisions) / area.size
	for surface in mesh.get_surface_count():
		var arrays := mesh.surface_get_arrays(surface)
		var vertices: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
		if mesh is ArrayMesh and mesh.surface_get_primitive_type(surface) != Mesh.PRIMITIVE_TRIANGLES:
			continue
		var indices: PackedInt32Array = arrays[Mesh.ARRAY_INDEX] if arrays[Mesh.ARRAY_INDEX] != null else PackedInt32Array()
		for i in vertices.size():
			var world := local_to_world * vertices[i]
			var pixel := (Vector2(world.x, world.z) - area.position) * scale
			vertices[i] = Vector3(pixel.x, world.y, pixel.y)
		var count := vertices.size() if indices.is_empty() else indices.size()
		for i in range(0, count - 2, 3):
			if indices.is_empty():
				field._rasterize(vertices[i], vertices[i + 1], vertices[i + 2])
			else:
				field._rasterize(vertices[indices[i]], vertices[indices[i + 1]], vertices[indices[i + 2]])
	for i in field.samples.size():
		if field.samples[i] == -INF:
			field.samples[i] = uncovered_height
	return field


func _rasterize(a: Vector3, b: Vector3, c: Vector3) -> void:
	const EPSILON := 0.00001
	var p := Vector2(a.x, a.z)
	var u := Vector2(b.x, b.z) - p
	var v := Vector2(c.x, c.z) - p
	var area := u.cross(v)
	if absf(area) < EPSILON:
		return
	var low := Vector2i(ceili(minf(a.x, minf(b.x, c.x)) - EPSILON), ceili(minf(a.z, minf(b.z, c.z)) - EPSILON))
	var high := Vector2i(floori(maxf(a.x, maxf(b.x, c.x)) + EPSILON), floori(maxf(a.z, maxf(b.z, c.z)) + EPSILON))
	low = low.max(Vector2i.ZERO)
	high = high.min(size - Vector2i.ONE)
	for z in range(low.y, high.y + 1):
		for x in range(low.x, high.x + 1):
			var delta := Vector2(x, z) - p
			var s := delta.cross(v) / area
			var t := u.cross(delta) / area
			if s >= -EPSILON and t >= -EPSILON and s + t <= 1.0 + EPSILON:
				var index := z * size.x + x
				samples[index] = maxf(samples[index], a.y + s * (b.y - a.y) + t * (c.y - a.y))


func height_at(at: Vector2) -> float:
	if at.x < bounds.position.x or at.y < bounds.position.y or at.x > bounds.end.x or at.y > bounds.end.y:
		return fallback
	var p := (at - bounds.position) / bounds.size * Vector2(size - Vector2i.ONE)
	return interpolate(samples, size, p)


static func interpolate(heights: PackedFloat32Array, grid_size: Vector2i, at: Vector2) -> float:
	var p := at.clamp(Vector2.ZERO, Vector2(grid_size - Vector2i.ONE))
	var cell := Vector2i(p).min(grid_size - Vector2i(2, 2))
	var weight := p - Vector2(cell)
	var a := cell.y * grid_size.x + cell.x
	var b := a + grid_size.x
	if weight.x + weight.y <= 1.0:
		return heights[a] * (1.0 - weight.x - weight.y) + heights[a + 1] * weight.x + heights[b] * weight.y
	return heights[b + 1] * (weight.x + weight.y - 1.0) + heights[a + 1] * (1.0 - weight.y) + heights[b] * (1.0 - weight.x)
