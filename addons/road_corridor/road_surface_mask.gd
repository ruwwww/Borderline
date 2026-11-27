extends RefCounted

const SIZE := Vector2i(768, 720)
const CHANNELS := 2


static func bake(areas: Array[Dictionary], bounds: Rect2, shoulder_width: float, size := SIZE) -> Image:
	var pixels := PackedByteArray()
	pixels.resize(size.x * size.y * CHANNELS)
	for area in areas:
		var pavement: PackedVector2Array = area.polygon
		for shoulder in Geometry2D.offset_polygon(pavement, shoulder_width, Geometry2D.JOIN_ROUND):
			_fill(pixels, shoulder, bounds, size, 1)
		_fill(pixels, pavement, bounds, size, 0)
	return Image.create_from_data(size.x, size.y, false, Image.FORMAT_RG8, pixels)


static func _fill(pixels: PackedByteArray, outline: PackedVector2Array, bounds: Rect2, size: Vector2i, channel: int) -> void:
	var polygon := PackedVector2Array()
	var low := INF
	var high := -INF
	for point in outline:
		var pixel := (point - bounds.position) / bounds.size * Vector2(size)
		polygon.append(pixel)
		low = minf(low, pixel.y)
		high = maxf(high, pixel.y)
	for row in range(maxi(0, floori(low)), mini(size.y, ceili(high))):
		var y := row + 0.5
		var intersections := PackedFloat32Array()
		var a := polygon[-1]
		for b in polygon:
			if (a.y <= y and y < b.y) or (b.y <= y and y < a.y):
				intersections.append(lerpf(a.x, b.x, (y - a.y) / (b.y - a.y)))
			a = b
		intersections.sort()
		for i in range(0, intersections.size() - 1, 2):
			var start := maxi(0, ceili(intersections[i] - 0.5))
			var end := mini(size.x, ceili(intersections[i + 1] - 0.5))
			for column in range(start, end):
				pixels[(row * size.x + column) * CHANNELS + channel] = 255
