extends Node3D
## District-local 3D road network, graded terrain height sampler, chunked meshes,
## 3x3 cell collision streaming, traffic/GPS polylines, and spawn anchor for Gulf Port.

const Contract = preload("res://addons/city_layout/city_layout_contract.gd")
const WeatherField = preload("res://world/weather/weather_field.gd")

const ORIGIN_XZ_M := Vector2(-56000.0, 28000.0)
const CELL_SIZE_M := 400.0
const HEIGHT_BUCKET_M := 32.0
const SUBSPAN_MAX_M := 45.0

const CROWN_HEIGHT_M := 0.08
const CROWN_SLOPE := 0.02
const SHOULDER_WIDTH_M := 1.6
const SHOULDER_SLOPE := 0.04
const TIE_IN_WIDTH_M := 2.2
const APRON_EXTRA_M := 1.0
const APRON_DROP_M := 0.18

const ASPHALT_COLOR := Color("#363b40")
const SHOULDER_COLOR := Color("#8c897e")
const CENTERLINE_YELLOW := Color("#e2b84b")
const CENTERLINE_WHITE := Color("#d8d8d2")

var map_areas: Array[Dictionary] = []
var road_segments_local: Array[Dictionary] = []
var road_nodes_local: Dictionary = {}

var _terrain_height_world_fn: Callable = Callable()
var _height_buckets: Dictionary = {} # Vector2i -> Array[Dictionary]
var _visual_root: Node3D
var _collision_root: Node3D
var _cell_col_faces: Dictionary = {} # Vector2i -> PackedVector3Array
var _collision_cells: Dictionary = {} # Vector2i -> StaticBody3D
var _active_collision_cells: Dictionary = {} # Vector2i -> StaticBody3D
var _last_collision_cell := Vector2i(2147483647, 2147483647)
var _road_material := ShaderMaterial.new()


func _init() -> void:
	_road_material.shader = preload("res://world/weather/regional_pavement.gdshader")


func set_weather_surface(field: WeatherField) -> void:
	_road_material.set_shader_parameter("weather_surface", field.surface_texture)
	var bounds := field.bounds
	_road_material.set_shader_parameter("weather_rect", Vector4(bounds.position.x, bounds.position.y, bounds.size.x, bounds.size.y))


func set_weather_origin(origin: Vector2) -> void:
	_road_material.set_shader_parameter("weather_origin", origin)


func _exit_tree() -> void:
	for c: Vector2i in _collision_cells:
		var body: StaticBody3D = _collision_cells[c]
		if is_instance_valid(body) and body.get_parent() == null:
			body.free()
	_collision_cells.clear()
	_active_collision_cells.clear()


func build_from_layout(layout: Dictionary, terrain_height_world_fn: Callable) -> void:
	_clear_built()
	_terrain_height_world_fn = terrain_height_world_fn

	_visual_root = Node3D.new()
	_visual_root.name = "VisualCells"
	add_child(_visual_root)

	_collision_root = Node3D.new()
	_collision_root.name = "CollisionCells"
	add_child(_collision_root)

	var nodes: Array = layout.get("nodes", [])
	var edges: Array = layout.get("edges", [])

	var node_incident_half_w: Dictionary = {}
	for n_var in nodes:
		if not (n_var is Dictionary):
			continue
		var n: Dictionary = n_var
		var nid := str(n.get("id", ""))
		if nid.is_empty():
			continue
		var world_xz := Contract.to_vec2(n)
		var local_xz := world_xz - ORIGIN_XZ_M
		var elev := _sample_terrain_world(world_xz, float(n.get("elevation_m", 0.0)))
		road_nodes_local[nid] = {
			"id": nid,
			"xz": local_xz,
			"elev": elev,
			"degree": int(n.get("degree", 0)),
			"is_backbone": bool(n.get("is_backbone", false)),
			"attachment_id": str(n.get("attachment_id", "")),
		}
		node_incident_half_w[nid] = 0.0

	var cell_visual_st: Dictionary = {} # Vector2i -> SurfaceTool
	var cell_col_faces: Dictionary = {} # Vector2i -> PackedVector3Array

	for e_var in edges:
		if not (e_var is Dictionary):
			continue
		var e: Dictionary = e_var
		var eid := str(e.get("id", ""))
		var u_id := str(e.get("from_node_id", e.get("u", "")))
		var v_id := str(e.get("to_node_id", e.get("v", "")))
		if eid.is_empty() or not road_nodes_local.has(u_id) or not road_nodes_local.has(v_id) or u_id == v_id:
			continue

		var u_node: Dictionary = road_nodes_local[u_id]
		var v_node: Dictionary = road_nodes_local[v_id]
		var a_xz: Vector2 = u_node["xz"]
		var b_xz: Vector2 = v_node["xz"]
		var seg_len := a_xz.distance_to(b_xz)
		if seg_len < 0.5:
			continue

		var road_class := str(e.get("road_class", Contract.ROAD_CLASS_LOCAL))
		var spec := Contract.get_road_spec(road_class)
		var width_m := float(e.get("width_m", spec["width_m"]))
		var speed_mps := float(e.get("speed_mps", spec["speed_mps"]))
		var half_w := width_m * 0.5
		var is_bb := bool(e.get("is_backbone", false))

		node_incident_half_w[u_id] = maxf(float(node_incident_half_w[u_id]), half_w)
		node_incident_half_w[v_id] = maxf(float(node_incident_half_w[v_id]), half_w)

		road_segments_local.append({
			"id": eid,
			"from_id": u_id,
			"to_id": v_id,
			"a": a_xz,
			"b": b_xz,
			"width_m": width_m,
			"speed_mps": speed_mps,
			"road_class": road_class,
			"is_backbone": is_bb,
		})

		var dir := (b_xz - a_xz) / seg_len
		var right := Vector2(-dir.y, dir.x)
		map_areas.append({
			"kind": "road",
			"polygon": PackedVector2Array([
				a_xz - right * half_w,
				b_xz - right * half_w,
				b_xz + right * half_w,
				a_xz + right * half_w,
			]),
		})

		# Subdivide segment into <= 45 m sub-spans so roads drape smoothly over 1 km hills
		var n_sub := maxi(1, ceili(seg_len / SUBSPAN_MAX_M))
		var u_trim := (float(node_incident_half_w.get(u_id, half_w)) + 0.8) if int(u_node["degree"]) >= 2 else 0.0
		var v_trim := (float(node_incident_half_w.get(v_id, half_w)) + 0.8) if int(v_node["degree"]) >= 2 else 0.0
		var dash_period := 7.0
		var dash_len := 2.8
		var stripe_color := CENTERLINE_YELLOW if (is_bb or road_class == Contract.ROAD_CLASS_ARTERIAL) else CENTERLINE_WHITE

		for si in range(n_sub):
			var t0 := float(si) / float(n_sub)
			var t1 := float(si + 1) / float(n_sub)
			var p0 := a_xz.lerp(b_xz, t0)
			var p1 := a_xz.lerp(b_xz, t1)
			var h0 := _sample_terrain_local(p0)
			var h1 := _sample_terrain_local(p1)

			_register_height_span(p0, p1, h0, h1, half_w)

			var mid := (p0 + p1) * 0.5
			var cell := _cell_of(mid)
			var st := _get_cell_st(cell_visual_st, cell)
			var faces := _get_cell_faces(cell_col_faces, cell)

			_emit_road_subspan(st, faces, p0, p1, h0, h1, right, half_w)

			# Centerline dashes along sub-span (skip junction interiors)
			var s_start := maxf(t0 * seg_len, u_trim + 1.2)
			var s_end := minf(t1 * seg_len, seg_len - v_trim - 1.2)
			if s_end - s_start > 1.0:
				var cursor := ceilf(s_start / dash_period) * dash_period
				while cursor + dash_len <= s_end:
					var dt0 := cursor / seg_len
					var dt1 := (cursor + dash_len) / seg_len
					var dp0 := a_xz.lerp(b_xz, dt0)
					var dp1 := a_xz.lerp(b_xz, dt1)
					var dh0 := lerpf(h0, h1, (cursor - t0 * seg_len) / maxf(1e-3, (t1 - t0) * seg_len))
					var dh1 := lerpf(h0, h1, (cursor + dash_len - t0 * seg_len) / maxf(1e-3, (t1 - t0) * seg_len))
					_emit_quad_up(
						st,
						Vector3(dp0.x - right.x * 0.08, dh0 + CROWN_HEIGHT_M + 0.014, dp0.y - right.y * 0.08),
						Vector3(dp0.x + right.x * 0.08, dh0 + CROWN_HEIGHT_M + 0.014, dp0.y + right.y * 0.08),
						Vector3(dp1.x - right.x * 0.08, dh1 + CROWN_HEIGHT_M + 0.014, dp1.y - right.y * 0.08),
						Vector3(dp1.x + right.x * 0.08, dh1 + CROWN_HEIGHT_M + 0.014, dp1.y + right.y * 0.08),
						CENTERLINE_YELLOW if stripe_color == CENTERLINE_YELLOW else CENTERLINE_WHITE
					)
					cursor += dash_period

	# Emit solid junction pads at intersections (degree >= 2)
	for nid: String in road_nodes_local:
		var node: Dictionary = road_nodes_local[nid]
		if int(node["degree"]) < 2:
			continue
		var half_w := maxf(4.0, float(node_incident_half_w.get(nid, 5.25)))
		var n_xz: Vector2 = node["xz"]
		var nh: float = float(node["elev"])
		var cell := _cell_of(n_xz)
		var st := _get_cell_st(cell_visual_st, cell)
		var faces := _get_cell_faces(cell_col_faces, cell)
		_emit_junction_pad(st, faces, n_xz, nh, half_w)

	# Commit chunked visual meshes per 400x400 m cell
	var cell_keys := cell_visual_st.keys()
	cell_keys.sort_custom(func(a: Vector2i, b: Vector2i) -> bool:
		return a.y < b.y if a.y != b.y else a.x < b.x
	)
	for cell: Vector2i in cell_keys:
		var st: SurfaceTool = cell_visual_st[cell]
		st.generate_normals()
		var mi := MeshInstance3D.new()
		mi.name = "RoadCell_%d_%d" % [cell.x, cell.y]
		mi.mesh = st.commit()
		mi.material_override = _road_material
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		mi.visibility_range_end = 2600.0
		mi.visibility_range_end_margin = 150.0
		_visual_root.add_child(mi)

	# Store per-cell collision triangle faces; StaticBody3Ds are built lazily for the active 3x3 window
	for cell: Vector2i in cell_col_faces:
		var faces: PackedVector3Array = cell_col_faces[cell]
		if not faces.is_empty():
			_cell_col_faces[cell] = faces

	update_collision(Vector2.ZERO)


func update_collision(local_player_xz: Vector2) -> void:
	if _collision_root == null:
		return
	var center := _cell_of(local_player_xz)
	if center == _last_collision_cell and not _active_collision_cells.is_empty():
		return
	_last_collision_cell = center

	var wanted: Dictionary = {}
	for dx in range(-1, 2):
		for dz in range(-1, 2):
			var c := Vector2i(center.x + dx, center.y + dz)
			if _cell_col_faces.has(c):
				wanted[c] = true

	var to_remove: Array[Vector2i] = []
	for c: Vector2i in _active_collision_cells:
		if not wanted.has(c):
			to_remove.append(c)
	for c in to_remove:
		var body: StaticBody3D = _active_collision_cells[c]
		if body.get_parent() == _collision_root:
			_collision_root.remove_child(body)
		_active_collision_cells.erase(c)

	for c: Vector2i in wanted:
		if not _active_collision_cells.has(c):
			if not _collision_cells.has(c):
				var body := StaticBody3D.new()
				body.name = "RoadCol_%d_%d" % [c.x, c.y]
				var shape := ConcavePolygonShape3D.new()
				shape.set_faces(_cell_col_faces[c])
				var col := CollisionShape3D.new()
				col.shape = shape
				body.add_child(col)
				_collision_cells[c] = body
			var active_body: StaticBody3D = _collision_cells[c]
			if active_body.get_parent() == null:
				_collision_root.add_child(active_body)
			_active_collision_cells[c] = active_body


func road_height_at(local_xz: Vector2) -> Vector2:
	var bkey := _bucket_of(local_xz)
	var nat_y := _sample_terrain_local(local_xz)
	if not _height_buckets.has(bkey):
		return Vector2(INF, nat_y)

	var best_clearance := INF
	var best_dist := INF
	var best_half_w := 4.0
	var best_span_y := nat_y

	var spans: Array = _height_buckets[bkey]
	for s_var in spans:
		var s: Array = s_var
		var a: Vector2 = s[0]
		var ab: Vector2 = s[1]
		var inv_len_sq: float = float(s[2])
		var h0: float = float(s[3])
		var h1: float = float(s[4])
		var hw: float = float(s[5])

		var t := clampf((local_xz - a).dot(ab) * inv_len_sq, 0.0, 1.0)
		var closest := a + ab * t
		var d := local_xz.distance_to(closest)
		var clearance := d - hw
		if clearance < best_clearance:
			best_clearance = clearance
			best_dist = d
			best_half_w = hw
			best_span_y = lerpf(h0, h1, t)

	var hinge := best_half_w + SHOULDER_WIDTH_M
	if best_dist > hinge + TIE_IN_WIDTH_M:
		return Vector2(best_dist, nat_y)

	var crown_y := best_span_y + CROWN_HEIGHT_M
	var pavement_drop := minf(best_dist, best_half_w) * CROWN_SLOPE
	var shoulder_drop := clampf(best_dist - best_half_w, 0.0, SHOULDER_WIDTH_M) * SHOULDER_SLOPE
	var shoulder_edge_y := crown_y - best_half_w * CROWN_SLOPE - SHOULDER_WIDTH_M * SHOULDER_SLOPE
	var graded_y := crown_y - pavement_drop - shoulder_drop
	if best_dist > hinge:
		var blend := smoothstep(hinge, hinge + TIE_IN_WIDTH_M, best_dist)
		graded_y = lerpf(shoulder_edge_y, nat_y, blend)
	return Vector2(best_dist, graded_y)


func ground_height(local_xz: Vector2) -> float:
	return road_height_at(local_xz).y


func is_on_road(local_xz: Vector2, extra_margin: float = 1.5) -> bool:
	var bkey := _bucket_of(local_xz)
	if not _height_buckets.has(bkey):
		return false
	var spans: Array = _height_buckets[bkey]
	for s_var in spans:
		var s: Array = s_var
		var a: Vector2 = s[0]
		var ab: Vector2 = s[1]
		var inv_len_sq: float = float(s[2])
		var hw: float = float(s[5])
		var t := clampf((local_xz - a).dot(ab) * inv_len_sq, 0.0, 1.0)
		var d_sq := local_xz.distance_squared_to(a + ab * t)
		var limit := hw + SHOULDER_WIDTH_M + extra_margin
		if d_sq <= limit * limit:
			return true
	return false


func is_rect_on_road(center: Vector2, half_size: Vector2, rot_y: float, extra_margin: float = 1.6) -> bool:
	var ca := absf(cos(rot_y))
	var sa := absf(sin(rot_y))
	var pad := extra_margin + SHOULDER_WIDTH_M + 10.0
	var ext := Vector2(half_size.x * ca + half_size.y * sa + pad, half_size.x * sa + half_size.y * ca + pad)
	var min_b := _bucket_of(center - ext)
	var max_b := _bucket_of(center + ext)
	for bx in range(min_b.x, max_b.x + 1):
		for bz in range(min_b.y, max_b.y + 1):
			var bkey := Vector2i(bx, bz)
			if not _height_buckets.has(bkey):
				continue
			var spans: Array = _height_buckets[bkey]
			for s_var in spans:
				var s: Array = s_var
				var a: Vector2 = s[0]
				var ab: Vector2 = s[1]
				var hw: float = float(s[5])
				var la := (a - center).rotated(rot_y)
				var lb := (a + ab - center).rotated(rot_y)
				var d_sq := _segment_to_box_dist_sq(la, lb, half_size)
				var limit := hw + SHOULDER_WIDTH_M + extra_margin
				if d_sq <= limit * limit:
					return true
	return false


static func _segment_to_box_dist_sq(p0: Vector2, p1: Vector2, half_size: Vector2) -> float:
	# Exact Liang-Barsky clip to check segment vs [-half_size, +half_size] intersection.
	var d := p1 - p0
	var t0 := 0.0
	var t1 := 1.0
	var hit := true
	for axis in 2:
		var p_val := p0.x if axis == 0 else p0.y
		var d_val := d.x if axis == 0 else d.y
		var h_val := half_size.x if axis == 0 else half_size.y
		if absf(d_val) < 1e-8:
			if p_val < -h_val or p_val > h_val:
				hit = false
				break
		else:
			var inv_d := 1.0 / d_val
			var ta := (-h_val - p_val) * inv_d
			var tb := (h_val - p_val) * inv_d
			if ta > tb:
				var tmp := ta
				ta = tb
				tb = tmp
			t0 = maxf(t0, ta)
			t1 = minf(t1, tb)
			if t0 > t1:
				hit = false
				break
	if hit:
		return 0.0

	var best := minf(_point_to_box_dist_sq(p0, half_size), _point_to_box_dist_sq(p1, half_size))
	best = minf(best, _point_to_seg_dist_sq(Vector2(-half_size.x, -half_size.y), p0, p1))
	best = minf(best, _point_to_seg_dist_sq(Vector2(half_size.x, -half_size.y), p0, p1))
	best = minf(best, _point_to_seg_dist_sq(Vector2(half_size.x, half_size.y), p0, p1))
	best = minf(best, _point_to_seg_dist_sq(Vector2(-half_size.x, half_size.y), p0, p1))
	return best


static func _point_to_box_dist_sq(p: Vector2, half_size: Vector2) -> float:
	var dx := maxf(0.0, absf(p.x) - half_size.x)
	var dy := maxf(0.0, absf(p.y) - half_size.y)
	return dx * dx + dy * dy


static func _point_to_seg_dist_sq(p: Vector2, a: Vector2, b: Vector2) -> float:
	var ab := b - a
	var len_sq := ab.length_squared()
	if len_sq < 1e-8:
		return p.distance_squared_to(a)
	var t := clampf((p - a).dot(ab) / len_sq, 0.0, 1.0)
	return p.distance_squared_to(a + ab * t)


func get_traffic_polylines(max_radius_m: float = 2400.0) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var r2 := max_radius_m * max_radius_m
	for seg in road_segments_local:
		var a: Vector2 = seg["a"]
		var b: Vector2 = seg["b"]
		var mid := (a + b) * 0.5
		if mid.length_squared() > r2 and a.length_squared() > r2 and b.length_squared() > r2:
			continue
		var spec := Contract.get_road_spec(str(seg["road_class"]))
		var lane_offset := clampf(float(spec.get("lane_offset_m", 2.0)), 1.6, 2.8)
		out.append({
			"id": StringName(str(seg["id"])),
			"points": PackedVector2Array([a, b]),
			"speed_mps": float(seg["speed_mps"]),
			"lane_offset": lane_offset,
			"bidirectional": true,
		})
	return out


func get_spawn_anchor() -> Dictionary:
	# Find segments attached near Gulf Port Core (0, 0), preferring wide arterial/backbone avenues
	var candidates: Array[Dictionary] = []
	for seg in road_segments_local:
		var a: Vector2 = seg["a"]
		var b: Vector2 = seg["b"]
		var da := a.length()
		var db := b.length()
		if minf(da, db) > 600.0:
			continue
		var len_m := a.distance_to(b)
		if len_m < 45.0:
			continue
		var from_origin := da <= db
		var p_start := a if from_origin else b
		var p_end := b if from_origin else a
		var dir := (p_end - p_start).normalized()
		var score := float(seg["width_m"]) * 10.0 - minf(da, db) * 0.1 + minf(len_m, 500.0) * 0.05
		if str(seg["road_class"]) == Contract.ROAD_CLASS_ARTERIAL:
			score += 25.0
		candidates.append({
			"seg": seg,
			"start": p_start,
			"dir": dir,
			"len": len_m,
			"half_w": float(seg["width_m"]) * 0.5,
			"score": score,
		})

	candidates.sort_custom(func(x: Dictionary, y: Dictionary) -> bool:
		return float(x["score"]) > float(y["score"])
	)

	for c in candidates:
		var start: Vector2 = c["start"]
		var dir: Vector2 = c["dir"]
		var right := Vector2(-dir.y, dir.x)
		var half_w: float = float(c["half_w"])
		var seg_len: float = float(c["len"])
		for along_frac: float in [36.0, 48.0, 28.0, 62.0]:
			if along_frac + 14.0 > seg_len:
				continue
			for side_sign: float in [1.0, -1.0]:
				var verge_offset := half_w + SHOULDER_WIDTH_M + 1.6
				var p_xz := start + dir * along_frac + right * (side_sign * verge_offset)
				var pk_xz := start + dir * (along_frac + 6.5) + right * (side_sign * (half_w + 0.6))
				if not is_on_road(p_xz, 0.35):
					var player_yaw := atan2(-dir.x, -dir.y)
					var pickup_yaw := atan2(dir.x, dir.y)
					return {
						"player_xz": p_xz,
						"player_yaw": player_yaw,
						"pickup_xz": pk_xz,
						"pickup_yaw": pickup_yaw,
						"road_dir": dir,
					}

	# Deterministic fallback beside (0, 0)
	var fallback_dir := Vector2(1.0, 0.0)
	return {
		"player_xz": Vector2(36.0, 10.2),
		"player_yaw": atan2(-fallback_dir.x, -fallback_dir.y),
		"pickup_xz": Vector2(42.5, 7.6),
		"pickup_yaw": atan2(fallback_dir.x, fallback_dir.y),
		"road_dir": fallback_dir,
	}


func _clear_built() -> void:
	map_areas.clear()
	road_segments_local.clear()
	road_nodes_local.clear()
	_height_buckets.clear()
	for c: Vector2i in _collision_cells:
		var body: StaticBody3D = _collision_cells[c]
		if is_instance_valid(body):
			body.queue_free()
	_cell_col_faces.clear()
	_collision_cells.clear()
	_active_collision_cells.clear()
	_last_collision_cell = Vector2i(2147483647, 2147483647)
	if is_instance_valid(_visual_root):
		_visual_root.queue_free()
	if is_instance_valid(_collision_root):
		_collision_root.queue_free()
	_visual_root = null
	_collision_root = null


func _sample_terrain_world(world_xz: Vector2, fallback: float = 0.0) -> float:
	if _terrain_height_world_fn.is_valid():
		return float(_terrain_height_world_fn.call(world_xz))
	return fallback


func _sample_terrain_local(local_xz: Vector2) -> float:
	return _sample_terrain_world(ORIGIN_XZ_M + local_xz, 0.0)


func _register_height_span(p0: Vector2, p1: Vector2, h0: float, h1: float, half_w: float) -> void:
	var ab := p1 - p0
	var len_sq := ab.length_squared()
	if len_sq < 1e-4:
		return
	var span := [p0, ab, 1.0 / len_sq, h0, h1, half_w]
	var pad := half_w + SHOULDER_WIDTH_M + TIE_IN_WIDTH_M + 2.0
	var min_b := _bucket_of(p0.min(p1) - Vector2(pad, pad))
	var max_b := _bucket_of(p0.max(p1) + Vector2(pad, pad))
	for bx in range(min_b.x, max_b.x + 1):
		for bz in range(min_b.y, max_b.y + 1):
			var key := Vector2i(bx, bz)
			if not _height_buckets.has(key):
				_height_buckets[key] = []
			_height_buckets[key].append(span)


func _emit_road_subspan(
		st: SurfaceTool,
		faces: PackedVector3Array,
		p0: Vector2,
		p1: Vector2,
		h0: float,
		h1: float,
		right: Vector2,
		half_w: float
) -> void:
	var crown0 := h0 + CROWN_HEIGHT_M
	var crown1 := h1 + CROWN_HEIGHT_M
	var edge_drop := half_w * CROWN_SLOPE
	var sh_w := half_w + SHOULDER_WIDTH_M
	var sh_drop := edge_drop + SHOULDER_WIDTH_M * SHOULDER_SLOPE
	var ap_w := sh_w + APRON_EXTRA_M

	var c0 := Vector3(p0.x, crown0, p0.y)
	var c1 := Vector3(p1.x, crown1, p1.y)

	var l_edge0 := Vector3(p0.x - right.x * half_w, crown0 - edge_drop, p0.y - right.y * half_w)
	var l_edge1 := Vector3(p1.x - right.x * half_w, crown1 - edge_drop, p1.y - right.y * half_w)
	var r_edge0 := Vector3(p0.x + right.x * half_w, crown0 - edge_drop, p0.y + right.y * half_w)
	var r_edge1 := Vector3(p1.x + right.x * half_w, crown1 - edge_drop, p1.y + right.y * half_w)

	var l_sh0 := Vector3(p0.x - right.x * sh_w, crown0 - sh_drop, p0.y - right.y * sh_w)
	var l_sh1 := Vector3(p1.x - right.x * sh_w, crown1 - sh_drop, p1.y - right.y * sh_w)
	var r_sh0 := Vector3(p0.x + right.x * sh_w, crown0 - sh_drop, p0.y + right.y * sh_w)
	var r_sh1 := Vector3(p1.x + right.x * sh_w, crown1 - sh_drop, p1.y + right.y * sh_w)

	var l_ap0_xz := p0 - right * ap_w
	var l_ap1_xz := p1 - right * ap_w
	var r_ap0_xz := p0 + right * ap_w
	var r_ap1_xz := p1 + right * ap_w
	var l_ap0 := Vector3(l_ap0_xz.x, _sample_terrain_local(l_ap0_xz) - APRON_DROP_M, l_ap0_xz.y)
	var l_ap1 := Vector3(l_ap1_xz.x, _sample_terrain_local(l_ap1_xz) - APRON_DROP_M, l_ap1_xz.y)
	var r_ap0 := Vector3(r_ap0_xz.x, _sample_terrain_local(r_ap0_xz) - APRON_DROP_M, r_ap0_xz.y)
	var r_ap1 := Vector3(r_ap1_xz.x, _sample_terrain_local(r_ap1_xz) - APRON_DROP_M, r_ap1_xz.y)

	# Pavement (crowned 2% left & right)
	_emit_quad_up_col(st, faces, l_edge0, c0, l_edge1, c1, ASPHALT_COLOR)
	_emit_quad_up_col(st, faces, c0, r_edge0, c1, r_edge1, ASPHALT_COLOR)

	# Concrete shoulders (4% crossfall)
	_emit_quad_up_col(st, faces, l_sh0, l_edge0, l_sh1, l_edge1, SHOULDER_COLOR)
	_emit_quad_up_col(st, faces, r_edge0, r_sh0, r_edge1, r_sh1, SHOULDER_COLOR)

	# Curb / embankment apron skirts down below terrain (prevents floating asphalt gaps)
	_emit_quad_up(st, l_ap0, l_sh0, l_ap1, l_sh1, SHOULDER_COLOR.darkened(0.12))
	_emit_quad_up(st, r_sh0, r_ap0, r_sh1, r_ap1, SHOULDER_COLOR.darkened(0.12))


func _emit_junction_pad(
		st: SurfaceTool,
		faces: PackedVector3Array,
		center: Vector2,
		terrain_h: float,
		half_w: float
) -> void:
	var crown_y := terrain_h + CROWN_HEIGHT_M - 0.006
	var edge_y := crown_y - half_w * CROWN_SLOPE
	var sh_r := half_w + SHOULDER_WIDTH_M
	var sh_y := edge_y - SHOULDER_WIDTH_M * SHOULDER_SLOPE
	var c3 := Vector3(center.x, crown_y, center.y)
	var sides := 10
	for i in range(sides):
		var a0 := float(i) * TAU / float(sides)
		var a1 := float(i + 1) * TAU / float(sides)
		var d0 := Vector2.from_angle(a0)
		var d1 := Vector2.from_angle(a1)
		var p0 := Vector3(center.x + d0.x * half_w, edge_y, center.y + d0.y * half_w)
		var p1 := Vector3(center.x + d1.x * half_w, edge_y, center.y + d1.y * half_w)
		var s0 := Vector3(center.x + d0.x * sh_r, sh_y, center.y + d0.y * sh_r)
		var s1 := Vector3(center.x + d1.x * sh_r, sh_y, center.y + d1.y * sh_r)
		_emit_tri_up_col(st, faces, c3, p0, p1, ASPHALT_COLOR)
		_emit_quad_up_col(st, faces, p0, s0, p1, s1, SHOULDER_COLOR)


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


func _get_cell_st(map: Dictionary, cell: Vector2i) -> SurfaceTool:
	if not map.has(cell):
		var st := SurfaceTool.new()
		st.begin(Mesh.PRIMITIVE_TRIANGLES)
		map[cell] = st
	return map[cell]


func _get_cell_faces(map: Dictionary, cell: Vector2i) -> PackedVector3Array:
	if not map.has(cell):
		map[cell] = PackedVector3Array()
	return map[cell]


func _cell_of(xz: Vector2) -> Vector2i:
	return Vector2i(floori(xz.x / CELL_SIZE_M), floori(xz.y / CELL_SIZE_M))


func _bucket_of(xz: Vector2) -> Vector2i:
	return Vector2i(floori(xz.x / HEIGHT_BUCKET_M), floori(xz.y / HEIGHT_BUCKET_M))
