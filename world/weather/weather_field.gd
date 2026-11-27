extends RefCounted

enum Mode { LOCAL, CLEAR, STORM }

const BOUNDS := Rect2(-72.0, -75.0, 270.0, 140.0)
const SIZE := Vector2i(72, 40)
const WIND := Vector2(4.2, -1.6)
const UPDATE_INTERVAL := 0.25

var mode := Mode.LOCAL
var elapsed := 0.0
var surface_texture: ImageTexture
var bounds: Rect2
var _size: Vector2i
var _state := PackedFloat32Array()
var _image: Image
var _remaining := 0.0


func _init(region_bounds := BOUNDS, resolution := SIZE) -> void:
	bounds = region_bounds
	_size = resolution
	_image = Image.create_empty(_size.x, _size.y, false, Image.FORMAT_RGBA8)
	_state.resize(_size.x * _size.y)
	surface_texture = ImageTexture.create_from_image(_image)
	_update_surface(4.0)


func storm_center() -> Vector2:
	return Vector2(120.0 + 16.0 * sin(elapsed * 0.023), 16.0 + 6.0 * sin(elapsed * 0.017))


func rain_at(xz: Vector2) -> float:
	if mode == Mode.CLEAR:
		return 0.0
	if mode == Mode.STORM:
		return 0.91
	var delta := (xz - storm_center()) / Vector2(54.0, 39.0)
	return (1.0 - smoothstep(0.15, 1.0, delta.length())) * 0.96


func wetness_at(xz: Vector2) -> float:
	var pixel := (xz - bounds.position) / bounds.size * Vector2(_size) - Vector2(0.5, 0.5)
	var floor_pixel := pixel.floor()
	var weight := pixel - floor_pixel
	var p := Vector2i(floor_pixel)
	return lerpf(lerpf(_cell(p), _cell(p + Vector2i.RIGHT), weight.x),
		lerpf(_cell(p + Vector2i.DOWN), _cell(p + Vector2i.ONE), weight.x), weight.y)


func tick(delta: float) -> void:
	elapsed += delta
	_remaining += delta
	if _remaining >= UPDATE_INTERVAL:
		_update_surface(_remaining)
		_remaining = 0.0


func _cell(at: Vector2i) -> float:
	var column := clampi(at.x, 0, _size.x - 1)
	var row := clampi(at.y, 0, _size.y - 1)
	return _state[row * _size.x + column]


func _update_surface(delta: float) -> void:
	for y in _size.y:
		for x in _size.x:
			var uv := Vector2(x + 0.5, y + 0.5) / Vector2(_size)
			var rain := rain_at(bounds.position + bounds.size * uv)
			var index := y * _size.x + x
			var rate := 0.28 if rain > _state[index] else 0.027
			_state[index] = lerpf(_state[index], rain, 1.0 - exp(-rate * delta))
			_image.set_pixel(x, y, Color(_state[index], rain, 0, 1))
	surface_texture.update(_image)
