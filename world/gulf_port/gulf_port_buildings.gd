extends Node3D
## 2-tier streamed enterable buildings & skyline proxies for 3D Gulf Port.
## Consumes `res://exports/gulf_port_layout_88807732.json` blocks in district local XZ
## (`world_xz - ORIGIN_XZ_M`), populates direct_rect & frontage_strips lots, strictly
## excludes roads/shoulders/exclusions/steep terrain, renders all lots via a batched
## MultiMesh skyline proxy (Tier 1), and streams up to 32 nearby EnterableBuildings (Tier 2).

const Blocks = preload("res://addons/city_blocks/block_layout.gd")
const Enterable = preload("res://addons/enterable_buildings/enterable_building.gd")
const Plan = preload("res://addons/enterable_buildings/floor_plan.gd")

const ORIGIN_XZ_M := Vector2(-56000.0, 28000.0)
const CELL_SIZE_M := 160.0
const LOAD_RADIUS_M := 200.0
const UNLOAD_RADIUS_M := 250.0
const MAX_ACTIVE_ENTERABLES := 32
const CORE_CLUSTER_RADIUS_M := 180.0
const FLOOR_LIP := 0.01
const MAX_FOUNDATION_DROP_M := 2.8
const ROAD_CLEARANCE_MARGIN_M := 1.1
const LOT_SPACING_M := 1.6
const PROXY_CULL_DISTANCE_M := 2400.0
const PROXY_CELL_M := 1000.0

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

var map_areas: Array[Dictionary] = []
var lot_count := 0
var active_enterable_count := 0
var active_interior: Node3D = null

var _kit_plans: Dictionary = {}
var _lots: Array[Dictionary] = []
var _grid: Dictionary = {} # Vector2i -> Array[int] (lot indices)
var _light_states: Dictionary = {} # stable lot ID -> changed circuit values
var _active_buildings: Dictionary = {} # int (lot_idx) -> Enterable
var _proxy_cells: Dictionary = {} # Vector2i -> {walls: MultiMeshInstance3D, roofs: MultiMeshInstance3D}
var _last_stream_xz := Vector2(INF, INF)
var _ground_height_fn: Callable = Callable()
var _is_rect_on_road_fn: Callable = Callable()
var _gi_exposure := 1.0


func build_from_layout(
		layout: Dictionary,
		ground_height_local_fn: Callable,
		is_on_road_fn: Callable,
		is_rect_on_road_fn: Callable = Callable()
) -> void:
	_clear_existing()
	_ground_height_fn = ground_height_local_fn
	_is_rect_on_road_fn = is_rect_on_road_fn
	_load_kit_plans()

	var exclusions_local := _extract_local_exclusions(layout)
	var edge_lookup := _build_local_edge_lookup(layout)
	var blocks: Array = layout.get("blocks", [])
	var base_seed := int(layout.get("seed", 88807732))

	var occupied_grid: Dictionary = {} # Vector2i -> Array[Dictionary] ({center, radius})
	var candidates: Array[Dictionary] = []

	for blk_idx in range(blocks.size()):
		var blk_var: Variant = blocks[blk_idx]
		if not (blk_var is Dictionary):
			continue
		var blk: Dictionary = blk_var
		var district_id := str(blk.get("district_id", "port_downtown"))
		var mode := str(blk.get("city_blocks_mode", "direct_rect"))
		var cb_in: Dictionary = blk.get("city_blocks_input", {})
		var env_arr: Array = cb_in.get("envelope_xz_m", [])
		var blk_poly_local := _poly_to_local(blk.get("polygon_xz_m", []))
		if blk_poly_local.size() < 3:
			continue

		var blk_center_local := _to_local_vec2(blk.get("centroid_xz_m", [0.0, 0.0]))
		var is_core_block := blk_center_local.length() <= 650.0
		var blk_seed := base_seed + blk_idx * 97

		# 1) Place frontage strip lots on irregular blocks (or strips if provided).
		var strips: Array = cb_in.get("frontage_strips", [])
		if not strips.is_empty():
			_generate_strip_lots(
				candidates, strips, district_id, blk_seed, is_core_block,
				ground_height_local_fn, is_on_road_fn, exclusions_local, occupied_grid
			)

		# 2) For direct_rect (or strip blocks with valid fallback envelope), generate perimeter-facing lots.
		if env_arr.size() == 4 and float(env_arr[2]) > 8.0 and float(env_arr[3]) > 8.0:
			var env_local := Rect2(
				float(env_arr[0]) - ORIGIN_XZ_M.x,
				float(env_arr[1]) - ORIGIN_XZ_M.y,
				float(env_arr[2]),
				float(env_arr[3])
			)
			if mode == "direct_rect" or strips.is_empty():
				_generate_rect_perimeter_lots(
					candidates, str(blk.get("id", "blk_%d" % blk_idx)), env_local,
					bool(cb_in.get("frontage_along_x", true)), district_id, blk_seed, is_core_block,
					ground_height_local_fn, is_on_road_fn, exclusions_local, occupied_grid
				)

		# 3) For core blocks (< 650m from (0,0)), also ensure dense coverage along every boundary street edge.
		if is_core_block:
			_generate_core_edge_lots(
				candidates, blk_poly_local, blk.get("frontage_edge_ids", []), edge_lookup,
				district_id, blk_seed + 409, ground_height_local_fn, is_on_road_fn,
				exclusions_local, occupied_grid
			)

	# Guarantee >= 8 lots clustered near Gulf Port Core (0, 0) if blocks sit slightly back.
	_ensure_core_cluster(candidates, ground_height_local_fn, is_on_road_fn, exclusions_local, occupied_grid, base_seed)

	# Commit accepted lots into spatial index and build Tier-1 skyline MultiMesh.
	_lots = candidates
	lot_count = _lots.size()
	for idx in range(_lots.size()):
		var lot := _lots[idx]
		lot["idx"] = idx
		var cell := _cell_of(lot["center"])
		if not _grid.has(cell):
			_grid[cell] = []
		_grid[cell].append(idx)
		map_areas.append({
			"kind": "building",
			"polygon": _lot_polygon(lot["center"], Vector2(lot["kit_w"], lot["kit_d"]), float(lot["rot_y"])),
		})

	_build_skyline_proxies()


func update_streaming(player_local_pos: Vector3, force := false) -> void:
	var player_xz := Vector2(player_local_pos.x, player_local_pos.z)
	var player_global := to_global(player_local_pos) if is_inside_tree() else player_local_pos

	if force or player_xz.distance_squared_to(_last_stream_xz) >= 36.0:
		_last_stream_xz = player_xz
		_reconcile_tier2_enterables(player_xz, player_global)

	# Always update FitOut / doors & active_interior on active Tier-2 buildings.
	var new_interior: Node3D = null
	for lot_idx_var in _active_buildings.keys():
		var b: Enterable = _active_buildings[lot_idx_var]
		if not is_instance_valid(b) or not b.is_inside_tree():
			continue
		b.update_observer(player_global)
		if new_interior == null and b.contains_player(player_global):
			new_interior = b
	active_interior = new_interior
	active_enterable_count = _active_buildings.size()


func set_gi_exposure(exposure: float) -> void:
	_gi_exposure = exposure
	for building: Enterable in _active_buildings.values():
		building.set_gi_exposure(exposure)


func find_nearest_door(world_pos: Vector3, max_dist := 2.4) -> Node3D:
	var best: Node3D = null
	var best_d2 := max_dist * max_dist
	for lot_idx_var in _active_buildings.keys():
		var b: Enterable = _active_buildings[lot_idx_var]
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


func _reconcile_tier2_enterables(player_xz: Vector2, player_global: Vector3) -> void:
	var candidates: Array[Dictionary] = []
	var min_c := _cell_of(player_xz - Vector2(UNLOAD_RADIUS_M, UNLOAD_RADIUS_M))
	var max_c := _cell_of(player_xz + Vector2(UNLOAD_RADIUS_M, UNLOAD_RADIUS_M))
	var load_r2 := LOAD_RADIUS_M * LOAD_RADIUS_M
	var unload_r2 := UNLOAD_RADIUS_M * UNLOAD_RADIUS_M

	for cx in range(min_c.x, max_c.x + 1):
		for cz in range(min_c.y, max_c.y + 1):
			var cell := Vector2i(cx, cz)
			if not _grid.has(cell):
				continue
			for lot_idx: int in _grid[cell]:
				var lot := _lots[lot_idx]
				var d2 := player_xz.distance_squared_to(lot["center"])
				var is_active := _active_buildings.has(lot_idx)
				if (is_active and d2 <= unload_r2) or (not is_active and d2 <= load_r2):
					candidates.append({"idx": lot_idx, "d2": d2})

	candidates.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return float(a["d2"]) < float(b["d2"])
	)

	var keep_set: Dictionary = {}
	var count := mini(MAX_ACTIVE_ENTERABLES, candidates.size())
	for i in range(count):
		keep_set[int(candidates[i]["idx"])] = true

	# Unload buildings outside hysteresis radius or beyond cap.
	var to_remove: Array[int] = []
	for lot_idx_var in _active_buildings.keys():
		var lot_idx := int(lot_idx_var)
		if not keep_set.has(lot_idx):
			to_remove.append(lot_idx)

	for lot_idx in to_remove:
		var b: Enterable = _active_buildings[lot_idx]
		_active_buildings.erase(lot_idx)
		if is_instance_valid(b):
			remove_child(b)
			b.queue_free()
		_set_proxy_visible(lot_idx, true)

	# Spawn newly promoted Tier-2 EnterableBuildings.
	for lot_idx_var in keep_set.keys():
		var lot_idx := int(lot_idx_var)
		if _active_buildings.has(lot_idx):
			continue
		var lot := _lots[lot_idx]
		var b := _spawn_enterable(lot)
		if b == null:
			continue
		_active_buildings[lot_idx] = b
		add_child(b)
		if b.is_inside_tree():
			b.set_gi_exposure(_gi_exposure)
			b.update_observer(player_global)
		_set_proxy_visible(lot_idx, false)


func _spawn_enterable(lot: Dictionary) -> Enterable:
	var kit_id := str(lot["kit_id"])
	var b := Enterable.new()
	b.name = str(lot["id"])
	b.setup_baked("res://assets/buildings/%s" % kit_id, kit_id)
	if b.plan == null or not b.plan.valid():
		b.queue_free()
		return null
	b.plan.label = str(lot["label"])
	if not b.plan.light_circuits.is_empty():
		var lot_id: String = lot["id"]
		if not _light_states.has(lot_id):
			_light_states[lot_id] = {}
		b.light_state = _light_states[lot_id]
	b.exterior_color = lot["wall_color"]
	b.roof_color = lot["roof_color"]
	b.shell_cull_distance = 460.0
	var center: Vector2 = lot["center"]
	b.position = Vector3(center.x, float(lot["ground_y"]) + FLOOR_LIP, center.y)
	b.rotation.y = float(lot["rot_y"])
	return b


func _build_skyline_proxies() -> void:
	if _lots.is_empty():
		return
	var wall_mesh := BoxMesh.new()
	wall_mesh.size = Vector3.ONE
	var roof_mesh := BoxMesh.new()
	roof_mesh.size = Vector3.ONE

	var mat := StandardMaterial3D.new()
	mat.vertex_color_use_as_albedo = true
	mat.roughness = 0.88

	var buckets: Dictionary = {} # Vector2i -> Array[int]
	for i in range(_lots.size()):
		var c: Vector2 = _lots[i]["center"]
		var pcell := Vector2i(floori(c.x / PROXY_CELL_M), floori(c.y / PROXY_CELL_M))
		if not buckets.has(pcell):
			buckets[pcell] = []
		buckets[pcell].append(i)

	for pcell_var in buckets.keys():
		var pcell: Vector2i = pcell_var
		var lot_indices: Array = buckets[pcell]
		var wall_mm := MultiMesh.new()
		wall_mm.transform_format = MultiMesh.TRANSFORM_3D
		wall_mm.use_colors = true
		wall_mm.mesh = wall_mesh
		wall_mm.instance_count = lot_indices.size()

		var roof_mm := MultiMesh.new()
		roof_mm.transform_format = MultiMesh.TRANSFORM_3D
		roof_mm.use_colors = true
		roof_mm.mesh = roof_mesh
		roof_mm.instance_count = lot_indices.size()

		for slot in range(lot_indices.size()):
			var lot_idx := int(lot_indices[slot])
			var lot := _lots[lot_idx]
			lot["proxy_cell"] = pcell
			lot["proxy_slot"] = slot
			wall_mm.set_instance_transform(slot, lot["proxy_wall_xform"])
			wall_mm.set_instance_color(slot, lot["wall_color"])
			roof_mm.set_instance_transform(slot, lot["proxy_roof_xform"])
			roof_mm.set_instance_color(slot, lot["roof_color"])

		var walls_mi := MultiMeshInstance3D.new()
		walls_mi.name = "SkylineProxyWalls_%d_%d" % [pcell.x, pcell.y]
		walls_mi.multimesh = wall_mm
		walls_mi.material_override = mat
		walls_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		walls_mi.visibility_range_end = PROXY_CULL_DISTANCE_M
		walls_mi.visibility_range_end_margin = 100.0
		add_child(walls_mi)

		var roofs_mi := MultiMeshInstance3D.new()
		roofs_mi.name = "SkylineProxyRoofs_%d_%d" % [pcell.x, pcell.y]
		roofs_mi.multimesh = roof_mm
		roofs_mi.material_override = mat
		roofs_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		roofs_mi.visibility_range_end = PROXY_CULL_DISTANCE_M
		roofs_mi.visibility_range_end_margin = 100.0
		add_child(roofs_mi)

		_proxy_cells[pcell] = {"walls": walls_mi, "roofs": roofs_mi}


func _set_proxy_visible(lot_idx: int, is_visible: bool) -> void:
	var lot := _lots[lot_idx]
	if not lot.has("proxy_cell"):
		return
	var pcell: Vector2i = lot["proxy_cell"]
	if not _proxy_cells.has(pcell):
		return
	var slot := int(lot["proxy_slot"])
	var cell_nodes: Dictionary = _proxy_cells[pcell]
	var walls_mi: MultiMeshInstance3D = cell_nodes["walls"]
	var roofs_mi: MultiMeshInstance3D = cell_nodes["roofs"]
	if is_visible:
		walls_mi.multimesh.set_instance_transform(slot, lot["proxy_wall_xform"])
		roofs_mi.multimesh.set_instance_transform(slot, lot["proxy_roof_xform"])
	else:
		var hidden_xform := Transform3D(Basis.from_scale(Vector3.ZERO), Vector3(lot["center"].x, float(lot["ground_y"]), lot["center"].y))
		walls_mi.multimesh.set_instance_transform(slot, hidden_xform)
		roofs_mi.multimesh.set_instance_transform(slot, hidden_xform)


func _generate_rect_perimeter_lots(
		out: Array[Dictionary],
		block_id: String,
		env_local: Rect2,
		frontage_along_x: bool,
		district_id: String,
		blk_seed: int,
		is_core: bool,
		ground_height_fn: Callable,
		is_on_road_fn: Callable,
		exclusions: Array[Dictionary],
		occupied: Dictionary
) -> void:
	# Call BlockLayout.subdivide() on the block envelope (contract check + lot widths/variations).
	var sub_lots := Blocks.subdivide(
		StringName(block_id),
		env_local,
		frontage_along_x,
		blk_seed,
		Vector2(14.0, 26.0),
		ground_height_fn,
		[],
		MAX_FOUNDATION_DROP_M
	)

	var rng := RandomNumberGenerator.new()
	rng.seed = blk_seed + 17

	# Place street-edge aligned lots from subdivide() outputs on the primary frontages.
	for i in range(sub_lots.size()):
		var slot: Dictionary = sub_lots[i]
		var fp: Rect2 = slot["footprint"]
		var var_val := float(slot.get("variation", rng.randf()))
		var kit_id := _pick_kit(district_id, fp.size, var_val, is_core, out.size())
		var info: Dictionary = _kit_plans[kit_id]
		var kit_w := float(info["w"])
		var kit_d := float(info["d"])
		var veranda := float(info["veranda"])
		var setback_inward := kit_d * 0.5 + veranda + 3.0

		var center: Vector2
		var outward: Vector2
		if frontage_along_x:
			var near_north := absf(fp.position.y - env_local.position.y) < absf(fp.end.y - env_local.end.y)
			if near_north:
				center = Vector2(fp.get_center().x, env_local.position.y + setback_inward)
				outward = Vector2(0.0, -1.0)
			else:
				center = Vector2(fp.get_center().x, env_local.end.y - setback_inward)
				outward = Vector2(0.0, 1.0)
		else:
			var near_west := absf(fp.position.x - env_local.position.x) < absf(fp.end.x - env_local.end.x)
			if near_west:
				center = Vector2(env_local.position.x + setback_inward, fp.get_center().y)
				outward = Vector2(-1.0, 0.0)
			else:
				center = Vector2(env_local.end.x - setback_inward, fp.get_center().y)
				outward = Vector2(1.0, 0.0)

		if kit_w <= fp.size.x + 2.0 or kit_w <= fp.size.y + 2.0:
			_try_add_lot(
				out, "lot_%s_%03d" % [block_id, i], center, outward, kit_id,
				district_id, var_val, ground_height_fn, is_on_road_fn, exclusions, occupied
			)

	# Also populate the perpendicular sides of large rectangular blocks for complete street walls.
	var span_perp := env_local.size.y if frontage_along_x else env_local.size.x
	if span_perp >= 85.0:
		for side_idx in 2:
			var dir := Vector2(0.0, 1.0) if frontage_along_x else Vector2(1.0, 0.0)
			var outward := (Vector2(-1.0, 0.0) if side_idx == 0 else Vector2(1.0, 0.0)) if frontage_along_x else (Vector2(0.0, -1.0) if side_idx == 0 else Vector2(0.0, 1.0))
			var edge_pos := env_local.position if side_idx == 0 else env_local.end
			var cursor := 28.0
			var j := 0
			while cursor + 28.0 <= span_perp - 28.0:
				var var_val := rng.randf()
				var kit_id := _pick_kit(district_id, Vector2(22.0, 20.0), var_val, is_core, out.size() + j)
				var info: Dictionary = _kit_plans[kit_id]
				var kit_w := float(info["w"])
				var kit_d := float(info["d"])
				var setback := kit_d * 0.5 + float(info["veranda"]) + 3.0
				var along_pt := (Vector2(edge_pos.x, env_local.position.y + cursor + kit_w * 0.5) if frontage_along_x
					else Vector2(env_local.position.x + cursor + kit_w * 0.5, edge_pos.y))
				var center := along_pt - outward * setback
				_try_add_lot(
					out, "lot_%s_p%d_%03d" % [block_id, side_idx, j], center, outward, kit_id,
					district_id, var_val, ground_height_fn, is_on_road_fn, exclusions, occupied
				)
				cursor += kit_w + rng.randf_range(4.0, 9.0)
				j += 1


func _generate_strip_lots(
		out: Array[Dictionary],
		strips: Array,
		district_id: String,
		blk_seed: int,
		is_core: bool,
		ground_height_fn: Callable,
		is_on_road_fn: Callable,
		exclusions: Array[Dictionary],
		occupied: Dictionary
) -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = blk_seed + 31

	for s_idx in range(strips.size()):
		var st_var: Variant = strips[s_idx]
		if not (st_var is Dictionary):
			continue
		var st: Dictionary = st_var
		var origin_local := _to_local_vec2(st.get("origin_xz_m", [0.0, 0.0]))
		var dir_arr: Array = st.get("dir_xz", [1.0, 0.0])
		var norm_arr: Array = st.get("normal_xz", [0.0, 1.0])
		var dir := Vector2(float(dir_arr[0]), float(dir_arr[1])).normalized()
		var inward := Vector2(float(norm_arr[0]), float(norm_arr[1])).normalized()
		var outward := -inward
		var length_m := float(st.get("length_m", 0.0))
		var depth_m := float(st.get("depth_m", 0.0))
		if length_m < 10.0 or depth_m < 8.0:
			continue

		var cursor := 1.0
		var k := 0
		while cursor + 5.0 <= length_m:
			var var_val := rng.randf()
			var avail := Vector2(length_m - cursor, depth_m)
			var kit_id := _pick_kit(district_id, avail, var_val, is_core, out.size() + k)
			var info: Dictionary = _kit_plans[kit_id]
			var kit_w := float(info["w"])
			var kit_d := float(info["d"])
			if cursor + kit_w > length_m or kit_d > depth_m + 3.0:
				kit_id = "shophouse" if (length_m - cursor >= 8.4 and depth_m >= 11.5) else "shophouse_single"
				info = _kit_plans[kit_id]
				kit_w = float(info["w"])
				kit_d = float(info["d"])
			if cursor + kit_w > length_m:
				break
			var veranda := float(info["veranda"])
			var along := cursor + kit_w * 0.5
			# Strips from tightened BlockExtractor begin at setback ~4.5m; push front veranda >= 5.2m inward
			# from strip origin so building walls & doorsteps clear arterial/collector shoulders cleanly.
			var inset := maxf(kit_d * 0.5 + veranda + 5.2, minf(depth_m * 0.55, kit_d * 0.5 + veranda + 6.0))
			var center := origin_local + dir * along + inward * inset
			_try_add_lot(
				out, "lot_s_%d_%d_%02d" % [blk_seed, s_idx, k], center, outward, kit_id,
				district_id, var_val, ground_height_fn, is_on_road_fn, exclusions, occupied
			)
			cursor += kit_w + (rng.randf_range(1.6, 3.6) if is_core else rng.randf_range(5.0, 10.0))
			k += 1


func _generate_core_edge_lots(
		out: Array[Dictionary],
		blk_poly_local: PackedVector2Array,
		edge_ids: Array,
		edge_lookup: Dictionary,
		district_id: String,
		seed_val: int,
		ground_height_fn: Callable,
		is_on_road_fn: Callable,
		exclusions: Array[Dictionary],
		occupied: Dictionary
) -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_val
	var n := blk_poly_local.size()
	for i in range(n):
		var a := blk_poly_local[i]
		var b := blk_poly_local[(i + 1) % n]
		if minf(a.length(), b.length()) > 450.0:
			continue
		var seg := b - a
		var seg_len := seg.length()
		if seg_len < 40.0:
			continue
		var dir := seg / seg_len
		# CCW polygon in (X, Z): (-dir.y, dir.x) points inward.
		var inward := Vector2(-dir.y, dir.x)
		var outward := -inward
		var edge_w := 12.0
		if i < edge_ids.size() and edge_lookup.has(str(edge_ids[i])):
			edge_w = float(edge_lookup[str(edge_ids[i])].get("width_m", 12.0))
		var road_offset := edge_w * 0.5 + 4.8

		var cursor := 18.0
		var k := 0
		while cursor + 22.0 <= seg_len - 18.0:
			var var_val := rng.randf()
			var kit_id := _pick_kit(district_id, Vector2(24.0, 22.0), var_val, true, out.size() + k)
			var info: Dictionary = _kit_plans[kit_id]
			var kit_w := float(info["w"])
			var kit_d := float(info["d"])
			var veranda := float(info["veranda"])
			var center := a + dir * (cursor + kit_w * 0.5) + inward * (road_offset + kit_d * 0.5 + veranda)
			if center.length() <= 380.0 and Geometry2D.is_point_in_polygon(center, blk_poly_local):
				_try_add_lot(
					out, "lot_core_%d_%02d_%02d" % [seed_val % 1000, i, k], center, outward, kit_id,
					district_id, var_val, ground_height_fn, is_on_road_fn, exclusions, occupied
				)
			cursor += kit_w + rng.randf_range(4.0, 8.0)
			k += 1


func _ensure_core_cluster(
		out: Array[Dictionary],
		ground_height_fn: Callable,
		is_on_road_fn: Callable,
		exclusions: Array[Dictionary],
		occupied: Dictionary,
		base_seed: int
) -> void:
	var core_count := 0
	var boulevard_count := 0
	var boulevard_anchor := Vector2(60.0, 0.0)
	for lot in out:
		var c: Vector2 = lot["center"]
		if c.length() <= 160.0:
			core_count += 1
		if c.distance_squared_to(boulevard_anchor) <= 45.0 * 45.0:
			boulevard_count += 1
	if core_count >= 10 and boulevard_count >= 4:
		return

	var core_kits := ["hotel", "office", "civic_grocer", "apartment", "shophouse", "civic_office"]
	var rng := RandomNumberGenerator.new()
	rng.seed = base_seed + 991
	var step_idx := 0
	for x_off: float in [24.0, 56.0, 88.0, 120.0, 152.0, -32.0, -64.0, -96.0, -128.0]:
		for side_sign: float in [-1.0, 1.0]:
			var kit_id: String = core_kits[step_idx % core_kits.size()]
			var info: Dictionary = _kit_plans[kit_id]
			var z_pos := side_sign * (13.0 + float(info["d"]) * 0.5 + float(info["veranda"]))
			var outward := Vector2(0.0, -side_sign)
			_try_add_lot(
				out, "lot_anchor_%02d" % step_idx, Vector2(x_off, z_pos), outward, kit_id,
				"port_downtown", rng.randf(), ground_height_fn, is_on_road_fn, exclusions, occupied
			)
			step_idx += 1


func _try_add_lot(
		out: Array[Dictionary],
		lot_id: String,
		center: Vector2,
		outward_dir: Vector2,
		kit_id: String,
		district_id: String,
		variation: float,
		ground_height_fn: Callable,
		is_on_road_fn: Callable,
		exclusions: Array[Dictionary],
		occupied: Dictionary
) -> bool:
	var info: Dictionary = _kit_plans.get(kit_id, {})
	if info.is_empty():
		return false
	var kit_w := float(info["w"])
	var kit_d := float(info["d"])
	var veranda := float(info["veranda"])
	var total_h := float(info["total_h"])
	var entrance_x := float(info["entrance_x"])
	var rot_y := atan2(outward_dir.x, outward_dir.y)
	var obb_center := center + Vector2(0.0, veranda * 0.5).rotated(-rot_y)
	var half_size := Vector2(kit_w * 0.5, kit_d * 0.5 + veranda * 0.5)
	var radius := half_size.length()

	# 1. Fast OBB-vs-OBB spacing check first (no terrain/road bucket calls on overlapping candidates).
	var cell := _cell_of(obb_center)
	for dx in range(-1, 2):
		for dz in range(-1, 2):
			var c := cell + Vector2i(dx, dz)
			if not occupied.has(c):
				continue
			for prev: Dictionary in occupied[c]:
				var min_sep := radius + float(prev["radius"]) + LOT_SPACING_M
				if obb_center.distance_squared_to(prev["obb_center"]) > min_sep * min_sep:
					continue
				if _obbs_overlap(
					obb_center, half_size, rot_y,
					prev["obb_center"] as Vector2, prev["half_size"] as Vector2, float(prev["rot_y"]),
					LOT_SPACING_M
				):
					return false

	# 2. Exact OBB vs road segment+shoulder check across full building + veranda footprint.
	if _is_rect_on_road_fn.is_valid():
		if bool(_is_rect_on_road_fn.call(obb_center, half_size, rot_y, 1.6)):
			return false

	# 3. 9-point (3x3) footprint grid + doorstep for exclusions, point-road fallback, and terrain foundation drop.
	var grid_pts: Array[Vector2] = []
	for sx: float in [-kit_w * 0.5, 0.0, kit_w * 0.5]:
		for sz: float in [-kit_d * 0.5, 0.0, kit_d * 0.5 + veranda]:
			grid_pts.append(center + Vector2(sx, sz).rotated(-rot_y))
	var door_pt := center + Vector2(entrance_x, kit_d * 0.5 + veranda + 1.0).rotated(-rot_y)

	if not _is_rect_on_road_fn.is_valid() and is_on_road_fn.is_valid():
		for pt in grid_pts:
			if bool(is_on_road_fn.call(pt, ROAD_CLEARANCE_MARGIN_M)):
				return false
		if bool(is_on_road_fn.call(door_pt, 0.4)):
			return false

	var lot_aabb := Rect2(obb_center - Vector2(radius + 2.0, radius + 2.0), Vector2((radius + 2.0) * 2.0, (radius + 2.0) * 2.0))
	for ex: Dictionary in exclusions:
		var aabb: Rect2 = ex["aabb"]
		if not aabb.intersects(lot_aabb):
			continue
		var poly: PackedVector2Array = ex["poly"]
		for pt in grid_pts:
			if aabb.has_point(pt) and Geometry2D.is_point_in_polygon(pt, poly):
				return false
		if aabb.has_point(door_pt) and Geometry2D.is_point_in_polygon(door_pt, poly):
			return false

	# 4. Check foundation drop across 3x3 grid + doorstep.
	var low := INF
	var high := -INF
	var threshold_pt := center + Vector2(entrance_x, kit_d * 0.5).rotated(-rot_y)
	var door_y := 0.0
	if ground_height_fn.is_valid():
		door_y = maxf(float(ground_height_fn.call(door_pt)), float(ground_height_fn.call(threshold_pt)))
		if door_y <= 0.15:
			return false
		for pt in grid_pts:
			var h := float(ground_height_fn.call(pt))
			if h <= 0.10:
				return false
			low = minf(low, h)
			high = maxf(high, h)
		if high - low > MAX_FOUNDATION_DROP_M:
			return false

	if not occupied.has(cell):
		occupied[cell] = []
	occupied[cell].append({"obb_center": obb_center, "half_size": half_size, "rot_y": rot_y, "radius": radius})

	var wall_color: Color = WALL_COLORS[mini(int(variation * WALL_COLORS.size()), WALL_COLORS.size() - 1)]
	var roof_color: Color = ROOF_COLORS[mini(int(fmod(variation * 3.7, 1.0) * ROOF_COLORS.size()), ROOF_COLORS.size() - 1)]
	var basis_rot := Basis(Vector3.UP, rot_y)
	var wall_xform := Transform3D(
		basis_rot * Basis.from_scale(Vector3(kit_w, total_h, kit_d)),
		Vector3(center.x, door_y + FLOOR_LIP + total_h * 0.5, center.y)
	)
	var roof_xform := Transform3D(
		basis_rot * Basis.from_scale(Vector3(kit_w + 0.5, 0.36, kit_d + 0.5)),
		Vector3(center.x, door_y + FLOOR_LIP + total_h + 0.18, center.y)
	)

	out.append({
		"id": lot_id,
		"kit_id": kit_id,
		"label": _label_for_kit(kit_id, district_id),
		"district_id": district_id,
		"center": center,
		"rot_y": rot_y,
		"ground_y": door_y,
		"kit_w": kit_w,
		"kit_d": kit_d,
		"total_h": total_h,
		"wall_color": wall_color,
		"roof_color": roof_color,
		"proxy_wall_xform": wall_xform,
		"proxy_roof_xform": roof_xform,
	})
	return true


func _pick_kit(district_id: String, avail: Vector2, variation: float, is_core: bool, seq_idx: int) -> String:
	var max_w := maxf(avail.x, avail.y)
	if is_core and seq_idx < 8:
		var showcase := ["hotel", "office", "civic_grocer", "apartment", "shophouse", "civic_office", "shophouse", "shophouse_single"]
		var chosen: String = showcase[seq_idx % showcase.size()]
		var info: Dictionary = _kit_plans[chosen]
		if float(info["w"]) <= max_w + 6.0:
			return chosen

	match district_id:
		"port_downtown":
			if variation < 0.22 and max_w >= 22.0:
				return "hotel"
			if variation < 0.44 and max_w >= 20.0:
				return "office"
			if variation < 0.66 and max_w >= 18.0:
				return "apartment"
			return "shophouse" if max_w >= 8.4 else "shophouse_single"
		"harbor_quay":
			if variation < 0.22 and max_w >= 28.0:
				return "civic_office"
			if variation < 0.48 and max_w >= 22.0:
				return "civic_grocer"
			if variation < 0.68 and max_w >= 20.0:
				return "office"
			return "shophouse" if max_w >= 8.4 else "shophouse_single"
		"corridor_midtown":
			if variation < 0.30 and max_w >= 18.0:
				return "apartment"
			if variation < 0.72 and max_w >= 8.4:
				return "shophouse"
			return "shophouse_single"
		_:
			# south_river_edge or fallback
			return "shophouse" if (variation < 0.58 and max_w >= 8.4) else "shophouse_single"


func _label_for_kit(kit_id: String, district_id: String) -> String:
	match kit_id:
		"hotel":
			return "Gulf Port Hotel"
		"office":
			return "Harbor Trade Office" if district_id == "harbor_quay" else "Port Commerce Office"
		"civic_office":
			return "Port Authority Hall"
		"civic_grocer":
			return "Harbor Provision Market"
		"apartment":
			return "Coastal Apartments"
		"shophouse_single":
			return "Narrow Shophouse"
		_:
			return "Gulf Shophouse"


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


func _extract_local_exclusions(layout: Dictionary) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var cm: Dictionary = layout.get("control_map", {})
	var ex_arr: Array = cm.get("exclusions", [])
	for ex_var in ex_arr:
		if not (ex_var is Dictionary):
			continue
		var poly := _poly_to_local(ex_var.get("polygon_xz_m", []))
		if poly.size() >= 3:
			var aabb := Rect2(poly[0], Vector2.ZERO)
			for p in poly:
				aabb = aabb.expand(p)
			out.append({"poly": poly, "aabb": aabb})
	return out


func _build_local_edge_lookup(layout: Dictionary) -> Dictionary:
	var lookup := {}
	for e_var in layout.get("edges", []):
		if e_var is Dictionary:
			lookup[str(e_var.get("id", ""))] = e_var
	return lookup


func _poly_to_local(pts: Array) -> PackedVector2Array:
	var out := PackedVector2Array()
	for p in pts:
		if p is Array and p.size() >= 2:
			out.append(Vector2(float(p[0]) - ORIGIN_XZ_M.x, float(p[1]) - ORIGIN_XZ_M.y))
	return out


func _to_local_vec2(pair: Variant) -> Vector2:
	if pair is Array and (pair as Array).size() >= 2:
		return Vector2(float(pair[0]) - ORIGIN_XZ_M.x, float(pair[1]) - ORIGIN_XZ_M.y)
	return Vector2.ZERO


func _lot_polygon(center: Vector2, size_xz: Vector2, rot_y: float) -> PackedVector2Array:
	var hw := size_xz.x * 0.5
	var hd := size_xz.y * 0.5
	return PackedVector2Array([
		center + Vector2(-hw, -hd).rotated(-rot_y),
		center + Vector2(hw, -hd).rotated(-rot_y),
		center + Vector2(hw, hd).rotated(-rot_y),
		center + Vector2(-hw, hd).rotated(-rot_y),
	])


static func _obbs_overlap(
		c1: Vector2, h1: Vector2, r1: float,
		c2: Vector2, h2: Vector2, r2: float,
		spacing: float
) -> bool:
	var u1 := Vector2(cos(r1), -sin(r1))
	var v1 := Vector2(sin(r1), cos(r1))
	var u2 := Vector2(cos(r2), -sin(r2))
	var v2 := Vector2(sin(r2), cos(r2))
	var pad := spacing * 0.5
	var ph1 := h1 + Vector2(pad, pad)
	var ph2 := h2 + Vector2(pad, pad)
	var d := c2 - c1
	for ax: Vector2 in [u1, v1, u2, v2]:
		var dist := absf(d.dot(ax))
		var r_a := ph1.x * absf(u1.dot(ax)) + ph1.y * absf(v1.dot(ax))
		var r_b := ph2.x * absf(u2.dot(ax)) + ph2.y * absf(v2.dot(ax))
		if dist >= r_a + r_b:
			return false
	return true


func _cell_of(xz: Vector2) -> Vector2i:
	return Vector2i(floori(xz.x / CELL_SIZE_M), floori(xz.y / CELL_SIZE_M))


func _clear_existing() -> void:
	map_areas.clear()
	_lots.clear()
	_grid.clear()
	_active_buildings.clear()
	lot_count = 0
	active_enterable_count = 0
	active_interior = null
	_last_stream_xz = Vector2(INF, INF)
	for child in get_children():
		remove_child(child)
		child.queue_free()
	_proxy_cells.clear()
