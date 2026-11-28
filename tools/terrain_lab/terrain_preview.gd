extends RefCounted

const Terrain = preload("res://addons/regional_terrain/regional_terrain.gd")
const Water = Terrain.Water
const VERTICAL_EXAGGERATION := 9.0

static func map_image(grid: Terrain.Grid, wet: bool) -> Image:
	var pixels := PackedByteArray()
	pixels.resize(grid.heights.size() * 3)
	var water := grid.monsoon if wet else grid.dry
	for z in grid.size.y:
		for x in grid.size.x:
			var index := z * grid.size.x + x
			var elevation := grid.heights[index]
			var kind := int(water[index])
			var color := terrain_color(elevation, kind)
			if kind == Water.LAND:
				var east := grid.heights[z * grid.size.x + mini(x + 1, grid.size.x - 1)]
				var south := grid.heights[mini(z + 1, grid.size.y - 1) * grid.size.x + x]
				var shade := clampf(((east - elevation) * 0.65 + south - elevation) / 90.0, -0.32, 0.30)
				color = (color * (1.0 + shade)).clamp()
			var pixel := index * 3
			pixels[pixel] = color.r8
			pixels[pixel + 1] = color.g8
			pixels[pixel + 2] = color.b8
	return Image.create_from_data(grid.size.x, grid.size.y, false, Image.FORMAT_RGB8, pixels)


static func terrain_color(elevation: float, kind: int) -> Color:
	match kind:
		Water.OCEAN:
			return Color("#347a8a").lerp(Color("#163b50"), smoothstep(0.0, 100.0, -elevation))
		Water.LAKE:
			return Color("#4195a0")
		Water.RIVER:
			return Color("#4eabba")
		Water.FLOOD:
			return Color("#69ac9a")
	if elevation < 17.0:
		return Color("#a9b285").lerp(Color("#c7c89b"), smoothstep(1.0, 16.0, elevation))
	if elevation < 95.0:
		return Color("#c7c89b").lerp(Color("#7c9b70"), smoothstep(17.0, 95.0, elevation))
	if elevation < 385.0:
		return Color("#7c9b70").lerp(Color("#415950"), smoothstep(95.0, 385.0, elevation))
	return Color("#415950").lerp(Color("#b5a38d"), smoothstep(385.0, 1100.0, elevation))


static func relief_mesh(grid: Terrain.Grid, wet: bool) -> ArrayMesh:
	var builder := SurfaceTool.new()
	builder.begin(Mesh.PRIMITIVE_TRIANGLES)
	var water := grid.monsoon if wet else grid.dry
	var surface := grid.monsoon_surface if wet else grid.dry_surface
	var world_scale := 80.0 / maxf(grid.extent_m.x, grid.extent_m.y)
	var extent := grid.extent_m * world_scale
	var stride := maxi(1, grid.size.x / 190)
	stride = maxi(stride, grid.size.y / 190)
	var size := Vector2i(ceili((grid.size.x - 1) / float(stride)), ceili((grid.size.y - 1) / float(stride))) + Vector2i.ONE
	for z in size.y:
		for x in size.x:
			var source := Vector2i(mini(x * stride, grid.size.x - 1), mini(z * stride, grid.size.y - 1))
			var index := source.y * grid.size.x + source.x
			var at := (Vector2(source) / Vector2(grid.size - Vector2i.ONE) - Vector2(0.5, 0.5)) * extent
			builder.set_color(terrain_color(grid.heights[index], water[index]))
			# Keep horizontal proportions and exaggerate elevation for inspection.
			builder.add_vertex(Vector3(at.x, surface[index] * world_scale * VERTICAL_EXAGGERATION, at.y))
	for z in size.y - 1:
		for x in size.x - 1:
			var a := z * size.x + x
			var b := a + size.x
			builder.add_index(a)
			builder.add_index(a + 1)
			builder.add_index(b)
			builder.add_index(a + 1)
			builder.add_index(b + 1)
			builder.add_index(b)
	builder.generate_normals()
	return builder.commit()
