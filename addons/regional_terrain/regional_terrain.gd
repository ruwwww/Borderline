extends RefCounted
## Seed the initial geology, evolve it, and return elevation and seasonal water.

const LandscapeWater = preload("landscape_water.gd")
const Water = LandscapeWater.Water
const VERSION := 4
const DEFAULTS := {
	"seed": 27183, "width_km": 144, "depth_km": 112, "rotation": 17,
	"ocean_percent": 23, "relief_percent": 100, "flood_percent": 100,
	"erosion_passes": 3, "lake_limit_percent": 0.7,
}

class Grid:
	var size: Vector2i
	var extent_m: Vector2
	var config: Dictionary
	var heights: PackedFloat32Array
	var dry: PackedByteArray
	var monsoon: PackedByteArray
	var dry_surface: PackedFloat32Array
	var monsoon_surface: PackedFloat32Array
	var ocean_share: float
	var flood_area_km2: float
	var lake_area_km2: float
	var lake_land_fraction: float
	var eroded_m3: float
	var deposited_m3: float
	var min_height := INF
	var max_height := -INF

	func spacing_m() -> Vector2:
		return extent_m / Vector2(size - Vector2i.ONE)

	func world_bounds() -> Rect2:
		return Rect2(-extent_m * 0.5, extent_m)

static func generate(settings: Dictionary, long_edge: int = 321) -> Grid:
	var config := {
		"seed": int(settings.get("seed", DEFAULTS.seed)),
		"width_km": clampi(int(settings.get("width_km", DEFAULTS.width_km)), 64, 320),
		"depth_km": clampi(int(settings.get("depth_km", DEFAULTS.depth_km)), 48, 256),
		"rotation": clampi(int(settings.get("rotation", DEFAULTS.rotation)), -25, 30),
		"ocean_percent": clampi(int(settings.get("ocean_percent", DEFAULTS.ocean_percent)), 14, 38),
		"relief_percent": clampi(int(settings.get("relief_percent", DEFAULTS.relief_percent)), 45, 160),
		"flood_percent": clampi(int(settings.get("flood_percent", DEFAULTS.flood_percent)), 0, 160),
		"erosion_passes": clampi(int(settings.get("erosion_passes", DEFAULTS.erosion_passes)), 0, 8),
		"lake_limit_percent": snappedf(clampf(float(settings.get("lake_limit_percent", DEFAULTS.lake_limit_percent)), 0.0, 10.0), 0.1),
	}
	return new()._build(config, clampi(long_edge, 65, 1025))

var _continental: FastNoiseLite
var _shelf: FastNoiseLite
var _lowlands: FastNoiseLite
var _uplift: FastNoiseLite
var _rock: FastNoiseLite
var _rotation: float

func _build(config: Dictionary, long_edge: int) -> Grid:
	var grid := Grid.new()
	grid.config = config
	grid.extent_m = Vector2(config.width_km, config.depth_km) * 1000.0
	var divisions := Vector2i((grid.extent_m / maxf(grid.extent_m.x, grid.extent_m.y) * (long_edge - 1)).round())
	grid.size = divisions + Vector2i.ONE
	_rotation = -deg_to_rad(config.rotation)
	_continental = _noise(config.seed, 2.1, 4)
	_shelf = _noise(config.seed ^ 13781, 7.1, 3)
	_lowlands = _noise(config.seed ^ 6977, 2.25, 3)
	_uplift = _noise(config.seed ^ 39119, 1.75, 2)
	_rock = _noise(config.seed ^ 49783, 12.0, 4)
	var shoreline := _fit_coast(config.ocean_percent / 100.0)
	var base := PackedFloat32Array()
	var rainfall := PackedFloat32Array()
	var count := grid.size.x * grid.size.y
	var spacing := grid.spacing_m()
	var cell_km2 := spacing.x * spacing.y * 0.000001
	base.resize(count)
	rainfall.resize(count)
	for z in grid.size.y:
		for x in grid.size.x:
			var cell := z * grid.size.x + x
			var at := _position(x, z, Vector2(divisions))
			var shelf := _shelf_sample(at)
			var inshore := _continentality(at, shelf) - shoreline
			var land := _emergence(inshore, shelf)
			base[cell] = _initial_elevation(at, land, inshore, config.relief_percent * 0.01)
			rainfall[cell] = cell_km2 * (1.0 + _continental.get_noise_2dv(at + Vector2(2.0, 3.0)) * 0.52)

	var model := LandscapeWater.new(grid.size, spacing, rainfall)
	var terrain := model.evolve(base, config.erosion_passes, config.flood_percent * 0.01, config.lake_limit_percent * 0.01)
	grid.heights = terrain.heights
	grid.dry = terrain.dry
	grid.monsoon = terrain.monsoon
	grid.dry_surface = terrain.dry_surface
	grid.monsoon_surface = terrain.monsoon_surface
	grid.eroded_m3 = terrain.eroded_m3
	grid.deposited_m3 = terrain.deposited_m3
	var ocean := 0
	var lake := 0
	var flood := 0
	for cell in count:
		var height := grid.heights[cell]
		grid.min_height = minf(grid.min_height, height)
		grid.max_height = maxf(grid.max_height, height)
		ocean += int(grid.dry[cell] == Water.OCEAN)
		lake += int(grid.dry[cell] == Water.LAKE)
		flood += int(grid.monsoon[cell] == Water.FLOOD)
	grid.ocean_share = float(ocean) / count
	grid.lake_area_km2 = float(lake) / count * config.width_km * config.depth_km
	grid.lake_land_fraction = float(lake) / maxi(1, count - ocean)
	grid.flood_area_km2 = float(flood) / count * config.width_km * config.depth_km
	return grid

func _noise(seed: int, frequency: float, octaves: int) -> FastNoiseLite:
	var layer := FastNoiseLite.new()
	layer.seed = seed
	layer.frequency = frequency
	layer.fractal_octaves = octaves
	return layer

func _position(x: int, z: int, divisions: Vector2) -> Vector2:
	return (Vector2(x, z) / divisions * 2.0 - Vector2.ONE).rotated(_rotation)

func _shelf_sample(at: Vector2) -> float:
	return _shelf.get_noise_2dv(at * Vector2(1.0, 0.83))

func _continentality(at: Vector2, shelf: float) -> float:
	return at.x - 0.45 * at.y + 0.18 * _continental.get_noise_2dv(at) + 0.053 * shelf

func _emergence(inshore: float, shelf: float) -> float:
	var offshore_belt := smoothstep(0.036, 0.11, -inshore) * (1.0 - smoothstep(0.24, 0.38, -inshore))
	var island_uplift := (shelf - 0.18) * 0.52 * offshore_belt - (1.0 - offshore_belt) * 0.42
	return maxf(inshore, island_uplift)

func _fit_coast(target: float) -> float:
	var fields := PackedVector2Array()
	for z in 65:
		for x in 65:
			var at := _position(x, z, Vector2(64.0, 64.0))
			var shelf := _shelf_sample(at)
			fields.append(Vector2(_continentality(at, shelf), shelf))
	var lower := -1.5
	var upper := 0.7
	for _attempt in 12:
		var cutoff := (lower + upper) * 0.5
		var water := 0
		for field in fields:
			water += int(_emergence(field.x - cutoff, field.y) < 0.0)
		if float(water) / fields.size() < target:
			lower = cutoff
		else:
			upper = cutoff
	return (lower + upper) * 0.5

func _initial_elevation(at: Vector2, land: float, inshore: float, relief: float) -> float:
	if land < 0.0:
		return -0.45 - 115.0 * smoothstep(0.0, 0.48, -land)
	var rock := _rock.get_noise_2dv(at)
	if inshore < 0.0:
		return 0.55 + minf(48.0, land * (310.0 + rock * 90.0))

	# A slowly rising shelf stays low near the Gulf. Inland uplift is driven by noise.
	var foothills := smoothstep(0.52, 0.96, inshore)
	var north_bias := smoothstep(-0.42, 0.72, -at.y + 0.24 * at.x)
	var tectonics := _uplift.get_noise_2dv(at * Vector2(1.1, 0.85))
	var mountain_mass := pow(clampf((tectonics + 0.40) / 0.68, 0.0, 1.0), 1.6)
	var mountains := relief * foothills * (0.18 + 0.82 * north_bias) * mountain_mass * (1375.0 + rock * 370.0)
	var subsidence := _lowlands.get_noise_2dv(at * Vector2(1.05, 0.82))
	var plain := minf(inshore, 1.2) * 49.0 + subsidence * 72.0 + 6.0 * rock
	var coast_weight := smoothstep(0.0, 0.32, inshore)
	var minimum_land := 0.8 + 3.5 * inshore
	return minimum_land + log(1.0 + exp(clampf((plain - minimum_land) * 0.19, -35.0, 35.0))) / 0.19 * coast_weight + mountains
