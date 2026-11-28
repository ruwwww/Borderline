extends RefCounted
## Routes on the terrain's native raster. Distances and grades use world metres.

const Terrain = preload("res://addons/regional_terrain/regional_terrain.gd")
const Water = Terrain.Water
const BLOCKED := 1.0e12
const MAX_GRADE := 0.16

class RoadSearch extends AStarGrid2D:
	var terrain: Terrain.Grid
	var step_m: Vector2
	var built: PackedByteArray

	func _init(grid: Terrain.Grid) -> void:
		terrain = grid
		step_m = grid.spacing_m()
		built.resize(grid.heights.size())
		region = Rect2i(Vector2i.ZERO, grid.size)
		diagonal_mode = AStarGrid2D.DIAGONAL_MODE_ONLY_IF_NO_OBSTACLES
		update()
		for i in grid.dry.size():
			if grid.dry[i] == Water.OCEAN or grid.dry[i] == Water.LAKE:
				set_point_solid(Vector2i(i % grid.size.x, i / grid.size.x))

	func _estimate_cost(from_id: Vector2i, end_id: Vector2i) -> float:
		return (Vector2(end_id - from_id) * step_m).length()

	func _compute_cost(from_id: Vector2i, to_id: Vector2i) -> float:
		var from := from_id.y * terrain.size.x + from_id.x
		var to := to_id.y * terrain.size.x + to_id.x
		var distance := _estimate_cost(from_id, to_id)
		var grade := absf(terrain.heights[to] - terrain.heights[from]) / distance
		if grade > MAX_GRADE:
			return BLOCKED
		var river_from := terrain.dry[from] == Water.RIVER
		var river_to := terrain.dry[to] == Water.RIVER
		if river_from and river_to:
			return BLOCKED
		if river_from or river_to or crosses_river_corner(from_id, to_id):
			return distance * (3.2 + grade * 24.0)
		var seasonal := terrain.monsoon[to] == Water.FLOOD
		var slope_cost := 1.0 + pow(grade * 22.0, 2.0)
		var flood_cost := 2.4 if seasonal else 0.0
		var construction := 0.72 if built[from] != 0 and built[to] != 0 else 1.0
		return distance * (1.0 + (slope_cost + flood_cost) * construction)

	func crosses_river_corner(from_id: Vector2i, to_id: Vector2i) -> bool:
		if from_id.x == to_id.x or from_id.y == to_id.y:
			return false
		return terrain.dry[from_id.y * terrain.size.x + to_id.x] == Water.RIVER \
			and terrain.dry[to_id.y * terrain.size.x + from_id.x] == Water.RIVER

	func trace(start: Vector2i, finish: Vector2i) -> Array[Vector2i]:
		var path := get_id_path(start, finish)
		for index in range(1, path.size()):
			if _compute_cost(path[index - 1], path[index]) >= BLOCKED:
				path.clear()
				break
		return path

	func mark_built(path: Array[Vector2i]) -> void:
		for at in path:
			built[at.y * terrain.size.x + at.x] = 1

	func new_share(path: Array[Vector2i]) -> float:
		var fresh := 0
		for at in path:
			fresh += int(built[at.y * terrain.size.x + at.x] == 0)
		return float(fresh) / maxf(1.0, path.size())

static func water_search(grid: Terrain.Grid) -> AStarGrid2D:
	var search := AStarGrid2D.new()
	search.region = Rect2i(Vector2i.ZERO, grid.size)
	search.cell_size = grid.spacing_m()
	search.diagonal_mode = AStarGrid2D.DIAGONAL_MODE_ONLY_IF_NO_OBSTACLES
	search.update()
	for i in grid.dry.size():
		if grid.dry[i] != Water.OCEAN:
			search.set_point_solid(Vector2i(i % grid.size.x, i / grid.size.x))
	return search
