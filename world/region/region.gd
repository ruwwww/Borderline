extends Node3D

const Layout = preload("layout.gd")
const RegionRoads = preload("region_roads.gd")
const TargetHeight = preload("res://addons/terrain_field/target_height.gd")
const HeightTile = preload("res://addons/terrain_field/height_tile.gd")
const RegionBuildings = preload("buildings.gd")
const CivicInteriors = preload("civic_interiors.gd")
const Interior = preload("res://addons/enterable_buildings/enterable_building.gd")
const Countryside = preload("res://world/nature/countryside.gd")
const LOAD_RADIUS := 180.0
const UNLOAD_RADIUS := 230.0
const INTERIOR_BUCKET_SIZE := 64.0

var bounds := Layout.BOUNDS
var roads := RegionRoads.new()
var cells: Dictionary[Vector2i, HeightTile] = {}
var active_cells: Dictionary[Vector2i, StaticBody3D] = {}
var map_areas: Array[Dictionary] = []
var map_points: Array[Dictionary] = []
var buildings: Array[Dictionary] = []
var interiors: Array[Interior] = []
var civic_interiors: Array[Interior] = []
var active_interior: Interior
var _interior_buckets: Dictionary = {}
var _registered_interiors: Dictionary = {}
var _loaded_interiors: Array[Interior] = []
var civic_arrival: Area3D
var terrain_surface: ShaderMaterial
var water_surface := ShaderMaterial.new()
var build_ms := 0.0
var _target: TargetHeight
var _detail := FastNoiseLite.new()
var _foliage_noise := FastNoiseLite.new()
var _countryside: Countryside
var _player: CharacterBody3D
var _city := RegionBuildings.new()
var _last_update := Vector2(INF, INF)
var _interior_heights := PackedFloat32Array()


func _ready() -> void:
	var start := Time.get_ticks_usec()
	_countryside = get_parent().get_node("Countryside")
	_player = get_parent().get_node("Player")
	_target = TargetHeight.from_mesh(Layout.target_mesh(), Transform3D.IDENTITY, bounds, Vector2i(384, 340), 0.0)
	print_verbose("Region target sampled")
	_detail.seed = 4333
	_detail.frequency = 0.024
	_foliage_noise.seed = 84157
	_foliage_noise.frequency = 0.008
	roads.name = "RoadNetwork"
	add_child(roads)
	roads.build_region(natural_height, _countryside.ground_height(Countryside.RIDGE_GATE) + 0.004)
	print_verbose("Region road graph built")
	var paint := StandardMaterial3D.new()
	paint.albedo_color = Color("#dfd1ab")
	paint.roughness = 0.82
	roads.marking_material = paint
	terrain_surface = _countryside.terrain_surface.duplicate()
	var ridge_join := _countryside.ridge_join()
	terrain_surface.set_shader_parameter("road_mask", ImageTexture.create_from_image(bake_road_mask()))
	terrain_surface.set_shader_parameter("terrain_rect", Vector4(bounds.position.x, bounds.position.y, bounds.size.x, bounds.size.y))
	print_verbose("Region road mask baked")
	for site: Rect2 in CivicInteriors.SITES:
		_interior_heights.append(natural_height(site.get_center()))
	_build_cells()
	print_verbose("Region ground cells baked")
	roads.build_markings(ground_height)
	print_verbose("Region road markings sampled")
	map_areas.append({"kind": "natural", "polygon": rectangle(bounds)})
	map_areas.append_array(roads.map_areas)
	map_areas.append(ridge_join)
	map_areas.append({"kind": "yard", "polygon": rectangle(Layout.CIVIC_PLAZA)})
	map_areas.append({"kind": "yard", "polygon": rectangle(Layout.FREIGHT_YARD)})
	map_areas.append({"kind": "checkpoint", "polygon": rectangle(Layout.CUSTOMS_GATE)})
	map_areas.append({"kind": "yard", "polygon": rectangle(Layout.SOUTH_DEPOT)})
	for row in Layout.POINTS:
		map_points.append({"id": row[0], "label": row[1], "position": row[2]})
	add_child(_city)
	buildings = _city.build(self)
	set_visibility_lod(true)
	civic_interiors = CivicInteriors.add_to(self, _interior_heights)
	for i in civic_interiors.size():
		var interior := civic_interiors[i]
		register_interior(interior)
		var exit: Vector2 = interior.floor_map.exit
		var location := interior.to_global(Vector3(exit.x, 0.0, exit.y))
		map_areas.append({"kind": "building", "polygon": rectangle(CivicInteriors.SITES[i])})
		map_points.append({"id": CivicInteriors.SITES_IDS[i], "label": interior.plan.label, "kind": "entrance",
			"position": Vector2(location.x, location.z)})
	_build_reservoir()
	_build_canal()
	_build_freight_infrastructure()
	_build_roadside_infrastructure()
	_build_civic_arrival()
	_build_boundaries()
	_refresh_collision(true)
	build_ms = (Time.get_ticks_usec() - start) / 1000.0
	print_verbose("Region initialized in ", build_ms, " ms")


func _physics_process(_delta: float) -> void:
	refresh_player_streaming()


func register_interior(building: Interior) -> void:
	if building == null or _registered_interiors.has(building):
		return
	_registered_interiors[building] = true
	interiors.append(building)
	var b_rect: Rect2 = building.plan.bounds() if building.plan else Rect2(-10, -10, 20, 20)
	var world_rect: Rect2
	if building.is_inside_tree():
		var c0 := building.to_global(Vector3(b_rect.position.x, 0.0, b_rect.position.y))
		world_rect = Rect2(Vector2(c0.x, c0.z), Vector2.ZERO)
		for corner: Vector2 in [
			Vector2(b_rect.end.x, b_rect.position.y),
			b_rect.end,
			Vector2(b_rect.position.x, b_rect.end.y),
		]:
			var pt := building.to_global(Vector3(corner.x, 0.0, corner.y))
			world_rect = world_rect.expand(Vector2(pt.x, pt.z))
	else:
		var pos := building.position
		var span := maxf(b_rect.size.x, b_rect.size.y)
		world_rect = Rect2(Vector2(pos.x, pos.z) - Vector2(span, span) * 0.5, Vector2(span, span))
	world_rect = world_rect.grow(building.unload_radius)
	var min_b := _interior_bucket(world_rect.position)
	var max_b := _interior_bucket(world_rect.end)
	for bx in range(min_b.x, max_b.x + 1):
		for bz in range(min_b.y, max_b.y + 1):
			var key := Vector2i(bx, bz)
			if not _interior_buckets.has(key):
				_interior_buckets[key] = []
			_interior_buckets[key].append(building)


func register_interiors(list: Array[Interior]) -> void:
	for building in list:
		register_interior(building)


func _interior_bucket(at: Vector2) -> Vector2i:
	return Vector2i(floori(at.x / INTERIOR_BUCKET_SIZE), floori(at.y / INTERIOR_BUCKET_SIZE))


func refresh_player_streaming(force := false) -> void:
	_refresh_collision(force)
	var player_pos := _player.global_position
	var bucket := _interior_bucket(Vector2(player_pos.x, player_pos.z))
	var nearby: Array = _interior_buckets.get(bucket, [])
	active_interior = null
	var still_loaded: Array[Interior] = []
	var checked: Dictionary = {}
	for interior: Interior in nearby:
		if not is_instance_valid(interior):
			continue
		checked[interior] = true
		interior.update_observer(player_pos)
		if interior.is_content_loaded():
			still_loaded.append(interior)
		if active_interior == null and interior.contains_player(player_pos):
			active_interior = interior
	for interior: Interior in _loaded_interiors:
		if not is_instance_valid(interior) or checked.has(interior):
			continue
		interior.update_observer(player_pos)
		if interior.is_content_loaded():
			still_loaded.append(interior)
	_loaded_interiors = still_loaded


func set_visibility_lod(enabled: bool) -> void:
	_city.set_visibility_lod(enabled)


func find_nearest_door(world_pos: Vector3, max_dist: float = 2.4) -> Node3D:
	var best: Node3D = null
	var best_dist := max_dist
	for interior: Interior in _loaded_interiors:
		if not is_instance_valid(interior) or not interior.has_method("find_nearest_door"):
			continue
		var candidate: Node3D = interior.find_nearest_door(world_pos, best_dist)
		if candidate != null and is_instance_valid(candidate):
			var pt: Vector3 = candidate.interaction_point() if candidate.has_method("interaction_point") else candidate.global_position
			var d := world_pos.distance_to(pt)
			if d <= best_dist:
				best_dist = d
				best = candidate
	return best


func natural_height(at: Vector2) -> float:
	var water_distance := ((at - Layout.RESERVOIR) / Layout.WATER_RADIUS).length()
	var basin := 3.6 * (1.0 - smoothstep(0.18, 1.48, water_distance))
	var canal_dist := _canal_distance(at)
	var canal_cut := 1.6 * (1.0 - smoothstep(3.5, 9.0, canal_dist))
	var amplitude := 0.55 if at.x < -220.0 and absf(at.y) < 240.0 else 1.5
	return _target.height_at(at) + amplitude * _detail.get_noise_2dv(at) - basin - canal_cut


func ground_height(at: Vector2) -> float:
	if Layout.INLAY.has_point(at):
		return _inlay_height(at)
	var tile: HeightTile = cells.get(cell_id(at))
	return tile.height_at(at) if tile else natural_height(at)


func cell_id(at: Vector2) -> Vector2i:
	return Vector2i(_interval(Layout.X_CUTS, at.x), _interval(Layout.Z_CUTS, at.y))


func bake_road_mask() -> Image:
	return roads.bake_surface_mask(bounds, Vector2i(3768, 3320), [_countryside.ridge_join()])


static func rectangle(area: Rect2) -> PackedVector2Array:
	return PackedVector2Array([area.position, Vector2(area.end.x, area.position.y), area.end, Vector2(area.position.x, area.end.y)])


func _interval(cuts: Array, at: float) -> int:
	var index := maxi(cuts.bsearch(at, false) - 1, 0)
	return mini(index, cuts.size() - 2)


func _graded_height(at: Vector2) -> float:
	var base := natural_height(at)
	if Layout.FREIGHT_YARD.grow(8.0).has_point(at):
		var yard_edge := at.clamp(Layout.FREIGHT_YARD.position, Layout.FREIGHT_YARD.end)
		var yard_dist := at.distance_to(yard_edge)
		base = lerpf(natural_height(Layout.FREIGHT_DOCK), base, smoothstep(0.0, 8.0, yard_dist))
	var alignment := roads.local_alignment(at)
	var height := roads.profile.grade(alignment.x, alignment.y, base)
	var edge := at.clamp(Layout.INLAY.position, Layout.INLAY.end)
	var distance := at.distance_to(edge)
	if distance < 12.0:
		height = lerpf(_inlay_height(edge), height, smoothstep(0.0, 12.0, distance))
	if Layout.CIVIC_PLAZA.grow(6.0).has_point(at):
		for i in CivicInteriors.SITES.size():
			var pad: Rect2 = CivicInteriors.SITES[i].grow(2.3)
			var offset := at.distance_to(at.clamp(pad.position, pad.end))
			height = lerpf(_interior_heights[i], height, smoothstep(0.0, 3.0, offset))
	return height


func _inlay_height(at: Vector2) -> float:
	if at.x >= Countryside.BOUNDS.position.x:
		return _countryside.ground_height(at)
	if is_equal_approx(at.x, Layout.INLAY.position.x):
		return lerpf(0.017, -0.005, smoothstep(4.95, 5.55, absf(at.y - 19.0)))
	return -0.005


func _surface_color(at: Vector2, elevation: float) -> Color:
	var variation := _detail.get_noise_2dv(at * 2.1)
	var color := Color("#667751").lerp(Color("#a4a670"), clampf(0.4 + variation * 0.73, 0.0, 1.0))
	var silt := 1.0 - smoothstep(1.0, 4.0, elevation)
	color = color.lerp(Color("#9c895c"), silt * 0.65)
	if at.y > 240.0 and at.y < 540.0 and at.x > -240.0 and at.x < 360.0:
		var row := fposmod(at.y - at.x * 0.12, 24.0)
		color = color.lerp(Color("#808e48") if row > 3.2 else Color("#a4915e"), 0.52)
	if Layout.FREIGHT_YARD.has_point(at):
		color = color.lerp(Color("#7f7c71"), 0.88)
	if Layout.CIVIC_PLAZA.has_point(at):
		color = color.lerp(Color("#77766d"), 0.90)
	if Layout.SOUTH_DEPOT.has_point(at):
		color = color.lerp(Color("#8c7f68"), 0.85)
	return color


func _build_cells() -> void:
	for row in range(Layout.Z_CUTS.size() - 1):
		for column in range(Layout.X_CUTS.size() - 1):
			var a := Vector2(Layout.X_CUTS[column], Layout.Z_CUTS[row])
			var b := Vector2(Layout.X_CUTS[column + 1], Layout.Z_CUTS[row + 1])
			var area := Rect2(a, b - a)
			if Layout.INLAY.encloses(area):
				continue
			var columns := Countryside.COLUMNS if a.x == Countryside.BOUNDS.position.x else ceili(area.size.x / 3.0)
			var rows := Countryside.ROWS if a.y == Countryside.BOUNDS.position.y else ceili(area.size.y / 3.0)
			var id := Vector2i(column, row)
			var tile := HeightTile.new()
			tile.name = "Tile_%d_%d" % [column, row]
			tile.bake(area, Vector2i(columns, rows), _graded_height, _surface_color)
			tile.material_override = terrain_surface
			tile.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			add_child(tile)
			cells[id] = tile
			_build_trees(tile, id)


func _build_trees(tile: HeightTile, id: Vector2i) -> void:
	if tile.area.intersects(Rect2(-640, -235, 400, 400)):
		return
	var random := RandomNumberGenerator.new()
	random.seed = 39523 + id.x * 14719 + id.y * 8563
	var transforms: Array[Transform3D] = []
	for i in 110:
		var point := tile.area.position + tile.area.size * Vector2(random.randf(), random.randf())
		var height := tile.height_at(point)
		if _foliage_noise.get_noise_2dv(point) < 0.015 or roads.local_alignment(point).x < 12.0 or height < 2.6:
			continue
		if point.y > 240.0 and point.y < 540.0 and point.x > -240.0 and point.x < 360.0:
			continue
		if Layout.FREIGHT_YARD.grow(10.0).has_point(point) or Layout.TERRACE_STRIP.grow(10.0).has_point(point):
			continue
		if Layout.SOUTH_DEPOT.grow(10.0).has_point(point) or _canal_distance(point) < 12.0:
			continue
		var scale := random.randf_range(2.0, 4.6)
		var pose := Vector3(point.x - tile.area.position.x, height + scale * 0.80, point.y - tile.area.position.y)
		transforms.append(Transform3D(Basis.from_scale(Vector3(scale * 0.52, scale * 0.8, scale * 0.52)), pose))
	_city.add_trees(tile, transforms)


func _canal_distance(at: Vector2) -> float:
	var best := INF
	for i in range(Layout.CANAL_PATH.size() - 1):
		var a := Layout.CANAL_PATH[i]
		var b := Layout.CANAL_PATH[i + 1]
		var seg := b - a
		var t := clampf((at - a).dot(seg) / seg.length_squared(), 0.0, 1.0)
		best = minf(best, at.distance_to(a + seg * t))
	return best


func _build_reservoir() -> void:
	var mesh := SurfaceTool.new()
	mesh.begin(Mesh.PRIMITIVE_TRIANGLES)
	var outline := PackedVector2Array()
	for i in 48:
		var edge := Layout.RESERVOIR + Vector2.from_angle(TAU * i / 48.0) * Layout.WATER_RADIUS
		var next := Layout.RESERVOIR + Vector2.from_angle(TAU * (i + 1) / 48.0) * Layout.WATER_RADIUS
		outline.append(edge)
		for at: Vector2 in [Layout.RESERVOIR, edge, next]:
			mesh.set_uv((at - Layout.RESERVOIR) / (2.0 * Layout.WATER_RADIUS) + Vector2(0.5, 0.5))
			mesh.add_vertex(Vector3(at.x, Layout.WATER_LEVEL, at.y))
	mesh.generate_normals()
	var water := MeshInstance3D.new()
	water.name = "Reservoir"
	water.mesh = mesh.commit()
	water_surface.shader = preload("res://world/weather/pond.gdshader")
	water.material_override = water_surface
	add_child(water)
	map_areas.append({"kind": "water", "polygon": outline})


func _build_canal() -> void:
	var water_mesh := SurfaceTool.new()
	water_mesh.begin(Mesh.PRIMITIVE_TRIANGLES)
	var left_bank := PackedVector2Array()
	var right_bank := PackedVector2Array()
	var half_w := Layout.CANAL_WIDTH * 0.5
	var bank_mat := StandardMaterial3D.new()
	bank_mat.albedo_color = Color("#8f8778")
	bank_mat.roughness = 0.92
	var canal_node := Node3D.new()
	canal_node.name = "IrrigationCanal"
	add_child(canal_node)
	for i in range(Layout.CANAL_PATH.size() - 1):
		var a := Layout.CANAL_PATH[i]
		var b := Layout.CANAL_PATH[i + 1]
		var dir := (b - a).normalized()
		var side := Vector2(-dir.y, dir.x) * half_w
		var a_l := a + side
		var a_r := a - side
		var b_l := b + side
		var b_r := b - side
		if i == 0:
			left_bank.append(a_l)
			right_bank.append(a_r)
		left_bank.append(b_l)
		right_bank.append(b_r)
		for tri in [[a_l, b_l, b_r], [a_l, b_r, a_r]]:
			for pt: Vector2 in tri:
				water_mesh.set_uv(pt * 0.05)
				water_mesh.add_vertex(Vector3(pt.x, Layout.WATER_LEVEL, pt.y))
		var length := a.distance_to(b)
		var mid := (a + b) * 0.5
		var angle := atan2(dir.x, dir.y)
		for bank_sign: float in [-1.0, 1.0]:
			var wall := MeshInstance3D.new()
			var box := BoxMesh.new()
			box.size = Vector3(0.9, 1.6, length + 0.5)
			wall.mesh = box
			wall.material_override = bank_mat
			var offset: Vector2 = mid + Vector2(-dir.y, dir.x) * (half_w + 0.45) * bank_sign
			wall.position = Vector3(offset.x, Layout.WATER_LEVEL + 0.25, offset.y)
			wall.rotation.y = angle
			canal_node.add_child(wall)
	water_mesh.generate_normals()
	var water := MeshInstance3D.new()
	water.name = "CanalWater"
	water.mesh = water_mesh.commit()
	water.material_override = water_surface
	canal_node.add_child(water)
	right_bank.reverse()
	var poly := PackedVector2Array()
	poly.append_array(left_bank)
	poly.append_array(right_bank)
	map_areas.append({"kind": "water", "polygon": poly})
	# Concrete canal bridge where the southern road crosses the canal near (215, 398).
	var bridge := StaticBody3D.new()
	bridge.name = "CanalBridge"
	var bridge_at := Vector2(215.0, 398.0)
	bridge.position = Vector3(bridge_at.x, ground_height(bridge_at), bridge_at.y)
	bridge.rotation.y = -0.34
	canal_node.add_child(bridge)
	_add_kiosk_box(bridge, Vector3(0.0, 0.15, 0.0), Vector3(16.0, 0.45, 11.5), Color("#928e84"))
	for z_side in [-5.4, 5.4]:
		_add_kiosk_box(bridge, Vector3(0.0, 0.78, z_side), Vector3(16.0, 0.85, 0.35), Color("#b9b3a3"))


func _build_freight_infrastructure() -> void:
	var infra := Node3D.new()
	infra.name = "FreightInfrastructure"
	add_child(infra)
	# Cambodia x Thailand border/customs checkpoint arch straddling the freight highway.
	var gate := StaticBody3D.new()
	gate.name = "CustomsCheckpointArch"
	var gate_at := Layout.CUSTOMS_GATE.get_center()
	gate.position = Vector3(gate_at.x, ground_height(gate_at), gate_at.y)
	infra.add_child(gate)
	for z_offset in [-7.6, 7.6]:
		_add_kiosk_box(gate, Vector3(0.0, 2.7, z_offset), Vector3(1.6, 5.4, 1.6), Color("#d7d0be"))
	_add_kiosk_box(gate, Vector3(0.0, 5.55, 0.0), Vector3(5.6, 0.55, 18.2), Color("#3c5b59"), false)
	_add_kiosk_box(gate, Vector3(0.0, 6.15, 0.0), Vector3(4.2, 0.65, 16.0), Color("#ca9c54"), false)
	# Freight yard perimeter bollards & loading bay stripes.
	var yard := Layout.FREIGHT_YARD
	var y_base := ground_height(Layout.FREIGHT_DOCK)
	for i in 6:
		var bay_x := yard.position.x + 22.0 + i * 22.0
		_add_kiosk_box(gate, Vector3(bay_x - gate_at.x, y_base - gate.position.y + 0.03, -24.0 - gate_at.y),
			Vector3(0.28, 0.06, 26.0), Color("#dfd1ab"), false)
	for corner in [
		Vector2(yard.position.x + 2.0, yard.position.y + 2.0),
		Vector2(yard.end.x - 2.0, yard.position.y + 2.0),
		Vector2(yard.position.x + 2.0, yard.end.y - 2.0),
		Vector2(yard.end.x - 2.0, yard.end.y - 2.0),
	]:
		_add_kiosk_box(gate, Vector3(corner.x - gate_at.x, ground_height(corner) - gate.position.y + 0.6, corner.y - gate_at.y),
			Vector3(0.5, 1.2, 0.5), Color("#c26f43"))


func _build_roadside_infrastructure() -> void:
	var pole_mat := StandardMaterial3D.new()
	pole_mat.albedo_color = Color("#9b9990")
	pole_mat.roughness = 0.9
	var poles := Node3D.new()
	poles.name = "UtilityPoles"
	add_child(poles)
	var pole_mesh := BoxMesh.new()
	pole_mesh.size = Vector3(0.26, 7.2, 0.26)
	var arm_mesh := BoxMesh.new()
	arm_mesh.size = Vector3(0.18, 0.16, 1.8)
	for x in range(-240, -60, 45):
		var at := Vector2(float(x), 30.5)
		var h := ground_height(at)
		var pole := MeshInstance3D.new()
		pole.mesh = pole_mesh
		pole.material_override = pole_mat
		pole.position = Vector3(at.x, h + 3.6, at.y)
		poles.add_child(pole)
		var arm := MeshInstance3D.new()
		arm.mesh = arm_mesh
		arm.material_override = pole_mat
		arm.position = Vector3(at.x, h + 6.7, at.y)
		poles.add_child(arm)


func _build_civic_arrival() -> void:
	civic_arrival = Area3D.new()
	civic_arrival.name = "CivicArrival"
	civic_arrival.collision_layer = 0
	civic_arrival.collision_mask = 2
	var at := Layout.CIVIC_DESK
	civic_arrival.position = Vector3(at.x, ground_height(at) + 0.9, at.y)
	_add_box_shape(civic_arrival, Vector3.ZERO, Vector3(6.5, 3.0, 6.5))
	add_child(civic_arrival)
	var kiosk := StaticBody3D.new()
	kiosk.name = "CivicDispatchKiosk"
	var site := at + Vector2(4.4, 0.0)
	kiosk.position = Vector3(site.x, ground_height(site), site.y)
	add_child(kiosk)
	_add_kiosk_box(kiosk, Vector3(0, 1.35, 0), Vector3(2.8, 2.9, 4.5), Color("#c2b59b"))
	_add_kiosk_box(kiosk, Vector3(-0.6, 2.8, 0), Vector3(4.8, 0.24, 5.1), Color("#3f5b58"))
	_add_kiosk_box(kiosk, Vector3(-0.4, 3.1, 0), Vector3(3.6, 0.35, 3.8), Color("#ca9c54"), false)
	_add_kiosk_box(kiosk, Vector3(-1.42, 1.23, 0), Vector3(0.10, 0.65, 2.6), Color("#495c5b"), false)
	_add_kiosk_box(kiosk, Vector3(-1.42, 2.22, 0), Vector3(0.12, 0.25, 3.2), Color("#ca9c54"), false)


func _add_kiosk_box(body: StaticBody3D, offset: Vector3, dimensions: Vector3, color: Color, collides := true) -> void:
	var mesh := BoxMesh.new()
	mesh.size = dimensions
	var material := StandardMaterial3D.new()
	material.albedo_color = color
	material.roughness = 0.9
	var model := MeshInstance3D.new()
	model.position = offset
	model.mesh = mesh
	model.material_override = material
	body.add_child(model)
	if collides:
		_add_box_shape(body, offset, dimensions)


func _build_boundaries() -> void:
	var edge := StaticBody3D.new()
	edge.name = "RegionBoundary"
	for x in [bounds.position.x, bounds.end.x]:
		_add_box_shape(edge, Vector3(x, 48, bounds.get_center().y), Vector3(0.5, 128, bounds.size.y))
	for z in [bounds.position.y, bounds.end.y]:
		_add_box_shape(edge, Vector3(bounds.get_center().x, 48, z), Vector3(bounds.size.x, 128, 0.5))
	add_child(edge)


func _add_box_shape(parent: CollisionObject3D, at: Vector3, size: Vector3) -> void:
	var shape := BoxShape3D.new()
	shape.size = size
	var collider := CollisionShape3D.new()
	collider.position = at
	collider.shape = shape
	parent.add_child(collider)


var _shape_cache: Dictionary = {}


func _refresh_collision(initial: bool) -> void:
	var at := Vector2(_player.position.x, _player.position.z)
	if not initial and at.distance_squared_to(_last_update) < 256.0:
		return
	_last_update = at
	for id: Vector2i in cells:
		var tile := cells[id]
		var distance := at.distance_to(at.clamp(tile.area.position, tile.area.end))
		if active_cells.has(id):
			if distance > UNLOAD_RADIUS:
				active_cells[id].queue_free()
				active_cells.erase(id)
		elif distance <= LOAD_RADIUS:
			var body := StaticBody3D.new()
			body.name = "ActiveCollision"
			var collider := CollisionShape3D.new()
			if not _shape_cache.has(id):
				_shape_cache[id] = tile.mesh.create_trimesh_shape()
			collider.shape = _shape_cache[id]
			body.add_child(collider)
			_city.add_colliders(id, tile.area.position, body)
			tile.add_child(body)
			active_cells[id] = body
