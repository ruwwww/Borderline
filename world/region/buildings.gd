extends Node3D

const Layout = preload("layout.gd")
const Blocks = preload("res://addons/city_blocks/block_layout.gd")
const Visibility = preload("res://addons/world_visibility/visibility_ranges.gd")
const Enterable = preload("res://addons/enterable_buildings/enterable_building.gd")
const Plan = preload("res://addons/enterable_buildings/floor_plan.gd")
const Solver = preload("res://addons/enterable_buildings/layout_solver.gd")

const TREE_RANGE := 160.0
const TRUNK_RANGE := 118.0
const RANGE_MARGIN := 14.0
const SHELL_CULL_DISTANCE := 460.0
const FLOOR_LIP := 0.009

const WALLS := [
	Color("#e2d4b7"), Color("#d5ab74"), Color("#c67e5c"), Color("#b4c2b1"),
	Color("#dec88e"), Color("#c5baa5"), Color("#9fb3ad"),
]
const ROOFS := [
	Color("#9c4f3b"), Color("#3e5c58"), Color("#b35e43"), Color("#6c7675"), Color("#8c683d"),
]

var _by_cell: Dictionary = {}
var _box := BoxMesh.new()
var _tree := SphereMesh.new()
var _tree_proxy := SphereMesh.new()
var _material := StandardMaterial3D.new()
var _trunks: Array[MultiMeshInstance3D] = []
var _canopies: Array[MultiMeshInstance3D] = []
var _canopy_proxies: Array[MultiMeshInstance3D] = []
var _enterables: Array[Enterable] = []


func _init() -> void:
	_material.vertex_color_use_as_albedo = true
	_material.roughness = 0.89
	_tree.radial_segments = 7
	_tree.rings = 4
	_tree.radius = 1.0
	_tree.height = 2.0
	_tree_proxy.radial_segments = 4
	_tree_proxy.rings = 1
	_tree_proxy.radius = 1.0
	_tree_proxy.height = 2.0


func set_visibility_lod(enabled: bool) -> void:
	for trunk in _trunks:
		Visibility.near_detail(trunk, TRUNK_RANGE if enabled else 0.0, RANGE_MARGIN)
	for i in _canopies.size():
		var near_model := _canopies[i]
		var proxy := _canopy_proxies[i]
		var bounds := near_model.get_aabb().merge(proxy.get_aabb())
		Visibility.lod_pair(near_model, proxy, bounds, TREE_RANGE if enabled else 0.0, RANGE_MARGIN)
	for building in _enterables:
		building.shell_cull_distance = SHELL_CULL_DISTANCE if enabled else 0.0
		var shell := building.get_node_or_null("Shell")
		if shell:
			var occluder := shell.get_node_or_null("ShellOccluder") as OccluderInstance3D
			if occluder:
				occluder.visible = enabled


func build(region: Node3D) -> Array[Dictionary]:
	var sites: Array[Dictionary] = []
	var exclusions: Array[Rect2] = [Layout.CIVIC_PLAZA, Layout.FREIGHT_YARD, Layout.CUSTOMS_GATE]
	for x in range(Layout.CITY_X.size() - 1):
		for z in range(Layout.CITY_Z.size() - 1):
			var low := Vector2(Layout.CITY_X[x] + 10.0, Layout.CITY_Z[z] + 10.0)
			var high := Vector2(Layout.CITY_X[x + 1] - 10.0, Layout.CITY_Z[z + 1] - 10.0)
			var id := Layout.grid_id(x, z)
			var envelope := Rect2(low, high - low)
			var lots := Blocks.subdivide(id, envelope, true, 6832 + x * 13 + z * 7,
				Vector2(10.0, 20.0), region.ground_height, exclusions, 2.5)
			for lot_idx in lots.size():
				var lot: Dictionary = lots[lot_idx]
				var variation: float = lot.variation
				var downtown := x < 2 and z != 2
				lot.district = &"downtown" if downtown else &"old_town"
				lot.seed = 6832 + x * 131 + z * 53 + lot_idx * 17
				lot.rot = PI if lot.footprint.get_center().y > envelope.get_center().y else 0.0
				lot.storeys = 3 if downtown else 2
				sites.append(lot)
	# North Terrace enterable shophouses along Layout.TERRACE_STRIP (clear of z=-420 road).
	var terrace := Layout.TERRACE_STRIP
	for row_idx in 2:
		var z_top: float = terrace.position.y + 4.0 if row_idx == 0 else terrace.end.y - 20.0
		var lots := Blocks.subdivide(StringName("terrace_%d" % row_idx),
			Rect2(terrace.position.x + 6.0, z_top, terrace.size.x - 12.0, 18.0),
			true, 5201 + row_idx, Vector2(9.0, 17.0), region.ground_height, [], 2.3)
		for lot_idx in lots.size():
			var lot: Dictionary = lots[lot_idx]
			lot.district = &"terrace"
			lot.seed = 5201 + row_idx * 97 + lot_idx * 19
			lot.rot = 0.0 if row_idx == 0 else PI
			lot.storeys = 1 + int(lot.variation > 0.42)
			sites.append(lot)
	# South Paddy Fields / Depot enterable rural shophouses & depot buildings in Layout.SOUTH_DEPOT.
	var depot := Layout.SOUTH_DEPOT
	for i in 4:
		var footprint := Rect2(depot.position.x + 10.0 + i * 24.0, depot.position.y + 34.0, 13.0, 11.0)
		var center_h: float = region.ground_height.call(footprint.get_center())
		sites.append({
			"id": StringName("fields_%d" % i), "footprint": footprint, "storeys": 1,
			"district": &"fields", "seed": 9100 + i * 29, "rot": PI,
			"ground_low": center_h - 0.25,
			"ground_high": center_h + 0.10,
			"variation": 0.18 + i * 0.19,
		})

	var spawned: Array[Enterable] = []
	for lot in sites:
		var building := _spawn_enterable(lot, region)
		if building == null:
			continue
		add_child(building)
		_enterables.append(building)
		spawned.append(building)
		var footprint: Rect2 = lot.footprint
		var id: Vector2i = region.cell_id(footprint.get_center())
		region.map_areas.append({"kind": "building", "polygon": region.rectangle(footprint)})
		if not _by_cell.has(id):
			_by_cell[id] = []
		_by_cell[id].append(lot)

	if region.has_method("register_interiors"):
		region.register_interiors(spawned)
	return sites


func add_trees(tile: MeshInstance3D, transforms: Array[Transform3D]) -> void:
	if transforms.is_empty():
		return
	var bodies: Array[Dictionary] = []
	var trunks: Array[Dictionary] = []
	for i in transforms.size():
		var pose := transforms[i]
		var color := Color("#365431").lerp(Color("#728450"), (i % 13) / 12.0)
		bodies.append({"transform": pose, "color": color})
		var height := pose.basis.y.y
		var center := pose.origin - Vector3.UP * (height * 0.56)
		_box_at(trunks, center, Vector3(0.20, height * 1.1, 0.20), Color("#654c37"))
	_canopies.append(_batch(tile, "Canopy", _tree, bodies))
	_canopy_proxies.append(_batch(tile, "CanopyProxy", _tree_proxy, bodies))
	_trunks.append(_batch(tile, "Trunks", _box, trunks))


func add_colliders(_id: Vector2i, _origin: Vector2, _body: StaticBody3D) -> void:
	# EnterableBuilding owns its own Shell & lazy-loaded FitOut StaticBody3D colliders.
	pass


func _spawn_enterable(lot: Dictionary, region: Node3D) -> Enterable:
	var footprint: Rect2 = lot.footprint
	var variation: float = lot.variation
	var district: StringName = lot.get("district", &"old_town")
	var kit_id := _kit_for_lot(footprint, variation, district)
	var building := Enterable.new()
	building.name = String(lot.id)
	building.setup_baked("res://assets/buildings/%s" % kit_id, kit_id)
	if building.plan == null or not building.plan.valid():
		building.queue_free()
		return null
	building.plan.label = _label_for_kit(kit_id, district)
	building.exterior_color = WALLS[mini(int(variation * WALLS.size()), WALLS.size() - 1)]
	building.roof_color = ROOFS[mini(int(fmod(variation * 3.7, 1.0) * ROOFS.size()), ROOFS.size() - 1)]
	var center := footprint.get_center()
	var rot_y := float(lot.get("rot", 0.0))
	var door_local := Vector2(building.plan.entrance_x, building.plan.bounds().end.y)
	var door_world := center + door_local.rotated(-rot_y)
	var door_ground: float = region.ground_height(door_world)
	building.position = Vector3(center.x, door_ground + FLOOR_LIP, center.y)
	building.rotation.y = rot_y
	return building


func _kit_for_lot(footprint: Rect2, variation: float, district: StringName) -> String:
	var w := footprint.size.x
	var d := footprint.size.y
	if district == &"downtown":
		if variation < 0.28 and w >= 20.0 and d >= 18.0:
			return "office"
		if variation < 0.56 and w >= 22.0 and d >= 16.0:
			return "hotel"
		if variation < 0.82 and w >= 18.0 and d >= 15.0:
			return "apartment"
		if w >= 8.4 and d >= 14.0:
			return "shophouse"
		return "shophouse_single"
	if district == &"old_town":
		if variation > 0.72 and w >= 18.0 and d >= 15.0:
			return "apartment"
		if variation > 0.55 and w >= 16.0 and d >= 13.0:
			return "civic_grocer"
		if w >= 8.4 and d >= 14.0:
			return "shophouse"
		return "shophouse_single"
	if district == &"fields":
		return "shophouse" if w >= 8.4 and d >= 14.0 else "shophouse_single"
	# North Terrace
	return "shophouse" if w >= 8.4 and d >= 14.0 else "shophouse_single"


func _label_for_kit(kit_id: String, district: StringName) -> String:
	if district == &"fields":
		return "Paddy Depot House"
	if district == &"terrace":
		return "Terrace Shophouse"
	match kit_id:
		"office":
			return "District Office"
		"hotel":
			return "Border Hotel"
		"apartment":
			return "City Apartments"
		"civic_grocer":
			return "Guild Hall"
		"shophouse_single":
			return "Narrow Shophouse"
		_:
			return "Town Shophouse"


func _box_at(pieces: Array[Dictionary], center: Vector3, size: Vector3, color: Color) -> void:
	pieces.append({"transform": Transform3D(Basis.from_scale(size), center), "color": color})


func _batch(tile: MeshInstance3D, label: String, mesh: Mesh, items: Array[Dictionary]) -> MultiMeshInstance3D:
	var batch := MultiMesh.new()
	batch.transform_format = MultiMesh.TRANSFORM_3D
	batch.use_colors = true
	batch.mesh = mesh
	batch.instance_count = items.size()
	for i in items.size():
		batch.set_instance_transform(i, items[i].transform)
		batch.set_instance_color(i, items[i].color)
	var node := MultiMeshInstance3D.new()
	node.name = label
	node.multimesh = batch
	node.material_override = _material
	tile.add_child(node)
	return node
