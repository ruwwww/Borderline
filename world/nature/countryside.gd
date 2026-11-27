extends Node3D

const RoadNetwork = preload("res://addons/road_corridor/road_network.gd")
const Visibility = preload("res://addons/world_visibility/visibility_ranges.gd")
const ASPHALT_SHADER = preload("res://world/weather/wet_asphalt.gdshader")
const BOUNDS := Rect2(58.0, -65.0, 127.0, 120.0)
const CROSSING := &"shelter_crossing"
const POND := Vector2(154.0, -36.0)
const POND_RADIUS := Vector2(11.7, 8.3)
const RIDGE_GATE := Vector2(185, -5)
const HALF_WIDTH := RoadNetwork.WIDTH * 0.5
const VERGE_CLEARANCE := HALF_WIDTH + RoadNetwork.SHOULDER_WIDTH
const COLUMNS := 170
const ROWS := 160

var roads := RoadNetwork.new()
var map_areas: Array[Dictionary] = []
var shelter_position: Vector3
var pavement_surface: ShaderMaterial
var terrain_surface: ShaderMaterial
var pond_surface := ShaderMaterial.new()
var plant_footprints: Array[Vector3] = []
var _noise := FastNoiseLite.new()
var _ground_heights := PackedFloat32Array()


func _ready() -> void:
	_noise.seed = 39100
	_noise.frequency = 0.053
	roads.name = "RoadNetwork"
	add_child(roads)
	_build_roads()
	_build_ground()
	roads.build_markings(ground_height)
	_build_pond()
	_build_canal()
	_build_shelter()
	_build_roadside_infrastructure()
	_build_vegetation()


func ground_height(xz: Vector2) -> float:
	var point := ((xz - BOUNDS.position) / BOUNDS.size).clamp(Vector2.ZERO, Vector2.ONE) * Vector2(COLUMNS, ROWS)
	var column := mini(floori(point.x), COLUMNS - 1)
	var row := mini(floori(point.y), ROWS - 1)
	var u := point.x - column
	var v := point.y - row
	var a := row * (COLUMNS + 1) + column
	var b := a + COLUMNS + 1
	# Interpolate across the same diagonal the ground mesh uses for collision.
	if u + v <= 1.0:
		return _ground_heights[a] * (1.0 - u - v) + _ground_heights[a + 1] * u + _ground_heights[b] * v
	return _ground_heights[b + 1] * (u + v - 1.0) + _ground_heights[a + 1] * (1.0 - v) + _ground_heights[b] * (1.0 - u)


func ridge_join() -> Dictionary:
	return {"kind": "road", "polygon": PackedVector2Array([
		RIDGE_GATE + Vector2(-4, -HALF_WIDTH), RIDGE_GATE + Vector2(4, -HALF_WIDTH),
		RIDGE_GATE + Vector2(4, HALF_WIDTH), RIDGE_GATE + Vector2(-4, HALF_WIDTH),
	])}


func bake_road_mask() -> Image:
	return roads.bake_surface_mask(BOUNDS, RoadNetwork.RoadSurfaceMask.SIZE, [ridge_join()])


func _grade_terrain(xz: Vector2, alignment: Vector2) -> float:
	var inland := smoothstep(58.0, 89.0, xz.x)
	var lowland := 1.0 - smoothstep(0.32, 1.35, ((xz - POND) / Vector2(16, 11)).length())
	var canal_t := 1.0 if (xz.y < 11.0 or xz.y > 25.0) else 0.0
	var canal_basin := canal_t * (1.0 - smoothstep(2.8, 6.2, absf(xz.x - 132.0)))
	var bank := 5.7 * exp(-((xz - Vector2(171, 42)) / Vector2(35, 20)).length_squared())
	var ridge := 6.3 * exp(-((xz - Vector2(82, -51)) / Vector2(27, 18)).length_squared())
	var base := _grade(xz.x) - lerpf(0.022, 0.10, inland) + inland * (bank + ridge + _noise.get_noise_2dv(xz) * 1.55 - lowland * 4.9 - canal_basin * 3.4)
	var road_distance := alignment.x
	var shelter_distance := xz.distance_to(Vector2(shelter_position.x, shelter_position.z))
	var graded := roads.profile.grade(road_distance, alignment.y, base, smoothstep(1.0, 4.0, shelter_distance))
	var entry := lerpf(0.017, -0.005, smoothstep(HALF_WIDTH, HALF_WIDTH + 0.36, road_distance))
	return lerpf(entry, graded, smoothstep(BOUNDS.position.x, 69.0, xz.x))


func _grade(x: float) -> float:
	return 0.017 + 2.18 * smoothstep(58.0, 111.0, x) + 1.72 * smoothstep(127.0, 171.0, x)


func _build_roads() -> void:
	for spec in [[&"market_east", Vector2(58, 19)], [&"canal_junction", Vector2(119, 19)],
		[&"ridge_end", RIDGE_GATE], [&"canal_end", Vector2(115, -46)]]:
		var xz: Vector2 = spec[1]
		roads.add_junction(spec[0], Vector3(xz.x, _grade(xz.x), xz.y))
	_add_road(&"market_approach", &"market_east", &"canal_junction", [Vector2(87, 19), Vector2(111, 19)], 10.0)
	_add_road(&"ridge_road", &"canal_junction", &"ridge_end",
		[Vector2(127, 18.9), Vector2(142, 17), Vector2(160, 9), Vector2(174, -2), Vector2(181, -5)], 11.0)
	_add_road(&"canal_road", &"canal_junction", &"canal_end", [Vector2(119, -7), Vector2(116, -29)], 8.0)
	roads.add_crossing(CROSSING, &"market_approach", 35.0)
	var paint := StandardMaterial3D.new()
	paint.albedo_color = Color("#d9d4ad")
	paint.roughness = 0.78
	roads.marking_material = paint
	roads.build()
	shelter_position = roads.crosswalk(CROSSING, 8.5).origin
	map_areas.append({"kind": "natural", "polygon": PackedVector2Array([
		BOUNDS.position, Vector2(BOUNDS.end.x, BOUNDS.position.y), BOUNDS.end, Vector2(BOUNDS.position.x, BOUNDS.end.y)])})


func _add_road(id: StringName, from: StringName, to: StringName, middle: Array[Vector2], speed: float) -> void:
	var curve := Curve3D.new()
	curve.bake_interval = 0.5
	var points: Array[Vector3] = [roads.junctions[from].position]
	for xz in middle:
		points.append(Vector3(xz.x, _grade(xz.x), xz.y))
	points.append(roads.junctions[to].position)
	for i in points.size():
		var tangent := (points[mini(i + 1, points.size() - 1)] - points[maxi(i - 1, 0)]) / 6.0
		tangent.y = (_grade(points[i].x + 0.5) - _grade(points[i].x - 0.5)) * tangent.x
		curve.add_point(points[i], -tangent, tangent)
	roads.add_segment(id, from, to, curve, speed)


func _build_ground() -> void:
	var mesh := SurfaceTool.new()
	mesh.begin(Mesh.PRIMITIVE_TRIANGLES)
	_ground_heights.resize((COLUMNS + 1) * (ROWS + 1))
	for z in range(ROWS + 1):
		for x in range(COLUMNS + 1):
			var xz := BOUNDS.position + BOUNDS.size * Vector2(float(x) / COLUMNS, float(z) / ROWS)
			var alignment := roads.closest_road(Vector3(xz.x, 0.0, xz.y))
			var h := _grade_terrain(xz, alignment)
			_ground_heights[z * (COLUMNS + 1) + x] = h
			var texture_mix := clampf(0.47 + 0.57 * _noise.get_noise_2dv(xz * 1.9), 0.0, 1.0)
			var color := Color("#5e7140").lerp(Color("#82915b"), texture_mix)
			color = Color("#a28d65").lerp(color, smoothstep(VERGE_CLEARANCE, VERGE_CLEARANCE + 1.9, alignment.x))
			mesh.set_color(color)
			mesh.add_vertex(Vector3(xz.x, h, xz.y))
	for z in ROWS:
		for x in COLUMNS:
			var current := z * (COLUMNS + 1) + x
			var next_row := current + COLUMNS + 1
			for index: int in [current, current + 1, next_row, current + 1, next_row + 1, next_row]:
				mesh.add_index(index)
	mesh.generate_normals()
	var ground := MeshInstance3D.new()
	ground.name = "Ground"
	ground.mesh = mesh.commit()
	pavement_surface = ShaderMaterial.new()
	pavement_surface.shader = ASPHALT_SHADER
	pavement_surface.set_shader_parameter("asphalt", preload("res://assets/textures/asphalt_track_color.jpg"))
	pavement_surface.set_shader_parameter("asphalt_normal", preload("res://assets/textures/asphalt_track_normal.jpg"))
	pavement_surface.set_shader_parameter("asphalt_roughness", preload("res://assets/textures/asphalt_track_roughness.jpg"))
	terrain_surface = pavement_surface.duplicate() as ShaderMaterial
	terrain_surface.set_shader_parameter("terrain_corridor", true)
	terrain_surface.set_shader_parameter("road_mask", ImageTexture.create_from_image(bake_road_mask()))
	terrain_surface.set_shader_parameter("terrain_rect", Vector4(BOUNDS.position.x, BOUNDS.position.y, BOUNDS.size.x, BOUNDS.size.y))
	ground.material_override = terrain_surface
	add_child(ground)
	ground.create_trimesh_collision()


func _build_pond() -> void:
	var polygon := PackedVector2Array()
	var mesh := SurfaceTool.new()
	mesh.begin(Mesh.PRIMITIVE_TRIANGLES)
	const WATER_HEIGHT := 0.25
	for i in 40:
		var edge := POND + Vector2.from_angle(TAU * i / 40.0) * POND_RADIUS
		var next := POND + Vector2.from_angle(TAU * (i + 1) / 40.0) * POND_RADIUS
		polygon.append(edge)
		for xz: Vector2 in [POND, edge, next]:
			mesh.set_uv((xz - POND) / (2.0 * POND_RADIUS) + Vector2(0.5, 0.5))
			mesh.add_vertex(Vector3(xz.x, WATER_HEIGHT, xz.y))
	mesh.generate_normals()
	var water := MeshInstance3D.new()
	water.name = "Pond"
	water.mesh = mesh.commit()
	pond_surface.shader = preload("res://world/weather/pond.gdshader")
	water.material_override = pond_surface
	add_child(water)
	map_areas.append({"kind": "water", "polygon": polygon})


func _build_canal() -> void:
	const WATER_HEIGHT := 0.25
	var canal := Node3D.new()
	canal.name = "KhlongCanal"
	add_child(canal)
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var bank_st := SurfaceTool.new()
	bank_st.begin(Mesh.PRIMITIVE_TRIANGLES)
	for span in [Vector2(-55.0, 10.5), Vector2(26.0, 55.0)]:
		var z0: float = span.x
		var z1: float = span.y
		var corners := [Vector2(128.5, z0), Vector2(135.5, z0), Vector2(135.5, z1), Vector2(128.5, z1)]
		for tri in [[corners[0], corners[1], corners[2]], [corners[0], corners[2], corners[3]]]:
			for pt: Vector2 in tri:
				st.set_uv(Vector2(pt.x * 0.08, pt.y * 0.08))
				st.add_vertex(Vector3(pt.x, WATER_HEIGHT, pt.y))
		map_areas.append({"kind": "water", "polygon": PackedVector2Array(corners)})
		var mid_z := (z0 + z1) * 0.5
		var span_len := z1 - z0
		for side_x in [128.1, 135.9]:
			_append_box(bank_st, Vector3(side_x, WATER_HEIGHT + 0.35, mid_z), Vector3(0.7, 1.3, span_len), Color("#8d8372"))
		var head_z := z1 if z0 < 0.0 else z0
		_append_box(bank_st, Vector3(132.0, WATER_HEIGHT + 0.5, head_z), Vector3(8.4, 1.5, 0.8), Color("#9c9281"))
	st.generate_normals()
	var water := MeshInstance3D.new()
	water.name = "CanalWater"
	water.mesh = st.commit()
	water.material_override = pond_surface
	canal.add_child(water)
	bank_st.generate_normals()
	var banks := MeshInstance3D.new()
	banks.name = "CanalBanks"
	banks.mesh = bank_st.commit()
	var bank_mat := StandardMaterial3D.new()
	bank_mat.vertex_color_use_as_albedo = true
	bank_mat.roughness = 0.92
	banks.material_override = bank_mat
	canal.add_child(banks)


func _build_shelter() -> void:
	var floor_height := ground_height(Vector2(shelter_position.x, shelter_position.z)) + 0.17
	shelter_position.y = floor_height

	var shelter := StaticBody3D.new()
	shelter.name = "CanalShelter"
	shelter.position = shelter_position
	shelter.collision_layer = 1
	add_child(shelter)

	var parts := [
		[Vector3(0.0, -0.13, 0.0), Vector3(5.2, 0.28, 4.1), Color("#9b9781")],
		[Vector3(0.0, 2.86, 0.0), Vector3(5.6, 0.16, 4.45), Color("#3f5b58")],
		[Vector3(0.0, 3.10, 0.0), Vector3(4.3, 0.22, 3.3), Color("#ca9c54")],
		[Vector3(0.0, 3.34, 0.0), Vector3(3.0, 0.20, 2.2), Color("#3f5b58")],
		[Vector3(0.0, 0.49, 1.05), Vector3(3.05, 0.17, 0.5), Color("#7b6650")],
	]
	for x in [-2.25, 2.25]:
		for z in [-1.64, 1.64]:
			parts.append([Vector3(x, 1.39, z), Vector3(0.19, 2.8, 0.19), Color("#54453b")])

	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	for part in parts:
		var offset: Vector3 = part[0]
		var size: Vector3 = part[1]
		var color: Color = part[2]
		_append_box(st, offset, size, color)
		var shape := BoxShape3D.new()
		shape.size = size
		var collider := CollisionShape3D.new()
		collider.position = offset
		collider.shape = shape
		shelter.add_child(collider)
	st.generate_normals()

	var material := StandardMaterial3D.new()
	material.vertex_color_use_as_albedo = true
	material.roughness = 0.86
	var model := MeshInstance3D.new()
	model.name = "Mesh"
	model.mesh = st.commit()
	model.material_override = material
	Visibility.near_detail(model, 160.0, 12.0)
	shelter.add_child(model)

	map_areas.append({"kind": "building", "polygon": PackedVector2Array([
		Vector2(shelter_position.x - 2.6, shelter_position.z - 2.05), Vector2(shelter_position.x + 2.6, shelter_position.z - 2.05),
		Vector2(shelter_position.x + 2.6, shelter_position.z + 2.05), Vector2(shelter_position.x - 2.6, shelter_position.z + 2.05)])})


func _build_roadside_infrastructure() -> void:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	for x in [74.0, 106.0, 148.0]:
		var xz := Vector2(x, 29.0)
		var h := ground_height(xz)
		_append_box(st, Vector3(xz.x, h + 3.4, xz.y), Vector3(0.24, 6.8, 0.24), Color("#9d9a90"))
		_append_box(st, Vector3(xz.x, h + 6.4, xz.y), Vector3(0.16, 0.16, 1.6), Color("#7e7b73"))
	st.generate_normals()
	var poles := MeshInstance3D.new()
	poles.name = "RoadsidePoles"
	poles.mesh = st.commit()
	var mat := StandardMaterial3D.new()
	mat.vertex_color_use_as_albedo = true
	mat.roughness = 0.9
	poles.material_override = mat
	add_child(poles)


func _build_vegetation() -> void:
	var random := RandomNumberGenerator.new()
	random.seed = 8751
	var trunks: Array[Transform3D] = []
	var foliage: Array[Transform3D] = []
	var scrub: Array[Transform3D] = []
	for i in 1250:
		var xz := BOUNDS.position + Vector2(random.randf_range(2, BOUNDS.size.x - 2), random.randf_range(3.6, BOUNDS.size.y - 3.6))
		var h := ground_height(xz)
		var position := Vector3(xz.x, h, xz.y)
		var near := roads.closest_road(position).x
		var is_tree := i < 340 and _noise.get_noise_2dv(xz) > -0.34
		var radius := random.randf_range(1.1, 2.8) if is_tree else random.randf_range(0.22, 0.58)
		if near < VERGE_CLEARANCE + radius or position.distance_to(shelter_position) < 5.0 + radius:
			continue
		if h < 0.38 or (xz - POND).length() < 8.0 or (absf(xz.x - 132.0) < 6.5 and (xz.y < 12.0 or xz.y > 24.0)):
			continue
		var slope := Vector2(ground_height(xz + Vector2.RIGHT) - h, ground_height(xz + Vector2.DOWN) - h).length()
		if slope > 0.7:
			continue
		plant_footprints.append(Vector3(xz.x, radius, xz.y))
		if is_tree:
			var height := random.randf_range(3.2, 6.9)
			trunks.append(Transform3D(Basis.from_scale(Vector3(0.21, height, 0.21)), position + Vector3.UP * height * 0.5))
			foliage.append(Transform3D(Basis.from_scale(Vector3(radius, height * 0.37, radius)), position + Vector3.UP * height))
			foliage.append(Transform3D(Basis.from_scale(Vector3(radius * 0.65, height * 0.29, radius * 0.65)),
				position + Vector3(0.3, height * 1.2, -0.25)))
		else:
			scrub.append(Transform3D(Basis.from_scale(Vector3(radius, radius * 1.3, radius)), position + Vector3.UP * radius * 0.42))
	var cylinder := CylinderMesh.new()
	cylinder.radial_segments = 6
	cylinder.rings = 0
	cylinder.top_radius = 0.29
	cylinder.bottom_radius = 0.72
	cylinder.height = 1.0
	var canopy := SphereMesh.new()
	canopy.radial_segments = 7
	canopy.rings = 4
	canopy.radius = 1.0
	canopy.height = 2.0
	_instances("Trunks", cylinder, Color("#615040"), trunks, random)
	_instances("Canopy", canopy, Color("#3d643e"), foliage, random)
	_instances("Scrub", canopy, Color("#6c873f"), scrub, random)


func _instances(label: String, mesh: Mesh, color: Color, poses: Array[Transform3D], random: RandomNumberGenerator) -> void:
	var batch := MultiMesh.new()
	batch.transform_format = MultiMesh.TRANSFORM_3D
	batch.use_colors = true
	batch.mesh = mesh
	batch.instance_count = poses.size()
	for i in poses.size():
		batch.set_instance_transform(i, poses[i])
		batch.set_instance_color(i, color.lerp(color.lightened(0.24), random.randf()))
	var instance := MultiMeshInstance3D.new()
	instance.name = label
	instance.multimesh = batch
	var material := StandardMaterial3D.new()
	material.vertex_color_use_as_albedo = true
	material.roughness = 0.89
	instance.material_override = material
	add_child(instance)


func _append_box(st: SurfaceTool, center: Vector3, size: Vector3, color: Color) -> void:
	var h := size * 0.5
	var corners := [
		center + Vector3(-h.x, -h.y, -h.z), center + Vector3(h.x, -h.y, -h.z),
		center + Vector3(h.x, h.y, -h.z), center + Vector3(-h.x, h.y, -h.z),
		center + Vector3(-h.x, -h.y, h.z), center + Vector3(h.x, -h.y, h.z),
		center + Vector3(h.x, h.y, h.z), center + Vector3(-h.x, h.y, h.z),
	]
	var faces := [
		[0, 1, 2, 3], [5, 4, 7, 6], [4, 0, 3, 7],
		[1, 5, 6, 2], [3, 2, 6, 7], [4, 5, 1, 0],
	]
	st.set_color(color)
	for f in faces:
		for idx in [f[0], f[1], f[2], f[0], f[2], f[3]]:
			st.add_vertex(corners[idx])


