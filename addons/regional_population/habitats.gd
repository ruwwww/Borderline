extends Node3D
## Streams seeded vegetation and nearby wildlife around the observer.

const Batch = preload("instance_batch.gd")
const AnimalProxy = preload("animal_proxy.gd")
const WOOD_TILE := 6000.0
const WILDLIFE_TILE := 750.0

var _seed: int
var _bounds: Rect2
var _height_at: Callable
var _can_stand: Callable
var _submerged: Callable
var _developed: Callable
var _wood: Dictionary[Vector2i, Node3D] = {}
var _animals: Dictionary[Vector2i, Node3D] = {}
var _pending: Array[Vector2i] = []
var _wood_center := Vector2i(-999999, -999999)
var _animal_center := Vector2i(-999999, -999999)
var _close_enough := false
var _clock := 0
var _forest := FastNoiseLite.new()
var _trunk: CylinderMesh
var _crown: SphereMesh

func setup(seed_value: int, bounds: Rect2, height_at: Callable, can_stand: Callable,
		submerged: Callable, developed: Callable) -> void:
	_seed = seed_value
	_bounds = bounds
	_height_at = height_at
	_can_stand = can_stand
	_submerged = submerged
	_developed = developed
	_forest.seed = _seed ^ 44671
	_forest.frequency = 0.00028
	_forest.fractal_octaves = 3
	_trunk = CylinderMesh.new()
	_trunk.height = 1.0
	_trunk.top_radius = 0.31
	_trunk.bottom_radius = 0.5
	_trunk.radial_segments = 5
	_trunk.material = Batch.material()
	_crown = SphereMesh.new()
	_crown.radius = 0.5
	_crown.height = 1.0
	_crown.radial_segments = 7
	_crown.rings = 4
	_crown.material = Batch.material()

func update_observer(at: Vector2, altitude: float) -> void:
	var wood_tile := Vector2i((at / WOOD_TILE).floor())
	if wood_tile != _wood_center:
		_wood_center = wood_tile
		_queue_wood(wood_tile)
	_close_enough = altitude < 280.0
	var wildlife_tile := Vector2i((at / WILDLIFE_TILE).floor()) if _close_enough else Vector2i(-999999, -999999)
	if wildlife_tile != _animal_center:
		_animal_center = wildlife_tile
		_sync_animals(wildlife_tile)

func _process(delta: float) -> void:
	_clock += 1
	if not _pending.is_empty() and _clock % 2 == 0:
		var key: Vector2i = _pending.pop_front()
		_wood[key] = _plant(key)
	for tile in _animals.values():
		for animal: AnimalProxy in tile.get_children():
			animal.advance(delta)

func wildlife_counts() -> Vector2i:
	var counts := Vector2i.ZERO
	for tile in _animals.values():
		for animal: AnimalProxy in tile.get_children():
			if animal.avian:
				counts.x += 1
			else:
				counts.y += 1
	return counts

func find_habitat(near: Vector2, birds: bool) -> Vector2:
	var closest := Vector2(INF, INF)
	var best_distance := INF
	for z in range(-14, 15):
		for x in range(-14, 15):
			var at := near + Vector2(x, z) * 450.0
			var distance := at.distance_squared_to(near)
			if distance >= best_distance or not _bounds.grow(-90.0).has_point(at) or not _can_stand.call(at) or _developed.call(at):
				continue
			var elevation: float = _height_at.call(at)
			var matches := _near_water(at) if birds else (elevation > 14.0 and _forest.get_noise_2dv(at) > -0.08)
			if matches:
				best_distance = distance
				closest = at
	return closest

func _queue_wood(center: Vector2i) -> void:
	for key in _wood.keys():
		if absi(key.x - center.x) > 2 or absi(key.y - center.y) > 2:
			_wood[key].queue_free()
			_wood.erase(key)
	_pending.clear()
	for z in range(-2, 3):
		for x in range(-2, 3):
			var key := center + Vector2i(x, z)
			if not _wood.has(key):
				_pending.append(key)
	_pending.sort_custom(func(a: Vector2i, b: Vector2i) -> bool:
		return a.distance_squared_to(center) < b.distance_squared_to(center)
	)

func _plant(key: Vector2i) -> Node3D:
	var tile := Node3D.new()
	var origin := Vector2(key) * WOOD_TILE
	tile.position = Vector3(origin.x, 0.0, origin.y)
	add_child(tile)
	var random := _rng(key, 65783)
	var trunks: Array[Transform3D] = []
	var crowns: Array[Transform3D] = []
	var trunk_colors := PackedColorArray()
	var crown_colors := PackedColorArray()
	for _grove in 132:
		var at := origin + Vector2(random.randf(), random.randf()) * WOOD_TILE
		var elevation: float = _height_at.call(at)
		if not _bounds.has_point(at) or elevation < 0.3 or elevation > 1350.0:
			continue
		var woodland := _forest.get_noise_2dv(at) + smoothstep(30.0, 330.0, elevation) * 0.29
		var wetland := _near_water(at) and elevation < 9.0
		if woodland < -0.14 and not wetland:
			continue
		var count := 12 + roundi(19.0 * clampf(woodland + 0.35, 0.0, 1.0))
		for _plant_index in count:
			var point := at + Vector2(random.randf_range(-120, 120), random.randf_range(-120, 120))
			if not Rect2(origin, Vector2.ONE * WOOD_TILE).has_point(point) or not _bounds.has_point(point):
				continue
			if _submerged.call(point) or _developed.call(point):
				continue
			var base: float = _height_at.call(point)
			var height := random.randf_range(4.0, 10.0) if wetland else random.randf_range(7.0, 20.0)
			var width := height * (0.53 if wetland else random.randf_range(0.55, 0.79))
			var local := point - origin
			trunks.append(Transform3D(Basis.from_scale(Vector3(height * 0.052, height * 0.73, height * 0.052)),
				Vector3(local.x, base + height * 0.36, local.y)))
			trunk_colors.append(Color("#564633"))
			crowns.append(Transform3D(Basis.from_scale(Vector3(width, height * 0.51, width)),
				Vector3(local.x, base + height * 0.74, local.y)))
			crown_colors.append(Color("#23472e").lerp(Color("#557043"), random.randf()))
	if not crowns.is_empty():
		tile.add_child(Batch.make_node(_trunk, trunks, trunk_colors))
		tile.add_child(Batch.make_node(_crown, crowns, crown_colors))
	return tile

func _sync_animals(center: Vector2i) -> void:
	for key in _animals.keys():
		if not _close_enough or absi(key.x - center.x) > 1 or absi(key.y - center.y) > 1:
			_animals[key].queue_free()
			_animals.erase(key)
	if not _close_enough:
		return
	for z in range(-1, 2):
		for x in range(-1, 2):
			var key := center + Vector2i(x, z)
			if not _animals.has(key):
				_animals[key] = _spawn_wildlife(key)

func _spawn_wildlife(key: Vector2i) -> Node3D:
	var group := Node3D.new()
	add_child(group)
	var random := _rng(key, 37511)
	var origin := Vector2(key) * WILDLIFE_TILE
	for _sample in 14:
		var at := origin + Vector2(random.randf_range(40.0, 710.0), random.randf_range(40.0, 710.0))
		if not _bounds.grow(-90.0).has_point(at):
			continue
		var elevation: float = _height_at.call(at)
		var bird := elevation < 32.0 and _near_water(at)
		var deer: bool = elevation > 8.0 and elevation < 750.0 and _forest.get_noise_2dv(at) > -0.16 and not _developed.call(at)
		if not bird and (not deer or not _can_stand.call(at)):
			continue
		var count := 5 if bird else 3
		for index in count:
			var home := at + Vector2(random.randf_range(-11, 11), random.randf_range(-11, 11))
			if not bird and (not _can_stand.call(home) or _developed.call(home)):
				continue
			var animal := AnimalProxy.new()
			group.add_child(animal)
			animal.setup(bird, home, random.randf_range(0.0, 16.0) + index * 0.63, _height_at, _wild_ground)
		break
	return group

func _wild_ground(at: Vector2) -> bool:
	return _can_stand.call(at) and not _developed.call(at)

func _near_water(at: Vector2) -> bool:
	var center_wet: bool = _submerged.call(at)
	for offset in [Vector2(330, 0), Vector2(-330, 0), Vector2(0, 330), Vector2(0, -330)]:
		if _bounds.has_point(at + offset) and _submerged.call(at + offset) != center_wet:
			return true
	return false

func _rng(key: Vector2i, salt: int) -> RandomNumberGenerator:
	var random := RandomNumberGenerator.new()
	random.seed = _seed ^ key.x * 73856093 ^ key.y * 19349669 ^ salt
	return random
