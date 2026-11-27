class_name VehicleBodyBuilder
extends RefCounted

## Parametric boxy vehicle body builder driven by VehicleCatalog specs.
## Uses SurfaceTool-merged ArrayMeshes with vertex colors and static mesh caching
## to minimize draw calls on Intel Iris Xe / OpenGL Compatibility.
## Shared by all 3 consumers:
##   1) build_drivable_body(...) -> DrivableCar merged chassis + headlights + wheels
##   2) build_traffic_node(...)  -> Single merged ArrayMesh traffic car (shadow-off, distance-culled)
##   3) build_into_geobuf(...)   -> Static/parked car GeoBuffer-compatible mesh

const VehCat := preload("res://addons/vehicle_system/vehicle_catalog.gd")
const VehicleLights := preload("res://addons/vehicle_system/vehicle_lights.gd")

const TRAFFIC_VISIBILITY_END := 110.0
const TRAFFIC_VISIBILITY_MARGIN := 10.0

static var _shared_vertex_mat: StandardMaterial3D = null
static var _traffic_mesh_cache: Dictionary = {}
static var _chassis_mesh_cache: Dictionary = {}
static var _lens_mesh_cache: Dictionary = {}
static var _lit_lens_material: StandardMaterial3D


static func _get_shared_vertex_mat() -> StandardMaterial3D:
	if _shared_vertex_mat == null:
		var m := StandardMaterial3D.new()
		m.vertex_color_use_as_albedo = true
		m.roughness = 0.45
		m.metallic = 0.18
		_shared_vertex_mat = m
	return _shared_vertex_mat


static func _make_mat(col: Color, rough: float = 0.35, metal: float = 0.25) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = col
	m.roughness = rough
	m.metallic = metal
	return m


static func _st_tri(st: SurfaceTool, a: Vector3, b: Vector3, c: Vector3, n: Vector3, col: Color) -> void:
	st.set_color(col)
	st.set_normal(n)
	if (b - a).cross(c - a).dot(n) > 0.0:
		st.add_vertex(a)
		st.add_vertex(c)
		st.add_vertex(b)
	else:
		st.add_vertex(a)
		st.add_vertex(b)
		st.add_vertex(c)


static func _st_quad(st: SurfaceTool, a: Vector3, b: Vector3, c: Vector3, d: Vector3, n: Vector3, col: Color) -> void:
	_st_tri(st, a, b, c, n, col)
	_st_tri(st, a, c, d, n, col)


static func _st_box(st: SurfaceTool, center: Vector3, size: Vector3, col: Color) -> void:
	var hx := size.x * 0.5
	var hy := size.y * 0.5
	var hz := size.z * 0.5
	var p000 := center + Vector3(-hx, -hy, -hz)
	var p100 := center + Vector3(hx, -hy, -hz)
	var p110 := center + Vector3(hx, hy, -hz)
	var p010 := center + Vector3(-hx, hy, -hz)
	var p001 := center + Vector3(-hx, -hy, hz)
	var p101 := center + Vector3(hx, -hy, hz)
	var p111 := center + Vector3(hx, hy, hz)
	var p011 := center + Vector3(-hx, hy, hz)
	_st_quad(st, p001, p101, p111, p011, Vector3.BACK, col)
	_st_quad(st, p000, p100, p110, p010, Vector3.FORWARD, col)
	_st_quad(st, p100, p101, p111, p110, Vector3.RIGHT, col)
	_st_quad(st, p000, p001, p011, p010, Vector3.LEFT, col)
	_st_quad(st, p010, p110, p111, p011, Vector3.UP, col)
	_st_quad(st, p000, p100, p101, p001, Vector3.DOWN, col)


static func _get_drivable_chassis_mesh(col: Color, type_name: String) -> ArrayMesh:
	var sp := VehCat.spec_for(type_name)
	var norm_type := String(sp["type"])
	var key := "%s|%s" % [norm_type, col.to_html(false)]
	if _chassis_mesh_cache.has(key):
		return _chassis_mesh_cache[key]

	var is_sedan_baseline := (norm_type == "SEDAN")
	var bw := float(sp["body_w"])
	var bh := float(sp["body_h"])
	var bl := float(sp["body_len"])
	var gc := float(sp["ground_clear"])
	var cab_l := float(sp["cabin_len"])
	var cab_h := float(sp["cabin_h"])
	var cab_z := float(sp["cabin_z"])

	var glass_col := Color(sp["glass_col"])
	var trim_col := Color("#cbd5e1") if bool(sp["chrome_trim"]) else Color("#1e293b")
	var bed_col := Color("#27272a")

	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)

	var lower_y := 0.56 if is_sedan_baseline else (gc + bh * 0.5)
	var bed_l := float(sp["bed_len"])
	if bed_l > 0.1:
		# Crew-cab pickup: split front/cab hull + recessed open cargo bed + side rails + tailgate
		var front_len := bl - bed_l
		var front_z := bl * 0.5 - front_len * 0.5
		_st_box(st, Vector3(0.0, lower_y, front_z), Vector3(bw, bh, front_len), col)
		var bed_z := -bl * 0.5 + bed_l * 0.5
		_st_box(st, Vector3(0.0, lower_y - bh * 0.16, bed_z), Vector3(bw - 0.08, bh * 0.34, bed_l), bed_col)
		var rail_y := lower_y + bh * 0.22
		for sx in [-bw * 0.5 + 0.08, bw * 0.5 - 0.08]:
			_st_box(st, Vector3(sx, rail_y, bed_z), Vector3(0.14, bh * 0.56, bed_l), col)
		_st_box(st, Vector3(0.0, rail_y, -bl * 0.5 + 0.07), Vector3(bw, bh * 0.56, 0.14), col)
	else:
		_st_box(st, Vector3(0.0, lower_y, 0.0), Vector3(bw, bh, bl), col)

	var cab_w := bw - 0.28
	var cab_y := 1.04 if is_sedan_baseline else (gc + bh + cab_h * 0.5 - 0.04)
	_st_box(st, Vector3(0.0, cab_y, cab_z), Vector3(cab_w, cab_h, cab_l), glass_col)

	var roof_y := 1.29 if is_sedan_baseline else (cab_y + cab_h * 0.5 + 0.03)
	_st_box(st, Vector3(0.0, roof_y, cab_z - 0.02), Vector3(cab_w - 0.06, 0.08, maxf(cab_l - 0.22, 0.95)), col)

	if bool(sp["roof_rail"]):
		for rx in [-cab_w * 0.40, cab_w * 0.40]:
			_st_box(st, Vector3(rx, roof_y + 0.06, cab_z - 0.04), Vector3(0.07, 0.07, cab_l * 0.76), trim_col)

	if bed_l > 0.1:
		# Rear cab window frame
		_st_box(st, Vector3(0.0, cab_y + 0.03, cab_z - cab_l * 0.5 - 0.01), Vector3(cab_w * 0.74, cab_h * 0.62, 0.04), Color("#0f172a"))

	if bool(sp["chrome_trim"]):
		_st_box(st, Vector3(0.0, lower_y, bl * 0.5 + 0.01), Vector3(bw * 0.68, 0.18, 0.06), trim_col)

	for hx in [-bw * 0.34, bw * 0.34]:
		_st_box(st, Vector3(hx, lower_y + 0.04, bl * 0.5 + 0.01), Vector3(0.28, 0.13, 0.05), Color("#d9d2b4"))
		_st_box(st, Vector3(hx, lower_y + 0.04, -bl * 0.5 - 0.01), Vector3(0.28, 0.13, 0.05), Color("#a12e25"))

	var mesh := st.commit()
	mesh.surface_set_material(0, _get_shared_vertex_mat())
	_chassis_mesh_cache[key] = mesh
	return mesh


static func _get_traffic_mesh(col: Color, type_name: String) -> ArrayMesh:
	var sp := VehCat.spec_for(type_name)
	var norm_type := String(sp["type"])
	var key := "%s|%s" % [norm_type, col.to_html(false)]
	if _traffic_mesh_cache.has(key):
		return _traffic_mesh_cache[key]

	var bw := float(sp["body_w"])
	var bh := float(sp["body_h"])
	var bl := float(sp["body_len"])
	var gc := float(sp["ground_clear"])
	var cab_l := float(sp["cabin_len"])
	var cab_h := float(sp["cabin_h"])
	var cab_z := float(sp["cabin_z"])
	var wr := float(sp["wheel_r"])
	var wb_half := float(sp["wheelbase"]) * 0.5

	var glass_col := Color(sp["glass_col"])
	var tire_col := Color(0.06, 0.07, 0.09)
	var bed_col := Color("#27272a")

	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)

	var lower_y := gc + bh * 0.5
	var bed_l := float(sp["bed_len"])
	if bed_l > 0.1:
		var front_len := bl - bed_l
		var front_z := bl * 0.5 - front_len * 0.5
		_st_box(st, Vector3(0.0, lower_y, front_z), Vector3(bw, bh, front_len), col)
		var bed_z := -bl * 0.5 + bed_l * 0.5
		_st_box(st, Vector3(0.0, lower_y - bh * 0.16, bed_z), Vector3(bw - 0.08, bh * 0.34, bed_l), bed_col)
		var rail_y := lower_y + bh * 0.22
		for sx in [-bw * 0.5 + 0.08, bw * 0.5 - 0.08]:
			_st_box(st, Vector3(sx, rail_y, bed_z), Vector3(0.14, bh * 0.56, bed_l), col)
		_st_box(st, Vector3(0.0, rail_y, -bl * 0.5 + 0.07), Vector3(bw, bh * 0.56, 0.14), col)
	else:
		_st_box(st, Vector3(0.0, lower_y, 0.0), Vector3(bw, bh, bl), col)

	var cab_y := gc + bh + cab_h * 0.5 - 0.04
	_st_box(st, Vector3(0.0, cab_y, cab_z), Vector3(bw - 0.24, cab_h, cab_l), glass_col)
	_st_box(st, Vector3(0.0, cab_y + cab_h * 0.5 + 0.02, cab_z), Vector3(bw - 0.28, 0.07, maxf(cab_l - 0.18, 0.90)), col)

	for wz in [-wb_half, wb_half]:
		for wx in [-bw * 0.44, bw * 0.44]:
			_st_box(st, Vector3(wx, wr * 0.92, wz), Vector3(0.26, wr * 1.85, wr * 1.95), tire_col)

	# Headlights (+Z front) & taillights (-Z rear) baked into the same single mesh
	for hx in [-bw * 0.34, bw * 0.34]:
		_st_box(st, Vector3(hx, lower_y + 0.04, bl * 0.5 + 0.01), Vector3(0.28, 0.12, 0.04), Color("#fef08a"))
		_st_box(st, Vector3(hx, lower_y + 0.04, -bl * 0.5 - 0.01), Vector3(0.28, 0.12, 0.04), Color("#ef4444"))

	var mesh := st.commit()
	mesh.surface_set_material(0, _get_shared_vertex_mat())
	_traffic_mesh_cache[key] = mesh
	return mesh


## Populates a DrivableCar (VehicleBody3D) with spec-driven collision shape, single merged
## chassis ArrayMesh, headlights, and 4 VehicleWheel3D nodes (+Z = forward).
static func build_drivable_body(car_body: VehicleBody3D, col: Color, type_name: String) -> VehicleLights:
	var sp := VehCat.spec_for(type_name)
	var is_sedan_baseline := (String(sp["type"]) == "SEDAN")

	var bw := float(sp["body_w"])
	var bh := float(sp["body_h"])
	var bl := float(sp["body_len"])
	var gc := float(sp["ground_clear"])
	var wr := float(sp["wheel_r"])
	var wt := float(sp["wheel_track"])
	var wb_half := float(sp["wheelbase"]) * 0.5

	# Collider cleanly matching lower hull
	var col_shape := CollisionShape3D.new()
	var cbox := BoxShape3D.new()
	cbox.size = Vector3(1.88, 0.82, 4.15) if is_sedan_baseline else Vector3(bw - 0.04, 0.82, bl - 0.06)
	col_shape.shape = cbox
	col_shape.position = Vector3(0.0, 0.72, 0.0) if is_sedan_baseline else Vector3(0.0, gc + bh * 0.68, 0.0)
	car_body.add_child(col_shape)

	# Single merged chassis MeshInstance3D
	var chassis := MeshInstance3D.new()
	chassis.name = "ChassisMesh"
	chassis.mesh = _get_drivable_chassis_mesh(col, type_name)
	car_body.add_child(chassis)

	var lower_y := 0.56 if is_sedan_baseline else (gc + bh * 0.5)
	var tire_mat := _make_mat(Color("#1f2329"), 0.88, 0.0)
	var lens := Vector3(bw * 0.34, lower_y + 0.04, bl * 0.5 + 0.041)
	var lights := build_lights(car_body, lens, Vector2(0.28, 0.13), 1.0, true)

	# 4 VehicleWheel3D nodes (+Z front, -Z rear)
	var wheel_specs := [
		{"name": "FL", "pos": Vector3(wt, wr, wb_half), "steer": true, "drive": true, "grip": float(sp["grip_f"])},
		{"name": "FR", "pos": Vector3(-wt, wr, wb_half), "steer": true, "drive": true, "grip": float(sp["grip_f"])},
		{"name": "RL", "pos": Vector3(wt, wr, -wb_half), "steer": false, "drive": true, "grip": float(sp["grip_r"])},
		{"name": "RR", "pos": Vector3(-wt, wr, -wb_half), "steer": false, "drive": true, "grip": float(sp["grip_r"])},
	]
	for ws in wheel_specs:
		var w := VehicleWheel3D.new()
		w.name = String(ws["name"])
		w.position = ws["pos"]
		w.use_as_steering = bool(ws["steer"])
		w.use_as_traction = bool(ws["drive"])
		w.wheel_radius = wr
		w.wheel_rest_length = 0.22
		w.suspension_travel = 0.25
		w.suspension_stiffness = float(sp["stiffness"])
		w.damping_compression = 4.8
		w.damping_relaxation = 5.8
		w.wheel_friction_slip = float(ws["grip"])

		var wm := MeshInstance3D.new()
		var cyl := CylinderMesh.new()
		cyl.top_radius = wr
		cyl.bottom_radius = wr
		cyl.height = 0.24
		cyl.radial_segments = 14
		cyl.material = tire_mat
		wm.mesh = cyl
		wm.rotation_degrees = Vector3(0.0, 0.0, 90.0)
		w.add_child(wm)
		car_body.add_child(w)

	return lights


## Builds typed traffic car as a single merged ArrayMesh (shadow-off, distance-culled).
static func build_traffic_node(parent: Node3D, col: Color, type_name: String) -> Dictionary:
	var mi := MeshInstance3D.new()
	mi.name = "VehicleMesh"
	mi.mesh = _get_traffic_mesh(col, type_name)
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.visibility_range_end = TRAFFIC_VISIBILITY_END
	mi.visibility_range_end_margin = TRAFFIC_VISIBILITY_MARGIN
	mi.visibility_range_fade_mode = GeometryInstance3D.VISIBILITY_RANGE_FADE_DISABLED
	parent.add_child(mi)
	var sp := VehCat.spec_for(type_name)
	var lens := Vector3(float(sp["body_w"]) * 0.34, float(sp["ground_clear"]) + float(sp["body_h"]) * 0.5 + 0.04,
		float(sp["body_len"]) * 0.5 + 0.036)
	var lights := build_lights(parent, lens, Vector2(0.28, 0.12), 1.0, false, TRAFFIC_VISIBILITY_END)
	return {"left": [], "right": [], "mesh": mi, "lights": lights}


static func build_lights(parent: Node3D, lens: Vector3, size: Vector2, forward_sign: float,
		player_beam := false, visibility_end := 0.0) -> VehicleLights:
	var lights := VehicleLights.new()
	lights.name = "VehicleLights"
	lights.setup(_get_lit_lens_mesh(lens, size, forward_sign),
		Vector3(0.0, lens.y, forward_sign * lens.z), forward_sign, player_beam, visibility_end)
	parent.add_child(lights)
	return lights


static func _get_lit_lens_mesh(lens: Vector3, size: Vector2, forward_sign: float) -> ArrayMesh:
	var key := [lens, size, forward_sign]
	if _lens_mesh_cache.has(key):
		return _lens_mesh_cache[key]
	if _lit_lens_material == null:
		_lit_lens_material = StandardMaterial3D.new()
		_lit_lens_material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		_lit_lens_material.vertex_color_use_as_albedo = true

	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var right := Vector3.RIGHT * size.x * 0.5
	var up := Vector3.UP * size.y * 0.5
	for side in [-1.0, 1.0]:
		for end in [-1.0, 1.0]:
			var center := Vector3(lens.x * side, lens.y, lens.z * end)
			var color := Color("#fff4d9") if end == forward_sign else Color("#ff3629")
			_st_quad(st, center - right - up, center + right - up, center + right + up, center - right + up,
				Vector3(0.0, 0.0, end), color)
	var mesh := st.commit()
	mesh.surface_set_material(0, _lit_lens_material)
	_lens_mesh_cache[key] = mesh
	return mesh


## Emits a typed parked vehicle into GeoBuffer-compatible surfaces (any object exposing
## `box(origin: Vector3, basis: Basis, size: Vector3, col: Color)`), centered at pos, facing +Z yaw.
static func build_into_geobuf(paint_b: Variant, glass_b: Variant, tire_b: Variant, pos: Vector3, yaw: float, col: Color, type_name: String = "SEDAN") -> void:
	var sp := VehCat.spec_for(type_name)
	var bw := float(sp["body_w"])
	var bh := float(sp["body_h"])
	var bl := float(sp["body_len"])
	var gc := float(sp["ground_clear"]) * 0.72
	var cab_l := float(sp["cabin_len"])
	var cab_h := float(sp["cabin_h"])
	var cab_z := float(sp["cabin_z"])
	var wr := float(sp["wheel_r"]) * 1.65
	var wb_half := float(sp["wheelbase"]) * 0.5

	var b := Basis(Vector3.UP, yaw)
	var org := pos - b.x * (bw * 0.5) - b.z * (bl * 0.5)
	paint_b.box(org + b.y * gc, b, Vector3(bw, bh, bl), col)

	var cab_w := bw - 0.28
	var cab_x := (bw - cab_w) * 0.5
	var cab_z0 := bl * 0.5 + cab_z - cab_l * 0.5
	paint_b.box(org + b.x * cab_x + b.y * (gc + bh) + b.z * cab_z0, b, Vector3(cab_w, cab_h, cab_l), col.lightened(0.06))
	glass_b.box(org + b.x * (cab_x + 0.04) + b.y * (gc + bh + 0.03) + b.z * (cab_z0 - 0.05), b, Vector3(cab_w - 0.08, maxf(cab_h - 0.08, 0.25), cab_l + 0.10), Color("#233447"))

	if float(sp["bed_len"]) > 0.1:
		var bed_l := float(sp["bed_len"])
		tire_b.box(org + b.x * 0.12 + b.y * (gc + bh - 0.02) + b.z * 0.08, b, Vector3(bw - 0.24, 0.06, bed_l - 0.12), Color("#27272a"))

	for wx in [0.02, bw - 0.24]:
		for wz in [bl * 0.5 - wb_half - wr * 0.5, bl * 0.5 + wb_half - wr * 0.5]:
			tire_b.box(org + b.x * wx + b.y * 0.02 + b.z * wz, b, Vector3(0.22, wr, wr), Color("#18181b"))

	glass_b.box(org + b.x * 0.16 + b.y * (gc + 0.20) + b.z * (bl - 0.04), b, Vector3(0.30, 0.14, 0.06), Color("#fef08a"))
	glass_b.box(org + b.x * (bw - 0.46) + b.y * (gc + 0.20) + b.z * (bl - 0.04), b, Vector3(0.30, 0.14, 0.06), Color("#fef08a"))
	paint_b.box(org + b.x * 0.16 + b.y * (gc + 0.22) - b.z * 0.02, b, Vector3(0.30, 0.14, 0.06), Color("#ef4444"))
	paint_b.box(org + b.x * (bw - 0.46) + b.y * (gc + 0.22) - b.z * 0.02, b, Vector3(0.30, 0.14, 0.06), Color("#ef4444"))
