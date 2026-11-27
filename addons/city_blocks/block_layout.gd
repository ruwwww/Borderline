extends RefCounted


static func subdivide(id: StringName, envelope: Rect2, frontage_along_x: bool, seed: int,
		width_range: Vector2, height_at: Callable, exclusions: Array[Rect2], max_foundation_drop := 1.5) -> Array[Dictionary]:
	assert(envelope.has_area() and width_range.x > 0.0 and width_range.y >= width_range.x)
	var results: Array[Dictionary] = []
	var random := RandomNumberGenerator.new()
	random.seed = seed
	var span := envelope.size.x if frontage_along_x else envelope.size.y
	var depth := envelope.size.y if frontage_along_x else envelope.size.x
	for side in 2:
		var cursor := 0.0
		var index := 0
		while cursor + width_range.x <= span:
			var width := minf(random.randf_range(width_range.x, width_range.y), span - cursor)
			var building_depth := depth * random.randf_range(0.28, 0.44)
			var across := 0.0 if side == 0 else depth - building_depth
			var origin := Vector2(cursor, across) if frontage_along_x else Vector2(across, cursor)
			var dimensions := Vector2(width, building_depth) if frontage_along_x else Vector2(building_depth, width)
			var footprint := Rect2(envelope.position + origin, dimensions)
			var variation := random.randf()
			var lot_id := StringName("%s_%d_%02d" % [id, side, index])
			cursor += width + random.randf_range(1.6, 3.0)
			index += 1
			var blocked := false
			for area in exclusions:
				if footprint.intersects(area):
					blocked = true
					break
			if blocked:
				continue
			var low := INF
			var high := -INF
			for x in 3:
				for y in 3:
					var height: float = height_at.call(footprint.position + footprint.size * Vector2(x, y) * 0.5)
					low = minf(low, height)
					high = maxf(high, height)
			if high - low <= max_foundation_drop:
				results.append({"id": lot_id, "footprint": footprint, "ground_low": low, "ground_high": high,
					"foundation_drop": high - low, "variation": variation})
	return results
