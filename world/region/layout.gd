extends RefCounted

const INLAY := Rect2(-59, -65, 244, 120)
const BOUNDS := Rect2(-899, -825, 1884, 1660)
const X_CUTS := [-899.0, -739.0, -579.0, -419.0, -259.0, -155.0, -59.0, 58.0, 185.0, 345.0, 505.0, 665.0, 825.0, 985.0]
const Z_CUTS := [-825.0, -665.0, -505.0, -345.0, -205.0, -65.0, 55.0, 195.0, 355.0, 515.0, 675.0, 835.0]

# Enlarged Cambodia x Thailand regional urban grid (360 m x 360 m core, 120 m blocks).
const CITY_X := [-620.0, -500.0, -380.0, -260.0]
const CITY_Z := [-215.0, -105.0, 20.0, 145.0]

# Enlarged parcel / freight / civic coordinates for realistic engineering scale.
const FREIGHT_YARD := Rect2(-235.0, -55.0, 160.0, 115.0)
const FREIGHT_DOCK := Vector2(-155.0, 0.0)
const CUSTOMS_GATE := Rect2(-78.0, 4.0, 18.0, 30.0)
const CIVIC_PLAZA := Rect2(-492.0, -96.0, 104.0, 108.0)
const CIVIC_DESK := Vector2(-440.0, -64.0)
const CIVIC_OFFICE := Rect2(-476.0, -38.0, 28.0, 20.0)
const CIVIC_SHOP := Rect2(-432.0, -42.0, 22.0, 20.0)
const TERRACE_STRIP := Rect2(-260.0, -455.0, 290.0, 64.0)
const SOUTH_DEPOT := Rect2(-115.0, 395.0, 110.0, 72.0)

const PARCEL_RECTS := {
	&"freight_yard": FREIGHT_YARD,
	&"customs_gate": CUSTOMS_GATE,
	&"civic_plaza": CIVIC_PLAZA,
	&"civic_office": CIVIC_OFFICE,
	&"civic_shop": CIVIC_SHOP,
	&"terrace_strip": TERRACE_STRIP,
	&"south_depot": SOUTH_DEPOT,
}

const RESERVOIR := Vector2(260.0, 540.0)
const WATER_LEVEL := 1.2
const WATER_RADIUS := Vector2(115.0, 62.0)

# Regional irrigation canal (khlong / prek) connecting Countryside canal (132, 55) to Reservoir.
const CANAL_PATH: Array[Vector2] = [
	Vector2(132.0, 55.0),
	Vector2(148.0, 210.0),
	Vector2(215.0, 385.0),
	Vector2(260.0, 520.0),
]
const CANAL_WIDTH := 10.0

const POINTS := [
	[&"old_town", "Old Town", Vector2(-320, 20)],
	[&"freight_yard", "Freight & Customs Yard", FREIGHT_DOCK],
	[&"civic_plaza", "Civic Plaza", CIVIC_DESK],
	[&"north_terrace", "North Terrace", Vector2(-140, -420)],
	[&"ridge_overlook", "Border Ridge Pass", Vector2(610, -110)],
	[&"south_fields", "South Paddy Fields", Vector2(-40, 415)],
	[&"reservoir", "Irrigation Reservoir", RESERVOIR],
]
const SPINE := {
	&"market_west": Vector2(-59, 19),
	&"freight_gate": Vector2(-75, 19),
	&"freight_west": Vector2(-235, 20),
	&"terrace_west": Vector2(-320, -345),
	&"terrace": Vector2(-140, -420),
	&"terrace_east": Vector2(55, -420),
	&"north_bend": Vector2(230, -355),
	&"ridge_north": Vector2(420, -255),
	&"ridge_fork": Vector2(520, -140),
	&"ridge": Vector2(610, -110),
	&"ridge_inner": Vector2(360, -15),
	&"ridge_gateway": Vector2(185, -5),
	&"foothill": Vector2(680, 40),
	&"ridge_south": Vector2(620, 190),
	&"farm_east": Vector2(420, 330),
	&"fields_east": Vector2(165, 420),
	&"fields": Vector2(-40, 415),
	&"fields_west": Vector2(-195, 290),
}
const CHAINS := [
	[&"market_west", &"freight_gate", &"freight_west", &"grid_3_2"],
	[&"grid_2_0", &"terrace_west", &"terrace", &"terrace_east", &"north_bend", &"ridge_north", &"ridge_fork", &"ridge"],
	[&"ridge_gateway", &"ridge_inner", &"ridge_fork"],
	[&"grid_3_3", &"fields_west", &"fields", &"fields_east", &"farm_east", &"ridge_south", &"foothill", &"ridge"],
]

# Elevation control points in metres, north to south (12 rows x 14 columns).
const CONTOURS := [
	[42, 48, 54, 58, 50, 44, 38, 42, 56, 68, 74, 70, 58, 48],
	[34, 40, 46, 50, 42, 34, 30, 34, 48, 62, 72, 68, 54, 44],
	[26, 30, 34, 36, 30, 24, 20, 22, 34, 50, 64, 64, 50, 40],
	[18, 20, 22, 22, 18, 15, 13, 15, 24, 38, 54, 58, 46, 36],
	[13, 13, 12, 11, 9, 8, 9, 12, 18, 28, 44, 52, 42, 32],
	[10, 9, 7, 5, 3, 2, 1, 4, 10, 20, 34, 44, 38, 29],
	[9, 8, 6, 4, 2, 1, 0, 2, 7, 16, 26, 35, 32, 26],
	[11, 9, 7, 5, 3, 2, 2, 3, 6, 12, 19, 26, 28, 24],
	[13, 11, 8, 6, 4, 3, 3, 3, 5, 8, 13, 20, 24, 23],
	[15, 13, 10, 8, 6, 5, 4, 4, 4, 6, 10, 17, 22, 22],
	[18, 15, 12, 10, 8, 7, 6, 6, 6, 8, 12, 16, 20, 21],
	[21, 18, 15, 12, 10, 9, 8, 8, 8, 10, 13, 17, 19, 20],
]


static func grid_id(column: int, row: int) -> StringName:
	return StringName("grid_%d_%d" % [column, row])


static func target_mesh() -> ArrayMesh:
	var vertices := PackedVector3Array()
	var indices := PackedInt32Array()
	var width: int = X_CUTS.size()
	for z in Z_CUTS.size():
		for x in width:
			vertices.append(Vector3(X_CUTS[x], CONTOURS[z][x], Z_CUTS[z]))
			if x < width - 1 and z < Z_CUTS.size() - 1:
				var i := z * width + x
				indices.append_array([i, i + 1, i + width, i + 1, i + width + 1, i + width])
	var data := []
	data.resize(Mesh.ARRAY_MAX)
	data[Mesh.ARRAY_VERTEX] = vertices
	data[Mesh.ARRAY_INDEX] = indices
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, data)
	return mesh
