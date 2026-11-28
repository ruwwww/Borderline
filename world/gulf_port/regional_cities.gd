extends Node3D
## Populates and streams all 29 non-Gulf-Port regional settlements across 320 x 256 km
## with natural TerrainCityGrower street networks, weather-shaded 3D roads + trimesh
## colliders, mathematical OBB-vs-road clearance, Tier-1 Gulf Harbor skyline proxies
## (walls + roofs + five-foot-way veranda canopies), and Tier-2 baked GI EnterableBuildings.

const TerrainCityGrower = preload("res://addons/city_layout/terrain_city_grower.gd")
const WeatherField = preload("res://world/weather/weather_field.gd")
const Enterable = preload("res://addons/enterable_buildings/enterable_building.gd")
const Plan = preload("res://addons/enterable_buildings/floor_plan.gd")

const LOAD_RADIUS_M := 5500.0
const UNLOAD_RADIUS_M := 7000.0
const COLLISION_RADIUS_M := 260.0
const COLLISION_UNLOAD_M := 310.0
const ENTERABLE_LOAD_RADIUS_M := 220.0
const ENTERABLE_UNLOAD_RADIUS_M := 270.0
const MAX_ACTIVE_ENTERABLES := 24
const HEIGHT_BUCKET_M := 60.0
const LOT_BUCKET_M := 160.0
const SUBSPAN_MAX_M := 65.0

const CROWN_HEIGHT_M := 0.08
const CROWN_SLOPE := 0.02
const SHOULDER_WIDTH_M := 1.6
const SHOULDER_DROP_M := 0.40
const HIGHWAY_HALF_WIDTH_M := 7.0
const HIGHWAY_SHOULDER_M := 2.5
const ROAD_CLEARANCE_MARGIN_M := 1.8
const LOT_SPACING_M := 1.6
const FLOOR_LIP := 0.01
const MAX_FOUNDATION_DROP_M := 2.8

const ASPHALT_COLOR := Color("#363b40")
const SHOULDER_COLOR := Color("#8a8679")
const CENTERLINE_YELLOW := Color("#e2b84b")
const CENTERLINE_WHITE := Color("#d8d8d2")
const VERANDA_COLOR := Color("#cdc4b2")

const KIT_IDS := [
	"office",
	"hotel",
	"apartment",
	"civic_grocer",
	"civic_office",
	"shophouse",
	"shophouse_single",
]

const WALL_COLORS := [
	Color("#e2d4b7"),
	Color("#d5ab74"),
	Color("#c67e5c"),
	Color("#b4c2b1"),
	Color("#dec88e"),
	Color("#c5baa5"),
	Color("#9fb3ad"),
]

const ROOF_COLORS := [
	Color("#9c4f3b"),
	Color("#3e5c58"),
	Color("#b35e43"),
	Color("#6c7675"),
	Color("#8c683d"),
]

const ROLE_PROFILES := {
	"hub": {
		"radius_m": 4200.0,
		"max_segments": 620,
		"caps": [26, 10, 5],
		"base_lengths_m": [240.0, 140.0, 85.0],
		"max_bridge_m": 320.0,
		"max_stories": 5,
	},
	"town": {
		"radius_m": 2800.0,
		"max_segments": 360,
		"caps": [20, 8, 5],
		"base_lengths_m": [215.0, 130.0, 78.0],
		"max_bridge_m": 240.0,
		"max_stories": 3,
	},
	"coast_dock": {
		"radius_m": 2100.0,
		"max_segments": 240,
		"caps": [15, 7, 4],
		"base_lengths_m": [195.0, 120.0, 72.0],
		"max_bridge_m": 200.0,
		"max_stories": 2,
	},
	"village": {
		"radius_m": 1550.0,
		"max_segments": 160,
		"caps": [12, 6, 4],
		"base_lengths_m": [175.0, 110.0, 68.0],
		"max_bridge_m": 180.0,
		"max_stories": 2,
	},
	"island": {
		"radius_m": 1550.0,
		"max_segments": 160,
		"caps": [12, 6, 4],
		"base_lengths_m": [175.0, 110.0, 68.0],
		"max_bridge_m": 180.0,
		"max_stories": 2,
	},
}

const ROAD_WIDTHS_M := {
	"arterial": 12.0,
	"collector": 10.0,
	"local": 7.5,
}

var settlement_count := 0
var total_road_segments := 0
var active_enterable_count := 0
var active_interior: Node3D = null

var _snapshot: RefCounted = null
var _world_seed := 88807732
var _kit_plans: Dictionary = {}
var _cities: Array[Dictionary] = []
var _active_cities: Dictionary = {} # int (city_idx) -> Node3D
var _active_bodies: Dictionary = {} # String (lot_key) -> StaticBody3D
var _active_enterables: Dictionary = {} # String (lot_key) -> {node: Enterable, city_idx: int, slot: int}
var _light_states: Dictionary = {} # String (lot_key) -> Dictionary
var _last_stream_xz := Vector2(INF, INF)
var _last_col_xz := Vector2(INF, INF)
var _last_enterable_xz := Vector2(INF, INF)
var _gi_exposure := 1.0
var _next_span_id := 1
var _road_material := ShaderMaterial.new()
var _bldg_material := StandardMaterial3D.new()
var _box_mesh := BoxMesh.new()


func _init() -> void:
	_road_material.shader = preload("res://world/weather/regional_pavement.gdshader")
	_bldg_material.vertex_color_use_as_albedo = true
	_bldg_material.roughness = 0.88
	_box_mesh.size = Vector3.ONE


func _exit_tree() -> void:
	for bkey_var in _active_enterables.keys():
		var rec: Dictionary = _active_enterables[bkey_var]
		var b: Node3D = rec.get("node", null)
		if is_instance_valid(b) and b.get_parent() == null:
			b.free()
	_active_enterables.clear()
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


func set_gi_exposure(exposure: float) -> void:
	_gi_exposure = exposure
	for rec_var in _active_enterables.values():
		var rec: Dictionary = rec_var
		var b: Node3D = rec.get("node", null)
		if is_instance_valid(b) and b.has_method("set_gi_exposure"):
			b.call("set_gi_exposure", exposure)


func build_from_snapshot(snapshot: RefCounted, sites: Array, highway_polylines: Array, world_seed: int) -> void:
	_clear_all()
	_snapshot = snapshot
	_world_seed = world_seed
	if _snapshot == null:
		return
	_load_kit_plans()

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
			"caps": profile["caps"],
			"base_lengths_m": profile["base_lengths_m"],
			"max_bridge_m": float(profile["max_bridge_m"]),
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
		var city_bounds: Rect2 = (bounds_var if bounds_var is Rect2 else Rect2(center - Vector2.ONE * radius_m, Vector2.ONE * radius_m * 2.0)).grow(60.0)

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
			_index_segment_heights(a, b, width_m * 0.5, SHOULDER_WIDTH_M, h_buckets)

		if segs.is_empty():
			continue

		var hw_buckets := _index_city_highways(city_bounds, highway_polylines)
		var city_rec := {
			"idx": _cities.size(),
			"id": sid,
			"name": str(site.get("name", sid.capitalize())),
			"role": role,
			"center": center,
			"radius_m": radius_m,
			"bounds": city_bounds,
			"polylines": polylines,
			"segments": segs,
			"height_buckets": h_buckets,
			"highway_buckets": hw_buckets,
			"lots_built": false,
			"lots": [],
			"lot_buckets": {},
			"walls_mi": null,
			"roofs_mi": null,
			"verandas_mi": null,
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


func update_observer_buildings(world_xz: Vector2, player_global_pos: Vector3, force: bool = false) -> void:
	if _snapshot == null or _cities.is_empty():
		active_interior = null
		active_enterable_count = 0
		return

	if force or world_xz.distance_squared_to(_last_enterable_xz) >= 36.0:
		_last_enterable_xz = world_xz
		_reconcile_tier2_enterables(world_xz, player_global_pos)

	var new_interior: Node3D = null
	for bkey_var in _active_enterables.keys():
		var rec: Dictionary = _active_enterables[bkey_var]
		var b: Enterable = rec.get("node", null) as Enterable
		if not is_instance_valid(b) or not b.is_inside_tree():
			continue
		b.update_observer(player_global_pos)
		if new_interior == null and b.contains_player(player_global_pos):
			new_interior = b
	active_interior = new_interior
	active_enterable_count = _active_enterables.size()


func find_nearest_door(world_pos: Vector3, max_dist: float = 2.4) -> Node3D:
	var best: Node3D = null
	var best_d2 := max_dist * max_dist
	for bkey_var in _active_enterables.keys():
		var rec: Dictionary = _active_enterables[bkey_var]
		var b: Enterable = rec.get("node", null) as Enterable
		if not is_instance_valid(b) or not b.has_method("find_nearest_door"):
			continue
		var candidate: Node3D = b.find_nearest_door(world_pos, sqrt(best_d2))
		if candidate != null:
			var ip: Vector3 = candidate.interaction_point()
			var d2 := Vector2(ip.x - world_pos.x, ip.z - world_pos.z).length_squared()
			if d2 < best_d2:
				best_d2 = d2
				best = candidate
	return best


func count_road_overlapping_lots(city_id_filter: String = "") -> int:
	var overlap_count := 0
	for city in _cities:
		if not city_id_filter.is_empty() and str(city["id"]) != city_id_filter:
			continue
		if not bool(city["lots_built"]):
			_populate_city_lots(city)
		var h_buckets: Dictionary = city["height_buckets"]
		var hw_buckets: Dictionary = city["highway_buckets"]
		for lot: Dictionary in city["lots"]:
			var obb_c: Vector2 = lot["obb_center"]
			var half_sz: Vector2 = lot["half_size"]
			var rot_y := float(lot["rot_y"])
			if _obb_overlaps_buckets(obb_c, half_sz, rot_y, h_buckets, 0.0) or _obb_overlaps_buckets(obb_c, half_sz, rot_y, hw_buckets, 0.0):
				overlap_count += 1
	return overlap_count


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


func find_street_spawn_near(world_xz: Vector2) -> Vector2:
	for city in _cities:
		if not (city["bounds"] as Rect2).has_point(world_xz):
			continue
		var best_pt := world_xz
		var best_d2 := INF
		for seg: Dictionary in city["segments"]:
			var a: Vector2 = seg["a"]
			var b: Vector2 = seg["b"]
			var ab := b - a
			var len_sq := ab.length_squared()
			if len_sq < 4.0:
				continue
			var t := clampf((world_xz - a).dot(ab) / len_sq, 0.15, 0.85)
			var pt := a + ab * t
			var d2 := pt.distance_squared_to(world_xz)
			if d2 < best_d2:
				best_d2 = d2
				best_pt = pt
		return best_pt
	return world_xz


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
		_unload_city_enterables(c_idx)
		var node: Node3D = _active_cities[c_idx]
		_active_cities.erase(c_idx)
		var city := _cities[c_idx]
		city["walls_mi"] = null
		city["roofs_mi"] = null
		city["verandas_mi"] = null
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


func _unload_city_enterables(c_idx: int) -> void:
	var remove_keys: Array[String] = []
	for bkey_var in _active_enterables.keys():
		var rec: Dictionary = _active_enterables[bkey_var]
		if int(rec.get("city_idx", -1)) == c_idx:
			remove_keys.append(str(bkey_var))
	for bkey in remove_keys:
		var rec: Dictionary = _active_enterables[bkey]
		_active_enterables.erase(bkey)
		var b: Node3D = rec.get("node", null)
		if is_instance_valid(b):
			if b.get_parent() == self:
				remove_child(b)
			b.queue_free()
	if not remove_keys.is_empty():
		active_enterable_count = _active_enterables.size()


func _reconcile_tier2_enterables(world_xz: Vector2, player_global_pos: Vector3) -> void:
	var candidates: Array[Dictionary] = []
	var load_r2 := ENTERABLE_LOAD_RADIUS_M * ENTERABLE_LOAD_RADIUS_M
	var unload_r2 := ENTERABLE_UNLOAD_RADIUS_M * ENTERABLE_UNLOAD_RADIUS_M
	var lkey := _bucket_of(world_xz, LOT_BUCKET_M)

	for c_idx_var in _active_cities.keys():
		var c_idx := int(c_idx_var)
		var city := _cities[c_idx]
		if not bool(city["lots_built"]):
			continue
		var l_buckets: Dictionary = city["lot_buckets"]
		for dx in range(-2, 3):
			for dz in range(-2, 3):
				var nk := lkey + Vector2i(dx, dz)
				if not l_buckets.has(nk):
					continue
				for lot: Dictionary in l_buckets[nk]:
					var center: Vector2 = lot["center"]
					var d2 := center.distance_squared_to(world_xz)
					var bkey := str(lot["key"])
					var is_active := _active_enterables.has(bkey)
					if (is_active and d2 <= unload_r2) or (not is_active and d2 <= load_r2):
						candidates.append({"key": bkey, "d2": d2, "city_idx": c_idx, "lot": lot})

	candidates.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return float(a["d2"]) < float(b["d2"])
	)

	var keep_set: Dictionary = {}
	var count := mini(MAX_ACTIVE_ENTERABLES, candidates.size())
	for i in range(count):
		keep_set[str(candidates[i]["key"])] = candidates[i]

	var to_remove: Array[String] = []
	for bkey_var in _active_enterables.keys():
		var bkey := str(bkey_var)
		if not keep_set.has(bkey):
			to_remove.append(bkey)

	for bkey in to_remove:
		var rec: Dictionary = _active_enterables[bkey]
		_active_enterables.erase(bkey)
		var b: Node3D = rec.get("node", null)
		if is_instance_valid(b):
			if b.get_parent() == self:
				remove_child(b)
			b.queue_free()
		_set_city_proxy_visible(int(rec.get("city_idx", -1)), int(rec.get("slot", -1)), true)

	for bkey_var in keep_set.keys():
		var bkey := str(bkey_var)
		if _active_enterables.has(bkey):
			continue
		var cand: Dictionary = keep_set[bkey]
		var c_idx := int(cand["city_idx"])
		var lot: Dictionary = cand["lot"]
		var b := _spawn_enterable(lot)
		if b == null:
			continue
		var slot := int(lot.get("slot", -1))
		_active_enterables[bkey] = {"node": b, "city_idx": c_idx, "slot": slot}
		add_child(b)
		if b.is_inside_tree():
			b.set_gi_exposure(_gi_exposure)
			b.update_observer(player_global_pos)
		_set_city_proxy_visible(c_idx, slot, false)
		# Remove solid Tier-1 box collider if present so doorways are walkable.
		if _active_bodies.has(bkey):
			var col_body: StaticBody3D = _active_bodies[bkey]
			_active_bodies.erase(bkey)
			if is_instance_valid(col_body):
				if col_body.get_parent() == self:
					remove_child(col_body)
				col_body.queue_free()


func _spawn_enterable(lot: Dictionary) -> Enterable:
	var kit_id := str(lot["kit_id"])
	var b := Enterable.new()
	b.name = ("Ent_%s" % str(lot["key"])).validate_node_name()
	b.setup_baked("res://assets/buildings/%s" % kit_id, kit_id)
	if b.plan == null or not b.plan.valid():
		b.queue_free()
		return null
	b.plan.label = str(lot["label"])
	if not b.plan.light_circuits.is_empty():
		var bkey := str(lot["key"])
		if not _light_states.has(bkey):
			_light_states[bkey] = {}
		b.light_state = _light_states[bkey]
	b.exterior_color = lot["wall_color"]
	b.roof_color = lot["roof_color"]
	b.shell_cull_distance = 420.0
	var center: Vector2 = lot["center"]
	b.position = Vector3(center.x, float(lot["ground_y"]) + FLOOR_LIP, center.y)
	b.rotation.y = float(lot["rot_y"])
	return b


func _set_city_proxy_visible(c_idx: int, slot: int, is_visible: bool) -> void:
	if c_idx < 0 or c_idx >= _cities.size() or slot < 0:
		return
	var city := _cities[c_idx]
	var lots: Array = city["lots"]
	if slot >= lots.size():
		return
	var walls_mi: MultiMeshInstance3D = city.get("walls_mi", null) as MultiMeshInstance3D
	var roofs_mi: MultiMeshInstance3D = city.get("roofs_mi", null) as MultiMeshInstance3D
	var verandas_mi: MultiMeshInstance3D = city.get("verandas_mi", null) as MultiMeshInstance3D
	if not is_instance_valid(walls_mi) or not is_instance_valid(roofs_mi) or not is_instance_valid(verandas_mi):
		return
	var lot: Dictionary = lots[slot]
	if is_visible:
		walls_mi.multimesh.set_instance_transform(slot, lot["wall_xform"])
		roofs_mi.multimesh.set_instance_transform(slot, lot["roof_xform"])
		verandas_mi.multimesh.set_instance_transform(slot, lot["veranda_xform"])
	else:
		var hidden_xform := Transform3D(Basis.from_scale(Vector3.ZERO), Vector3(lot["center"].x, float(lot["ground_y"]), lot["center"].y))
		walls_mi.multimesh.set_instance_transform(slot, hidden_xform)
		roofs_mi.multimesh.set_instance_transform(slot, hidden_xform)
		verandas_mi.multimesh.set_instance_transform(slot, hidden_xform)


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
					if _active_enterables.has(bkey):
						continue
					keep[bkey] = true
					if _active_bodies.has(bkey):
						continue
					var body := StaticBody3D.new()
					body.name = ("Col_%s" % bkey).validate_node_name()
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

	# 2. Build MultiMesh Tier-1 Gulf Harbor skyline proxies (walls + roofs + veranda canopies)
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

		var ver_mm := MultiMesh.new()
		ver_mm.transform_format = MultiMesh.TRANSFORM_3D
		ver_mm.use_colors = true
		ver_mm.mesh = _box_mesh
		ver_mm.instance_count = lots.size()

		for i in range(lots.size()):
			var lot: Dictionary = lots[i]
			lot["slot"] = i
			wall_mm.set_instance_transform(i, lot["wall_xform"])
			wall_mm.set_instance_color(i, lot["wall_color"])
			roof_mm.set_instance_transform(i, lot["roof_xform"])
			roof_mm.set_instance_color(i, lot["roof_color"])
			ver_mm.set_instance_transform(i, lot["veranda_xform"])
			ver_mm.set_instance_color(i, VERANDA_COLOR)

		var mm_walls := MultiMeshInstance3D.new()
		mm_walls.name = "CityWalls"
		mm_walls.multimesh = wall_mm
		mm_walls.material_override = _bldg_material
		mm_walls.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		city_node.add_child(mm_walls)

		var mm_roofs := MultiMeshInstance3D.new()
		mm_roofs.name = "CityRoofs"
		mm_roofs.multimesh = roof_mm
		mm_roofs.material_override = _bldg_material
		mm_roofs.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		city_node.add_child(mm_roofs)

		var mm_ver := MultiMeshInstance3D.new()
		mm_ver.name = "CityVerandas"
		mm_ver.multimesh = ver_mm
		mm_ver.material_override = _bldg_material
		mm_ver.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		city_node.add_child(mm_ver)

		city["walls_mi"] = mm_walls
		city["roofs_mi"] = mm_roofs
		city["verandas_mi"] = mm_ver

	return city_node


func _populate_city_lots(city: Dictionary) -> void:
	city["lots_built"] = true
	var lots: Array = []
	var lot_buckets: Dictionary = {}
	var occupied: Dictionary = {}
	var center: Vector2 = city["center"]
	var radius_m := float(city["radius_m"])
	var role := str(city["role"])
	var h_buckets: Dictionary = city["height_buckets"]
	var hw_buckets: Dictionary = city["highway_buckets"]
	var city_name := str(city["name"])

	var rng := RandomNumberGenerator.new()
	rng.seed = _world_seed ^ str(city["id"]).hash() ^ 0x51A7

	for seg: Dictionary in city["segments"]:
		var a: Vector2 = seg["a"]
		var b: Vector2 = seg["b"]
		var ab := b - a
		var seg_len := ab.length()
		if seg_len < 22.0:
			continue
		var dir := ab / seg_len
		var right := Vector2(-dir.y, dir.x)
		var hw := float(seg["half_w"])

		for side_sign: float in [-1.0, 1.0]:
			var outward := -right * side_sign
			var rot_y := atan2(outward.x, outward.y)
			var cursor := 10.0
			while cursor + 8.0 <= seg_len - 10.0:
				var probe_pt := a + dir * (cursor + 8.0)
				var dist_norm := clampf(probe_pt.distance_to(center) / maxf(240.0, radius_m), 0.0, 1.0)
				var var_val := rng.randf()
				var kit_id := _pick_kit(role, dist_norm, seg_len - cursor - 10.0, var_val, lots.size())
				var info: Dictionary = _kit_plans.get(kit_id, {})
				if info.is_empty():
					cursor += 12.0
					continue
				var kit_w := float(info["w"])
				var kit_d := float(info["d"])
				var veranda := float(info["veranda"])
				var total_h := float(info["total_h"])
				var entrance_x := float(info["entrance_x"])

				if cursor + kit_w > seg_len - 9.0:
					break
				var setback := hw + SHOULDER_WIDTH_M + ROAD_CLEARANCE_MARGIN_M + 0.4 + veranda + kit_d * 0.5
				var lot_center := a + dir * (cursor + kit_w * 0.5) + right * (side_sign * setback)
				cursor += kit_w + rng.randf_range(LOT_SPACING_M, LOT_SPACING_M + 2.2)

				if dist_norm > 0.78 and rng.randf() < (dist_norm - 0.66):
					continue
				if bool(_snapshot.call("is_submerged", lot_center)):
					continue

				# Full building + veranda oriented box in world XZ.
				var obb_center := lot_center + Vector2(0.0, veranda * 0.5).rotated(-rot_y)
				var half_size := Vector2(kit_w * 0.5, kit_d * 0.5 + veranda * 0.5)

				if _obb_overlaps_buckets(obb_center, half_size, rot_y, h_buckets, ROAD_CLEARANCE_MARGIN_M):
					continue
				if _obb_overlaps_buckets(obb_center, half_size, rot_y, hw_buckets, ROAD_CLEARANCE_MARGIN_M):
					continue

				# Check 3x3 sample grid across footprint + veranda for terrain slope and water.
				var blocked := false
				var y_min := INF
				var y_max := -INF
				for gx in [-0.5, 0.0, 0.5]:
					for gz in [-0.5, 0.0, 0.5]:
						var sample_pt := lot_center + Vector2(gx * kit_w, gz * kit_d + (veranda if gz > 0.0 else 0.0)).rotated(-rot_y)
						if bool(_snapshot.call("is_submerged", sample_pt)):
							blocked = true
							break
						var sh := _sample_height(sample_pt)
						if sh <= 0.12:
							blocked = true
							break
						y_min = minf(y_min, sh)
						y_max = maxf(y_max, sh)
					if blocked:
						break
				if blocked or y_max - y_min > MAX_FOUNDATION_DROP_M:
					continue

				var door_pt := lot_center + Vector2(entrance_x, kit_d * 0.5 + veranda + 0.8).rotated(-rot_y)
				var threshold_pt := lot_center + Vector2(entrance_x, kit_d * 0.5).rotated(-rot_y)
				var door_y := maxf(_sample_height(door_pt), _sample_height(threshold_pt))
				if door_y <= 0.15 or door_y < y_min - 0.35:
					door_y = maxf(door_y, y_min)

				var lot_radius := half_size.length()
				if _overlaps_occupied_obb(obb_center, half_size, rot_y, lot_radius, occupied):
					continue
				_add_occupied_obb(obb_center, half_size, rot_y, lot_radius, occupied)

				var basis_rot := Basis(Vector3.UP, rot_y)
				var wall_xform := Transform3D(
					basis_rot * Basis.from_scale(Vector3(kit_w, total_h, kit_d)),
					Vector3(lot_center.x, door_y + FLOOR_LIP + total_h * 0.5, lot_center.y)
				)
				var roof_xform := Transform3D(
					basis_rot * Basis.from_scale(Vector3(kit_w + 0.8, 0.65, kit_d + 0.8)),
					Vector3(lot_center.x, door_y + FLOOR_LIP + total_h + 0.325, lot_center.y)
				)
				var veranda_center := lot_center + Vector2(0.0, kit_d * 0.5 + veranda * 0.5).rotated(-rot_y)
				var veranda_xform := Transform3D(
					basis_rot * Basis.from_scale(Vector3(kit_w, 0.25, maxf(0.4, veranda))),
					Vector3(veranda_center.x, door_y + FLOOR_LIP + 3.15, veranda_center.y)
				)
				var wall_color: Color = WALL_COLORS[mini(int(var_val * WALL_COLORS.size()), WALL_COLORS.size() - 1)]
				var roof_color: Color = ROOF_COLORS[mini(int(fmod(var_val * 3.7, 1.0) * ROOF_COLORS.size()), ROOF_COLORS.size() - 1)]
				var lot_rec := {
					"key": "%s_%d" % [str(city["id"]), lots.size()],
					"slot": lots.size(),
					"kit_id": kit_id,
					"label": _label_for_kit(kit_id, city_name),
					"center": lot_center,
					"obb_center": obb_center,
					"half_size": half_size,
					"radius": lot_radius,
					"rot_y": rot_y,
					"ground_y": door_y,
					"col_pos": Vector3(lot_center.x, door_y + FLOOR_LIP + total_h * 0.5, lot_center.y),
					"col_size": Vector3(kit_w, total_h, kit_d),
					"wall_xform": wall_xform,
					"roof_xform": roof_xform,
					"veranda_xform": veranda_xform,
					"wall_color": wall_color,
					"roof_color": roof_color,
				}
				lots.append(lot_rec)
				var lkey := _bucket_of(lot_center, LOT_BUCKET_M)
				if not lot_buckets.has(lkey):
					lot_buckets[lkey] = []
				lot_buckets[lkey].append(lot_rec)

	city["lots"] = lots
	city["lot_buckets"] = lot_buckets


func _pick_kit(role: String, dist_norm: float, avail_w: float, variation: float, seq_idx: int) -> String:
	if dist_norm < 0.25 and seq_idx < 7:
		var showcase := ["hotel", "office", "civic_grocer", "apartment", "shophouse", "civic_office", "shophouse_single"]
		var chosen := str(showcase[seq_idx % showcase.size()])
		var info: Dictionary = _kit_plans.get(chosen, {})
		if not info.is_empty() and float(info["w"]) <= avail_w + 2.0:
			return chosen

	match role:
		"hub":
			if dist_norm < 0.45:
				if variation < 0.20 and avail_w >= 26.0:
					return "hotel"
				if variation < 0.40 and avail_w >= 24.0:
					return "office"
				if variation < 0.56 and avail_w >= 22.0:
					return "apartment"
				if variation < 0.68 and avail_w >= 26.0:
					return "civic_grocer"
			return "shophouse" if (variation < 0.72 and avail_w >= 11.0) else "shophouse_single"
		"town":
			if dist_norm < 0.40:
				if variation < 0.22 and avail_w >= 26.0:
					return "civic_office"
				if variation < 0.45 and avail_w >= 22.0:
					return "apartment"
				if variation < 0.62 and avail_w >= 22.0:
					return "civic_grocer"
			return "shophouse" if (variation < 0.68 and avail_w >= 11.0) else "shophouse_single"
		"coast_dock":
			if dist_norm < 0.45 and variation < 0.30 and avail_w >= 24.0:
				return "civic_grocer"
			return "shophouse" if (variation < 0.64 and avail_w >= 11.0) else "shophouse_single"
		_:
			return "shophouse" if (variation < 0.55 and avail_w >= 11.0) else "shophouse_single"


func _label_for_kit(kit_id: String, city_name: String) -> String:
	match kit_id:
		"hotel":
			return "%s Hotel" % city_name
		"office":
			return "%s Commerce Office" % city_name
		"civic_office":
			return "%s Municipal Hall" % city_name
		"civic_grocer":
			return "%s Provision Market" % city_name
		"apartment":
			return "%s Apartments" % city_name
		"shophouse_single":
			return "%s Narrow Shophouse" % city_name
		_:
			return "%s Shophouse" % city_name


func _load_kit_plans() -> void:
	if not _kit_plans.is_empty():
		return
	for kit_id: String in KIT_IDS:
		var plan_path := "res://assets/buildings/%s/%s_plan.json" % [kit_id, kit_id]
		var fp := Plan.from_plan_json(plan_path)
		if fp != null:
			_kit_plans[kit_id] = {
				"w": fp.size.x,
				"d": fp.size.y,
				"veranda": fp.veranda_depth,
				"total_h": fp.total_height(),
				"entrance_x": fp.entrance_x,
			}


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


func _index_city_highways(city_bounds: Rect2, highway_polylines: Array) -> Dictionary:
	var hw_buckets: Dictionary = {}
	var expanded := city_bounds.grow(120.0)
	for poly_var in highway_polylines:
		if not (poly_var is Dictionary):
			continue
		var pts_var: Variant = poly_var.get("points", PackedVector2Array())
		if not (pts_var is PackedVector2Array):
			continue
		var pts: PackedVector2Array = pts_var
		for i in range(pts.size() - 1):
			var a := pts[i]
			var b := pts[i + 1]
			var seg_rect := Rect2(a.min(b), (a - b).abs()).grow(25.0)
			if not expanded.intersects(seg_rect):
				continue
			var seg_len := a.distance_to(b)
			var n_sub := maxi(1, ceili(seg_len / 120.0))
			for si in range(n_sub):
				var p0 := a.lerp(b, float(si) / float(n_sub))
				var p1 := a.lerp(b, float(si + 1) / float(n_sub))
				_index_segment_heights(p0, p1, HIGHWAY_HALF_WIDTH_M, HIGHWAY_SHOULDER_M, hw_buckets)
	return hw_buckets


func _index_segment_heights(a: Vector2, b: Vector2, half_w: float, shoulder_w: float, buckets: Dictionary) -> void:
	var ab := b - a
	var len_sq := ab.length_squared()
	if len_sq < 1.0:
		return
	var h0 := _sample_height(a)
	var h1 := _sample_height(b)
	var sid := _next_span_id
	_next_span_id += 1
	var span := [a, ab, 1.0 / len_sq, h0, h1, half_w, shoulder_w, sid]
	var pad := half_w + shoulder_w + 16.0
	var min_b := _bucket_of(a.min(b) - Vector2(pad, pad), HEIGHT_BUCKET_M)
	var max_b := _bucket_of(a.max(b) + Vector2(pad, pad), HEIGHT_BUCKET_M)
	for bx in range(min_b.x, max_b.x + 1):
		for bz in range(min_b.y, max_b.y + 1):
			var bkey := Vector2i(bx, bz)
			if not buckets.has(bkey):
				buckets[bkey] = []
			buckets[bkey].append(span)


func _obb_overlaps_buckets(obb_center: Vector2, half_size: Vector2, rot_y: float, buckets: Dictionary, extra_margin: float) -> bool:
	if buckets.is_empty():
		return false
	var c := absf(cos(rot_y))
	var s := absf(sin(rot_y))
	var world_ext := Vector2(half_size.x * c + half_size.y * s, half_size.x * s + half_size.y * c)
	var pad := world_ext + Vector2(extra_margin + 12.0, extra_margin + 12.0)
	var min_b := _bucket_of(obb_center - pad, HEIGHT_BUCKET_M)
	var max_b := _bucket_of(obb_center + pad, HEIGHT_BUCKET_M)
	var seen: Dictionary = {}
	for bx in range(min_b.x, max_b.x + 1):
		for bz in range(min_b.y, max_b.y + 1):
			var bkey := Vector2i(bx, bz)
			if not buckets.has(bkey):
				continue
			for sp: Array in buckets[bkey]:
				var sid := int(sp[7])
				if seen.has(sid):
					continue
				seen[sid] = true
				var a: Vector2 = sp[0]
				var ab: Vector2 = sp[1]
				var hw := float(sp[5])
				var sh_w := float(sp[6]) if sp.size() > 6 else SHOULDER_WIDTH_M
				var clear_r := hw + sh_w + extra_margin
				var q0 := (a - obb_center).rotated(rot_y)
				var q1 := (a + ab - obb_center).rotated(rot_y)
				if _segment_to_box_dist_sq(q0, q1, half_size) <= clear_r * clear_r:
					return true
	return false


func _segment_to_box_dist_sq(p0: Vector2, p1: Vector2, half_size: Vector2) -> float:
	# Exact 2D distance squared between segment [p0, p1] and axis-aligned box [-half_size, +half_size].
	var d := p1 - p0
	var t_min := 0.0
	var t_max := 1.0
	for axis in range(2):
		var origin_v := p0.x if axis == 0 else p0.y
		var dir_v := d.x if axis == 0 else d.y
		var bound := half_size.x if axis == 0 else half_size.y
		if absf(dir_v) < 1e-6:
			if origin_v < -bound or origin_v > bound:
				t_min = 2.0
				break
		else:
			var inv_d := 1.0 / dir_v
			var t0 := (-bound - origin_v) * inv_d
			var t1 := (bound - origin_v) * inv_d
			if t0 > t1:
				var tmp := t0
				t0 = t1
				t1 = tmp
			t_min = maxf(t_min, t0)
			t_max = minf(t_max, t1)
			if t_min > t_max:
				break
	if t_min <= t_max:
		return 0.0

	var best := minf(_point_to_box_dist_sq(p0, half_size), _point_to_box_dist_sq(p1, half_size))
	var len_sq := d.length_squared()
	if len_sq > 1e-6:
		var inv_len := 1.0 / len_sq
		for sx: float in [-1.0, 1.0]:
			for sy: float in [-1.0, 1.0]:
				var corner := Vector2(sx * half_size.x, sy * half_size.y)
				var t := clampf((corner - p0).dot(d) * inv_len, 0.0, 1.0)
				best = minf(best, corner.distance_squared_to(p0 + d * t))
	return best


func _point_to_box_dist_sq(p: Vector2, half_size: Vector2) -> float:
	var dx := maxf(absf(p.x) - half_size.x, 0.0)
	var dy := maxf(absf(p.y) - half_size.y, 0.0)
	return dx * dx + dy * dy


func _overlaps_occupied_obb(obb_c: Vector2, half_sz: Vector2, rot_y: float, radius: float, occupied: Dictionary) -> bool:
	var cell := _bucket_of(obb_c, 60.0)
	var pad := LOT_SPACING_M * 0.5
	var ax := Vector2(cos(rot_y), -sin(rot_y))
	var az := Vector2(sin(rot_y), cos(rot_y))
	var ahx := half_sz.x + pad
	var ahz := half_sz.y + pad

	for dx in range(-1, 2):
		for dz in range(-1, 2):
			var c := cell + Vector2i(dx, dz)
			if not occupied.has(c):
				continue
			for item: Array in occupied[c]:
				var oc: Vector2 = item[0]
				var r_sum := radius + float(item[3]) + LOT_SPACING_M
				if obb_c.distance_squared_to(oc) >= r_sum * r_sum:
					continue
				var oh: Vector2 = item[1]
				var orot := float(item[2])
				var bx := Vector2(cos(orot), -sin(orot))
				var bz := Vector2(sin(orot), cos(orot))
				var bhx := oh.x + pad
				var bhz := oh.y + pad
				var delta := oc - obb_c
				if _sat_separated(delta, ax, ahx, az, ahz, bx, bhx, bz, bhz):
					continue
				return true
	return false


func _sat_separated(delta: Vector2, ax: Vector2, ahx: float, az: Vector2, ahz: float, bx: Vector2, bhx: float, bz: Vector2, bhz: float) -> bool:
	for axis: Vector2 in [ax, az, bx, bz]:
		var ra := ahx * absf(ax.dot(axis)) + ahz * absf(az.dot(axis))
		var rb := bhx * absf(bx.dot(axis)) + bhz * absf(bz.dot(axis))
		if absf(delta.dot(axis)) > ra + rb:
			return true
	return false


func _add_occupied_obb(obb_c: Vector2, half_sz: Vector2, rot_y: float, radius: float, occupied: Dictionary) -> void:
	var cell := _bucket_of(obb_c, 60.0)
	if not occupied.has(cell):
		occupied[cell] = []
	occupied[cell].append([obb_c, half_sz, rot_y, radius])


func _sample_height(world_xz: Vector2) -> float:
	if _snapshot != null:
		return float(_snapshot.height_at(world_xz))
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
	for bkey_var in _active_enterables.keys():
		var rec: Dictionary = _active_enterables[bkey_var]
		var b: Node3D = rec.get("node", null)
		if is_instance_valid(b):
			if b.get_parent() == self:
				remove_child(b)
			b.queue_free()
	_active_enterables.clear()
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
	active_enterable_count = 0
	active_interior = null
	_last_stream_xz = Vector2(INF, INF)
	_last_col_xz = Vector2(INF, INF)
	_last_enterable_xz = Vector2(INF, INF)
