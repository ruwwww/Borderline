extends Node3D

const Snapshot = preload("region_snapshot.gd")
const MapStyle = preload("res://tools/terrain_lab/network_canvas.gd")
const TILE_CELLS := 16

var _data: Snapshot
var _tiles: Dictionary[Vector2i, MeshInstance3D] = {}
var _collision: Dictionary[Vector2i, StaticBody3D] = {}
var _last_collision_center := Vector2i(-1, -1)
var _guide := Node3D.new()
var _ground := ShaderMaterial.new()

func build(snapshot: Snapshot) -> void:
	_data = snapshot
	_ground.shader = preload("regional_ground.gdshader")
	var noise := FastNoiseLite.new()
	noise.seed = _data.seed
	noise.frequency = 0.045
	var grain := noise.get_seamless_image(256, 256)
	grain.generate_mipmaps()
	_ground.set_shader_parameter("ground_detail", ImageTexture.create_from_image(grain))
	for z in range(0, _data.size.y - 1, TILE_CELLS):
		for x in range(0, _data.size.x - 1, TILE_CELLS):
			var first := Vector2i(x, z)
			var last := (first + Vector2i.ONE * TILE_CELLS).min(_data.size - Vector2i.ONE)
			var tile := _build_tile(first, last, _ground)
			_tiles[Vector2i(x / TILE_CELLS, z / TILE_CELLS)] = tile
	_build_water()
	_guide.name = "BackboneGuides"
	add_child(_guide)
	_build_guides()

func set_origin(at: Vector2) -> void:
	position = Vector3(-at.x, 0.0, -at.y)
	_ground.set_shader_parameter("world_origin_m", at)

func update_collision(at: Vector2) -> void:
	var center := Vector2i(((at - _data.bounds.position) / (_data.step * float(TILE_CELLS))).floor())
	if center == _last_collision_center:
		return
	_last_collision_center = center
	for id in _collision.keys():
		if absi(id.x - center.x) > 1 or absi(id.y - center.y) > 1:
			_collision[id].queue_free()
			_collision.erase(id)
	for dz in range(-1, 2):
		for dx in range(-1, 2):
			var id := center + Vector2i(dx, dz)
			if not _tiles.has(id) or _collision.has(id):
				continue
			var tile := _tiles[id]
			var body := StaticBody3D.new()
			body.position = tile.position
			var collider := CollisionShape3D.new()
			collider.shape = tile.mesh.create_trimesh_shape()
			body.add_child(collider)
			add_child(body)
			_collision[id] = body

func set_guides_visible(shown: bool) -> void:
	_guide.visible = shown

func _build_tile(first: Vector2i, last: Vector2i, material: Material) -> MeshInstance3D:
	var surface := SurfaceTool.new()
	surface.begin(Mesh.PRIMITIVE_TRIANGLES)
	var cells := last - first
	for z in cells.y + 1:
		for x in cells.x + 1:
			var cell := first + Vector2i(x, z)
			var elevation := _data.heights[_data.index(cell)]
			surface.set_normal(_normal(cell))
			surface.set_color(_ground_color(elevation))
			surface.add_vertex(Vector3(x * _data.step.x, elevation, z * _data.step.y))
	for z in cells.y:
		for x in cells.x:
			var a := z * (cells.x + 1) + x
			var b := a + cells.x + 1
			for vertex in [a, a + 1, b, a + 1, b + 1, b]:
				surface.add_index(vertex)
	var tile := MeshInstance3D.new()
	tile.name = "Terrain_%d_%d" % [first.x, first.y]
	tile.mesh = surface.commit()
	tile.material_override = material
	var at := _data.position_at(first)
	tile.position = Vector3(at.x, 0, at.y)
	add_child(tile)
	return tile

func _normal(cell: Vector2i) -> Vector3:
	var low := (cell - Vector2i.ONE).max(Vector2i.ZERO)
	var high := (cell + Vector2i.ONE).min(_data.size - Vector2i.ONE)
	var east := _data.heights[_data.index(Vector2i(high.x, cell.y))] - _data.heights[_data.index(Vector2i(low.x, cell.y))]
	var south := _data.heights[_data.index(Vector2i(cell.x, high.y))] - _data.heights[_data.index(Vector2i(cell.x, low.y))]
	return Vector3(-east / ((high.x - low.x) * _data.step.x), 1.0, -south / ((high.y - low.y) * _data.step.y)).normalized()

func _ground_color(elevation: float) -> Color:
	if elevation < 5.0:
		return Color("#9ba275").lerp(Color("#788d57"), smoothstep(0.0, 5.0, elevation))
	if elevation < 270.0:
		return Color("#788d57").lerp(Color("#3c644c"), smoothstep(30.0, 270.0, elevation))
	return Color("#3c644c").lerp(Color("#9b9079"), smoothstep(450.0, 1450.0, elevation))

func _build_water() -> void:
	var water := StandardMaterial3D.new()
	water.albedo_color = Color("#386f83")
	water.roughness = 0.37
	var ocean := MeshInstance3D.new()
	var sea := SurfaceTool.new()
	sea.begin(Mesh.PRIMITIVE_TRIANGLES)
	for z in _data.size.y - 1:
		for x in _data.size.x - 1:
			var cell := Vector2i(x, z)
			var a := _data.index(cell)
			var b := a + _data.size.x
			if minf(minf(_data.heights[a], _data.heights[a + 1]), minf(_data.heights[b], _data.heights[b + 1])) >= -0.15:
				continue
			var at := _data.position_at(cell)
			var nw := Vector3(at.x, _data.heights[a], at.y)
			var ne := Vector3(at.x + _data.step.x, _data.heights[a + 1], at.y)
			var sw := Vector3(at.x, _data.heights[b], at.y + _data.step.y)
			var se := Vector3(ne.x, _data.heights[b + 1], sw.z)
			_clip_sea_triangle(sea, [nw, ne, sw])
			_clip_sea_triangle(sea, [ne, se, sw])
	ocean.mesh = sea.commit()
	ocean.material_override = water
	add_child(ocean)
	if _data.lake_stages.is_empty():
		return
	var surface := SurfaceTool.new()
	surface.begin(Mesh.PRIMITIVE_TRIANGLES)
	for cell_id in _data.lake_stages:
		var index := int(cell_id)
		var at := _data.position_at(Vector2i(index % _data.size.x, index / _data.size.x))
		var stage: float = _data.lake_stages[cell_id]
		var half := _data.step * 0.5
		for offset in [Vector2(-half.x, -half.y), Vector2(half.x, -half.y), Vector2(-half.x, half.y),
				Vector2(half.x, -half.y), Vector2(half.x, half.y), Vector2(-half.x, half.y)]:
			surface.set_normal(Vector3.UP)
			surface.add_vertex(Vector3(at.x + offset.x, stage, at.y + offset.y))
	var lake := MeshInstance3D.new()
	lake.mesh = surface.commit()
	lake.material_override = water
	add_child(lake)

func _clip_sea_triangle(surface: SurfaceTool, triangle: Array[Vector3]) -> void:
	var outline := PackedVector3Array()
	var previous := triangle[-1]
	for current in triangle:
		var was_below := previous.y < -0.15
		var is_below := current.y < -0.15
		if was_below != is_below:
			outline.append(previous.lerp(current, inverse_lerp(previous.y, current.y, -0.15)))
		if is_below:
			outline.append(current)
		previous = current
	for index in range(1, outline.size() - 1):
		for at in [outline[0], outline[index], outline[index + 1]]:
			surface.set_normal(Vector3.UP)
			surface.add_vertex(Vector3(at.x, 0.0, at.z))

func _build_guides() -> void:
	for link in _data.plan.links:
		var line := ImmediateMesh.new()
		var material := StandardMaterial3D.new()
		material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		material.albedo_color = MapStyle.CORRIDOR_COLORS.get(link.class, Color.WHEAT)
		line.surface_begin(Mesh.PRIMITIVE_LINE_STRIP, material)
		var path: PackedVector2Array = link.path
		for index in range(1, path.size()):
			var from := path[index - 1]
			var to := path[index]
			var samples := maxi(1, ceili(from.distance_to(to) / 100.0))
			for step in samples:
				_guide_vertex(line, from.lerp(to, float(step) / samples))
		_guide_vertex(line, path[-1])
		line.surface_end()
		var ribbon := MeshInstance3D.new()
		ribbon.mesh = line
		_guide.add_child(ribbon)
	for site in _data.plan.sites:
		var at: Vector2 = site.position
		var marker := Label3D.new()
		marker.text = site.name
		marker.position = Vector3(at.x, _data.height_at(at) + 32.0, at.y)
		marker.billboard = BaseMaterial3D.BILLBOARD_ENABLED
		marker.fixed_size = true
		marker.modulate = Color("#fff0bf")
		marker.font_size = 22
		marker.pixel_size = 0.001
		marker.outline_size = 7
		marker.visibility_range_end = 14000.0
		_guide.add_child(marker)

func _guide_vertex(line: ImmediateMesh, at: Vector2) -> void:
	line.surface_add_vertex(Vector3(at.x, _data.height_at(at) + 1.4, at.y))
