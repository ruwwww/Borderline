extends RefCounted
## Generates regional settlement anchors and travel corridors from a terrain grid.

const Terrain = preload("res://addons/regional_terrain/regional_terrain.gd")
const Router = preload("terrain_router.gd")
const Water = Terrain.Water
const VERSION := 1
const CARDINAL := [Vector2i.LEFT, Vector2i.UP, Vector2i.RIGHT, Vector2i.DOWN]

enum Role { PORT, HUB, TOWN, VILLAGE, COAST_DOCK, ISLAND }
const ROLE_NAMES := ["port", "hub", "town", "village", "coast_dock", "island"]

class Plan:
	var sites: Array[Dictionary] = []
	var links: Array[Dictionary] = []
	var crossings := PackedVector2Array()
	var junctions := PackedVector2Array()
	var disconnected: PackedStringArray
	var routed_road_km: float

	func document() -> Dictionary:
		var published_sites: Array[Dictionary] = []
		for site in sites:
			var record := site.duplicate()
			record.erase("cell")
			record.erase("component")
			record.erase("coast_cell")
			record.erase("river_mapped_nearby")
			if site.coast_cell.x < 0:
				record.coast_distance_km = null
			if not site.river_mapped_nearby:
				record.river_distance_km = null
			record.role = ROLE_NAMES[record.role]
			record.position_xz_m = [site.position.x, site.position.y]
			record.erase("position")
			published_sites.append(record)
		var published_links: Array[Dictionary] = []
		for link in links:
			var record := link.duplicate()
			record.path_xz_m = _pairs(link.path)
			record.erase("path")
			published_links.append(record)
		return {
			"generator_version": VERSION,
			"axes": "local metres; X east, Z south",
			"settlements": published_sites,
			"links": published_links,
			"crossings_xz_m": _pairs(crossings),
			"junctions_xz_m": _pairs(junctions),
			"disconnected_settlement_ids": disconnected,
			"unique_road_km": routed_road_km,
		}

	func _pairs(points: PackedVector2Array) -> Array:
		var pairs := []
		for point in points:
			pairs.append([point.x, point.y])
		return pairs

class NearestWater:
	var distance: PackedInt32Array
	var source: PackedInt32Array

var _grid: Terrain.Grid
var _step: Vector2
var _origin: Vector2
var _component: PackedInt32Array
var _land_sizes: PackedInt32Array
var _mainland: int
var _candidates: Array[Dictionary] = []
var _dock_candidates: Array[Dictionary] = []
var _island_candidates: Dictionary[int, Array] = {}
var _search: Router.RoadSearch
var _plan := Plan.new()
var _edges: Dictionary[Vector2i, bool] = {}
var _bridge_cells: Dictionary[int, bool] = {}
var _bridge_edges: Dictionary[Vector2i, bool] = {}

static func generate(grid: Terrain.Grid) -> Plan:
	return new()._build(grid)

func _build(grid: Terrain.Grid) -> Plan:
	_grid = grid
	_step = grid.spacing_m()
	_origin = grid.world_bounds().position
	_index_land()
	if _land_sizes.is_empty():
		return _plan
	_collect_candidates()
	_place_mainland()
	if _plan.sites.is_empty():
		return _plan
	_search = Router.RoadSearch.new(grid)
	_connect_roads()
	_add_port_access()
	_add_island_links()
	_collect_junctions()
	return _plan

func _index_land() -> void:
	_component.resize(_grid.heights.size())
	_component.fill(-1)
	for index in _component.size():
		if _component[index] >= 0 or _grid.dry[index] == Water.OCEAN:
			continue
		var id := _land_sizes.size()
		var cells := PackedInt32Array([index])
		_component[index] = id
		var next := 0
		while next < cells.size():
			var at := _point(cells[next])
			next += 1
			for delta: Vector2i in CARDINAL:
				var neighbor := at + delta
				if not _inside(neighbor):
					continue
				var key := _index(neighbor)
				if _component[key] < 0 and _grid.dry[key] != Water.OCEAN:
					_component[key] = id
					cells.append(key)
		_land_sizes.append(cells.size())
		if _land_sizes[id] > _land_sizes[_mainland]:
			_mainland = id

func _nearest(kind: int) -> NearestWater:
	var result := NearestWater.new()
	var count := _grid.heights.size()
	result.distance.resize(count)
	result.distance.fill(count)
	result.source.resize(count)
	result.source.fill(-1)
	var cells := PackedInt32Array()
	for index in count:
		if _grid.dry[index] == kind:
			result.distance[index] = 0
			result.source[index] = index
			cells.append(index)
	var next := 0
	while next < cells.size():
		var id := cells[next]
		next += 1
		if result.distance[id] >= 20:
			continue
		var at := _point(id)
		for delta: Vector2i in CARDINAL:
			var neighbor := at + delta
			if not _inside(neighbor):
				continue
			var key := _index(neighbor)
			if result.source[key] == -1:
				result.distance[key] = result.distance[id] + 1
				result.source[key] = result.source[id]
				cells.append(key)
	return result

func _collect_candidates() -> void:
	var shore := _nearest(Water.OCEAN)
	var rivers := _nearest(Water.RIVER)
	var spacing_km := minf(_step.x, _step.y) * 0.001
	var stride := maxi(1, roundi(1.8 / spacing_km))
	var survey := maxi(1, roundi(2.4 / spacing_km))
	var cells_km2 := _step.x * _step.y * 0.000001
	for z in range(survey, _grid.size.y - survey, stride):
		for x in range(survey, _grid.size.x - survey, stride):
			var at := Vector2i(x, z)
			var index := _index(at)
			if _grid.dry[index] != Water.LAND or _grid.monsoon[index] == Water.FLOOD:
				continue
			var elevation := _grid.heights[index]
			if elevation < 0.5 or elevation > 520.0:
				continue
			var id := _component[index]
			if _land_sizes[id] * cells_km2 < 22.0:
				continue
			var max_grade := 0.0
			var suitable := 0
			for dz in [-survey, 0, survey]:
				for dx in [-survey, 0, survey]:
					var offset := Vector2i(dx, dz)
					var sample := _index(at + offset)
					var distance := (Vector2(offset) * _step).length()
					var grade := absf(_grid.heights[sample] - elevation) / maxf(1.0, distance)
					if _grid.dry[sample] == Water.LAND and grade < 0.055 and _grid.monsoon[sample] != Water.FLOOD:
						suitable += 1
						max_grade = maxf(max_grade, grade)
			if suitable < 3:
				continue
			var coast_km := shore.distance[index] * spacing_km
			var river_km := rivers.distance[index] * spacing_km
			var edge_m := minf(mini(x, _grid.size.x - 1 - x) * _step.x, mini(z, _grid.size.y - 1 - z) * _step.y)
			var vulnerable := (river_km < 2.5 and elevation < 16.0) or (coast_km < 1.7 and elevation < 5.0)
			var score := 3.0 * suitable / 9.0 - max_grade * 18.0 + 0.65 * (1.0 - smoothstep(25.0, 205.0, elevation))
			score += 0.75 * (1.0 - smoothstep(3.0, 22.0, river_km)) - (1.05 if vulnerable else 0.0)
			var candidate := {
				"cell": at, "position": _position(at), "component": id, "score": score,
				"elevation_m": elevation, "local_grade_percent": max_grade * 100.0,
				"buildable_samples": suitable, "flood_exposure": vulnerable,
				"coast_distance_km": coast_km, "river_distance_km": river_km,
				"river_mapped_nearby": rivers.source[index] >= 0,
				"map_edge_distance_km": edge_m * 0.001,
				"coast_cell": _point(shore.source[index]) if shore.source[index] >= 0 else Vector2i(-1, -1),
			}
			if id == _mainland and coast_km <= 3.1 and elevation <= 30.0:
				_dock_candidates.append(candidate)
			if suitable < 5 or elevation < 2.0:
				continue
			if id == _mainland:
				_candidates.append(candidate)
			elif coast_km <= 4.0:
				if not _island_candidates.has(id):
					_island_candidates[id] = []
				_island_candidates[id].append(candidate)

func _place_mainland() -> void:
	var scale := clampf(sqrt(_grid.extent_m.x * _grid.extent_m.y / 81920000000.0), 0.45, 1.0)
	_pick(Role.PORT, "Gulf Port", 0.0)
	for name in ["River Hub", "Inland Hub"]:
		_pick(Role.HUB, name, 46000.0 * scale)
	for index in roundi(7 * scale):
		_pick(Role.TOWN, "Market Town %d" % (index + 1), 29000.0 * scale)
	for index in roundi(14 * scale):
		_pick(Role.VILLAGE, "Village %d" % (index + 1), 17200.0 * scale)

func _pick(role: Role, title: String, spacing: float) -> void:
	var best := {}
	var best_score := -INF
	for candidate in _candidates:
		if candidate.map_edge_distance_km < (8.0 if role <= Role.TOWN else 4.0):
			continue
		if role == Role.PORT and (candidate.coast_distance_km > 14.0 or candidate.elevation_m < 3.5 or candidate.elevation_m > 55.0 or candidate.buildable_samples < 6):
			continue
		if role == Role.HUB and (candidate.coast_distance_km < 8.0 or candidate.elevation_m < 5.0 or candidate.buildable_samples < 8 or candidate.flood_exposure):
			continue
		var nearest := INF
		for site in _plan.sites:
			nearest = minf(nearest, candidate.position.distance_to(site.position))
		if nearest < spacing:
			continue
		var score: float = candidate.score
		if role == Role.PORT:
			score += 0.9 - absf(candidate.coast_distance_km - 5.5) * 0.12
			score += 0.7 * smoothstep(4.0, 14.0, candidate.elevation_m)
			score += 0.55 * (1.0 - absf(candidate.position.y / (_grid.extent_m.y * 0.5)))
		elif role == Role.HUB:
			score += 1.2 * (1.0 - smoothstep(3.0, 28.0, candidate.river_distance_km))
		if spacing > 0.0:
			score += minf(1.25, maxf(0.0, (nearest / spacing - 1.0) * 0.80))
		if score > best_score:
			best = candidate
			best_score = score
	if not best.is_empty():
		_add_site(best, role, title)

func _add_site(candidate: Dictionary, role: Role, title: String) -> Dictionary:
	var site := candidate.duplicate()
	site.id = "%s_%d_%d" % [ROLE_NAMES[role], site.cell.x, site.cell.y]
	site.role = role
	site.name = title
	_plan.sites.append(site)
	return site

func _connect_roads() -> void:
	var connected: Array[Dictionary] = [_plan.sites[0]]
	for index in range(1, _plan.sites.size()):
		var site := _plan.sites[index]
		if _attach(site, connected, "trunk" if site.role == Role.HUB else "regional"):
			connected.append(site)
		else:
			_plan.disconnected.append(site.id)
	var alternatives := 0
	for site in connected:
		if alternatives == 4 or site.role > Role.TOWN:
			break
		var neighbors := _sorted_by_distance(connected, site.position)
		for target in neighbors.slice(1, 5):
			if _has_link(site.id, target.id):
				continue
			var path := _search.trace(site.cell, target.cell)
			if path.size() >= 2 and _search.new_share(path) >= 0.34:
				var direct: float = site.position.distance_to(target.position)
				if _path_length(path) <= direct * 1.65:
					_add_road(site, target, path, "alternate")
					alternatives += 1
					break

func _attach(site: Dictionary, connected: Array[Dictionary], route_class: String) -> bool:
	var targets := _sorted_by_distance(connected, site.position)
	for target in targets:
		var path := _search.trace(site.cell, target.cell)
		if path.size() >= 2:
			_add_road(site, target, path, route_class)
			return true
	return false

func _add_road(site: Dictionary, target: Dictionary, path: Array[Vector2i], route_class: String) -> void:
	_search.mark_built(path)
	for index in range(1, path.size()):
		var from := _index(path[index - 1])
		var to := _index(path[index])
		var edge := Vector2i(mini(from, to), maxi(from, to))
		if not _edges.has(edge):
			_edges[edge] = true
			_plan.routed_road_km += _position(path[index - 1]).distance_to(_position(path[index])) * 0.001
		if _grid.dry[to] == Water.RIVER and not _bridge_cells.has(to):
			_bridge_cells[to] = true
			_plan.crossings.append(_position(path[index]))
		elif _search.crosses_river_corner(path[index - 1], path[index]) and not _bridge_edges.has(edge):
			_bridge_edges[edge] = true
			_plan.crossings.append((_position(path[index - 1]) + _position(path[index])) * 0.5)
	_add_link(site, target, path, route_class)

func _add_port_access() -> void:
	var city := _plan.sites[0]
	if city.role != Role.PORT:
		return
	var coast := _sorted_by_distance(_dock_candidates, city.position)
	for candidate in coast.slice(0, 20):
		if city.position.distance_to(candidate.position) > 24000.0:
			break
		if candidate.cell == city.cell:
			city.harbor_id = city.id
			return
		var path := _search.trace(city.cell, candidate.cell)
		if path.size() < 2:
			continue
		var dock := _site_at(candidate.cell)
		if dock.is_empty():
			dock = _add_site(candidate, Role.COAST_DOCK, "Gulf Harbor")
		city.harbor_id = dock.id
		_add_road(city, dock, path, "port_access")
		return

func _site_at(cell: Vector2i) -> Dictionary:
	for site in _plan.sites:
		if site.cell == cell:
			return site
	return {}

func _add_island_links() -> void:
	if _island_candidates.is_empty():
		return
	var water_search := Router.water_search(_grid)
	var coast := _dock_candidates
	var mainland_connected: Array[Dictionary] = []
	for site in _plan.sites:
		if not _plan.disconnected.has(site.id):
			mainland_connected.append(site)
	var islands := _island_candidates.keys()
	islands.sort_custom(func(a: int, b: int) -> bool: return _land_sizes[a] > _land_sizes[b])
	var links := 0
	for id in islands:
		var candidates := _island_candidates[id]
		candidates.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a.score > b.score)
		for island: Dictionary in candidates.slice(0, 4):
			if _link_island(island, coast, mainland_connected, water_search, links + 1):
				links += 1
				break
		if links == 3:
			break

func _link_island(island: Dictionary, coast: Array[Dictionary], connected: Array[Dictionary], water_search: AStarGrid2D, number: int) -> bool:
	var targets := _sorted_by_distance(coast, island.position)
	for landing in targets.slice(0, 10):
		if island.position.distance_to(landing.position) > 47000.0:
			break
		var sea_path := water_search.get_id_path(landing.coast_cell, island.coast_cell)
		if sea_path.size() < 2 or _path_length(sea_path) > 58000.0:
			continue
		var dock := {}
		for site in connected:
			if site.cell == landing.cell:
				dock = site
				break
		if dock.is_empty():
			dock = _add_site(landing, Role.COAST_DOCK, "Coast Dock %d" % number)
			if not _attach(dock, connected, "dock_access"):
				_plan.sites.pop_back()
				continue
			connected.append(dock)
		var island_site := _add_site(island, Role.ISLAND, "Island Landing %d" % number)
		_add_link(dock, island_site, sea_path, "ferry")
		return true
	return false

func _add_link(site: Dictionary, target: Dictionary, cells: Array[Vector2i], route_class: String) -> void:
	var path := PackedVector2Array()
	for cell in cells:
		path.append(_position(cell))
	_plan.links.append({
		"id": "%s__%s__%s" % [route_class, site.id, target.id],
		"from_id": site.id, "to_id": target.id, "class": route_class,
		"path": path, "length_km": _path_length(cells) * 0.001,
	})

func _collect_junctions() -> void:
	var degrees := PackedInt32Array()
	degrees.resize(_grid.heights.size())
	for edge in _edges:
		degrees[edge.x] += 1
		degrees[edge.y] += 1
	for index in degrees.size():
		if degrees[index] >= 3:
			_plan.junctions.append(_position(_point(index)))

func _has_link(a: String, b: String) -> bool:
	for link in _plan.links:
		if (link.from_id == a and link.to_id == b) or (link.from_id == b and link.to_id == a):
			return true
	return false

func _sorted_by_distance(sites: Array[Dictionary], target: Vector2) -> Array[Dictionary]:
	var ordered := sites.duplicate()
	ordered.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return a.position.distance_squared_to(target) < b.position.distance_squared_to(target)
	)
	return ordered

func _path_length(path: Array[Vector2i]) -> float:
	var length := 0.0
	for index in range(1, path.size()):
		length += (Vector2(path[index] - path[index - 1]) * _step).length()
	return length

func _position(cell: Vector2i) -> Vector2:
	return _origin + Vector2(cell) * _step

func _point(index: int) -> Vector2i:
	return Vector2i(index % _grid.size.x, index / _grid.size.x)

func _index(cell: Vector2i) -> int:
	return cell.y * _grid.size.x + cell.x

func _inside(at: Vector2i) -> bool:
	return at.x >= 0 and at.y >= 0 and at.x < _grid.size.x and at.y < _grid.size.y
