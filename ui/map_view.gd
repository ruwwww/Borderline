extends Control

signal waypoint_requested(position: Vector2)
signal waypoint_cleared

const BACKGROUND := Color("#15232a")
const GRID := Color("#233740")
const COLORS := {
	"district": Color("#243640"),
	"natural": Color("#304239"),
	"water": Color("#385d68"),
	"road": Color("#50656a"),
	"yard": Color("#3c5555"),
	"building": Color("#354950"),
	"checkpoint": Color("#645d45"),
	"room": Color("#2f4b50"),
	"corridor": Color("#38575b"),
	"veranda": Color("#38544a"),
	"door": Color("#ca9c54"),
	"stair": Color("#6e847b"),
	"elevator": Color("#55666e"),
	"wall": Color("#8b9d9a"),
	"fixture": Color("#58706d"),
}
const INK := Color("#e0efe9")
const ACCENT := Color("#ffd482")
const WAYPOINT := Color("#a3e7e3")
const GPS_GLOW := Color(1.0, 0.24, 0.56, 0.34)
const GPS_RIBBON := Color("#ff4d94")
const GPS_CORE := Color("#ff98c4")

var world_bounds := Rect2(-60.0, -66.0, 120.0, 122.0)
var areas: Array[Dictionary] = []:
	set(value):
		areas = value
		_rebuild_area_meshes()
		queue_redraw()
var points: Array[Dictionary] = []
var rooms: Array[Dictionary] = []
var indoor := false
var full_map := false
@export var minimap_scale := 2.3
var rotate_with_heading := false:
	set(value):
		if rotate_with_heading == value:
			return
		rotate_with_heading = value
		snap_orientation()
		queue_redraw()
var rotation_smooth_speed := 10.0
var player_position := Vector2.ZERO
var heading := Vector2.UP
var north_direction := Vector2.UP
var mission_id: StringName = &"dispatch"
var has_waypoint := false
var waypoint := Vector2.ZERO
var gps_route := PackedVector2Array()
var gps_active := false
var gps_destination := Vector2.ZERO
var gps_distance_text := ""
var gps_turn_hint: StringName = &""
var _pan := Vector2.ZERO
var _zoom := 1.0
var _dragging := false
var _drag_total := 0.0
var _areas_mesh: ArrayMesh
var _outlines_mesh: ArrayMesh
var _stair_polygons: Array[PackedVector2Array] = []
var _view_rotation := 0.0
var _has_rotation_sample := false


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP if full_map else Control.MOUSE_FILTER_IGNORE
	resized.connect(queue_redraw)


func _rebuild_area_meshes() -> void:
	_areas_mesh = null
	_outlines_mesh = null
	_stair_polygons.clear()
	if areas.is_empty():
		return

	var fill_verts := PackedVector2Array()
	var fill_colors := PackedColorArray()
	var fill_indices := PackedInt32Array()

	var line_verts := PackedVector2Array()
	var line_colors := PackedColorArray()
	var outline_color := Color("#70838a")

	for shape in areas:
		var polygon: PackedVector2Array = shape.get("polygon", PackedVector2Array())
		if polygon.size() < 3:
			continue
		var kind := str(shape.get("kind", ""))
		var role := str(shape.get("role", ""))
		var fill: Color = COLORS[role] if kind == "room" and COLORS.has(role) else COLORS.get(kind, INK)

		var tris := Geometry2D.triangulate_polygon(polygon)
		if not tris.is_empty():
			var base_idx := fill_verts.size()
			fill_verts.append_array(polygon)
			for _i in range(polygon.size()):
				fill_colors.append(fill)
			for idx in tris:
				fill_indices.append(base_idx + idx)

		if kind == "stair" and polygon.size() >= 4:
			_stair_polygons.append(polygon)

		if kind not in ["district", "natural"]:
			var n := polygon.size()
			for i in range(n):
				line_verts.append(polygon[i])
				line_verts.append(polygon[(i + 1) % n])
				line_colors.append(outline_color)
				line_colors.append(outline_color)

	if not fill_verts.is_empty() and not fill_indices.is_empty():
		var arr := []
		arr.resize(Mesh.ARRAY_MAX)
		arr[Mesh.ARRAY_VERTEX] = fill_verts
		arr[Mesh.ARRAY_COLOR] = fill_colors
		arr[Mesh.ARRAY_INDEX] = fill_indices
		_areas_mesh = ArrayMesh.new()
		_areas_mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)

	if not line_verts.is_empty():
		var larr := []
		larr.resize(Mesh.ARRAY_MAX)
		larr[Mesh.ARRAY_VERTEX] = line_verts
		larr[Mesh.ARRAY_COLOR] = line_colors
		_outlines_mesh = ArrayMesh.new()
		_outlines_mesh.add_surface_from_arrays(Mesh.PRIMITIVE_LINES, larr)


func _draw() -> void:
	draw_rect(Rect2(Vector2.ZERO, size), BACKGROUND)
	_draw_grid()
	var s := _scale()
	var world_to_screen := Transform2D(_view_rotation, Vector2(s, s), 0.0, size * 0.5) * Transform2D(0.0, -_center())
	draw_set_transform_matrix(world_to_screen)
	if _areas_mesh != null:
		draw_mesh(_areas_mesh, null)
	if full_map and not indoor and _outlines_mesh != null and s >= 0.35:
		draw_mesh(_outlines_mesh, null)
	draw_set_transform_matrix(Transform2D.IDENTITY)
	for poly in _stair_polygons:
		var p0 := _to_screen(poly[0])
		var p1 := _to_screen(poly[1])
		var p2 := _to_screen(poly[2])
		var p3 := _to_screen(poly[3])
		for step_i in range(1, 5):
			var t := float(step_i) / 5.0
			draw_line(p0.lerp(p3, t), p1.lerp(p2, t), Color("#c8d6cd"), 1.0, true)
	_draw_gps_route()
	if has_waypoint:
		var target := _marker_position(waypoint)
		draw_arc(target, 9.0, 0.0, TAU, 24, WAYPOINT, 2.0, true)
		draw_circle(target, 3.0, WAYPOINT)
		if full_map:
			_draw_text(target + Vector2(13.0, 4.0), "Waypoint", WAYPOINT)
	var cull_rect := Rect2(-64.0, -64.0, size.x + 128.0, size.y + 128.0)
	for point in points:
		var active: bool = point["id"] == mission_id
		var center := _marker_position(point["position"]) if active else _to_screen(point["position"])
		if not full_map and not active and not cull_rect.has_point(center):
			continue
		var color := ACCENT if active else (WAYPOINT if point.get("kind") == "entrance" else INK)
		var radius := 6.0 if active else 4.0
		draw_colored_polygon(PackedVector2Array([center + Vector2(0, -radius), center + Vector2(radius, 0),
			center + Vector2(0, radius), center + Vector2(-radius, 0)]), color)
	if gps_active and not indoor:
		var blip := _marker_position(gps_destination)
		draw_circle(blip, 7.0 if not full_map else 6.0, Color("#0b151c"))
		draw_circle(blip, 5.4 if not full_map else 4.5, GPS_RIBBON)
		draw_circle(blip, 2.0, Color("#ffdce9"))
	if full_map:
		_draw_point_labels()
		for room in rooms:
			var center := _to_screen(room.rect.get_center())
			var width := ThemeDB.fallback_font.get_string_size(room.label, HORIZONTAL_ALIGNMENT_LEFT, -1, 14).x
			_draw_text(center - Vector2(width * 0.5, 14), room.label, INK)
	var marker := _to_screen(player_position)
	var screen_heading := heading.rotated(_view_rotation)
	if screen_heading.length_squared() < 0.0001:
		screen_heading = Vector2.UP
	else:
		screen_heading = screen_heading.normalized()
	var side := Vector2(-screen_heading.y, screen_heading.x)
	draw_circle(marker, 11, Color("#17252a"))
	draw_colored_polygon(PackedVector2Array([marker + screen_heading * 10.0, marker - screen_heading * 5.0 + side * 6.0,
		marker - screen_heading * 2.0, marker - screen_heading * 5.0 - side * 6.0]), INK)
	_draw_north_compass()
	_draw_gps_hud()


func _gui_input(event: InputEvent) -> void:
	if not full_map:
		return
	if event is InputEventMouseButton:
		if event.button_index == MOUSE_BUTTON_WHEEL_UP or event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			if event.pressed:
				var before := _to_world(event.position)
				_zoom = clampf(_zoom * (1.18 if event.button_index == MOUSE_BUTTON_WHEEL_UP else 1.0 / 1.18), 0.65, 24.0)
				_pan += before - _to_world(event.position)
		elif event.button_index == MOUSE_BUTTON_LEFT:
			if event.pressed:
				_dragging = true
				_drag_total = 0.0
			elif _dragging:
				_dragging = false
				var clicked := _to_world(event.position)
				if not indoor and _drag_total < 5.0 and world_bounds.has_point(clicked):
					waypoint_requested.emit(clicked)
		elif not indoor and event.button_index == MOUSE_BUTTON_RIGHT and event.pressed:
			waypoint_cleared.emit()
		accept_event()
		queue_redraw()
	elif event is InputEventMouseMotion and _dragging:
		_pan -= (event.relative / _scale()).rotated(-_view_rotation)
		_drag_total += event.relative.length()
		accept_event()
		queue_redraw()


func reset_camera() -> void:
	_pan = Vector2.ZERO
	_zoom = 1.0
	_dragging = false
	snap_orientation()
	queue_redraw()


func update_orientation(delta: float, snap := false) -> void:
	var target := _target_rotation()
	if snap or not _has_rotation_sample or not rotate_with_heading:
		_view_rotation = target
		_has_rotation_sample = true
	else:
		var weight := clampf(1.0 - exp(-rotation_smooth_speed * maxf(delta, 0.0)), 0.0, 1.0)
		_view_rotation = lerp_angle(_view_rotation, target, weight)


func snap_orientation() -> void:
	update_orientation(0.0, true)


func get_view_rotation() -> float:
	return _view_rotation


func _target_rotation() -> float:
	if not rotate_with_heading or heading.length_squared() < 0.0001:
		return 0.0
	return wrapf(-PI * 0.5 - heading.angle(), -PI, PI)


func _center() -> Vector2:
	return world_bounds.get_center() + _pan if full_map or indoor else player_position


func _scale() -> float:
	if not full_map and not indoor:
		return maxf(0.05, minimap_scale)
	return maxf(0.005, minf(size.x / world_bounds.size.x, size.y / world_bounds.size.y) * 0.88 * _zoom)


func _to_screen(coordinate: Vector2) -> Vector2:
	var offset := (coordinate - _center()).rotated(_view_rotation)
	return size * 0.5 + offset * _scale()


func _marker_position(coordinate: Vector2) -> Vector2:
	var mapped := _to_screen(coordinate)
	if full_map:
		return mapped
	var half_inset := (size * 0.5 - Vector2(11, 11)).max(Vector2.ONE)
	var offset := mapped - size * 0.5
	var edge_ratio := maxf(absf(offset.x) / half_inset.x, absf(offset.y) / half_inset.y)
	return size * 0.5 + offset / maxf(1.0, edge_ratio)


func _to_world(coordinate: Vector2) -> Vector2:
	return _center() + ((coordinate - size * 0.5) / _scale()).rotated(-_view_rotation)


func _visible_world_bounds() -> Rect2:
	var c0 := _to_world(Vector2.ZERO)
	var rect := Rect2(c0, Vector2.ZERO)
	for corner: Vector2 in [Vector2(size.x, 0.0), size, Vector2(0.0, size.y)]:
		rect = rect.expand(_to_world(corner))
	return rect


func _draw_grid() -> void:
	var vb := _visible_world_bounds()
	var s := _scale()
	var steps := [2, 5, 10, 25, 50, 100, 250, 500, 1000, 2000, 5000]
	var start_idx := 0 if indoor else 2
	var spacing := 5000
	for i in range(start_idx, steps.size()):
		if float(steps[i]) * s >= 56.0:
			spacing = steps[i]
			break
	var max_span := maxf(vb.size.x, vb.size.y)
	while max_span / float(spacing) > 30.0:
		spacing *= 2
	var x := floori(vb.position.x / float(spacing)) * spacing
	var x_end := ceili(vb.end.x)
	while x <= x_end:
		draw_line(_to_screen(Vector2(x, vb.position.y)), _to_screen(Vector2(x, vb.end.y)), GRID)
		x += spacing
	var y := floori(vb.position.y / float(spacing)) * spacing
	var y_end := ceili(vb.end.y)
	while y <= y_end:
		draw_line(_to_screen(Vector2(vb.position.x, y)), _to_screen(Vector2(vb.end.x, y)), GRID)
		y += spacing


func _draw_north_compass() -> void:
	if full_map or size.x < 40.0 or size.y < 40.0:
		return
	var north_screen := north_direction.rotated(_view_rotation)
	if north_screen.length_squared() < 0.0001:
		north_screen = Vector2.UP
	else:
		north_screen = north_screen.normalized()
	var half_inset := (size * 0.5 - Vector2(13.0, 13.0)).max(Vector2.ONE)
	var edge_ratio := maxf(absf(north_screen.x) / half_inset.x, absf(north_screen.y) / half_inset.y)
	var rim_pos := size * 0.5 + north_screen / maxf(0.0001, edge_ratio)
	draw_circle(rim_pos, 9.5, Color("#0b151c"))
	draw_arc(rim_pos, 9.5, 0.0, TAU, 20, ACCENT, 1.5, true)
	var tip := rim_pos + north_screen * 11.5
	var side := Vector2(-north_screen.y, north_screen.x)
	draw_colored_polygon(PackedVector2Array([
		tip,
		rim_pos + north_screen * 6.0 + side * 3.5,
		rim_pos + north_screen * 6.0 - side * 3.5,
	]), ACCENT)
	var font := ThemeDB.fallback_font
	var glyph_size := font.get_string_size("N", HORIZONTAL_ALIGNMENT_LEFT, -1, 11)
	var text_pos := rim_pos + Vector2(-glyph_size.x * 0.5, 4.0)
	draw_string(font, text_pos, "N", HORIZONTAL_ALIGNMENT_LEFT, -1, 11, ACCENT)


func _draw_gps_route() -> void:
	if not gps_active or indoor or gps_route.size() < 2:
		return
	var screen_pts := PackedVector2Array()
	screen_pts.resize(gps_route.size())
	for i in gps_route.size():
		screen_pts[i] = _to_screen(gps_route[i])
	var glow_w := 9.0 if not full_map else 7.5
	var ribbon_w := 4.5 if not full_map else 3.6
	draw_polyline(screen_pts, GPS_GLOW, glow_w, true)
	draw_polyline(screen_pts, GPS_RIBBON, ribbon_w, true)
	draw_polyline(screen_pts, GPS_CORE, 1.4, true)
	var joint_r := ribbon_w * 0.45
	for i in range(1, screen_pts.size() - 1):
		draw_circle(screen_pts[i], joint_r, GPS_RIBBON)


func _draw_gps_hud() -> void:
	if full_map or indoor or not gps_active or gps_distance_text.is_empty():
		return
	var arrow := ""
	match gps_turn_hint:
		&"left": arrow = "↰ "
		&"right": arrow = "↱ "
		&"straight": arrow = "↑ "
		&"arrive": arrow = "● "
	var label := arrow + gps_distance_text
	_draw_text(Vector2(8.0, 19.0), label, Color("#ffffff"))


func _draw_point_labels() -> void:
	var occupied: Array[Rect2] = []
	var visible := Rect2(Vector2.ZERO, size)
	if has_waypoint:
		var center := _to_screen(waypoint)
		occupied.append(Rect2(center - Vector2(10, 11), Vector2(91, 22)))
	for point in points:
		occupied.append(Rect2(_to_screen(point.position) - Vector2(6, 6), Vector2(12, 12)))
	occupied.append(Rect2(_to_screen(player_position) - Vector2(12, 12), Vector2(24, 24)))
	for active in [true, false]:
		for point in points:
			if (point.id == mission_id) != active:
				continue
			var center := _to_screen(point.position)
			if not visible.has_point(center):
				continue
			var width := ThemeDB.fallback_font.get_string_size(point.label, HORIZONTAL_ALIGNMENT_LEFT, -1, 14).x
			var offsets := [Vector2(11, -16), Vector2(11, 4), Vector2(-width - 14, -16), Vector2(-width - 14, 4)]
			if active:
				offsets.append_array([Vector2(-width * 0.5, -34), Vector2(-width * 0.5, 21),
					Vector2(16, -34), Vector2(-width - 18, 21)])
			for offset: Vector2 in offsets:
				var box := Rect2(center + offset, Vector2(width + 4, 17))
				if visible.encloses(box) and not occupied.any(func(area: Rect2) -> bool: return area.intersects(box)):
					_draw_text(box.position + Vector2(2, 13), point.label, ACCENT if active else INK)
					occupied.append(box)
					break


func _draw_text(at: Vector2, label: String, color: Color) -> void:
	draw_string_outline(ThemeDB.fallback_font, at, label, HORIZONTAL_ALIGNMENT_LEFT, -1, 14, 5, BACKGROUND)
	draw_string(ThemeDB.fallback_font, at, label, HORIZONTAL_ALIGNMENT_LEFT, -1, 14, color)
