extends Node3D
## Regional 81,920 km² (320 x 256 km) highway streamer for Gulf Port exploration.
## Mounted under RegionSurface ($Region) in regional world metres.
## Streams 4000 m x 4000 m merged road+shoulder+marking meshes and trimesh colliders
## across a 3x3 window around the player, keeping all 14 backbone links and non-ferry
## settlement links drivable outside Gulf Port's district bounds.

const WeatherField = preload("res://world/weather/weather_field.gd")

const DEFAULT_EXCLUDE_RECT := Rect2(-64500.0, 24000.0, 12000.0, 12500.0)
const SETTLEMENT_NETWORK_PATH := "res://terrain-v4-88807732-ff07e9a6/settlement-network.json"

const CELL_SIZE_M := 4000.0
const HEIGHT_BUCKET_M := 250.0
const SUBSPAN_MAX_M := 100.0

const HIGHWAY_HALF_WIDTH_M := 7.0
const SHOULDER_WIDTH_M := 2.5
const CROWN_HEIGHT_M := 0.10
const CROWN_SLOPE := 0.02
const SHOULDER_DROP_M := 0.45

const ASPHALT_COLOR := Color("#363b40")
const SHOULDER_COLOR := Color("#8a8679")
const CENTERLINE_YELLOW := Color("#e2b84b")

var _snapshot: RefCounted = null
var _exclude_rect: Rect2 = DEFAULT_EXCLUDE_RECT
var _polylines_world: Array[Dictionary] = []
var _cell_spans: Dictionary = {} # Vector2i -> Array[Array]
var _height_buckets: Dictionary = {} # Vector2i -> Array[Array]
var _active_cells: Dictionary = {} # Vector2i -> Node3D
var _last_stream_cell := Vector2i(2147483647, 2147483647)
var _highway_material := ShaderMaterial.new()


func _init() -> void:
	_highway_material.shader = preload("res://world/weather/regional_pavement.gdshader")


func set_weather_surface(field: WeatherField) -> void:
	_highway_material.set_shader_parameter("weather_surface", field.surface_texture)
	var bounds := field.bounds
	_highway_material.set_shader_parameter("weather_rect", Vector4(bounds.position.x, bounds.position.y, bounds.size.x, bounds.size.y))


func set_weather_origin(origin: Vector2) -> void:
	_highway_material.set_shader_parameter("weather_origin", origin)


func _exit_tree() -> void:
	for c: Vector2i in _active_cells:
		var node: Node3D = _active_cells[c]
		if is_instance_valid(node) and node.get_parent() == null:
			node.free()
	_active_cells.clear()


func build_from_snapshot(snapshot: RefCounted, exclude_rect: Rect2 = DEFAULT_EXCLUDE_RECT) -> void:
	_clear_all()
	_snapshot = snapshot
	_exclude_rect = exclude_rect
	if _snapshot == null:
		return

	var seen_subspans: Dictionary = {}

	# 1. Ingest all 14 approved backbone links from snapshot.plan.links
	var plan: Variant = _snapshot.get("plan")
	if plan != null:
		var bb_links: Variant = plan.get("links")
		if bb_links is Array:
			for link_var in bb_links:
				if not (link_var is Dictionary):
					continue
				var link: Dictionary = link_var
				var pts_var: Variant = link.get("path", PackedVector2Array())
				var pts: PackedVector2Array = pts_var if pts_var is PackedVector2Array else PackedVector2Array()
				if pts.size() < 2:
					continue
				var link_id := str(link.get("id", "backbone_%d" % _polylines_world.size()))
				var role := str(link.get("class", "backbone"))
				_polylines_world.append({
					"id": StringName(link_id),
					"points": pts,
					"speed_mps": 24.0,
					"road_class": role,
					"is_backbone": true,
				})
				_ingest_polyline_spans(pts, seen_subspans)

	# 2. Ingest non-ferry settlement links from settlement-network.json
	var net_data := _read_json(SETTLEMENT_NETWORK_PATH)
	var net_links: Variant = net_data.get("links", [])
	if net_links is Array:
		for link_var in net_links:
			if not (link_var is Dictionary):
				continue
			var link: Dictionary = link_var
			var link_class := str(link.get("class", "road"))
			if link_class == "ferry":
				continue
			var raw_pts: Variant = link.get("path_xz_m", [])
			if not (raw_pts is Array) or (raw_pts as Array).size() < 2:
				continue
			var pts := PackedVector2Array()
			for pair in raw_pts:
				if pair is Array and pair.size() >= 2:
					pts.append(Vector2(float(pair[0]), float(pair[1])))
			if pts.size() < 2:
				continue
			if link_class == "port_access" and _mostly_inside_rect(pts, _exclude_rect):
				continue
			var link_id := str(link.get("id", "settlement_%d" % _polylines_world.size()))
			_polylines_world.append({
				"id": StringName(link_id),
				"points": pts,
				"speed_mps": 18.0,
				"road_class": link_class,
				"is_backbone": false,
			})
			_ingest_polyline_spans(pts, seen_subspans)


func update_streaming(world_xz: Vector2, force: bool = false) -> void:
	if _snapshot == null:
		return
	var center := _cell_of(world_xz)
	if not force and center == _last_stream_cell and not _active_cells.is_empty():
		return
	_last_stream_cell = center

	var wanted: Dictionary = {}
	for dx in range(-1, 2):
		for dz in range(-1, 2):
			var c := Vector2i(center.x + dx, center.y + dz)
			if _cell_spans.has(c):
				wanted[c] = true

	var to_unload: Array[Vector2i] = []
	for c: Vector2i in _active_cells:
		if not wanted.has(c):
			to_unload.append(c)
	for c in to_unload:
		var node: Node3D = _active_cells[c]
		if is_instance_valid(node):
			if node.get_parent() == self:
				remove_child(node)
			node.queue_free()
		_active_cells.erase(c)

	for c: Vector2i in wanted:
		if not _active_cells.has(c):
			var cell_node := _build_cell_node(c, _cell_spans[c])
			add_child(cell_node)
			_active_cells[c] = cell_node


func ground_height_world(world_xz: Vector2) -> float:
	var nat_y := _sample_height(world_xz)
	var bkey := _bucket_of(world_xz)
	if not _height_buckets.has(bkey):
		return nat_y

	var best_dist := INF
	var best_span_y := nat_y
	var spans: Array = _height_buckets[bkey]
	for s_var in spans:
		var s: Array = s_var
		var a: Vector2 = s[0]
		var ab: Vector2 = s[1]
		var inv_len_sq := float(s[2])
		var h0 := float(s[3])
		var h1 := float(s[4])
		var t := clampf((world_xz - a).dot(ab) * inv_len_sq, 0.0, 1.0)
		var d := world_xz.distance_to(a + ab * t)
		if d < best_dist:
			best_dist = d
			best_span_y = lerpf(h0, h1, t)

	var max_reach := HIGHWAY_HALF_WIDTH_M + SHOULDER_WIDTH_M
	if best_dist > max_reach:
		return nat_y

	var crown_y := best_span_y + CROWN_HEIGHT_M
	if best_dist <= HIGHWAY_HALF_WIDTH_M:
		return crown_y - best_dist * CROWN_SLOPE

	var edge_y := crown_y - HIGHWAY_HALF_WIDTH_M * CROWN_SLOPE
	var blend := smoothstep(HIGHWAY_HALF_WIDTH_M, max_reach, best_dist)
	return lerpf(edge_y, nat_y, blend)


func get_all_highway_polylines_world() -> Array[Dictionary]:
	return _polylines_world.duplicate()


func _clear_all() -> void:
	for c: Vector2i in _active_cells:
		var node: Node3D = _active_cells[c]
		if is_instance_valid(node):
			if node.get_parent() == self:
				remove_child(node)
			node.queue_free()
	_active_cells.clear()
	_cell_spans.clear()
	_height_buckets.clear()
	_polylines_world.clear()
	_last_stream_cell = Vector2i(2147483647, 2147483647)


func _ingest_polyline_spans(pts: PackedVector2Array, seen_subspans: Dictionary) -> void:
	for i in range(pts.size() - 1):
		var a := pts[i]
		var b := pts[i + 1]
		var seg_len := a.distance_to(b)
		if seg_len < 1.0:
			continue
		var n_sub := maxi(1, ceili(seg_len / SUBSPAN_MAX_M))
		for si in range(n_sub):
			var p0 := a.lerp(b, float(si) / float(n_sub))
			var p1 := a.lerp(b, float(si + 1) / float(n_sub))
			var mid := (p0 + p1) * 0.5
			if _exclude_rect.has_point(mid):
				continue
			# Clip boundary-crossing sub-segment cleanly onto exclude_rect edge if one endpoint is inside
			if _exclude_rect.has_point(p0) != _exclude_rect.has_point(p1):
				var clipped := _clip_outside_rect(p0, p1, _exclude_rect)
				if clipped.size() == 2:
					p0 = clipped[0]
					p1 = clipped[1]
					mid = (p0 + p1) * 0.5
				if p0.distance_to(p1) < 2.0:
					continue

			var key := _span_dedup_key(p0, p1)
			if seen_subspans.has(key):
				continue
			seen_subspans[key] = true

			var h0 := _sample_height(p0)
			var h1 := _sample_height(p1)
			var ab := p1 - p0
			var len_sq := ab.length_squared()
			if len_sq < 1.0:
				continue
			var span := [p0, ab, 1.0 / len_sq, h0, h1]

			var cell := _cell_of(mid)
			if not _cell_spans.has(cell):
				_cell_spans[cell] = []
			_cell_spans[cell].append(span)

			var pad := HIGHWAY_HALF_WIDTH_M + SHOULDER_WIDTH_M + 4.0
			var min_b := _bucket_of(p0.min(p1) - Vector2(pad, pad))
			var max_b := _bucket_of(p0.max(p1) + Vector2(pad, pad))
			for bx in range(min_b.x, max_b.x + 1):
				for bz in range(min_b.y, max_b.y + 1):
					var bkey := Vector2i(bx, bz)
					if not _height_buckets.has(bkey):
						_height_buckets[bkey] = []
					_height_buckets[bkey].append(span)


func _build_cell_node(cell: Vector2i, spans: Array) -> Node3D:
	var root_node := Node3D.new()
	root_node.name = "HighwayCell_%d_%d" % [cell.x, cell.y]

	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var faces := PackedVector3Array()

	var hw := HIGHWAY_HALF_WIDTH_M
	var sh_w := hw + SHOULDER_WIDTH_M
	var edge_drop := hw * CROWN_SLOPE

	for s_var in spans:
		var s: Array = s_var
		var p0: Vector2 = s[0]
		var ab: Vector2 = s[1]
		var p1 := p0 + ab
		var seg_len := ab.length()
		if seg_len < 1.0:
			continue
		var dir := ab / seg_len
		var right := Vector2(-dir.y, dir.x)
		var h0 := float(s[3])
		var h1 := float(s[4])
		var crown0 := h0 + CROWN_HEIGHT_M
		var crown1 := h1 + CROWN_HEIGHT_M

		var c0 := Vector3(p0.x, crown0, p0.y)
		var c1 := Vector3(p1.x, crown1, p1.y)

		var l_edge0 := Vector3(p0.x - right.x * hw, crown0 - edge_drop, p0.y - right.y * hw)
		var l_edge1 := Vector3(p1.x - right.x * hw, crown1 - edge_drop, p1.y - right.y * hw)
		var r_edge0 := Vector3(p0.x + right.x * hw, crown0 - edge_drop, p0.y + right.y * hw)
		var r_edge1 := Vector3(p1.x + right.x * hw, crown1 - edge_drop, p1.y + right.y * hw)

		var l_sh0_xz := p0 - right * sh_w
		var l_sh1_xz := p1 - right * sh_w
		var r_sh0_xz := p0 + right * sh_w
		var r_sh1_xz := p1 + right * sh_w
		var l_sh0 := Vector3(l_sh0_xz.x, _sample_height(l_sh0_xz) - SHOULDER_DROP_M, l_sh0_xz.y)
		var l_sh1 := Vector3(l_sh1_xz.x, _sample_height(l_sh1_xz) - SHOULDER_DROP_M, l_sh1_xz.y)
		var r_sh0 := Vector3(r_sh0_xz.x, _sample_height(r_sh0_xz) - SHOULDER_DROP_M, r_sh0_xz.y)
		var r_sh1 := Vector3(r_sh1_xz.x, _sample_height(r_sh1_xz) - SHOULDER_DROP_M, r_sh1_xz.y)

		# Asphalt pavement
		_emit_quad_up_col(st, faces, l_edge0, c0, l_edge1, c1, ASPHALT_COLOR)
		_emit_quad_up_col(st, faces, c0, r_edge0, c1, r_edge1, ASPHALT_COLOR)

		# Sloped shoulders into terrain
		_emit_quad_up_col(st, faces, l_sh0, l_edge0, l_sh1, l_edge1, SHOULDER_COLOR)
		_emit_quad_up_col(st, faces, r_edge0, r_sh0, r_edge1, r_sh1, SHOULDER_COLOR)

		# Yellow dashed centerline markings (visual only)
		var dash_period := 12.0
		var dash_len := 4.5
		var cursor := 1.0
		while cursor + dash_len <= seg_len - 1.0:
			var t0 := cursor / seg_len
			var t1 := (cursor + dash_len) / seg_len
			var dp0 := p0.lerp(p1, t0)
			var dp1 := p0.lerp(p1, t1)
			var dy0 := lerpf(crown0, crown1, t0) + 0.018
			var dy1 := lerpf(crown0, crown1, t1) + 0.018
			_emit_quad_up(
				st,
				Vector3(dp0.x - right.x * 0.11, dy0, dp0.y - right.y * 0.11),
				Vector3(dp0.x + right.x * 0.11, dy0, dp0.y + right.y * 0.11),
				Vector3(dp1.x - right.x * 0.11, dy1, dp1.y - right.y * 0.11),
				Vector3(dp1.x + right.x * 0.11, dy1, dp1.y + right.y * 0.11),
				CENTERLINE_YELLOW
			)
			cursor += dash_period

	st.generate_normals()
	var mi := MeshInstance3D.new()
	mi.name = "Mesh"
	mi.mesh = st.commit()
	mi.material_override = _highway_material
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	root_node.add_child(mi)

	if not faces.is_empty():
		var body := StaticBody3D.new()
		body.name = "Collider"
		var shape := ConcavePolygonShape3D.new()
		shape.set_faces(faces)
		var col := CollisionShape3D.new()
		col.shape = shape
		body.add_child(col)
		root_node.add_child(body)

	return root_node


func _sample_height(world_xz: Vector2) -> float:
	if _snapshot != null:
		return float(_snapshot.call("height_at", world_xz))
	return 0.0


func _emit_quad_up(st: SurfaceTool, a: Vector3, b: Vector3, c: Vector3, d: Vector3, color: Color) -> void:
	_emit_tri_up(st, a, b, d, color)
	_emit_tri_up(st, a, d, c, color)


func _emit_quad_up_col(st: SurfaceTool, faces: PackedVector3Array, a: Vector3, b: Vector3, c: Vector3, d: Vector3, color: Color) -> void:
	_emit_tri_up_col(st, faces, a, b, d, color)
	_emit_tri_up_col(st, faces, a, d, c, color)


func _emit_tri_up(st: SurfaceTool, a: Vector3, b: Vector3, c: Vector3, color: Color) -> void:
	var flip := (b - a).cross(c - a).y > 0.0
	var v1 := c if flip else b
	var v2 := b if flip else c
	st.set_color(color)
	st.add_vertex(a)
	st.add_vertex(v1)
	st.add_vertex(v2)


func _emit_tri_up_col(st: SurfaceTool, faces: PackedVector3Array, a: Vector3, b: Vector3, c: Vector3, color: Color) -> void:
	var flip := (b - a).cross(c - a).y > 0.0
	var v1 := c if flip else b
	var v2 := b if flip else c
	st.set_color(color)
	st.add_vertex(a)
	st.add_vertex(v1)
	st.add_vertex(v2)
	faces.append(a)
	faces.append(v1)
	faces.append(v2)


static func _mostly_inside_rect(pts: PackedVector2Array, rect: Rect2) -> bool:
	var inside_count := 0
	for p in pts:
		if rect.has_point(p):
			inside_count += 1
	return inside_count * 2 >= pts.size()


static func _clip_outside_rect(a: Vector2, b: Vector2, rect: Rect2) -> Array[Vector2]:
	var d := b - a
	var t0 := 0.0
	var t1 := 1.0
	var p := [-d.x, d.x, -d.y, d.y]
	var q := [a.x - rect.position.x, rect.end.x - a.x, a.y - rect.position.y, rect.end.y - a.y]
	for i in range(4):
		if absf(p[i]) < 1e-8:
			if q[i] < 0.0:
				return [a, b]
		else:
			var t := float(q[i]) / float(p[i])
			if p[i] < 0.0:
				t0 = maxf(t0, t)
			else:
				t1 = minf(t1, t)
	if t0 > t1:
		return [a, b]
	# Keep the portion outside [t0, t1]
	if rect.has_point(a) and not rect.has_point(b):
		return [a.lerp(b, clampf(t1, 0.0, 1.0)), b]
	if rect.has_point(b) and not rect.has_point(a):
		return [a, a.lerp(b, clampf(t0, 0.0, 1.0))]
	return [a, b]


static func _span_dedup_key(a: Vector2, b: Vector2) -> String:
	var ax := roundi(a.x / 25.0)
	var az := roundi(a.y / 25.0)
	var bx := roundi(b.x / 25.0)
	var bz := roundi(b.y / 25.0)
	if ax < bx or (ax == bx and az <= bz):
		return "%d,%d|%d,%d" % [ax, az, bx, bz]
	return "%d,%d|%d,%d" % [bx, bz, ax, az]


static func _read_json(res_path: String) -> Dictionary:
	var f := FileAccess.open(res_path, FileAccess.READ)
	if f == null:
		return {}
	var parsed: Variant = JSON.parse_string(f.get_as_text())
	return parsed if parsed is Dictionary else {}


func _cell_of(xz: Vector2) -> Vector2i:
	return Vector2i(floori(xz.x / CELL_SIZE_M), floori(xz.y / CELL_SIZE_M))


func _bucket_of(xz: Vector2) -> Vector2i:
	return Vector2i(floori(xz.x / HEIGHT_BUCKET_M), floori(xz.y / HEIGHT_BUCKET_M))
