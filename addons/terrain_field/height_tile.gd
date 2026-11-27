extends MeshInstance3D

const Field = preload("target_height.gd")

var area: Rect2
var grid_size: Vector2i
var heights: PackedFloat32Array


func bake(bounds: Rect2, divisions: Vector2i, height_at: Callable, color_at: Callable) -> void:
	area = bounds
	grid_size = divisions + Vector2i.ONE
	heights.resize(grid_size.x * grid_size.y)
	var mesh_builder := SurfaceTool.new()
	mesh_builder.begin(Mesh.PRIMITIVE_TRIANGLES)
	for z in grid_size.y:
		for x in grid_size.x:
			var local := Vector2(float(x) / divisions.x, float(z) / divisions.y) * bounds.size
			var world_point := bounds.position + local
			var elevation: float = height_at.call(world_point)
			heights[z * grid_size.x + x] = elevation
			mesh_builder.set_color(color_at.call(world_point, elevation))
			mesh_builder.add_vertex(Vector3(local.x, elevation, local.y))
	for z in divisions.y:
		for x in divisions.x:
			var a := z * grid_size.x + x
			var b := a + grid_size.x
			mesh_builder.add_index(a)
			mesh_builder.add_index(a + 1)
			mesh_builder.add_index(b)
			mesh_builder.add_index(a + 1)
			mesh_builder.add_index(b + 1)
			mesh_builder.add_index(b)
	mesh_builder.generate_normals()
	mesh = mesh_builder.commit()
	position = Vector3(bounds.position.x, 0, bounds.position.y)


func height_at(at: Vector2) -> float:
	var grid_point := (at - area.position) / area.size * Vector2(grid_size - Vector2i.ONE)
	return Field.interpolate(heights, grid_size, grid_point)
