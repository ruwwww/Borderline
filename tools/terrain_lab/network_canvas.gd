extends Control

const Planning = preload("res://addons/regional_planning/settlement_network.gd")
const ROAD := Color("#e5aa67")
const TRUNK := Color("#ffda85")
const FERRY := Color("#72d9ed")
const BRIDGE := Color("#f7eee2")
const INK := Color("#132027")
const CORRIDOR_COLORS := {
	"coastal": Color("#f7c66c"), "inland": Color("#90e1af"),
	"central_cross": Color("#f4a4ee"), "east_link": Color("#f4a4ee"),
	"southern_link": Color("#d0d2bb"), "harbor_branch": FERRY,
}

signal inspected(description: String)
signal waypoint_requested(xz_m: Vector2)

var terrain_texture: Texture2D
var plan: Planning.Plan
var bounds_m: Rect2
var scale_km := 20
var allow_waypoint_jump := false
var show_position_marker := false
var position_marker_m: Vector2
var _zoom := 1.0
var _pan := Vector2.ZERO
var _selected := ""

func _ready() -> void:
	clip_contents = true

func update_map(texture: Texture2D, new_plan: Planning.Plan, bounds: Rect2) -> void:
	terrain_texture = texture
	plan = new_plan
	bounds_m = bounds
	queue_redraw()

func reset_inspection() -> void:
	_selected = ""
	_zoom = 1.0
	_pan = Vector2.ZERO
	inspected.emit("")
	queue_redraw()

func _map_rect() -> Rect2:
	var available := (size - Vector2(16, 16)).max(Vector2.ONE)
	var scale_factor := minf(available.x / bounds_m.size.x, available.y / bounds_m.size.y) * _zoom
	var map_size := bounds_m.size * scale_factor
	return Rect2((size - map_size) * 0.5 + _pan, map_size)

func _project(at: Vector2, rect: Rect2) -> Vector2:
	return rect.position + (at - bounds_m.position) / bounds_m.size * rect.size

func _draw() -> void:
	if terrain_texture == null or plan == null:
		return
	var rect := _map_rect()
	draw_texture_rect(terrain_texture, rect, false, Color(0.56, 0.66, 0.64))
	draw_rect(rect, Color("#526873"), false)
	for link in plan.links:
		var route := _project_path(link.path, rect)
		draw_polyline(route, INK, 3.8, true)
	for link in plan.links:
		var route := _project_path(link.path, rect)
		var major: bool = link.class == "trunk" or link.class == "port_access" or CORRIDOR_COLORS.has(link.class)
		var color: Color = CORRIDOR_COLORS.get(link.class, FERRY if link.class == "ferry" else (TRUNK if major else ROAD))
		var width := 2.5 if major else 1.65
		var active: bool = link.id == _selected
		draw_polyline(route, Color.WHITE if active else color, 4.0 if active else width, true)
	for crossing in plan.crossings:
		var center := _project(crossing, rect)
		draw_rect(Rect2(center - Vector2(2.0, 2.0), Vector2(4.0, 4.0)), BRIDGE)
	var font := ThemeDB.fallback_font
	var city_labels := PackedVector2Array()
	for site in plan.sites:
		var position := _project(site.position, rect)
		var active: bool = site.id == _selected
		var major: bool = site.role <= Planning.Role.HUB
		var gateway_side := str(site.get("gateway", ""))
		var gateway := not gateway_side.is_empty()
		var maritime: bool = site.role == Planning.Role.COAST_DOCK or site.role == Planning.Role.ISLAND
		var radius := 5.5 if major else (4.0 if site.role == Planning.Role.TOWN or maritime else 2.8)
		var color := FERRY if maritime else (TRUNK if major else Color("#e7eada"))
		if plan.disconnected.has(site.id):
			color = Color("#ff8888")
		if gateway:
			color = Color.WHITE
			draw_rect(Rect2(position - Vector2(5, 5), Vector2(10, 10)), INK)
			draw_rect(Rect2(position - Vector2(3, 3), Vector2(6, 6)), color)
		else:
			draw_circle(position, radius + 1.5, INK, true, -1.0, true)
			draw_circle(position, radius + (2.0 if active else 0.0), color, true, -1.0, true)
		if major or gateway or active or site.get("show_label", false) or (site.role == Planning.Role.TOWN and _zoom >= 1.7):
			var label_at := position + Vector2(radius + 4.0, -5.0)
			var label_width := font.get_string_size(site.name, HORIZONTAL_ALIGNMENT_LEFT, -1, 13).x
			if site.get("label_left", false) or position.x + label_width + 18.0 > minf(size.x, rect.end.x):
				label_at.x = position.x - radius - label_width - 5.0
			if gateway_side == "north":
				label_at.y = position.y + 16.0
			elif gateway_side == "south":
				label_at.y = position.y - 9.0
			label_at.y = clampf(label_at.y, 15.0, maxf(15.0, size.y - 7.0))
			var overlaps := false
			for used in city_labels:
				if absf(label_at.y - used.y) < 16.0 and absf(label_at.x - used.x) < 82.0:
					overlaps = true
			if active or gateway or not overlaps:
				city_labels.append(label_at)
				draw_string_outline(font, label_at, site.name, HORIZONTAL_ALIGNMENT_LEFT, -1, 13, 4, INK)
				draw_string(font, label_at, site.name, HORIZONTAL_ALIGNMENT_LEFT, -1, 13, color)
	var bar_start := Vector2(16.0, size.y - 17.0)
	var bar_end := bar_start + Vector2(scale_km * 1000.0 / bounds_m.size.x * rect.size.x, 0.0)
	draw_line(bar_start, bar_end, INK, 5.0)
	draw_line(bar_start, bar_end, Color.WHITE, 2.0)
	var scale_text := "%d km" % scale_km
	draw_string_outline(font, bar_start - Vector2(0.0, 5.0), scale_text, HORIZONTAL_ALIGNMENT_LEFT, -1, 13, 4, INK)
	draw_string(font, bar_start - Vector2(0.0, 5.0), scale_text, HORIZONTAL_ALIGNMENT_LEFT, -1, 13, Color.WHITE)
	if show_position_marker:
		var marker := _project(position_marker_m, rect)
		draw_circle(marker, 8.5, INK, true, -1.0, true)
		draw_circle(marker, 5.5, Color("#ffef92"), true, -1.0, true)

func _project_path(path: PackedVector2Array, rect: Rect2) -> PackedVector2Array:
	var points := PackedVector2Array()
	points.resize(path.size())
	for index in path.size():
		points[index] = _project(path[index], rect)
	return points

func _gui_input(event: InputEvent) -> void:
	if plan == null:
		return
	if event is InputEventMouseMotion and (event.button_mask & MOUSE_BUTTON_MASK_RIGHT) != 0:
		_pan += event.relative
		queue_redraw()
		accept_event()
	elif event is InputEventMouseButton and event.pressed:
		if event.button_index == MOUSE_BUTTON_LEFT:
			var rect := _map_rect()
			if allow_waypoint_jump and event.shift_pressed and rect.has_point(event.position):
				waypoint_requested.emit(bounds_m.position + (event.position - rect.position) / rect.size * bounds_m.size)
			else:
				_inspect(event.position)
		elif event.button_index == MOUSE_BUTTON_WHEEL_UP or event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			var previous := _zoom
			_zoom = clampf(_zoom * (1.2 if event.button_index == MOUSE_BUTTON_WHEEL_UP else 1.0 / 1.2), 1.0, 6.0)
			var offset: Vector2 = event.position - size * 0.5
			_pan = offset - (offset - _pan) * _zoom / previous
			if is_equal_approx(_zoom, 1.0):
				_pan = Vector2.ZERO
			queue_redraw()
		else:
			return
		accept_event()

func _inspect(at: Vector2) -> void:
	var rect := _map_rect()
	var best := {}
	var distance := 11.0
	for site in plan.sites:
		var proximity := _project(site.position, rect).distance_to(at)
		if proximity < distance:
			best = site
			distance = proximity
	if not best.is_empty():
		_selected = best.id
		var risk := "  ·  Check flood exposure" if best.get("flood_exposure", false) else ""
		var disconnected := "  ·  No connection found" if plan.disconnected.has(best.id) else ""
		var grade := "  ·  %.1f%% local grade" % best.local_grade_percent if best.has("local_grade_percent") else ""
		inspected.emit("%s  ·  %.0f m elevation%s  ·  X %.1f / Z %.1f km%s%s" % [
			best.name, best.elevation_m, grade, best.position.x / 1000.0, best.position.y / 1000.0, risk, disconnected,
		])
		queue_redraw()
		return
	for link in plan.links:
		var path := _project_path(link.path, rect)
		for index in range(1, path.size()):
			var proximity := Geometry2D.get_closest_point_to_segment(at, path[index - 1], path[index]).distance_to(at)
			if proximity < distance and proximity <= 6.0:
				distance = proximity
				best = link
	_selected = best.get("id", "")
	if best.is_empty():
		inspected.emit("")
	else:
		inspected.emit("%s  ·  %.1f km  ·  %s ↔ %s" % [
			str(best.class).capitalize(), best.length_km, _site_name(best.from_id), _site_name(best.to_id),
		])
	queue_redraw()

func _site_name(id: String) -> String:
	for site in plan.sites:
		if site.id == id:
			return site.name
	return id
