extends Node3D
## Spawns Blender-baked enterable Cambodia x Thailand buildings for the Ban Klang freight district,
## replacing legacy CSG blocks while preserving road, dispatch, and customs clearances.

const Enterable = preload("res://addons/enterable_buildings/enterable_building.gd")

const SITES := [
	{"id": &"market_shophouse_east", "label": "Market Shophouse", "kit": "shophouse",
		"at": Vector2(-26.0, 33.5), "rot": PI,
		"wall": Color("#e2d4b7"), "roof": Color("#9c4f3b")},
	{"id": &"market_shophouse_west", "label": "Tea & Dry Goods", "kit": "shophouse",
		"at": Vector2(-42.0, 33.5), "rot": PI,
		"wall": Color("#d5ab74"), "roof": Color("#3e5c58")},
	{"id": &"west_freight_civic", "label": "Trade Annex", "kit": "shophouse",
		"at": Vector2(-23.0, -5.0), "rot": 0.0,
		"wall": Color("#dfd2b4"), "roof": Color("#9c4f3b")},
	{"id": &"west_lane_apartments", "label": "Klang Residences", "kit": "apartment",
		"at": Vector2(-42.0, -14.0), "rot": PI * 0.5,
		"wall": Color("#b4c2b1"), "roof": Color("#3e5c58")},
	{"id": &"east_crossing_office", "label": "Brokerage Office", "kit": "office",
		"at": Vector2(44.0, 7.0), "rot": -PI * 0.5,
		"wall": Color("#c5baa5"), "roof": Color("#4c5b58")},
	{"id": &"east_crossing_hotel", "label": "Borderland Inn", "kit": "hotel",
		"at": Vector2(44.0, -18.0), "rot": -PI * 0.5,
		"wall": Color("#dec88e"), "roof": Color("#9c4f3b")},
	{"id": &"north_depot_office", "label": "Logistics HQ", "kit": "office",
		"at": Vector2(-1.0, -30.0), "rot": 0.0,
		"wall": Color("#9fb3ad"), "roof": Color("#3e5c58")},
	{"id": &"northwest_apartments", "label": "Canal Apartments", "kit": "apartment",
		"at": Vector2(-41.0, -37.0), "rot": 0.0,
		"wall": Color("#c67e5c"), "roof": Color("#6c7675")},
	{"id": &"customs_hotel", "label": "Siamburi Hotel", "kit": "hotel",
		"at": Vector2(45.0, -43.0), "rot": -PI * 0.5,
		"wall": Color("#e2d4b7"), "roof": Color("#b35e43")},
	{"id": &"customs_apartments", "label": "Customs Quarters", "kit": "apartment",
		"at": Vector2(15.0, -45.0), "rot": PI * 0.5,
		"wall": Color("#b4c2b1"), "roof": Color("#3e5c58")},
]

var _buildings: Array[Enterable] = []


func _ready() -> void:
	var region := get_parent().get_node_or_null("Region")
	for spec: Dictionary in SITES:
		var kit_id: String = String(spec.kit)
		var building := Enterable.new()
		building.name = String(spec.id)
		building.setup_baked("res://assets/buildings/%s" % kit_id, kit_id)
		if building.plan == null or not building.plan.valid():
			building.queue_free()
			continue
		building.plan.label = String(spec.label)
		building.exterior_color = spec.wall
		building.roof_color = spec.roof
		var at: Vector2 = spec.at
		var ground_y: float = region.ground_height(at) if region else 0.0
		building.position = Vector3(at.x, ground_y + 0.009, at.y)
		building.rotation.y = float(spec.rot)
		add_child(building)
		_buildings.append(building)
		if region:
			region.register_interior(building)
			region.map_areas.append({"kind": "building", "polygon": _world_polygon(building, building.plan.bounds())})


func set_visibility_lod(enabled: bool) -> void:
	for b in _buildings:
		b.shell_cull_distance = 460.0 if enabled else 0.0
		var shell := b.get_node_or_null("Shell")
		if shell:
			var occluder := shell.get_node_or_null("ShellOccluder") as OccluderInstance3D
			if occluder:
				occluder.visible = enabled


func _world_polygon(building: Enterable, bounds: Rect2) -> PackedVector2Array:
	var poly := PackedVector2Array()
	for corner: Vector2 in [
		bounds.position,
		Vector2(bounds.end.x, bounds.position.y),
		bounds.end,
		Vector2(bounds.position.x, bounds.end.y),
	]:
		var world_pt := building.to_global(Vector3(corner.x, 0.0, corner.y))
		poly.append(Vector2(world_pt.x, world_pt.z))
	return poly
