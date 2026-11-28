extends Node3D
## Populates and streams all 29 non-Gulf-Port regional settlements across 320 x 256 km
## with natural TerrainCityGrower street networks, weather-shaded 3D roads + trimesh
## colliders, street-aligned MultiMesh urban buildings, and local building colliders.

const TerrainCityGrower = preload("res://addons/city_layout/terrain_city_grower.gd")
const WeatherField = preload("res://world/weather/weather_field.gd")

const LOAD_RADIUS_M := 4500.0
const UNLOAD_RADIUS_M := 6000.0
const COLLISION_RADIUS_M := 260.0
const COLLISION_UNLOAD_M := 310.0
const HEIGHT_BUCKET_M := 250.0
const LOT_BUCKET_M := 160.0
const SUBSPAN_MAX_M := 65.0

const CROWN_HEIGHT_M := 0.08
const CROWN_SLOPE := 0.02
const SHOULDER_WIDTH_M := 1.6
const SHOULDER_DROP_M := 0.40

const ASPHALT_COLOR := Color("#363b40")
const SHOULDER_COLOR := Color("#8a8679")
const CENTERLINE_YELLOW := Color("#e2b84b")
const CENTERLINE_WHITE := Color("#d8d8d2")

const WALL_COLORS := [
	Color("#e4c6a0"),
	Color("#c9c6b0"),
	Color("#d6b3a0"),
	Color("#b0b9ad"),
	Color("#c2cfca"),
	Color("#dec88e"),
]
const ROOF_COLORS := [
	Color("#903f37"),
	Color("#656e68"),
	Color("#414f57"),
	Color("#ab8456"),
]

const ROLE_PROFILES := {
	"hub": {"radius_m": 2200.0, "max_segments": 220, "max_stories": 4, "story_h": 3.2},
	"town": {"radius_m": 1450.0, "max_segments": 130, "max_stories": 3, "story_h": 3.1},
	"coast_dock": {"radius_m": 1100.0, "max_segments": 90, "max_stories": 2, "story_h": 3.2},
	"village": {"radius_m": 850.0, "max_segments": 65, "max_stories": 2, "story_h": 3.0},
	"island": {"radius_m": 850.0, "max_segments": 65, "max_stories": 2, "story_h": 3.0},
}

const ROAD_WIDTHS_M := {
	"arterial": 12.0,
	"collector": 10.0,
	"local": 7.5,
}

var settlement_count := 0
var total_road_segments := 0

var _snapshot: RefCounted = null
var _world_seed := 88807732
var _cities: Array[Dictionary] = []
var _active_cities: Dictionary = {} # int (city_idx) -> Node3D
var _active_bodies: Dictionary = {} # String (lot_key) -> StaticBody3D
var _last_stream_xz := Vector2(INF, INF)
var _last_col_xz := Vector2(INF, INF)
var _road_material := ShaderMaterial.new()
var _bldg_material := StandardMaterial3D.new()
var _box_mesh := BoxMesh.new()


func _init() -> void:
	_road_material.shader = preload("res://world/weather/regional_pavement.gdshader")
	_bldg_material.vertex_color_use_as_albedo = true
	_bldg_material.roughness = 0.88
	_box_mesh.size = Vector3.ONE


func _exit_tree() -> void:
	for city_idx_var in _active_cities:
		var node: Node3D = _active_cities[city_idx_var]
		if is_instance_valid(node) and node.get_parent() == null:
			node.free()
	_active_cities.clear()
	for body_key in _active_bodies:
		var body: StaticBody3D = _active_bodies[body_key]
		if is_instance_valid(body) and body.get_parent() == null:
			body.free()
	_active_bodies.clear()


func set_weather_surface(field: WeatherField) -> void:
	_road_material.set_shader_parameter("weather_surface", field.surface_texture)
	var bounds := field.bounds
	_road_material.set_shader_parameter("weather_rect", Vector4(bounds.position.x, bounds.position.y, bounds.size.x, bounds.size.y))


func set_weather_origin(origin: Vector2) -> void:
	_road_material.set_shader_parameter("weather_origin", origin)


func build_from_snapshot(snapshot: RefCounted, sites: Array, highway_polylines: Array, world_seed: int) -> void:
	_clear_all()
	_snapshot = snapshot
	_world_seed = world_seed
	if _snapshot == null:
		return

	var height_fn := Callable(_snapshot, "height_at")
	var submerged_fn := Callable(_snapshot, "is_submerged")

	for site_var in sites:
		if not (site_var is Dictionary):
			continue
		var site: Dictionary = site_var
		var role := str(site.get("role", "village"))
		if not ROLE_PROFILES.has(role):
			continue
		var sid := str(site.get("id", ""))
		if sid == "port_104_156" or sid == "coast_dock_98_156":
			continue

		var pair: Array = site.get("position_xz_m", [0.0, 0.0])
		if pair.size() < 2:
			continue
		var center := Vector2(float(pair[0]), float(pair[1]))
		var profile: Dictionary = ROLE_PROFILES[role]
		var radius_m := float(profile["radius_m"])
		var max_segs := int(profile["max_segments"])
		var entry_dirs := _collect_entry_dirs(center, radius_m, highway_polylines)

		var grown: Dictionary = TerrainCityGrower.grow_settlement({
			"seed": world_seed ^ sid.hash(),
			"center_xz": center,
			"radius_m": radius_m,
			"max_segments": max_segs,
			"entry_dirs": entry_dirs,
			"height_at": height_fn,
			"is_submerged": submerged_fn,
			"grid_bias": 0.25,
			"ortho": 0.15,
			"radial_bias": 0.30,
		})

		var polylines: Array = grown.get("polylines_world", [])
		var raw_edges: Array = grown.get("edges", [])
		var raw_nodes: Array = grown.get("nodes", [])
		var bounds_var: Variant = grown.get("bounds", Rect2(center - Vector2.ONE * radius_m, Vector2.ONE * radius_m * 2.0))
		var city_bounds: Rect2 = bounds_var if bounds_var is Rect2 else Rect2(center - Vector2.ONE * radius_m, Vector2.ONE * radius_m * 2.0)

		var node_map := {}
		for n_var in raw_nodes:
			if n_var is Dictionary:
				var nid := str(n_var.get("id", ""))
				var xz_arr: Variant = n_var.get("xz_m", [0.0, 0.0])
				if xz_arr is Array and (xz_arr as Array).size() >= 2:
					node_map[nid] = Vector2(float(xz_arr[0]), float(xz_arr[1]))

		var segs: Array[Dictionary] = []
		var h_buckets: Dictionary = {}
		for e_var in raw_edges:
			if not (e_var is Dictionary):
				continue
			var u_id := str(e_var.get("from_node_id", ""))
			var v_id := str(e_var.get("to_node_id", ""))
			if not node_map.has(u_id) or not node_map.has(v_id):
				continue
			var a: Vector2 = node_map[u_id]
			var b: Vector2 = node_map[v_id]
			if a.distance_squared_to(b) < 4.0:
				continue
			var rc := str(e_var.get("road_class", "local"))
			var width_m := float(e_var.get("width_m", ROAD_WIDTHS_M.get(rc, 7.5)))
			var seg_rec := {
				"a": a,
				"b": b,
				"road_class": rc,
				"width_m": width_m,
				"half_w": width_m * 0.5,
			}
			segs.append(seg_rec)
			_index_segment_heights(a, b, width_m * 0.5, h_buckets)

		if segs.is_empty():
			continue

		var city_rec := {
			"idx": _cities.size(),
			"id": sid,
			"name": str(site.get("name", sid.capitalize())),
			"role": role,
			"center": center,
			"radius_m": radius_m,
			"bounds": city_bounds.grow(45.0),
			"polylines": polylines,
			"segments": segs,
			"height_buckets": h_buckets,
			"lots_built": false,
			"lots": [],
			"lot_buckets": {},
		}
		_cities.append(city_rec)
		total_road_segments += segs.size()

	settlement_count = _cities.size()


func update_streaming(world_xz: Vector2, walking: bool = true, force: bool = false) -> void:
	if _snapshot == null or _cities.is_empty():
		return

	if force or world_xz.distance_squared_to(_last_stream_xz) >= 120.0 * 120.0:
		_last_stream_xz = world_xz
		_reconcile_active_cities(world_xz)

	_reconcile_building_colliders(world_xz, walking, force)


func update_collision(world_xz: Vector2, walking: bool = true) -> void:
	update_streaming(world_xz, walking, false)


func ground_height_world(world_xz: Vector2) -> float:
	if _snapshot == null:
		return 0.0
	var nat_y := float(_snapshot.call("height_at", world_xz))
	for city in _cities:
		var bounds: Rect2 = city["bounds"]
		if not bounds.has_point(world_xz):
			continue
		var h_buckets: Dictionary = city["height_buckets"]
		var bkey := _bucket_of(world_xz, HEIGHT_BUCKET_M)
		if not h_buckets.has(bkey):
			continue
		var best_dist := INF
		var best_span_y := nat_y
		var best_hw := 5.0
		for s: Array in h_buckets[bkey]:
			var a: Vector2 = s[0]
			var ab: Vector2 = s[1]
			var inv_len_sq := float(s[2])
			var h0 := float(s[3])
			var h1 := float(s[4])
			var hw := float(s[5])
			var t := clampf((world_xz - a).dot(ab) * inv_len_sq, 0.0, 1.0)
			var d := world_xz.distance_to(a + ab * t)
			if d < best_dist:
				best_dist = d
				best_span_y = lerpf(h0, h1, t)
				best_hw = hw
		var max_reach := best_hw + SHOULDER_WIDTH_M
		if best_dist > max_reach:
			return nat_y
		var crown_y := best_span_y + CROWN_HEIGHT_M
		if best_dist <= best_hw:
			return crown_y - best_dist * CROWN_SLOPE
		var edge_y := crown_y - best_hw * CROWN_SLOPE
		var blend := smoothstep(best_hw, max_reach, best_dist)
		return lerpf(edge_y, nat_y, blend)
	return nat_y


func is_developed(world_xz: Vector2) -> bool:
	for city in _cities:
		if (city["bounds"] as Rect2).has_point(world_xz):
			if world_xz.distance_squared_to(city["center"]) <= float(city["radius_m"]) * float(city["radius_m"]):
				return true
	return false


func footprint_blocks(world_xz: Vector2) -> bool:
	for city in _cities:
		if not (city["bounds"] as Rect2).has_point(world_xz):
			continue
		var bkey := _bucket_of(world_xz, HEIGHT_BUCKET_M)
		var h_buckets: Dictionary = city["height_buckets"]
		if h_buckets.has(bkey):
			for s: Array in h_buckets[bkey]:
				var a: Vector2 = s[0]
				var ab: Vector2 = s[1]
				var inv_len_sq := float(s[2])
				var hw := float(s[5])
				var t := clampf((world_xz - a).dot(ab) * inv_len_sq, 0.0, 1.0)
				if world_xz.distance_to(a + ab * t) <= hw + 22.0:
					return true
		if bool(city["lots_built"]):
			var lkey := _bucket_of(world_xz, LOT_BUCKET_M)
			var l_buckets: Dictionary = city["lot_buckets"]
			for dx in range(-1, 2):
				for dz in range(-1, 2):
					var nk := lkey + Vector2i(dx, dz)
					if not l_buckets.has(nk):
						continue
					for lot: Dictionary in l_buckets[nk]:
						var c: Vector2 = lot["center"]
						var r := float(lot["radius"]) + 1.5
						if c.distance_squared_to(world_xz) <= r * r:
							return true
	return false


func get_all_city_networks_for_map() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for city in _cities:
		out.append({
			"id": city["id"],
			"name": city["name"],
			"role": city["role"],
			"center": city["center"],
			"bounds": city["bounds"],
			"polylines": city["polylines"],
		})
	return out


func _reconcile_active_cities(world_xz: Vector2) -> void:
	var load_r2 := LOAD_RADIUS_M * LOAD_RADIUS_M
	var unload_r2 := UNLOAD_RADIUS_M * UNLOAD_RADIUS_M

	var to_unload: Array[int] = []
	for c_idx_var in _active_cities.keys():
		var c_idx := int(c_idx_var)
		var city := _cities[c_idx]
		var r := float(city["radius_m"])
		var d2 := world_xz.distance_squared_to(city["center"])
		if d2 > (UNLOAD_RADIUS_M + r) * (UNLOAD_RADIUS_M + r) and d2 > unload_r2:
			to_unload.append(c_idx)

	for c_idx in to_unload:
		var node: Node3D = _active_cities[c_idx]
		_active_cities.erase(c_idx)
		if is_instance_valid(node):
			if node.get_parent() == self:
				remove_child(node)
			node.queue_free()

	for c_idx in range(_cities.size()):
		if _active_cities.has(c_idx):
			continue
		var city := _cities[c_idx]
		var r := float(city["radius_m"])
		var eff_r := LOAD_RADIUS_M + r * 0.5
		if world_xz.distance_squared_to(city["center"]) <= eff_r * eff_r or world_xz.distance_squared_to(city["center"]) <= load_r2:
			var node := _build_city_node(city)
			add_child(node)
			_active_cities[c_idx] = node


func _reconcile_building_colliders(world_xz: Vector2, walking: bool, force: bool) -> void:
	if not walking:
		if not _active_bodies.is_empty():
			for key in _active_bodies.keys():
				var body: StaticBody3D = _active_bodies[key]
				if is_instance_valid(body):
					if body.get_parent() == self:
						remove_child(body)
					body.queue_free()
			_active_bodies.clear()
		_last_col_xz = Vector2(INF, INF)
		return

	if not force and world_xz.distance_squared_to(_last_col_xz) < 35.0 * 35.0:
		return
	_last_col_xz = world_xz

	var keep: Dictionary = {}
	var r2 := COLLISION_RADIUS_M * COLLISION_RADIUS_M
	for c_idx_var in _active_cities.keys():
		var city := _cities[int(c_idx_var)]
		if not bool(city["lots_built"]):
			continue
		var lkey := _bucket_of(world_xz, LOT_BUCKET_M)
		var l_buckets: Dictionary = city["lot_buckets"]
		for dx in range(-2, 3):
			for dz in range(-2, 3):
				var nk := lkey + Vector2i(dx, dz)
				if not l_buckets.has(nk):
					continue
				for lot: Dictionary in l_buckets[nk]:
					var center: Vector2 = lot["center"]
					if center.distance_squared_to(world_xz) > r2:
						continue
					var bkey := str(lot["key"])
					keep[bkey] = true
					if _active_bodies.has(bkey):
						continue
					var body := StaticBody3D.new()
					body.name = "Col_%s" % bkey.validate_node_name()
					body.position = lot["col_pos"]
					body.rotation.y = float(lot["rot_y"])
					var shape := BoxShape3D.new()
					shape.size = lot["col_size"]
					var col := CollisionShape3D.new()
					col.shape = shape
					body.add_child(col)
					add_child(body)
					_active_bodies[bkey] = body

	var remove_keys: Array[String] = []
	for bkey_var in _active_bodies.keys():
		var bkey := str(bkey_var)
		if not keep.has(bkey):
			var body: StaticBody3D = _active_bodies[bkey]
			if is_instance_valid(body):
				var b_xz := Vector2(body.position.x, body.position.z)
				if b_xz.distance_squared_to(world_xz) > COLLISION_UNLOAD_M * COLLISION_UNLOAD_M:
					remove_keys.append(bkey)
	for bkey in remove_keys:
		var body: StaticBody3D = _active_bodies[bkey]
		_active_bodies.erase(bkey)
		if is_instance_valid(body):
			if body.get_parent() == self:
				remove_child(body)
			body.queue_free()


func _build_city_node(city: Dictionary) -> Node3D:
	if not bool(city["lots_built"]):
		_populate_city_lots(city)

	var city_node := Node3D.new()
	city_node.name = ("City_%s" % str(city["id"])).validate_node_name()

	# 1. Build merged city roads mesh + trimesh collider
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var faces := PackedVector3Array()

	for seg: Dictionary in city["segments"]:
		var a: Vector2 = seg["a"]
		var b: Vector2 = seg["b"]
		var hw := float(seg["half_w"])
		var rc := str(seg["road_class"])
		var seg_len := a.distance_to(b)
		var n_sub := maxi(1, ceili(seg_len / SUBSPAN_MAX_M))
		for si in range(n_sub):
			var p0 := a.lerp(b, float(si) / float(n_sub))
			var p1 := a.lerp(b, float(si + 1) / float(n_sub))
			_emit_road_span(st, faces, p0, p1, hw, rc)

	st.generate_normals()
	var road_mi := MeshInstance3D.new()
	road_mi.name = "CityRoadsMesh"
	road_mi.mesh = st.commit()
	road_mi.material_override = _road_material
	road_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	city_node.add_child(road_mi)

	if not faces.is_empty():
		var body := StaticBody3D.new()
		body.name = "CityRoadsCollider"
		var shape := ConcavePolygonShape3D.new()
		shape.set_faces(faces)
		var col := CollisionShape3D.new()
		col.shape = shape
		body.add_child(col)
		city_node.add_child(body)

	# 2. Build MultiMesh urban buildings (walls + roofs)
	var lots: Array = city["lots"]
	if not lots.is_empty():
		var wall_mm := MultiMesh.new()
		wall_mm.transform_format = MultiMesh.TRANSFORM_3D
		wall_mm.use_colors = true
		wall_mm.mesh = _box_mesh
		wall_mm.instance_count = lots.size()

		var roof_mm := MultiMesh.new()
		roof_mm.transform_format = MultiMesh.TRANSFORM_3D
		roof_mm.use_colors = true
		roof_mm.mesh = _box_mesh
		roof_mm.instance_count = lots.size()

		for i in range(lots.size()):
			var lot: Dictionary = lots[i]
			wall_mm.set_instance_transform(i, lot["wall_xform"])
			wall_mm.set_instance_color(i, lot["wall_color"])
			roof_mm.set_instance_transform(i, lot["roof_xform"])
			roof_mm.set_instance_color(i, lot["roof_color"])

		var walls_mi := MultiMeshInstance3D.new()
		walls_mi.name = "CityWalls"
		walls_mi.multimesh = wall_mm
		walls_mi.material_override = _bldg_material
		walls_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		city_node.add_child(walls_mi)

		var roofs_mi := MultiMeshInstance3D.new()
		roofs_mi.name = "CityRoofs"
		roofs_mi.multimesh = roof_mm
		roofs_mi.material_override = _bldg_material
		roofs_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		city_node.add_child(roofs_mi)

	return city_node


func _populate_city_lots(city: Dictionary) -> void:
	city["lots_built"] = true
	var lots: Array = []
	var lot_buckets: Dictionary = {}
	var occupied: Dictionary = {}
	var center: Vector2 = city["center"]
	var radius_m := float(city["radius_m"])
	var role := str(city["role"])
	var profile: Dictionary = ROLE_PROFILES.get(role, ROLE_PROFILES["village"])
	var max_stories := int(profile["max_stories"])
	var story_h := float(profile["story_h"])
	var h_buckets: Dictionary = city["height_buckets"]

	var rng := RandomNumberGenerator.new()
	rng.seed = _world_seed ^ str(city["id"]).hash() ^ 0x51A7

	for seg: Dictionary in city["segments"]:
		var a: Vector2 = seg["a"]
		var b: Vector2 = seg["b"]
		var ab := b - a
		var seg_len := ab.length()
		if seg_len < 24.0:
			continue
		var dir := ab / seg_len
		var right := Vector2(-dir.y, dir.x)
		var hw := float(seg["half_w"])

		for side_sign: float in [-1.0, 1.0]:
			var outward := -right * side_sign
			var cursor := 11.0
			while cursor + 12.0 <= seg_len - 11.0:
				var lot_w := rng.randf_range(10.0, 17.5)
				var lot_d := rng.randf_range(10.0, 14.5)
				if cursor + lot_w > seg_len - 10.0:
					break
				var setback := hw + SHOULDER_WIDTH_M + 1.6 + lot_d * 0.5
				var lot_center := a + dir * (cursor + lot_w * 0.5) + right * (side_sign * setback)
				cursor += lot_w + rng.randf_range(1.6, 3.8)

				var dist_norm := clampf(lot_center.distance_to(center) / maxf(200.0, radius_m), 0.0, 1.0)
				if dist_norm > 0.72 and rng.randf() < (dist_norm - 0.60):
					continue
				if bool(_snapshot.call("is_submerged", lot_center)):
					continue

				var rot_y := atan2(outward.x, outward.y)
				var corners := [
					lot_center,
					lot_center + Vector2(-lot_w * 0.5, -lot_d * 0.5).rotated(-rot_y),
					lot_center + Vector2(lot_w * 0.5, -lot_d * 0.5).rotated(-rot_y),
					lot_center + Vector2(lot_w * 0.5, lot_d * 0.5).rotated(-rot_y),
					lot_center + Vector2(-lot_w * 0.5, lot_d * 0.5).rotated(-rot_y),
				]
				var blocked := false
				var y_min := INF
				var y_max := -INF
				for pt: Vector2 in corners:
					if _is_near_city_road(pt, h_buckets, 1.0) or bool(_snapshot.call("is_submerged", pt)):
						blocked = true
						break
					var h := ground_height_world(pt)
					if h <= 0.10:
						blocked = true
						break
					y_min = minf(y_min, h)
					y_max = maxf(y_max, h)
				if blocked or y_max - y_min > 2.8:
					continue

				var lot_radius := Vector2(lot_w * 0.5, lot_d * 0.5).length()
				if _overlaps_occupied(lot_center, lot_radius + 1.5, occupied):
					continue
				_add_occupied(lot_center, lot_radius, occupied)

				var core_bias := 1.0 - dist_norm
				var stories := clampi(roundi(lerpf(1.0, float(max_stories), core_bias * rng.randf_range(0.55, 1.05))), 1, max_stories)
				var total_h := float(stories) * story_h + rng.randf_range(0.2, 0.7)
				var base_y := y_min - 0.20
				var mid_y := (base_y + y_max + total_h) * 0.5
				var bldg_h := (y_max + total_h) - base_y

				var basis_rot := Basis(Vector3.UP, rot_y)
				var wall_xform := Transform3D(
					basis_rot * Basis.from_scale(Vector3(lot_w, bldg_h, lot_d)),
					Vector3(lot_center.x, mid_y, lot_center.y)
				)
				var roof_xform := Transform3D(
					basis_rot * Basis.from_scale(Vector3(lot_w + 0.45, 0.40, lot_d + 0.45)),
					Vector3(lot_center.x, y_max + total_h + 0.20, lot_center.y)
				)
				var lot_rec := {
					"key": "%s_%d" % [str(city["id"]), lots.size()],
					"center": lot_center,
					"radius": lot_radius,
					"rot_y": rot_y,
					"col_pos": Vector3(lot_center.x, mid_y, lot_center.y),
					"col_size": Vector3(lot_w, bldg_h, lot_d),
					"wall_xform": wall_xform,
					"roof_xform": roof_xform,
					"wall_color": WALL_COLORS[rng.randi_range(0, WALL_COLORS.size() - 1)],
					"roof_color": ROOF_COLORS[rng.randi_range(0, ROOF_COLORS.size() - 1)],
				}
				lots.append(lot_rec)
				var lkey := _bucket_of(lot_center, LOT_BUCKET_M)
				if not lot_buckets.has(lkey):
					lot_buckets[lkey] = []
				lot_buckets[lkey].append(lot_rec)

	city["lots"] = lots
	city["lot_buckets"] = lot_buckets


func _emit_road_span(st: SurfaceTool, faces: PackedVector3Array, p0: Vector2, p1: Vector2, hw: float, road_class: String) -> void:
	var ab := p1 - p0
	var seg_len := ab.length()
	if seg_len < 1.0:
		return
	var dir := ab / seg_len
	var right := Vector2(-dir.y, dir.x)
	var sh_w := hw + SHOULDER_WIDTH_M
	var edge_drop := hw * CROWN_SLOPE

	var h0 := _sample_height(p0)
	var h1 := _sample_height(p1)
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

	_emit_quad_up_col(st, faces, l_edge0, c0, l_edge1, c1, ASPHALT_COLOR)
	_emit_quad_up_col(st, faces, c0, r_edge0, c1, r_edge1, ASPHALT_COLOR)
	_emit_quad_up_col(st, faces, l_sh0, l_edge0, l_sh1, l_edge1, SHOULDER_COLOR)
	_emit_quad_up_col(st, faces, r_edge0, r_sh0, r_edge1, r_sh1, SHOULDER_COLOR)

	if road_class == "arterial" or road_class == "collector":
		var line_color := CENTERLINE_YELLOW if road_class == "arterial" else CENTERLINE_WHITE
		var dash_period := 10.0
		var dash_len := 3.8
		var cursor := 1.5
		while cursor + dash_len <= seg_len - 1.5:
			var t0 := cursor / seg_len
			var t1 := (cursor + dash_len) / seg_len
			var dp0 := p0.lerp(p1, t0)
			var dp1 := p0.lerp(p1, t1)
			var dy0 := lerpf(crown0, crown1, t0) + 0.016
			var dy1 := lerpf(crown0, crown1, t1) + 0.016
			_emit_quad_up(
				st,
				Vector3(dp0.x - right.x * 0.09, dy0, dp0.y - right.y * 0.09),
				Vector3(dp0.x + right.x * 0.09, dy0, dp0.y + right.y * 0.09),
				Vector3(dp1.x - right.x * 0.09, dy1, dp1.y - right.y * 0.09),
				Vector3(dp1.x + right.x * 0.09, dy1, dp1.y + right.y * 0.09),
				line_color
			)
			cursor += dash_period


func _collect_entry_dirs(center: Vector2, radius_m: float, highway_polylines: Array) -> Array[Vector2]:
	var dirs: Array[Vector2] = []
	var check_r2 := (radius_m * 1.45) * (radius_m * 1.45)
	for poly_var in highway_polylines:
		if not (poly_var is Dictionary):
			continue
		var pts_var: Variant = poly_var.get("points", PackedVector2Array())
		if not (pts_var is PackedVector2Array):
			continue
		var pts: PackedVector2Array = pts_var
		if pts.size() < 2:
			continue
		var best_idx := -1
		var best_d2 := check_r2
		for i in range(pts.size()):
			var d2 := pts[i].distance_squared_to(center)
			if d2 < best_d2:
				best_d2 = d2
				best_idx = i
		if best_idx < 0:
			continue
		if best_idx > 0:
			var d_prev := (pts[best_idx - 1] - pts[best_idx]).normalized()
			if d_prev.length_squared() > 0.1:
				_append_unique_dir(dirs, d_prev)
		if best_idx + 1 < pts.size():
			var d_next := (pts[best_idx + 1] - pts[best_idx]).normalized()
			if d_next.length_squared() > 0.1:
				_append_unique_dir(dirs, d_next)
	return dirs


func _append_unique_dir(dirs: Array[Vector2], d: Vector2) -> void:
	for existing in dirs:
		if existing.dot(d) > 0.94:
			return
	dirs.append(d)


func _index_segment_heights(a: Vector2, b: Vector2, half_w: float, buckets: Dictionary) -> void:
	var ab := b - a
	var len_sq := ab.length_squared()
	if len_sq < 1.0:
		return
	var h0 := _sample_height(a)
	var h1 := _sample_height(b)
	var span := [a, ab, 1.0 / len_sq, h0, h1, half_w]
	var pad := half_w + SHOULDER_WIDTH_M + 4.0
	var min_b := _bucket_of(a.min(b) - Vector2(pad, pad), HEIGHT_BUCKET_M)
	var max_b := _bucket_of(a.max(b) + Vector2(pad, pad), HEIGHT_BUCKET_M)
	for bx in range(min_b.x, max_b.x + 1):
		for bz in range(min_b.y, max_b.y + 1):
			var bkey := Vector2i(bx, bz)
			if not buckets.has(bkey):
				buckets[bkey] = []
			buckets[bkey].append(span)


func _is_near_city_road(pt: Vector2, h_buckets: Dictionary, margin: float) -> bool:
	var bkey := _bucket_of(pt, HEIGHT_BUCKET_M)
	if not h_buckets.has(bkey):
		return false
	for s: Array in h_buckets[bkey]:
		var a: Vector2 = s[0]
		var ab: Vector2 = s[1]
		var inv_len_sq := float(s[2])
		var hw := float(s[5])
		var t := clampf((pt - a).dot(ab) * inv_len_sq, 0.0, 1.0)
		if pt.distance_to(a + ab * t) <= hw + SHOULDER_WIDTH_M + margin:
			return true
	return false


func _overlaps_occupied(center: Vector2, min_radius: float, occupied: Dictionary) -> bool:
	var cell := _bucket_of(center, 60.0)
	for dx in range(-1, 2):
		for dz in range(-1, 2):
			var c := cell + Vector2i(dx, dz)
			if not occupied.has(c):
				continue
			for item: Array in occupied[c]:
				var sep := min_radius + float(item[1])
				if center.distance_squared_to(item[0]) < sep * sep * 0.72:
					return true
	return false


func _add_occupied(center: Vector2, radius: float, occupied: Dictionary) -> void:
	var cell := _bucket_of(center, 60.0)
	if not occupied.has(cell):
		occupied[cell] = []
	occupied[cell].append([center, radius])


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


func _bucket_of(xz: Vector2, size_m: float) -> Vector2i:
	return Vector2i(floori(xz.x / size_m), floori(xz.y / size_m))


func _clear_all() -> void:
	for c_idx_var in _active_cities.keys():
		var node: Node3D = _active_cities[c_idx_var]
		if is_instance_valid(node):
			if node.get_parent() == self:
				remove_child(node)
			node.queue_free()
	_active_cities.clear()
	for bkey_var in _active_bodies.keys():
		var body: StaticBody3D = _active_bodies[bkey_var]
		if is_instance_valid(body):
			if body.get_parent() == self:
				remove_child(body)
			body.queue_free()
	_active_bodies.clear()
	_cities.clear()
	settlement_count = 0
	total_road_segments = 0
	_last_stream_xz = Vector2(INF, INF)
	_last_col_xz = Vector2(INF, INF)
