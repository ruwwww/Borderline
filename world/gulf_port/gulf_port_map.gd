extends CanvasLayer

## Seamless 320x256 km (81,920 km^2) Region Map (1x..180x LOD zoom into every city),
## Camera-Direction Heading-Up Minimap (City + Regional), and World-Space GPS/Teleport.

signal teleport_requested(world_xz: Vector2, altitude_m: float)

const MapView = preload("res://ui/map_view.gd")
const NavGraph = preload("res://addons/gps_navigation/nav_graph.gd")
const GpsRouter = preload("res://addons/gps_navigation/gps_router.gd")

const GULF_PORT_ORIGIN := Vector2(-56000.0, 28000.0)
const GULF_PORT_LOCAL_BOUNDS := Rect2(-8500.0, -4000.0, 12000.0, 12500.0)
const GULF_PORT_WORLD_BOUNDS := Rect2(-64500.0, 24000.0, 12000.0, 12500.0)
const DEFAULT_REGION_BOUNDS := Rect2(-160000.0, -128000.0, 320000.0, 256000.0)
const MINIMAP_SMOOTH_SPEED := 30.0

const TELEPORT_DESTINATIONS := [
	{"label": "Gulf Port Core", "xz_m": Vector2(-56000.0, 28000.0), "fly_alt_m": 220.0},
	{"label": "Gulf Harbor", "xz_m": Vector2(-62000.0, 28000.0), "fly_alt_m": 220.0},
	{"label": "Port Junction", "xz_m": Vector2(-46000.0, 28000.0), "fly_alt_m": 320.0},
	{"label": "Coastal Market", "xz_m": Vector2(-54000.0, -42000.0), "fly_alt_m": 450.0},
	{"label": "Central Market", "xz_m": Vector2(10000.0, -6000.0), "fly_alt_m": 450.0},
	{"label": "River Hub", "xz_m": Vector2(64000.0, 64000.0), "fly_alt_m": 520.0},
	{"label": "Inland Hub", "xz_m": Vector2(-18000.0, -104000.0), "fly_alt_m": 550.0},
	{"label": "East Market", "xz_m": Vector2(116000.0, -16000.0), "fly_alt_m": 600.0},
]

const HIGHWAY_COLORS := {
	"coastal": Color("#f7c66c"),
	"inland": Color("#90e1af"),
	"central_cross": Color("#f4a4ee"),
	"east_link": Color("#f4a4ee"),
	"southern_link": Color("#d0d2bb"),
	"harbor_branch": Color("#72d9ed"),
}
const ROAD_FALLBACK_COLOR := Color("#cfa16b")
const ARTERIAL_COLOR := Color("#f0be64")
const COLLECTOR_COLOR := Color("#d4dde0")
const LOCAL_STREET_COLOR := Color("#8ba2ae")
const BUILDING_FILL := Color("#354950")
const BUILDING_OUTLINE := Color("#627880")
const GPS_GLOW := Color(1.0, 0.24, 0.56, 0.34)
const GPS_RIBBON := Color("#ff4d94")
const GPS_CORE := Color("#ff98c4")
const INK := Color("#0e181e")


class RegionCanvas extends Control:
	signal waypoint_world_requested(world_xz: Vector2)
	signal waypoint_world_cleared
	signal teleport_world_requested(world_xz: Vector2)

	var terrain_texture: Texture2D
	var region_bounds := DEFAULT_REGION_BOUNDS
	var district_bounds_world := GULF_PORT_WORLD_BOUNDS
	var polylines: Array[Dictionary] = []
	var sites: Array[Dictionary] = []
	var city_networks: Array[Dictionary] = []
	var gulf_port_buildings: Array[Dictionary] = []

	var player_world_xz := GULF_PORT_ORIGIN
	var player_heading := Vector2.UP
	var has_waypoint := false
	var waypoint_world := Vector2.ZERO
	var gps_active := false
	var gps_route := PackedVector2Array()
	var gps_destination := Vector2.ZERO

	var _zoom := 1.0
	var _pan := Vector2.ZERO
	var _dragging := false
	var _drag_total := 0.0
	var _hover_world := GULF_PORT_ORIGIN
	var _hover_inside := false

	func _ready() -> void:
		clip_contents = true
		mouse_filter = Control.MOUSE_FILTER_STOP
		resized.connect(queue_redraw)

	func reset_camera() -> void:
		_zoom = 1.0
		_pan = Vector2.ZERO
		_dragging = false
		queue_redraw()

	func focus_world(world_xz: Vector2, zoom_val: float) -> void:
		_zoom = clampf(zoom_val, 1.0, 180.0)
		_pan = world_xz - region_bounds.get_center()
		_dragging = false
		queue_redraw()

	func _base_scale() -> float:
		var avail := (size - Vector2(36.0, 36.0)).max(Vector2(64.0, 64.0))
		return minf(avail.x / maxf(1.0, region_bounds.size.x), avail.y / maxf(1.0, region_bounds.size.y))

	func _scale() -> float:
		return _base_scale() * _zoom

	func _center() -> Vector2:
		return region_bounds.get_center() + _pan

	func _to_screen(world_xz: Vector2) -> Vector2:
		return size * 0.5 + (world_xz - _center()) * _scale()

	func _to_world(screen_pt: Vector2) -> Vector2:
		return _center() + (screen_pt - size * 0.5) / maxf(1e-6, _scale())

	func _visible_world_rect() -> Rect2:
		var tl := _to_world(Vector2.ZERO)
		var br := _to_world(size)
		return Rect2(tl.min(br), (br - tl).abs()).grow(120.0)

	func _gui_input(event: InputEvent) -> void:
		if event is InputEventMouseMotion:
			_hover_world = _to_world(event.position)
			_hover_inside = region_bounds.has_point(_hover_world)
			if _dragging:
				_pan -= event.relative / maxf(1e-6, _scale())
				_drag_total += event.relative.length()
			queue_redraw()
			accept_event()
		elif event is InputEventMouseButton:
			if event.button_index == MOUSE_BUTTON_WHEEL_UP or event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
				if event.pressed:
					var before := _to_world(event.position)
					_zoom = clampf(_zoom * (1.24 if event.button_index == MOUSE_BUTTON_WHEEL_UP else 1.0 / 1.24), 1.0, 180.0)
					_pan += before - _to_world(event.position)
					if is_equal_approx(_zoom, 1.0):
						_pan = Vector2.ZERO
					queue_redraw()
			elif event.button_index == MOUSE_BUTTON_LEFT:
				if event.pressed:
					if event.double_click:
						_dragging = false
						var dbl_clicked := _to_world(event.position)
						if region_bounds.has_point(dbl_clicked):
							teleport_world_requested.emit(dbl_clicked)
					else:
						_dragging = true
						_drag_total = 0.0
				elif _dragging:
					_dragging = false
					var clicked := _to_world(event.position)
					if _drag_total < 5.0 and region_bounds.has_point(clicked):
						if event.shift_pressed:
							teleport_world_requested.emit(clicked)
						else:
							waypoint_world_requested.emit(clicked)
			elif event.button_index == MOUSE_BUTTON_RIGHT and event.pressed:
				waypoint_world_cleared.emit()
			elif event.button_index == MOUSE_BUTTON_MIDDLE:
				if event.pressed:
					_dragging = true
					_drag_total = 10.0
				else:
					_dragging = false
			accept_event()

	func _draw() -> void:
		draw_rect(Rect2(Vector2.ZERO, size), Color("#0d171d"), true)
		var sc := _scale()
		var view_world := _visible_world_rect()
		var tl := _to_screen(region_bounds.position)
		var br := _to_screen(region_bounds.end)
		var map_rect := Rect2(tl, br - tl)
		if terrain_texture != null:
			draw_texture_rect(terrain_texture, map_rect, false, Color(0.66, 0.73, 0.72))
		draw_rect(map_rect, Color("#4a6470"), false, 1.5)

		_draw_grid(sc)

		# LOD >= 1.0x: Urban city footprint tints
		for city in city_networks:
			var cb: Rect2 = city.get("bounds", Rect2())
			if not cb.has_area() or not view_world.intersects(cb):
				continue
			var ctl := _to_screen(cb.position)
			var cbr := _to_screen(cb.end)
			var crect := Rect2(ctl, cbr - ctl)
			if crect.size.x >= 2.0 and crect.size.y >= 2.0:
				draw_rect(crect, Color(0.24, 0.42, 0.46, 0.22), true)
				if _zoom >= 2.0 and _zoom < 18.0:
					draw_rect(crect, Color(0.45, 0.72, 0.75, 0.40), false, 1.0)

		# LOD >= 18.0x: Gulf Port building footprints
		if _zoom >= 18.0 and view_world.intersects(district_bounds_world):
			for b_item in gulf_port_buildings:
				var bb: Rect2 = b_item.get("bounds", Rect2())
				if not view_world.intersects(bb):
					continue
				var bpts: PackedVector2Array = b_item.get("poly", PackedVector2Array())
				if bpts.size() < 3:
					continue
				var bs := PackedVector2Array()
				bs.resize(bpts.size())
				for i in bpts.size():
					bs[i] = _to_screen(bpts[i])
				draw_colored_polygon(bs, BUILDING_FILL)
				if _zoom >= 36.0:
					var closed := PackedVector2Array(bs)
					closed.append(bs[0])
					draw_polyline(closed, BUILDING_OUTLINE, 1.0, true)

		# LOD >= 3.5x: City arterial & collector streets; LOD >= 8.0x: local streets
		if _zoom >= 3.5:
			var w_local := clampf(6.5 * sc, 0.9, 3.6)
			var w_col := clampf(8.5 * sc, 1.1, 4.8)
			var w_art := clampf(11.0 * sc, 1.4, 6.8)
			for city in city_networks:
				var cb: Rect2 = city.get("bounds", Rect2())
				if not view_world.intersects(cb):
					continue
				if _zoom >= 8.0:
					_draw_street_bucket(city.get("locals", []), LOCAL_STREET_COLOR, w_local, view_world)
				_draw_street_bucket(city.get("collectors", []), COLLECTOR_COLOR, w_col, view_world)
				_draw_street_bucket(city.get("arterials", []), ARTERIAL_COLOR, w_art, view_world)

		# LOD >= 1.0x: Highways & settlement links
		for poly in polylines:
			var pb: Rect2 = poly.get("bounds", Rect2())
			if pb.has_area() and not view_world.intersects(pb):
				continue
			var pts: PackedVector2Array = poly.get("points", PackedVector2Array())
			if pts.size() < 2:
				continue
			var spts := PackedVector2Array()
			spts.resize(pts.size())
			for i in pts.size():
				spts[i] = _to_screen(pts[i])
			var is_bb := bool(poly.get("is_backbone", false))
			var road_cls := str(poly.get("road_class", ""))
			var w := (2.6 if is_bb else 1.5) * clampf(sqrt(_zoom) * 0.70, 0.9, 4.2)
			draw_polyline(spts, INK, w + 1.8, true)
			var col: Color = HIGHWAY_COLORS.get(road_cls, ROAD_FALLBACK_COLOR)
			draw_polyline(spts, col, w, true)

		# Gulf Port 12 x 12.5 km district outline
		var d_tl := _to_screen(district_bounds_world.position)
		var d_br := _to_screen(district_bounds_world.end)
		var d_rect := Rect2(d_tl, d_br - d_tl)
		if _zoom < 18.0:
			draw_rect(d_rect, Color(0.42, 0.88, 0.78, 0.12), true)
			draw_rect(d_rect, Color("#6ce0c7"), false, 1.8)

		var font := ThemeDB.fallback_font
		if _zoom < 10.0:
			var gp_tag := "Gulf Port (12×12.5 km)"
			draw_string_outline(font, d_tl + Vector2(0.0, -6.0), gp_tag, HORIZONTAL_ALIGNMENT_LEFT, -1, 12, 3, INK)
			draw_string(font, d_tl + Vector2(0.0, -6.0), gp_tag, HORIZONTAL_ALIGNMENT_LEFT, -1, 12, Color("#6ce0c7"))

		# Magenta GPS route
		var used_boxes: Array[Rect2] = []
		if gps_active and gps_route.size() >= 2:
			var rpts := PackedVector2Array()
			rpts.resize(gps_route.size())
			for i in gps_route.size():
				rpts[i] = _to_screen(gps_route[i])
			draw_polyline(rpts, GPS_GLOW, 8.0, true)
			draw_polyline(rpts, GPS_RIBBON, 3.8, true)
			draw_polyline(rpts, GPS_CORE, 1.5, true)
			var dst_s := _to_screen(gps_destination)
			draw_circle(dst_s, 7.0, INK)
			draw_circle(dst_s, 5.0, GPS_RIBBON)
			draw_circle(dst_s, 2.0, Color("#ffdce9"))

		if has_waypoint:
			var wp_s := _to_screen(waypoint_world)
			draw_arc(wp_s, 9.5, 0.0, TAU, 24, Color("#a3e7e3"), 2.0, true)
			draw_circle(wp_s, 3.2, Color("#a3e7e3"))
			var wp_lbl := "GPS Pin"
			var wp_w := font.get_string_size(wp_lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 11).x
			var wp_pos := wp_s + Vector2(-wp_w * 0.5, -14.0)
			used_boxes.append(Rect2(wp_pos.x - 3.0, wp_pos.y - 11.0, wp_w + 6.0, 15.0))
			draw_string_outline(font, wp_pos, wp_lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, 4, INK)
			draw_string(font, wp_pos, wp_lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, Color("#a3e7e3"))

		# Settlements & backbone nodes with non-overlapping labels
		var view_rect := Rect2(Vector2.ZERO, size)
		if _zoom < 24.0:
			for pass_major in [true, false]:
				for site in sites:
					var is_major := bool(site.get("major", false))
					if is_major != pass_major:
						continue
					var pos: Vector2 = site.get("pos", Vector2.ZERO)
					var sp := _to_screen(pos)
					if not view_rect.grow(30.0).has_point(sp):
						continue
					var sid := str(site.get("id", ""))
					var is_gateway := bool(site.get("gateway", false))
					var r := 5.0 if is_major else 3.2
					var col: Color = site.get("color", Color("#ffe082") if is_major else Color("#e5ebdf"))
					if is_gateway:
						draw_rect(Rect2(sp - Vector2(5.0, 5.0), Vector2(10.0, 10.0)), INK)
						draw_rect(Rect2(sp - Vector2(3.0, 3.0), Vector2(6.0, 6.0)), Color.WHITE)
					elif _zoom < 8.0:
						draw_circle(sp, r + 1.5, INK, true, -1.0, true)
						draw_circle(sp, r, col, true, -1.0, true)

					if sid == "port_104_156" and _zoom < 12.0:
						continue
					if is_major or is_gateway or _zoom >= 2.2:
						var label := str(site.get("label", ""))
						if label.is_empty():
							continue
						var tw := font.get_string_size(label, HORIZONTAL_ALIGNMENT_LEFT, -1, 12).x
						var lpos := sp + Vector2(r + 5.0, 4.0)
						if sid == "gulf_harbor" or sp.x + r + tw + 14.0 > size.x:
							lpos.x = sp.x - r - tw - 6.0
						var box := Rect2(lpos.x - 2.0, lpos.y - 12.0, tw + 6.0, 16.0)
						var overlaps := false
						for b in used_boxes:
							if b.intersects(box):
								overlaps = true
								break
						if overlaps and sid == "river_hub":
							lpos = sp + Vector2(r + 5.0, 16.0)
							box = Rect2(lpos.x - 2.0, lpos.y - 12.0, tw + 6.0, 16.0)
							overlaps = false
							for b in used_boxes:
								if b.intersects(box):
									overlaps = true
									break
						if not overlaps:
							used_boxes.append(box)
							draw_string_outline(font, lpos, label, HORIZONTAL_ALIGNMENT_LEFT, -1, 12, 4, INK)
							draw_string(font, lpos, label, HORIZONTAL_ALIGNMENT_LEFT, -1, 12, col)

		# Player chevron
		var p_s := _to_screen(player_world_xz)
		var hdir := player_heading.normalized() if player_heading.length_squared() > 0.0001 else Vector2.UP
		var side := Vector2(-hdir.y, hdir.x)
		draw_circle(p_s, 10.5, INK)
		draw_colored_polygon(PackedVector2Array([
			p_s + hdir * 9.5,
			p_s - hdir * 5.0 + side * 6.0,
			p_s - hdir * 2.0,
			p_s - hdir * 5.0 - side * 6.0,
		]), Color("#ffffff"))

		_draw_hud_overlays(sc, font)

	func _draw_street_bucket(seg_list: Array, color: Color, width_px: float, view_world: Rect2) -> void:
		for seg_var in seg_list:
			var seg := seg_var as Dictionary
			var sb: Rect2 = seg.get("bounds", Rect2())
			if sb.has_area() and not view_world.intersects(sb):
				continue
			var pts: PackedVector2Array = seg.get("points", PackedVector2Array())
			if pts.size() < 2:
				continue
			var spts := PackedVector2Array()
			spts.resize(pts.size())
			for i in pts.size():
				spts[i] = _to_screen(pts[i])
			draw_polyline(spts, INK, width_px + 1.2, true)
			draw_polyline(spts, color, width_px, true)

	func _draw_grid(sc: float) -> void:
		var steps: Array[float] = [50.0, 100.0, 250.0, 500.0, 1000.0, 2000.0, 5000.0, 10000.0, 20000.0, 40000.0, 80000.0]
		var step := 80000.0
		for candidate: float in steps:
			if candidate * sc >= 64.0:
				step = candidate
				break
		var tl := _to_world(Vector2.ZERO).max(region_bounds.position)
		var br := _to_world(size).min(region_bounds.end)
		var grid_col := Color(1.0, 1.0, 1.0, 0.08)
		var x := floorf(tl.x / step) * step
		var count := 0
		while x <= br.x and count < 32:
			var sx := _to_screen(Vector2(x, 0.0)).x
			draw_line(Vector2(sx, maxf(0.0, _to_screen(region_bounds.position).y)), Vector2(sx, minf(size.y, _to_screen(region_bounds.end).y)), grid_col, 1.0)
			x += step
			count += 1
		var z := floorf(tl.y / step) * step
		count = 0
		while z <= br.y and count < 32:
			var sz := _to_screen(Vector2(0.0, z)).y
			draw_line(Vector2(maxf(0.0, _to_screen(region_bounds.position).x), sz), Vector2(minf(size.x, _to_screen(region_bounds.end).x), sz), grid_col, 1.0)
			z += step
			count += 1

	func _draw_hud_overlays(sc: float, font: Font) -> void:
		var north_box := Rect2(14.0, 14.0, 108.0, 28.0)
		draw_rect(north_box, Color(0.05, 0.09, 0.12, 0.85), true)
		draw_rect(north_box, Color(0.24, 0.36, 0.42, 0.85), false, 1.0)
		draw_string(font, Vector2(24.0, 32.0), "↑ N · 320×256 km", HORIZONTAL_ALIGNMENT_LEFT, -1, 11, Color("#e0efe9"))

		var scale_choices: Array[float] = [50.0, 100.0, 250.0, 500.0, 1000.0, 2000.0, 5000.0, 10000.0, 20000.0, 40000.0, 80000.0]
		var chosen := 40000.0
		for c: float in scale_choices:
			var px := c * sc
			if px >= 75.0 and px <= 185.0:
				chosen = c
				break
			if px < 75.0:
				chosen = c
		var bar_px := clampf(chosen * sc, 45.0, 210.0)
		var sb := Rect2(14.0, size.y - 50.0, bar_px + 26.0, 36.0)
		draw_rect(sb, Color(0.05, 0.09, 0.12, 0.85), true)
		draw_rect(sb, Color(0.24, 0.36, 0.42, 0.85), false, 1.0)
		var b0 := Vector2(26.0, size.y - 23.0)
		var b1 := b0 + Vector2(bar_px, 0.0)
		draw_line(b0, b1, Color.WHITE, 2.2)
		draw_line(b0 + Vector2(0.0, -4.0), b0 + Vector2(0.0, 4.0), Color.WHITE, 2.0)
		draw_line(b1 + Vector2(0.0, -4.0), b1 + Vector2(0.0, 4.0), Color.WHITE, 2.0)
		var slbl := "%.0f m" % chosen if chosen < 1000.0 else "%.0f km" % (chosen / 1000.0)
		draw_string(font, b0 + Vector2(0.0, -8.0), slbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, Color.WHITE)

		var readout_pt := _hover_world if _hover_inside else player_world_xz
		var rtxt := "X %.2f km · Z %.2f km · Zoom %.1fx" % [readout_pt.x / 1000.0, readout_pt.y / 1000.0, _zoom]
		var rw := font.get_string_size(rtxt, HORIZONTAL_ALIGNMENT_LEFT, -1, 11).x + 22.0
		var rbox := Rect2(size.x - rw - 14.0, size.y - 40.0, rw, 26.0)
		draw_rect(rbox, Color(0.05, 0.09, 0.12, 0.85), true)
		draw_rect(rbox, Color(0.24, 0.36, 0.42, 0.85), false, 1.0)
		draw_string(font, Vector2(rbox.position.x + 11.0, rbox.position.y + 17.0), rtxt, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, Color("#cfe0e5"))


class RegionalMinimap extends Control:
	var terrain_texture: Texture2D
	var region_bounds := DEFAULT_REGION_BOUNDS
	var polylines: Array[Dictionary] = []
	var sites: Array[Dictionary] = []
	var city_networks: Array[Dictionary] = []

	var player_world_xz := Vector2.ZERO
	var heading := Vector2.UP
	var rotate_with_heading := true:
		set(value):
			rotate_with_heading = value
			snap_orientation()
			queue_redraw()
	var minimap_scale := 0.30
	var has_waypoint := false
	var waypoint_world := Vector2.ZERO
	var gps_active := false
	var gps_route := PackedVector2Array()
	var gps_destination := Vector2.ZERO
	var gps_distance_text := ""
	var gps_turn_hint: StringName = &""

	var _view_rotation := 0.0
	var _has_rotation_sample := false

	func _ready() -> void:
		mouse_filter = Control.MOUSE_FILTER_IGNORE
		clip_contents = true
		resized.connect(queue_redraw)

	func update_orientation(delta: float, snap := false) -> void:
		var target := _target_rotation()
		if snap or not _has_rotation_sample or not rotate_with_heading:
			_view_rotation = target
			_has_rotation_sample = true
		else:
			var weight := clampf(1.0 - exp(-MINIMAP_SMOOTH_SPEED * maxf(delta, 0.0)), 0.0, 1.0)
			_view_rotation = lerp_angle(_view_rotation, target, weight)

	func snap_orientation() -> void:
		update_orientation(0.0, true)

	func get_view_rotation() -> float:
		return _view_rotation

	func _target_rotation() -> float:
		if not rotate_with_heading or heading.length_squared() < 0.0001:
			return 0.0
		return wrapf(-PI * 0.5 - heading.angle(), -PI, PI)

	func _scale() -> float:
		return maxf(0.05, minimap_scale)

	func _to_screen(world_xz: Vector2) -> Vector2:
		var offset := (world_xz - player_world_xz).rotated(_view_rotation)
		return size * 0.5 + offset * _scale()

	func _marker_position(world_xz: Vector2) -> Vector2:
		var mapped := _to_screen(world_xz)
		var half_inset := (size * 0.5 - Vector2(11.0, 11.0)).max(Vector2.ONE)
		var offset := mapped - size * 0.5
		var edge_ratio := maxf(absf(offset.x) / half_inset.x, absf(offset.y) / half_inset.y)
		return size * 0.5 + offset / maxf(1.0, edge_ratio)

	func _draw() -> void:
		draw_rect(Rect2(Vector2.ZERO, size), Color("#15232a"), true)
		var sc := _scale()
		var half_diag := size.length() * 0.5 / sc + 60.0
		var cull_rect := Rect2(player_world_xz - Vector2(half_diag, half_diag), Vector2(half_diag * 2.0, half_diag * 2.0))

		# Rotated regional terrain backdrop
		if terrain_texture != null:
			var xform := Transform2D(0.0, size * 0.5) * Transform2D(_view_rotation, Vector2(sc, sc), 0.0, Vector2.ZERO) * Transform2D(0.0, -player_world_xz)
			draw_set_transform_matrix(xform)
			draw_texture_rect(terrain_texture, region_bounds, false, Color(0.55, 0.65, 0.64, 0.92))
			draw_set_transform_matrix(Transform2D.IDENTITY)

		# Subtle world grid aligned with rotated camera
		var grid_step := 500.0 if sc < 0.22 else 200.0
		var gx0 := floorf(cull_rect.position.x / grid_step) * grid_step
		var gz0 := floorf(cull_rect.position.y / grid_step) * grid_step
		var g_col := Color(1.0, 1.0, 1.0, 0.07)
		var gx := gx0
		while gx <= cull_rect.end.x:
			draw_line(_to_screen(Vector2(gx, cull_rect.position.y)), _to_screen(Vector2(gx, cull_rect.end.y)), g_col, 1.0)
			gx += grid_step
		var gz := gz0
		while gz <= cull_rect.end.y:
			draw_line(_to_screen(Vector2(cull_rect.position.x, gz)), _to_screen(Vector2(cull_rect.end.x, gz)), g_col, 1.0)
			gz += grid_step

		# Local city streets for any regional city intersecting minimap cull_rect
		var w_local := clampf(6.5 * sc, 1.2, 4.0)
		var w_col := clampf(8.5 * sc, 1.6, 5.2)
		var w_art := clampf(11.0 * sc, 2.2, 6.8)
		for city in city_networks:
			var cb: Rect2 = city.get("bounds", Rect2())
			if not cb.intersects(cull_rect):
				continue
			_draw_city_streets(city.get("locals", []), LOCAL_STREET_COLOR, w_local, cull_rect)
			_draw_city_streets(city.get("collectors", []), COLLECTOR_COLOR, w_col, cull_rect)
			_draw_city_streets(city.get("arterials", []), ARTERIAL_COLOR, w_art, cull_rect)

		# Nearby highways & settlement links
		var road_w := clampf(14.0 * sc, 3.0, 8.0)
		for poly in polylines:
			var bounds: Rect2 = poly.get("bounds", Rect2())
			if not cull_rect.intersects(bounds):
				continue
			var pts: PackedVector2Array = poly.get("points", PackedVector2Array())
			if pts.size() < 2:
				continue
			var spts := PackedVector2Array()
			spts.resize(pts.size())
			for i in pts.size():
				spts[i] = _to_screen(pts[i])
			var is_bb := bool(poly.get("is_backbone", false))
			var col: Color = HIGHWAY_COLORS.get(str(poly.get("road_class", "")), ROAD_FALLBACK_COLOR)
			draw_polyline(spts, Color("#152026"), road_w + 2.5, true)
			draw_polyline(spts, col if is_bb else Color("#95a6ab"), road_w, true)

		# Nearby settlements
		for site in sites:
			var pos: Vector2 = site.get("pos", Vector2.ZERO)
			if not cull_rect.has_point(pos):
				continue
			var sp := _to_screen(pos)
			draw_circle(sp, 5.0, INK)
			draw_circle(sp, 3.4, Color("#ffd482"))

		# Live GPS route
		if gps_active and gps_route.size() >= 2:
			var rpts := PackedVector2Array()
			rpts.resize(gps_route.size())
			for i in gps_route.size():
				rpts[i] = _to_screen(gps_route[i])
			draw_polyline(rpts, GPS_GLOW, 9.0, true)
			draw_polyline(rpts, GPS_RIBBON, 4.5, true)
			draw_polyline(rpts, GPS_CORE, 1.4, true)
			var blip := _marker_position(gps_destination)
			draw_circle(blip, 7.0, INK)
			draw_circle(blip, 5.2, GPS_RIBBON)
			draw_circle(blip, 2.0, Color("#ffdce9"))
		elif has_waypoint:
			var wp_m := _marker_position(waypoint_world)
			draw_arc(wp_m, 8.0, 0.0, TAU, 20, Color("#a3e7e3"), 2.0, true)
			draw_circle(wp_m, 2.8, Color("#a3e7e3"))

		# Center player chevron
		var marker := size * 0.5
		var screen_heading := heading.rotated(_view_rotation)
		if screen_heading.length_squared() < 0.0001:
			screen_heading = Vector2.UP
		else:
			screen_heading = screen_heading.normalized()
		var side := Vector2(-screen_heading.y, screen_heading.x)
		draw_circle(marker, 10.5, Color("#17252a"))
		draw_colored_polygon(PackedVector2Array([
			marker + screen_heading * 9.5,
			marker - screen_heading * 5.0 + side * 5.5,
			marker - screen_heading * 2.0,
			marker - screen_heading * 5.0 - side * 5.5,
		]), Color("#e0efe9"))

		# Rotating North compass on rim
		if size.x >= 40.0 and size.y >= 40.0:
			var north_screen := Vector2.UP.rotated(_view_rotation).normalized()
			var half_inset := (size * 0.5 - Vector2(13.0, 13.0)).max(Vector2.ONE)
			var edge_ratio := maxf(absf(north_screen.x) / half_inset.x, absf(north_screen.y) / half_inset.y)
			var rim_pos := size * 0.5 + north_screen / maxf(0.0001, edge_ratio)
			draw_circle(rim_pos, 9.5, Color("#0b151c"))
			draw_arc(rim_pos, 9.5, 0.0, TAU, 20, Color("#ffd482"), 1.5, true)
			var tip := rim_pos + north_screen * 11.5
			var nside := Vector2(-north_screen.y, north_screen.x)
			draw_colored_polygon(PackedVector2Array([
				tip,
				rim_pos + north_screen * 6.0 + nside * 3.5,
				rim_pos + north_screen * 6.0 - nside * 3.5,
			]), Color("#ffd482"))
			var font := ThemeDB.fallback_font
			var gs := font.get_string_size("N", HORIZONTAL_ALIGNMENT_LEFT, -1, 11)
			draw_string(font, rim_pos + Vector2(-gs.x * 0.5, 4.0), "N", HORIZONTAL_ALIGNMENT_LEFT, -1, 11, Color("#ffd482"))

		if gps_active and not gps_distance_text.is_empty():
			var arrow := ""
			match gps_turn_hint:
				&"left": arrow = "↰ "
				&"right": arrow = "↱ "
				&"straight": arrow = "↑ "
				&"arrive": arrow = "● "
			var lbl := arrow + gps_distance_text
			var font := ThemeDB.fallback_font
			draw_string_outline(font, Vector2(8.0, 19.0), lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 13, 4, Color("#15232a"))
			draw_string(font, Vector2(8.0, 19.0), lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 13, Color.WHITE)

	func _draw_city_streets(seg_list: Array, color: Color, width_px: float, cull_rect: Rect2) -> void:
		for seg_var in seg_list:
			var seg := seg_var as Dictionary
			var sb: Rect2 = seg.get("bounds", Rect2())
			if sb.has_area() and not cull_rect.intersects(sb):
				continue
			var pts: PackedVector2Array = seg.get("points", PackedVector2Array())
			if pts.size() < 2:
				continue
			var spts := PackedVector2Array()
			spts.resize(pts.size())
			for i in pts.size():
				spts[i] = _to_screen(pts[i])
			draw_polyline(spts, Color("#152026"), width_px + 1.5, true)
			draw_polyline(spts, color, width_px, true)


var _mini: MapView
var _mini_region: RegionalMinimap
var _map: MapView
var _region_canvas: RegionCanvas
var _overlay: ColorRect
var _legend: Label
var _header: Label
var _help: Label
var _map_switch: Button
var _orientation_button: Button
var _dest_opt: OptionButton
var _tp_pin_btn: Button
var _teleport_destinations: Array[Dictionary] = []

var _player: CharacterBody3D
var _roads: Node
var _buildings: Node
var _snapshot: RefCounted
var _regional_highways: Node
var _regional_cities: Node
var _waypoint_marker: Label3D
var _district_node: Node3D

var _world_areas: Array[Dictionary] = []
var _world_points: Array[Dictionary] = []
var _world_bounds := GULF_PORT_LOCAL_BOUNDS
var _region_tex: Texture2D = null
var _region_bounds := DEFAULT_REGION_BOUNDS
var _region_polylines: Array[Dictionary] = []
var _region_sites: Array[Dictionary] = []
var _city_networks: Array[Dictionary] = []
var _gulf_port_buildings_world: Array[Dictionary] = []

var _has_waypoint := false
var _waypoint_world := Vector2.ZERO
var _interior: Node3D = null
var _interior_floor := 0
var _show_world_inside := false
var _region_map_mode := true
var _minimap_follow_heading := true
var _capture_mode := false

var _nav_graph: NavGraph = NavGraph.new()
var _gps: GpsRouter
var _player_local_xz := Vector2.ZERO
var _mini_mode := ""
var _map_mode := ""


func setup(
	layout: Dictionary,
	roads_node: Node,
	buildings_node: Node,
	player_node: CharacterBody3D,
	district_node: Node3D,
	capture_mode: bool = false,
	snapshot: RefCounted = null,
	regional_highways: Node = null,
	regional_cities: Node = null
) -> void:
	_roads = roads_node
	_buildings = buildings_node
	_player = player_node
	_district_node = district_node
	_capture_mode = capture_mode
	_snapshot = snapshot
	_regional_highways = regional_highways
	_regional_cities = regional_cities
	process_mode = Node.PROCESS_MODE_ALWAYS
	layer = 5

	_populate_map_geometry(layout)
	_populate_regional_data()
	_build_ui()
	_build_nav_graph()
	_gps = GpsRouter.new(_nav_graph)

	if _district_node != null:
		_waypoint_marker = Label3D.new()
		_waypoint_marker.text = "GPS PIN"
		_waypoint_marker.font_size = 42
		_waypoint_marker.modulate = Color("#a3e7e3")
		_waypoint_marker.billboard = BaseMaterial3D.BILLBOARD_ENABLED
		_waypoint_marker.visible = false
		_district_node.add_child(_waypoint_marker)

	_map.waypoint_requested.connect(_set_waypoint_local)
	_map.waypoint_cleared.connect(clear_gps_waypoint)
	_region_canvas.waypoint_world_requested.connect(set_gps_waypoint_world)
	_region_canvas.waypoint_world_cleared.connect(clear_gps_waypoint)
	_region_canvas.teleport_world_requested.connect(_on_region_canvas_teleport)
	_apply_map_data()
	_sync_map_tab_visibility()


func _process(delta: float) -> void:
	if _player == null or not is_instance_valid(_player) or _mini == null or is_map_open():
		return
	var live_hdg := _live_camera_heading()
	if _mini.is_visible_in_tree():
		if _mini.indoor and _interior != null:
			var facing := _interior.global_basis.inverse() * Vector3(live_hdg.x, 0.0, live_hdg.y)
			_mini.heading = Vector2(facing.x, facing.z).normalized()
		else:
			_mini.heading = live_hdg
		_mini.update_orientation(delta)
		_mini.queue_redraw()
	if _mini_region != null and _mini_region.is_visible_in_tree():
		_mini_region.heading = live_hdg
		_mini_region.update_orientation(delta)
		_mini_region.queue_redraw()


func _live_camera_heading() -> Vector2:
	var vp := get_viewport() if is_inside_tree() else null
	var active_cam := vp.get_camera_3d() if vp != null else null
	if is_instance_valid(active_cam):
		var cam_fwd := -active_cam.global_basis.z
		var cam_flat := Vector2(cam_fwd.x, cam_fwd.z)
		if cam_flat.length_squared() > 0.01:
			return cam_flat.normalized()
	if _player != null and is_instance_valid(_player) and _player.has_method("get_map_heading"):
		return _player.get_map_heading()
	return Vector2.UP


func is_map_open() -> bool:
	return _overlay != null and _overlay.visible


func set_region_map_mode(enabled: bool) -> void:
	_region_map_mode = enabled
	_sync_map_tab_visibility()
	_sync_dynamic_overlays(false)


func focus_region_at(world_xz: Vector2, zoom_val: float) -> void:
	if _region_canvas != null:
		_region_canvas.focus_world(world_xz, zoom_val)


func focus_region_world(world_xz: Vector2, zoom_val: float) -> void:
	focus_region_at(world_xz, zoom_val)


func teleport_to_pin() -> bool:
	if not _has_waypoint:
		return false
	var alt := 0.0
	if _snapshot != null and _snapshot.has_method("is_submerged") and bool(_snapshot.call("is_submerged", _waypoint_world)):
		alt = 320.0
	if is_map_open():
		toggle_map()
	teleport_requested.emit(_waypoint_world, alt)
	return true


func get_gps_waypoint_world() -> Vector2:
	return _waypoint_world


func set_gps_waypoint_world(world_xz: Vector2) -> void:
	_waypoint_world = world_xz
	_has_waypoint = true
	if _waypoint_marker != null:
		var local_xz := world_xz - GULF_PORT_ORIGIN
		var h := 0.0
		if _roads != null and _roads.has_method("ground_height") and GULF_PORT_WORLD_BOUNDS.has_point(world_xz):
			h = float(_roads.call("ground_height", local_xz))
		elif _snapshot != null:
			h = float(_snapshot.call("height_at", world_xz))
		_waypoint_marker.position = Vector3(local_xz.x, h + 3.2, local_xz.y)
		_waypoint_marker.visible = _interior == null
	if _gps != null:
		_gps.set_destination(_waypoint_world)
	_sync_dynamic_overlays(true)


func set_gps_waypoint(local_xz: Vector2) -> void:
	set_gps_waypoint_world(local_xz + GULF_PORT_ORIGIN)


func clear_gps_waypoint() -> void:
	_has_waypoint = false
	if _waypoint_marker != null:
		_waypoint_marker.visible = false
	if _gps != null:
		_gps.clear_destination()
	_sync_dynamic_overlays(true)


func update_player_state(player_district_xz: Vector2, delta: float) -> void:
	_player_local_xz = player_district_xz
	if _player == null or not is_instance_valid(_player) or _mini == null:
		return

	var current: Node3D = _buildings.get("active_interior") as Node3D if _buildings != null else null
	if current == null and _regional_cities != null:
		current = _regional_cities.get("active_interior") as Node3D
	if current != null and not is_instance_valid(current):
		current = null
	var next_floor := 0
	if current != null and current.get("plan") != null:
		if current.has_method("current_floor"):
			next_floor = int(current.call("current_floor", _player.global_position.y))
		else:
			var local_y := current.to_local(_player.global_position).y
			var story_h := maxf(0.1, float(current.plan.story_height))
			next_floor = clampi(int(floor((local_y + 0.15) / story_h)), 0, maxi(0, int(current.plan.stories) - 1))

	if current != _interior or (current != null and next_floor != _interior_floor):
		var building_changed := current != _interior
		_interior = current
		_interior_floor = next_floor
		if current == null or building_changed:
			_show_world_inside = false
		_apply_map_data()
		_sync_map_tab_visibility()
	elif not _mini.indoor:
		var near_gulf := _is_in_gulf_minimap_zone(player_district_xz)
		var want_mini_mode := "world" if near_gulf else "regional"
		if want_mini_mode != _mini_mode:
			_apply_map_data()

	_sync_dynamic_overlays(true, delta)


func _is_in_gulf_minimap_zone(player_district_xz: Vector2) -> bool:
	return _world_bounds.grow(40.0).has_point(player_district_xz)


func _sync_dynamic_overlays(recompute_gps: bool = false, delta: float = 0.0) -> void:
	if _player == null or not is_instance_valid(_player) or _mini == null or _map == null:
		return
	if _waypoint_marker != null:
		_waypoint_marker.visible = _has_waypoint and _interior == null

	var player_world_xz := _player_local_xz + GULF_PORT_ORIGIN
	var player_heading := _live_camera_heading()
	if recompute_gps and _gps != null and _interior == null:
		_gps.update(player_world_xz, player_heading)

	var target_mini_scale := 0.45
	if bool(_player.get("developer_flying")):
		target_mini_scale = 0.14
	elif bool(_player.get("is_driving")):
		target_mini_scale = 0.30
	if "minimap_scale" in _mini:
		_mini.set("minimap_scale", target_mini_scale)
	if _mini_region != null:
		_mini_region.minimap_scale = target_mini_scale

	var local_route := PackedVector2Array()
	var local_dest := Vector2.ZERO
	var gps_is_active := _gps != null and _gps.active and not _gps.arrived
	if gps_is_active:
		local_dest = _gps.destination - GULF_PORT_ORIGIN
		local_route.resize(_gps.active_route.size())
		for i in _gps.active_route.size():
			local_route[i] = _gps.active_route[i] - GULF_PORT_ORIGIN

	var waypoint_local := _waypoint_world - GULF_PORT_ORIGIN

	for view: MapView in [_mini, _map]:
		if view.indoor and _interior != null:
			var local := _interior.to_local(_player.global_position)
			var facing := _interior.global_basis.inverse() * Vector3(player_heading.x, 0.0, player_heading.y)
			var north_local := _interior.global_basis.inverse() * Vector3(0.0, 0.0, -1.0)
			view.player_position = Vector2(local.x, local.z)
			view.heading = Vector2(facing.x, facing.z).normalized()
			view.north_direction = Vector2(north_local.x, north_local.z).normalized()
		else:
			view.player_position = _player_local_xz
			view.heading = player_heading
			view.north_direction = Vector2.UP
		view.update_orientation(delta)
		view.mission_id = &""
		view.has_waypoint = _has_waypoint and not view.indoor
		view.waypoint = waypoint_local
		if not view.indoor and gps_is_active:
			view.gps_active = true
			view.gps_route = local_route
			view.gps_destination = local_dest
			view.gps_distance_text = _gps.format_distance()
			view.gps_turn_hint = _gps.next_turn
		else:
			view.gps_active = false
			view.gps_route = PackedVector2Array()
			view.gps_distance_text = ""
			view.gps_turn_hint = &""
		if view.is_visible_in_tree():
			view.queue_redraw()

	if _mini_region != null:
		_mini_region.player_world_xz = player_world_xz
		_mini_region.heading = player_heading
		_mini_region.update_orientation(delta)
		_mini_region.has_waypoint = _has_waypoint
		_mini_region.waypoint_world = _waypoint_world
		if gps_is_active:
			_mini_region.gps_active = true
			_mini_region.gps_route = _gps.active_route
			_mini_region.gps_destination = _gps.destination
			_mini_region.gps_distance_text = _gps.format_distance()
			_mini_region.gps_turn_hint = _gps.next_turn
		else:
			_mini_region.gps_active = false
			_mini_region.gps_route = PackedVector2Array()
			_mini_region.gps_distance_text = ""
			_mini_region.gps_turn_hint = &""
		if _mini_region.is_visible_in_tree():
			_mini_region.queue_redraw()

	if _region_canvas != null and _region_canvas.is_visible_in_tree():
		_region_canvas.player_world_xz = player_world_xz
		_region_canvas.player_heading = player_heading
		_region_canvas.has_waypoint = _has_waypoint
		_region_canvas.waypoint_world = _waypoint_world
		if gps_is_active:
			_region_canvas.gps_active = true
			_region_canvas.gps_route = _gps.active_route
			_region_canvas.gps_destination = _gps.destination
		else:
			_region_canvas.gps_active = false
			_region_canvas.gps_route = PackedVector2Array()
		_region_canvas.queue_redraw()

	var mode_tag := "HDG" if _minimap_follow_heading else "N↑"
	if _interior != null and _interior.get("plan") != null:
		var stories := int(_interior.plan.stories)
		_legend.text = "%s · F%d/%d · M Floor" % [mode_tag, _interior_floor + 1, maxi(1, stories)] if stories > 1 else "%s · M Floor plan" % mode_tag
	elif _has_waypoint and _gps != null and _gps.active:
		_legend.text = "%s · GPS %s" % [mode_tag, "Arrived" if _gps.arrived else _gps.format_distance()]
	else:
		_legend.text = "%s · N Mode · M Map" % mode_tag

	_update_header_and_help()


func get_gps_status_text() -> String:
	if _gps != null and _gps.active:
		if _gps.arrived:
			return "GPS: Arrived at pin"
		return "GPS: %s" % _gps.format_distance()
	return ""


func get_gps_router() -> GpsRouter:
	return _gps


func get_nav_graph() -> NavGraph:
	return _nav_graph


func toggle_minimap_follow_heading() -> void:
	_minimap_follow_heading = not _minimap_follow_heading
	if _mini != null:
		_mini.rotate_with_heading = _minimap_follow_heading
		_mini.snap_orientation()
	if _mini_region != null:
		_mini_region.rotate_with_heading = _minimap_follow_heading
		_mini_region.snap_orientation()
	_update_orientation_ui()


func toggle_map() -> void:
	if _overlay == null:
		return
	_overlay.visible = not _overlay.visible
	get_tree().paused = _overlay.visible
	if not _capture_mode:
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE if _overlay.visible else Input.MOUSE_MODE_CAPTURED
	if _overlay.visible:
		_show_world_inside = false
		_apply_map_data()
		_sync_map_tab_visibility()
		_sync_dynamic_overlays(true)


func _unhandled_input(event: InputEvent) -> void:
	if _overlay == null:
		return
	if (event.is_action_pressed("world_map") and (_overlay.visible or not _is_hotkey_blocked())) or (
			_overlay.visible and event.is_action_pressed("ui_cancel")):
		toggle_map()
		get_viewport().set_input_as_handled()
		return
	if event is InputEventKey and event.pressed and not event.echo:
		var key := event as InputEventKey
		if key.physical_keycode == KEY_T and _overlay.visible and not key.ctrl_pressed and not key.alt_pressed and not key.meta_pressed:
			if not _is_hotkey_blocked() and teleport_to_pin():
				get_viewport().set_input_as_handled()
				return
		if key.physical_keycode == KEY_N and not key.ctrl_pressed and not key.alt_pressed and not key.meta_pressed:
			if _is_hotkey_blocked():
				return
			toggle_minimap_follow_heading()
			get_viewport().set_input_as_handled()


func _is_hotkey_blocked() -> bool:
	if is_instance_valid(_player) and bool(_player.get("developer_input_locked")):
		return true
	var focused := get_viewport().gui_get_focus_owner()
	return focused is LineEdit or focused is TextEdit


func _populate_regional_data() -> void:
	_region_polylines.clear()
	_region_sites.clear()
	_city_networks.clear()

	if _snapshot != null:
		var map_img: Variant = _snapshot.get("map_image")
		if map_img is Image and not (map_img as Image).is_empty():
			_region_tex = ImageTexture.create_from_image(map_img as Image)
		var b: Variant = _snapshot.get("bounds")
		if b is Rect2:
			_region_bounds = b as Rect2

		var overlay_plan: Variant = _snapshot.call("settlement_overlay") if _snapshot.has_method("settlement_overlay") else _snapshot.get("plan")
		if overlay_plan != null:
			var raw_sites: Variant = overlay_plan.get("sites")
			if raw_sites is Array:
				for s in raw_sites:
					if not (s is Dictionary):
						continue
					var pos: Vector2 = s.get("position", Vector2.ZERO)
					var role := int(s.get("role", 3))
					var major := role <= 1 or bool(s.get("show_label", false)) or not str(s.get("gateway", "")).is_empty()
					var sname := str(s.get("name", s.get("id", "")))
					if sname.ends_with(" Junction") and str(s.get("id", "")) != "port_junction":
						major = false
					_region_sites.append({
						"id": str(s.get("id", "")),
						"label": sname,
						"pos": pos,
						"major": major,
						"gateway": not str(s.get("gateway", "")).is_empty(),
						"color": Color("#72d9ed") if role == 4 else (Color("#ffda85") if major else Color("#e5ebdf")),
					})

	if _regional_highways != null and _regional_highways.has_method("get_all_highway_polylines_world"):
		var raw_hw: Variant = _regional_highways.call("get_all_highway_polylines_world")
		if raw_hw is Array:
			for p in raw_hw:
				if p is Dictionary:
					var pts: PackedVector2Array = p.get("points", PackedVector2Array())
					if pts.size() >= 2:
						var entry := (p as Dictionary).duplicate()
						entry["bounds"] = _poly_bounds(pts)
						_region_polylines.append(entry)
	elif _snapshot != null and _snapshot.get("plan") != null:
		var bb_links: Variant = _snapshot.get("plan").get("links")
		if bb_links is Array:
			for link in bb_links:
				if link is Dictionary:
					var pts: PackedVector2Array = link.get("path", PackedVector2Array())
					if pts.size() >= 2:
						_region_polylines.append({
							"id": StringName(str(link.get("id", "bb"))),
							"points": pts,
							"speed_mps": 24.0,
							"road_class": str(link.get("class", "coastal")),
							"is_backbone": true,
							"bounds": _poly_bounds(pts),
						})

	# Gulf Port city street network in world metres
	_ingest_gulf_port_city_network()

	# All 29 regional cities from RegionalCities
	if _regional_cities != null and _regional_cities.has_method("get_all_city_networks_for_map"):
		var raw_cities: Variant = _regional_cities.call("get_all_city_networks_for_map")
		if raw_cities is Array:
			for city_var in raw_cities:
				if not (city_var is Dictionary):
					continue
				var city := city_var as Dictionary
				var bucketed := _bucket_city_polylines(
					str(city.get("id", "")),
					str(city.get("name", "")),
					str(city.get("role", "town")),
					city.get("center", Vector2.ZERO) as Vector2,
					city.get("bounds", Rect2()) as Rect2,
					city.get("polylines", []) as Array
				)
				_city_networks.append(bucketed)

	_teleport_destinations.clear()
	var seen_labels := {}
	for d: Dictionary in TELEPORT_DESTINATIONS:
		_teleport_destinations.append(d)
		seen_labels[str(d["label"])] = true
	var extra_sites: Array[Dictionary] = []
	for s in _region_sites:
		var lbl := str(s.get("label", ""))
		if lbl.is_empty() or seen_labels.has(lbl):
			continue
		seen_labels[lbl] = true
		extra_sites.append({
			"label": lbl,
			"xz_m": s.get("pos", Vector2.ZERO),
			"fly_alt_m": 450.0,
		})
	extra_sites.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return str(a["label"]) < str(b["label"])
	)
	for es in extra_sites:
		_teleport_destinations.append(es)


func _ingest_gulf_port_city_network() -> void:
	var gp_polylines: Array[Dictionary] = []
	if _roads != null:
		var segs: Variant = _roads.get("road_segments_local")
		if segs is Array and not (segs as Array).is_empty():
			for s_var in segs:
				if not (s_var is Dictionary):
					continue
				var s := s_var as Dictionary
				var a := (s.get("a", Vector2.ZERO) as Vector2) + GULF_PORT_ORIGIN
				var b := (s.get("b", Vector2.ZERO) as Vector2) + GULF_PORT_ORIGIN
				gp_polylines.append({
					"points": PackedVector2Array([a, b]),
					"road_class": str(s.get("road_class", "local")),
				})
		elif _roads.has_method("get_traffic_polylines"):
			var tpolys: Variant = _roads.call("get_traffic_polylines", 8000.0)
			if tpolys is Array:
				for tp in tpolys:
					if tp is Dictionary:
						var pts: PackedVector2Array = tp.get("points", PackedVector2Array())
						if pts.size() >= 2:
							var wpts := PackedVector2Array()
							wpts.resize(pts.size())
							for i in pts.size():
								wpts[i] = pts[i] + GULF_PORT_ORIGIN
							gp_polylines.append({"points": wpts, "road_class": "arterial"})
	var gp_entry := _bucket_city_polylines("gulf_port", "Gulf Port", "hub", GULF_PORT_ORIGIN, GULF_PORT_WORLD_BOUNDS, gp_polylines)
	_city_networks.append(gp_entry)


func _bucket_city_polylines(
	city_id: String,
	city_name: String,
	role: String,
	center: Vector2,
	bounds: Rect2,
	raw_polylines: Array
) -> Dictionary:
	var arterials: Array = []
	var collectors: Array = []
	var locals: Array = []
	var full_bounds := bounds
	for p_var in raw_polylines:
		if not (p_var is Dictionary):
			continue
		var p := p_var as Dictionary
		var pts: PackedVector2Array = p.get("points", PackedVector2Array())
		if pts.size() < 2:
			continue
		var pb := _poly_bounds(pts)
		full_bounds = full_bounds.merge(pb) if full_bounds.has_area() else pb
		var rc := str(p.get("road_class", "local"))
		var entry := {"points": pts, "bounds": pb, "road_class": rc}
		if rc == "arterial" or rc == "backbone" or rc == "trunk":
			arterials.append(entry)
		elif rc == "collector":
			collectors.append(entry)
		else:
			locals.append(entry)
	if not full_bounds.has_area():
		full_bounds = Rect2(center - Vector2(600.0, 600.0), Vector2(1200.0, 1200.0))
	return {
		"id": city_id,
		"name": city_name,
		"role": role,
		"center": center,
		"bounds": full_bounds.grow(60.0),
		"arterials": arterials,
		"collectors": collectors,
		"locals": locals,
	}


func _poly_bounds(pts: PackedVector2Array) -> Rect2:
	if pts.is_empty():
		return Rect2()
	var r := Rect2(pts[0], Vector2.ZERO)
	for p in pts:
		r = r.expand(p)
	return r


func _populate_map_geometry(layout: Dictionary) -> void:
	_world_areas.clear()
	_world_points.clear()
	_gulf_port_buildings_world.clear()

	var cm: Dictionary = layout.get("control_map", {})
	var b_arr: Array = cm.get("district_bounds_xz_m", [-64500.0, 24000.0, 12000.0, 12500.0])
	var world_rect := GULF_PORT_LOCAL_BOUNDS
	if b_arr.size() >= 4:
		world_rect = Rect2(
			Vector2(float(b_arr[0]), float(b_arr[1])) - GULF_PORT_ORIGIN,
			Vector2(float(b_arr[2]), float(b_arr[3]))
		)
	_world_bounds = world_rect
	_world_areas.append({
		"kind": "district",
		"polygon": PackedVector2Array([
			world_rect.position,
			Vector2(world_rect.end.x, world_rect.position.y),
			world_rect.end,
			Vector2(world_rect.position.x, world_rect.end.y),
		]),
	})

	if _roads != null:
		var r_areas: Variant = _roads.get("map_areas")
		if r_areas is Array:
			for a in r_areas:
				if a is Dictionary:
					_world_areas.append(a)
	if _buildings != null:
		var b_areas: Variant = _buildings.get("map_areas")
		if b_areas is Array:
			for a in b_areas:
				if a is Dictionary:
					_world_areas.append(a)
					var poly: Variant = (a as Dictionary).get("polygon", PackedVector2Array())
					if poly is PackedVector2Array and (poly as PackedVector2Array).size() >= 3:
						var p_arr := poly as PackedVector2Array
						var wpoly := PackedVector2Array()
						wpoly.resize(p_arr.size())
						for i in p_arr.size():
							wpoly[i] = p_arr[i] + GULF_PORT_ORIGIN
						_gulf_port_buildings_world.append({
							"poly": wpoly,
							"bounds": _poly_bounds(wpoly),
						})

	for att in layout.get("backbone_attachments", []):
		if att is Dictionary:
			var xz: Array = att.get("xz_m", [0.0, 0.0])
			if xz.size() >= 2:
				var aid := str(att.get("attachment_id", "pin"))
				_world_points.append({
					"id": StringName(aid),
					"label": aid.replace("_", " ").capitalize(),
					"position": Vector2(float(xz[0]), float(xz[1])) - GULF_PORT_ORIGIN,
				})


func _build_nav_graph() -> void:
	_nav_graph.clear()
	_nav_graph.merge_tolerance = 4.0

	# 1. Gulf Port streets shifted into regional world metres
	if _roads != null and _roads.has_method("get_traffic_polylines"):
		var polylines: Variant = _roads.call("get_traffic_polylines", 2400.0)
		if polylines is Array:
			for seg in polylines:
				if seg is Dictionary:
					var pts: PackedVector2Array = seg.get("points", PackedVector2Array())
					if pts.size() >= 2:
						var wpts := PackedVector2Array()
						wpts.resize(pts.size())
						for i in pts.size():
							wpts[i] = pts[i] + GULF_PORT_ORIGIN
						_nav_graph.add_polyline(
							StringName("gp_" + str(seg.get("id", "seg"))),
							wpts,
							float(seg.get("speed_mps", 10.0)),
							bool(seg.get("bidirectional", true))
						)

	# 2. Full 320x256 km regional highways (backbone + non-ferry settlement roads)
	for rp in _region_polylines:
		var pts: PackedVector2Array = rp.get("points", PackedVector2Array())
		if pts.size() < 2:
			continue
		var simplified := _simplify_world_polyline(pts, 150.0)
		_nav_graph.add_polyline(
			StringName("reg_" + str(rp.get("id", "hw"))),
			simplified,
			float(rp.get("speed_mps", 20.0)),
			true
		)

	# 3. Regional city major arterials so GPS routes into city streets across all 29 settlements
	for city in _city_networks:
		var cid := str(city.get("id", ""))
		if cid == "gulf_port":
			continue
		var arts: Array = city.get("arterials", [])
		for idx in range(mini(arts.size(), 36)):
			var seg := arts[idx] as Dictionary
			var pts: PackedVector2Array = seg.get("points", PackedVector2Array())
			if pts.size() >= 2:
				_nav_graph.add_polyline(
					StringName("city_%s_%d" % [cid, idx]),
					pts,
					13.0,
					true
				)

	_nav_graph.build()


func _simplify_world_polyline(pts: PackedVector2Array, tol_m: float) -> PackedVector2Array:
	if pts.size() <= 4:
		return pts
	var out := PackedVector2Array([pts[0]])
	var last_kept := pts[0]
	for i in range(1, pts.size() - 1):
		var p := pts[i]
		var prev := last_kept
		var nxt := pts[i + 1]
		var dist_seg := Geometry2D.get_closest_point_to_segment(p, prev, nxt).distance_to(p)
		if dist_seg >= tol_m or last_kept.distance_squared_to(p) > 4000.0 * 4000.0:
			out.append(p)
			last_kept = p
	out.append(pts[pts.size() - 1])
	return out


func _set_waypoint_local(local_xz: Vector2) -> void:
	set_gps_waypoint_world(local_xz + GULF_PORT_ORIGIN)


func _on_region_canvas_teleport(world_xz: Vector2) -> void:
	var alt := 0.0
	if _snapshot != null and _snapshot.has_method("is_submerged") and bool(_snapshot.call("is_submerged", world_xz)):
		alt = 320.0
	toggle_map()
	teleport_requested.emit(world_xz, alt)


func _toggle_map_scope() -> void:
	_show_world_inside = not _show_world_inside
	_apply_map_data()
	_sync_map_tab_visibility()


func _apply_map_data() -> void:
	if _mini == null or _map == null:
		return
	var near_gulf := _is_in_gulf_minimap_zone(_player_local_xz)
	var interior_id := str(_interior.get_instance_id()) if _interior != null else ""

	for view: MapView in [_mini, _map]:
		var show_floor := _interior != null and (not view.full_map or not _show_world_inside)
		var target_mode := ""
		if show_floor:
			target_mode = "indoor:%s:%d" % [interior_id, _interior_floor]
		elif view == _mini and not near_gulf:
			target_mode = "regional"
		else:
			target_mode = "world"

		var prev_mode := _map_mode if view.full_map else _mini_mode
		if target_mode == prev_mode:
			continue
		if view.full_map:
			_map_mode = target_mode
		else:
			_mini_mode = target_mode

		view.indoor = show_floor
		view.has_waypoint = _has_waypoint and not show_floor
		view.waypoint = _waypoint_world - GULF_PORT_ORIGIN
		if show_floor and _interior != null:
			var plan: Dictionary = _interior.call("floor_map_for_floor", _interior_floor) if _interior.has_method("floor_map_for_floor") else _interior.get("floor_map")
			var typed_areas: Array[Dictionary] = []
			var typed_rooms: Array[Dictionary] = []
			for a in plan.get("areas", []):
				if a is Dictionary and (not a.has("floor") or int(a.floor) == _interior_floor):
					typed_areas.append(a)
			for r in plan.get("rooms", []):
				if r is Dictionary and (not r.has("floor") or int(r.floor) == _interior_floor):
					typed_rooms.append(r)
			view.areas = typed_areas
			view.rooms = typed_rooms
			view.world_bounds = (plan.get("bounds", Rect2(-10, -10, 20, 20)) as Rect2).grow(1.0)
			var exits: Array[Dictionary] = [{"id": &"exit", "label": "Exit", "position": plan.get("exit", Vector2.ZERO), "kind": "entrance"}]
			view.points = exits
		elif target_mode == "regional":
			var empty_pts: Array[Dictionary] = []
			var empty_areas: Array[Dictionary] = []
			var no_rooms: Array[Dictionary] = []
			view.areas = empty_areas
			view.world_bounds = _world_bounds
			view.rooms = no_rooms
			view.points = empty_pts
		else:
			view.areas = _world_areas
			view.world_bounds = _world_bounds
			var no_rooms: Array[Dictionary] = []
			view.rooms = no_rooms
			view.points = _world_points
		view.reset_camera()

	if _mini != null and _mini_region != null:
		var use_regional_mini := (_interior == null and not near_gulf)
		_mini.visible = not use_regional_mini
		_mini_region.visible = use_regional_mini

	_update_header_and_help()


func _sync_map_tab_visibility() -> void:
	if _map == null or _region_canvas == null:
		return
	var show_indoor_full := _interior != null and not _show_world_inside
	var show_region := _region_map_mode and not show_indoor_full
	_region_canvas.visible = show_region
	_map.visible = not show_region
	_map_switch.visible = _interior != null
	_map_switch.text = "Floor plan" if _show_world_inside else "World map"
	_update_header_and_help()


func _update_header_and_help() -> void:
	if _tp_pin_btn != null:
		_tp_pin_btn.disabled = not _has_waypoint
	if _header == null or _help == null:
		return
	if _map != null and _map.indoor and _interior != null and not _region_canvas.visible:
		var floor_tag := "GROUND FLOOR" if _interior_floor == 0 else "FLOOR %d" % (_interior_floor + 1)
		var label_str := str(_interior.plan.label).to_upper() if _interior.get("plan") != null else "INTERIOR"
		_header.text = "%s  /  %s" % [label_str, floor_tag]
		_help.text = "Drag to pan   ·   Scroll to zoom"
	elif _region_canvas != null and _region_canvas.visible:
		_header.text = "BORDERLINE MAP (320×256 KM)"
		if _has_waypoint and _gps != null and _gps.active:
			_help.text = "GPS Route: %s  ·  Scroll zoom 1x..180x into any city  ·  Click GPS pin  ·  Double-Click / Shift+Click / [T] Teleport  ·  Right-click clear" % ("Arrived" if _gps.arrived else _gps.format_distance())
		else:
			_help.text = "Left-drag pan  ·  Scroll zoom 1x..180x into any city  ·  Click GPS pin  ·  Double-Click / Shift+Click / [T] Teleport  ·  Right-click clear"
	else:
		_header.text = "GULF PORT STREETS"
		if _has_waypoint and _gps != null and _gps.active:
			_help.text = "GPS Route: %s  ·  Left-click move pin  ·  [T] Teleport to Pin  ·  Right-click clear" % ("Arrived" if _gps.arrived else _gps.format_distance())
		else:
			_help.text = "N ↑    Drag to pan   ·   Scroll to zoom   ·   Left-click GPS pin   ·   [T] Teleport to Pin   ·   Right-click clear"


func _update_orientation_ui() -> void:
	if _orientation_button != null:
		_orientation_button.text = "Follow [N]" if _minimap_follow_heading else "North-Up [N]"


func _build_ui() -> void:
	var mini_frame := PanelContainer.new()
	add_child(mini_frame)
	mini_frame.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_LEFT)
	mini_frame.offset_left = 18
	mini_frame.offset_top = -226
	mini_frame.offset_right = 242
	mini_frame.offset_bottom = -18
	mini_frame.mouse_filter = Control.MOUSE_FILTER_IGNORE
	mini_frame.clip_contents = true
	var mini_style := StyleBoxFlat.new()
	mini_style.bg_color = Color("#0b151ce0")
	mini_style.border_color = Color("#314954")
	mini_style.set_border_width_all(1)
	mini_style.set_corner_radius_all(6)
	mini_style.set_content_margin_all(2)
	mini_frame.add_theme_stylebox_override("panel", mini_style)

	var mini_vbox := VBoxContainer.new()
	mini_vbox.add_theme_constant_override("separation", 2)
	mini_vbox.mouse_filter = Control.MOUSE_FILTER_IGNORE
	mini_frame.add_child(mini_vbox)

	var mini_stack := Control.new()
	mini_stack.size_flags_vertical = Control.SIZE_EXPAND_FILL
	mini_stack.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	mini_stack.mouse_filter = Control.MOUSE_FILTER_IGNORE
	mini_stack.clip_contents = true
	mini_vbox.add_child(mini_stack)

	_mini = MapView.new()
	_mini.rotate_with_heading = _minimap_follow_heading
	_mini.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mini_stack.add_child(_mini)

	_mini_region = RegionalMinimap.new()
	_mini_region.terrain_texture = _region_tex
	_mini_region.region_bounds = _region_bounds
	_mini_region.polylines = _region_polylines
	_mini_region.sites = _region_sites
	_mini_region.city_networks = _city_networks
	_mini_region.rotate_with_heading = _minimap_follow_heading
	_mini_region.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_mini_region.visible = false
	mini_stack.add_child(_mini_region)

	_legend = Label.new()
	_legend.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_legend.add_theme_font_size_override("font_size", 11)
	_legend.add_theme_color_override("font_color", Color("#deece4"))
	mini_vbox.add_child(_legend)

	_overlay = ColorRect.new()
	_overlay.color = Color("#0b151c")
	_overlay.visible = false
	add_child(_overlay)
	_overlay.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	var header_bar := HBoxContainer.new()
	_overlay.add_child(header_bar)
	header_bar.set_anchors_and_offsets_preset(Control.PRESET_TOP_WIDE)
	header_bar.offset_left = 24
	header_bar.offset_right = -24
	header_bar.offset_top = 14
	header_bar.offset_bottom = 52
	header_bar.add_theme_constant_override("separation", 10)

	_header = Label.new()
	_header.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_header.clip_text = false
	_header.add_theme_font_size_override("font_size", 19)
	_header.text = "BORDERLINE MAP (320×256 KM)"
	header_bar.add_child(_header)

	var body := Control.new()
	_overlay.add_child(body)
	body.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	body.offset_left = 24
	body.offset_right = -24
	body.offset_top = 62
	body.offset_bottom = -44
	body.clip_contents = true

	_region_canvas = RegionCanvas.new()
	_region_canvas.terrain_texture = _region_tex
	_region_canvas.region_bounds = _region_bounds
	_region_canvas.district_bounds_world = GULF_PORT_WORLD_BOUNDS
	_region_canvas.polylines = _region_polylines
	_region_canvas.sites = _region_sites
	_region_canvas.city_networks = _city_networks
	_region_canvas.gulf_port_buildings = _gulf_port_buildings_world
	_region_canvas.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	body.add_child(_region_canvas)

	_map = MapView.new()
	_map.full_map = true
	_map.rotate_with_heading = false
	_map.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	body.add_child(_map)

	_help = Label.new()
	_overlay.add_child(_help)
	_help.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_LEFT)
	_help.offset_left = 24
	_help.offset_top = -32
	_help.text = "Left-drag pan  ·  Scroll zoom 1x..180x into any city  ·  Click set GPS pin  ·  Shift+Click teleport  ·  Right-click clear"

	var top_bar := HBoxContainer.new()
	header_bar.add_child(top_bar)
	top_bar.alignment = BoxContainer.ALIGNMENT_END
	top_bar.add_theme_constant_override("separation", 6)

	_dest_opt = OptionButton.new()
	_dest_opt.focus_mode = Control.FOCUS_NONE
	_dest_opt.custom_minimum_size = Vector2(168.0, 0.0)
	_dest_opt.clip_text = true
	for d: Dictionary in _teleport_destinations:
		_dest_opt.add_item(str(d["label"]))
	top_bar.add_child(_dest_opt)

	var drive_btn := Button.new()
	drive_btn.focus_mode = Control.FOCUS_NONE
	drive_btn.text = "Drive Here"
	drive_btn.pressed.connect(func() -> void:
		var idx := _dest_opt.selected
		if idx >= 0 and idx < _teleport_destinations.size():
			var d: Dictionary = _teleport_destinations[idx]
			toggle_map()
			teleport_requested.emit(d["xz_m"] as Vector2, 0.0)
	)
	top_bar.add_child(drive_btn)

	var fly_btn := Button.new()
	fly_btn.focus_mode = Control.FOCUS_NONE
	fly_btn.text = "Fly Here"
	fly_btn.pressed.connect(func() -> void:
		var idx := _dest_opt.selected
		if idx >= 0 and idx < _teleport_destinations.size():
			var d: Dictionary = _teleport_destinations[idx]
			toggle_map()
			teleport_requested.emit(d["xz_m"] as Vector2, float(d.get("fly_alt_m", 450.0)))
	)
	top_bar.add_child(fly_btn)

	_tp_pin_btn = Button.new()
	_tp_pin_btn.focus_mode = Control.FOCUS_NONE
	_tp_pin_btn.text = "TP Pin [T]"
	_tp_pin_btn.disabled = true
	_tp_pin_btn.pressed.connect(teleport_to_pin)
	top_bar.add_child(_tp_pin_btn)

	_orientation_button = Button.new()
	_orientation_button.focus_mode = Control.FOCUS_NONE
	top_bar.add_child(_orientation_button)
	_orientation_button.pressed.connect(toggle_minimap_follow_heading)

	var reset_btn := Button.new()
	reset_btn.focus_mode = Control.FOCUS_NONE
	reset_btn.text = "Reset"
	top_bar.add_child(reset_btn)
	reset_btn.pressed.connect(func() -> void:
		if _region_canvas != null and _region_canvas.visible:
			_region_canvas.reset_camera()
		elif _map != null:
			_map.reset_camera()
	)

	_map_switch = Button.new()
	_map_switch.focus_mode = Control.FOCUS_NONE
	top_bar.add_child(_map_switch)
	_map_switch.hide()
	_map_switch.pressed.connect(_toggle_map_scope)

	var close_button := Button.new()
	close_button.focus_mode = Control.FOCUS_NONE
	top_bar.add_child(close_button)
	close_button.text = "Close [M]"
	close_button.pressed.connect(toggle_map)
	_update_orientation_ui()
