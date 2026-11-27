extends RefCounted

const Layout = preload("layout.gd")
const Interior = preload("res://addons/enterable_buildings/enterable_building.gd")
const OFFICE := Layout.CIVIC_OFFICE
const SHOP := Layout.CIVIC_SHOP
const SITES := [OFFICE, SHOP]
const SITES_IDS := [&"records_office", &"civic_grocer"]
const KIT_IDS := ["civic_office", "civic_grocer"]
const LABELS := ["Records Office", "Civic Grocer"]
const FLOOR_LIP := 0.009


static func add_to(parent: Node3D, heights: PackedFloat32Array) -> Array[Interior]:
	var interiors: Array[Interior] = []
	for i in SITES.size():
		var site: Rect2 = SITES[i]
		var kit_id: String = KIT_IDS[i]
		var building := Interior.new()
		building.name = SITES_IDS[i]
		building.setup_baked("res://assets/buildings/%s" % kit_id, kit_id)
		if building.plan:
			building.plan.label = LABELS[i]
		building.exterior_color = Color("#dfd2b4") if i == 0 else Color("#b4c2b1")
		building.roof_color = Color("#9c4f3b") if i == 0 else Color("#3e5c58")
		var center := site.get_center()
		building.position = Vector3(center.x, heights[i] + FLOOR_LIP, center.y)
		parent.add_child(building)
		interiors.append(building)
	return interiors
