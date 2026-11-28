extends RefCounted
## Regional drainage and landscape evolution on a regular elevation grid.

enum Water { LAND, OCEAN, LAKE, RIVER, FLOOD }

const DX := [-1, 0, 1, -1, 1, -1, 0, 1]
const DZ := [-1, -1, -1, 0, 0, 1, 1, 1]
## Effective retained runoff depth across the watershed for the dry snapshot.
const DRY_WATERSHED_STORAGE_M := 0.85
const MIN_LAKE_DEPTH_M := 0.4
const MIN_LAKE_AREA_KM2 := 7.0

class Basin:
	var cells: PackedInt32Array
	var bottom: int
	var spill: float
	var supply: float

class MinHeap:
	var cells: PackedInt32Array
	var ranks: PackedFloat32Array

	func push(cell: int, rank: float) -> void:
		var spot := cells.size()
		cells.append(cell)
		ranks.append(rank)
		while spot > 0:
			var parent := (spot - 1) >> 1
			if ranks[parent] <= rank:
				break
			cells[spot] = cells[parent]
			ranks[spot] = ranks[parent]
			spot = parent
		cells[spot] = cell
		ranks[spot] = rank

	func pop() -> int:
		var result := cells[0]
		var last := cells.size() - 1
		var tail := cells[last]
		var rank := ranks[last]
		cells.resize(last)
		ranks.resize(last)
		if last == 0:
			return result
		var spot := 0
		while (spot << 1) + 1 < last:
			var child := (spot << 1) + 1
			if child + 1 < last and ranks[child + 1] < ranks[child]:
				child += 1
			if ranks[child] >= rank:
				break
			cells[spot] = cells[child]
			ranks[spot] = ranks[child]
			spot = child
		cells[spot] = tail
		ranks[spot] = rank
		return result

class Drainage:
	var receiver: PackedInt32Array
	var spill: PackedFloat32Array
	var order: PackedInt32Array
	var runoff: PackedFloat32Array

class Result:
	var heights: PackedFloat32Array
	var dry: PackedByteArray
	var monsoon: PackedByteArray
	var dry_surface: PackedFloat32Array
	var monsoon_surface: PackedFloat32Array
	var eroded_m3: float
	var deposited_m3: float

var _size: Vector2i
var _step_m: Vector2
var _cell_km2: float
var _neighbor_steps := PackedFloat32Array()
var _runoff_input: PackedFloat32Array

func _init(size: Vector2i, step_m: Vector2, rainfall: PackedFloat32Array) -> void:
	_size = size
	_step_m = step_m
	_cell_km2 = step_m.x * step_m.y * 0.000001
	_runoff_input = rainfall
	for side in 8:
		_neighbor_steps.append(Vector2(DX[side] * step_m.x, DZ[side] * step_m.y).length())

func evolve(base: PackedFloat32Array, passes: int, monsoon_intensity: float, lake_fraction_limit: float) -> Result:
	var result := Result.new()
	result.heights = base.duplicate()
	for pass_index in passes:
		var cycle := _route(result.heights)
		var movement := _erode(result, cycle)
		result.eroded_m3 += movement.x * _cell_km2 * 1000000.0
		result.deposited_m3 += movement.y * _cell_km2 * 1000000.0
	var drainage := _route(result.heights)
	_classify_water(result, drainage, monsoon_intensity, lake_fraction_limit)
	return result

func _route(height: PackedFloat32Array) -> Drainage:
	# Priority-Flood establishes spill elevations and an outlet path for flats.
	var drainage := Drainage.new()
	drainage.receiver.resize(height.size())
	drainage.receiver.fill(-2)
	drainage.spill.resize(height.size())
	drainage.runoff = _runoff_input.duplicate()
	var heap := MinHeap.new()
	for cell in height.size():
		var x := cell % _size.x
		var z := cell / _size.x
		if height[cell] < 0.0:
			drainage.receiver[cell] = -1
			drainage.runoff[cell] = 0.0
			drainage.spill[cell] = 0.0
		if x == 0 or z == 0 or x == _size.x - 1 or z == _size.y - 1:
			_seed(drainage, heap, cell, height[cell])
		if height[cell] < 0.0:
			if x > 0 and height[cell - 1] >= 0.0:
				_seed(drainage, heap, cell - 1, height[cell - 1])
			if x + 1 < _size.x and height[cell + 1] >= 0.0:
				_seed(drainage, heap, cell + 1, height[cell + 1])
			if z > 0 and height[cell - _size.x] >= 0.0:
				_seed(drainage, heap, cell - _size.x, height[cell - _size.x])
			if z + 1 < _size.y and height[cell + _size.x] >= 0.0:
				_seed(drainage, heap, cell + _size.x, height[cell + _size.x])

	while not heap.cells.is_empty():
		var cell := heap.pop()
		drainage.order.append(cell)
		var x := cell % _size.x
		var z := cell / _size.x
		for side in 8:
			var nx: int = x + DX[side]
			var nz: int = z + DZ[side]
			if nx < 0 or nx >= _size.x or nz < 0 or nz >= _size.y:
				continue
			var next := nz * _size.x + nx
			if drainage.receiver[next] != -2:
				continue
			drainage.receiver[next] = cell
			drainage.spill[next] = maxf(height[next], drainage.spill[cell])
			heap.push(next, drainage.spill[next])

	for index in range(drainage.order.size() - 1, -1, -1):
		var cell := drainage.order[index]
		var receiver := drainage.receiver[cell]
		if receiver < 0:
			continue
		# Follow steepest D8 descent where it exists. Flats keep the established outlet.
		var x := cell % _size.x
		var z := cell / _size.x
		var slope := 0.0
		for side in 8:
			var nx: int = x + DX[side]
			var nz: int = z + DZ[side]
			if nx < 0 or nx >= _size.x or nz < 0 or nz >= _size.y:
				continue
			var next := nz * _size.x + nx
			var grade := (drainage.spill[cell] - drainage.spill[next]) / _neighbor_steps[side]
			if grade > slope:
				slope = grade
				receiver = next
		drainage.receiver[cell] = receiver
		drainage.runoff[receiver] += drainage.runoff[cell]
	return drainage

func _seed(drainage: Drainage, heap: MinHeap, cell: int, elevation: float) -> void:
	if drainage.receiver[cell] != -2:
		return
	drainage.receiver[cell] = -1
	drainage.spill[cell] = elevation
	heap.push(cell, elevation)

func _erode(result: Result, drainage: Drainage) -> Vector2:
	var sediment := PackedFloat32Array()
	sediment.resize(result.heights.size())
	var delta := PackedFloat32Array()
	delta.resize(result.heights.size())
	var eroded := 0.0
	var deposited := 0.0
	for index in range(drainage.order.size() - 1, -1, -1):
		var cell := drainage.order[index]
		var receiver := drainage.receiver[cell]
		if receiver < 0:
			continue
		var diagonal := cell % _size.x != receiver % _size.x and cell / _size.x != receiver / _size.x
		var length_km := (_step_m.length() if diagonal else (_step_m.x if cell / _size.x == receiver / _size.x else _step_m.y)) * 0.001
		var grade := maxf(0.0, (result.heights[cell] - result.heights[receiver]) / length_km)
		var discharge := sqrt(drainage.runoff[cell])
		var incision := minf(8.0, 0.022 * discharge * pow(grade, 0.65))
		incision = minf(incision, maxf(0.0, result.heights[cell] - 0.15))
		var settle := 0.21 * (1.0 - smoothstep(0.8, 13.0, grade))
		var deposit := minf(1.25, sediment[cell] * settle)
		delta[cell] = deposit - incision
		sediment[receiver] += sediment[cell] + incision - deposit
		eroded += incision
		deposited += deposit
	for cell in result.heights.size():
		result.heights[cell] += delta[cell]
	_diffuse_hillslopes(result.heights)
	return Vector2(eroded, deposited)

func _diffuse_hillslopes(height: PackedFloat32Array) -> void:
	var delta := PackedFloat32Array()
	delta.resize(height.size())
	for z in range(1, _size.y - 1):
		for x in range(1, _size.x - 1):
			var cell := z * _size.x + x
			if height[cell] < 0.4:
				continue
			for next in [cell + 1, cell + _size.x]:
				if height[next] < 0.4:
					continue
				var movement := (height[cell] - height[next]) * 0.042
				delta[cell] -= movement
				delta[next] += movement
	for cell in height.size():
		height[cell] += delta[cell]

func _classify_water(result: Result, drainage: Drainage, monsoon_intensity: float, lake_fraction_limit: float) -> void:
	var count := result.heights.size()
	result.dry.resize(count)
	result.dry_surface = result.heights.duplicate()
	var channel_threshold := maxf(18.0, _cell_km2 * count * 0.0033)
	var land_cells := count
	for cell in count:
		if result.heights[cell] < 0.0:
			result.dry[cell] = Water.OCEAN
			result.dry_surface[cell] = 0.0
			land_cells -= 1
		elif drainage.runoff[cell] >= channel_threshold and _is_downhill(result.heights, drainage.receiver, cell):
			result.dry[cell] = Water.RIVER
			result.dry_surface[cell] = minf(drainage.spill[cell], result.heights[cell] + 0.9)

	var lake_cell_limit := floori(land_cells * lake_fraction_limit)
	if lake_cell_limit * _cell_km2 >= MIN_LAKE_AREA_KM2:
		var basins := _find_basins(result.heights, drainage)
		var stages := _bounded_lake_stages(result.heights, basins, lake_cell_limit)
		for index in basins.size():
			if is_finite(stages[index]):
				_mark_connected_lake(result, basins[index], stages[index])

	result.monsoon = result.dry.duplicate()
	result.monsoon_surface = result.dry_surface.duplicate()
	if monsoon_intensity > 0.0:
		_spread_flood(result, drainage, monsoon_intensity, channel_threshold)

func _find_basins(height: PackedFloat32Array, drainage: Drainage) -> Array[Basin]:
	var basins: Array[Basin] = []
	var visited := PackedByteArray()
	visited.resize(height.size())
	for cell in height.size():
		var spill := drainage.spill[cell]
		if visited[cell] != 0 or not _holds_water(height[cell], spill):
			continue
		var pool := PackedInt32Array([cell])
		visited[cell] = 1
		var head := 0
		var bottom := cell
		var watershed_km2 := 0.0
		while head < pool.size():
			var at := pool[head]
			head += 1
			if height[at] < height[bottom]:
				bottom = at
			var receiver := drainage.receiver[at]
			if receiver < 0 or absf(spill - drainage.spill[receiver]) > 0.05 or not _holds_water(height[receiver], spill):
				watershed_km2 += drainage.runoff[at]
			var x := at % _size.x
			var z := at / _size.x
			for side in 8:
				var nx: int = x + DX[side]
				var nz: int = z + DZ[side]
				if nx < 0 or nx >= _size.x or nz < 0 or nz >= _size.y:
					continue
				var next := nz * _size.x + nx
				if visited[next] != 0 or absf(spill - drainage.spill[next]) > 0.05:
					continue
				if _holds_water(height[next], spill):
					visited[next] = 1
					pool.append(next)
		if pool.size() * _cell_km2 < MIN_LAKE_AREA_KM2 or spill - height[bottom] < 1.5:
			continue
		var basin := Basin.new()
		basin.cells = pool
		basin.bottom = bottom
		basin.spill = spill
		basin.supply = maxf(watershed_km2 / _cell_km2, pool.size()) * DRY_WATERSHED_STORAGE_M
		basins.append(basin)
	return basins

func _bounded_lake_stages(height: PackedFloat32Array, basins: Array[Basin], cell_limit: int) -> PackedFloat32Array:
	var stages := PackedFloat32Array()
	stages.resize(basins.size())
	if _predict_lakes(height, basins, 1.0, stages) <= cell_limit:
		return stages
	var best := PackedFloat32Array()
	best.resize(basins.size())
	best.fill(-INF)
	var lower := 0.0
	var upper := 1.0
	# Reduce the fraction of runoff retained across the region until the basin
	# surfaces fit the area cap. The final connected surfaces can be smaller.
	for _pass in 12:
		var retention := (lower + upper) * 0.5
		if _predict_lakes(height, basins, retention, stages) <= cell_limit:
			lower = retention
			best = stages.duplicate()
		else:
			upper = retention
	return best

func _predict_lakes(height: PackedFloat32Array, basins: Array[Basin], retention: float, stages: PackedFloat32Array) -> int:
	var total := 0
	for index in basins.size():
		var basin := basins[index]
		stages[index] = _storage_stage(height, basin, basin.supply * retention)
		var stage := stages[index]
		var lake_cells := 0
		if stage - height[basin.bottom] >= 1.5:
			for cell in basin.cells:
				lake_cells += int(_holds_water(height[cell], stage))
		if lake_cells * _cell_km2 >= MIN_LAKE_AREA_KM2:
			total += lake_cells
		else:
			stages[index] = -INF
	return total

func _holds_water(elevation: float, stage: float) -> bool:
	return elevation >= 0.0 and stage - elevation > MIN_LAKE_DEPTH_M

func _is_downhill(height: PackedFloat32Array, receivers: PackedInt32Array, cell: int) -> bool:
	var receiver := receivers[cell]
	return receiver < 0 or height[receiver] <= height[cell] + 0.2

func _storage_stage(height: PackedFloat32Array, basin: Basin, supply: float) -> float:
	# Cell areas are uniform, so summing depths is equivalent to comparing volumes.
	# Priority-Flood's spill defines the highest possible lake, given enough water.
	if _storage_depth(height, basin.cells, basin.spill) <= supply:
		return basin.spill
	var lower := height[basin.bottom]
	var upper := basin.spill
	for _pass in 14:
		var stage := (lower + upper) * 0.5
		if _storage_depth(height, basin.cells, stage) <= supply:
			lower = stage
		else:
			upper = stage
	return lower

func _storage_depth(height: PackedFloat32Array, pool: PackedInt32Array, stage: float) -> float:
	var total := 0.0
	for cell in pool:
		total += maxf(0.0, stage - height[cell])
	return total

func _mark_connected_lake(result: Result, basin: Basin, stage: float) -> void:
	var wet_cells := PackedInt32Array([basin.bottom])
	var unvisited := {}
	for cell in basin.cells:
		if cell != basin.bottom and _holds_water(result.heights[cell], stage):
			unvisited[cell] = true
	var head := 0
	while head < wet_cells.size():
		var cell := wet_cells[head]
		head += 1
		var x := cell % _size.x
		var z := cell / _size.x
		for side in 8:
			var nx: int = x + DX[side]
			var nz: int = z + DZ[side]
			if nx < 0 or nx >= _size.x or nz < 0 or nz >= _size.y:
				continue
			var next := nz * _size.x + nx
			if unvisited.erase(next):
				wet_cells.append(next)
	if wet_cells.size() * _cell_km2 >= MIN_LAKE_AREA_KM2:
		for cell in wet_cells:
			result.dry[cell] = Water.LAKE
			result.dry_surface[cell] = stage

func _spread_flood(result: Result, drainage: Drainage, intensity: float, channel_threshold: float) -> void:
	var head_levels := PackedFloat32Array()
	head_levels.resize(result.heights.size())
	head_levels.fill(-INF)
	var queue := MinHeap.new()
	var max_overbank_depth := 1.2 + 2.8 * intensity
	for cell in result.heights.size():
		var kind := result.dry[cell]
		if kind != Water.LAKE and kind != Water.RIVER:
			continue
		var rise := 1.9 if kind == Water.LAKE else clampf(sqrt(drainage.runoff[cell] / channel_threshold), 1.0, 3.2)
		var stage := result.dry_surface[cell] + rise * intensity
		result.monsoon_surface[cell] = stage
		if kind == Water.RIVER and result.heights[cell] > 75.0:
			continue
		head_levels[cell] = stage
		queue.push(cell, -stage)

	while not queue.cells.is_empty():
		var stage := -queue.ranks[0]
		var cell := queue.pop()
		if stage + 0.0001 < head_levels[cell]:
			continue
		var x := cell % _size.x
		var z := cell / _size.x
		for side in 8:
			var nx: int = x + DX[side]
			var nz: int = z + DZ[side]
			if nx < 0 or nx >= _size.x or nz < 0 or nz >= _size.y:
				continue
			var next := nz * _size.x + nx
			var level := stage - _neighbor_steps[side] * 0.0034
			var depth := level - result.heights[next]
			# Water overtops local banks. A high lake spilling down a slope drains
			# downslope instead of maintaining its lake level above the valley.
			if result.dry[next] != Water.LAND or depth <= 0.0 or depth > max_overbank_depth:
				continue
			if level <= head_levels[next] + 0.0001:
				continue
			head_levels[next] = level
			result.monsoon[next] = Water.FLOOD
			result.monsoon_surface[next] = level
			queue.push(next, -level)
