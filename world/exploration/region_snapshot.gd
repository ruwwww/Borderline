extends RefCounted
## Frozen height, water and corridor data in local X/Z metres.

const Planning = preload("res://addons/regional_planning/settlement_network.gd")
const Terrain = preload("res://addons/regional_terrain/regional_terrain.gd")
const Water = Terrain.Water

var size: Vector2i
var bounds: Rect2
var step: Vector2
var seed: int
var heights: PackedFloat32Array
var dry: PackedByteArray
var lake_stages: Dictionary
var settlements: Array
var plan := Planning.Plan.new()
var map_image: Image

func load_snapshot(folder: String) -> Error:
	var metadata := _read_json(folder.path_join("terrain.json"))
	var backbone := _read_json(folder.path_join("backbone-proposal.json"))
	var water := _read_json(folder.path_join("exploration-water.json"))
	var settlement_network := _read_json(folder.path_join("settlement-network.json"))
	var elevation := Image.load_from_file(folder.path_join("elevation-m.exr"))
	var mask := Image.load_from_file(folder.path_join("water-dry.png"))
	map_image = Image.load_from_file(folder.path_join("preview.png"))
	if metadata.is_empty() or backbone.is_empty() or water.is_empty() or elevation == null or mask == null or map_image == null:
		return ERR_FILE_NOT_FOUND
	size = elevation.get_size()
	if size.x < 2 or size.y < 2 or mask.get_size() != size or map_image.get_size() != size:
		return ERR_INVALID_DATA
	if Vector2i(_vector(metadata.raster_size_px)) != size or Vector2i(_vector(water.size)) != size:
		return ERR_INVALID_DATA
	seed = int(metadata.settings.seed)
	if int(water.seed) != seed or int(backbone.terrain_settings.seed) != seed:
		return ERR_INVALID_DATA
	step = _vector(metadata.sample_spacing_m)
	bounds = Rect2(_vector(metadata.northwest_sample_xz_m), Vector2(size - Vector2i.ONE) * step)
	elevation.convert(Image.FORMAT_RF)
	mask.convert(Image.FORMAT_L8)
	heights = elevation.get_data().to_float32_array()
	dry = mask.get_data()
	lake_stages = water.lake_stages_m
	settlements = settlement_network.get("settlements", [])
	for id in backbone.nodes:
		var row: Dictionary = backbone.nodes[id]
		plan.sites.append({
			"id": id, "name": _site_title(id), "position": _vector(row.xz_km) * 1000.0,
			"role": Planning.Role.COAST_DOCK if id == "gulf_harbor" else Planning.Role.TOWN,
			"gateway": row.gateway, "show_label": not str(id).ends_with("_junction"),
			"label_left": str(id).begins_with("coast_") and not str(row.gateway).is_empty(),
			"elevation_m": row.elevation_m,
		})
	for row in backbone.links:
		var points := PackedVector2Array()
		for pair in row.path_xz_km:
			points.append(_vector(pair) * 1000.0)
		plan.links.append({
			"id": "%s__%s" % [row.from, row.to], "from_id": row.from, "to_id": row.to,
			"class": row.role, "length_km": row.km, "path": points,
		})
	return OK

func index(cell: Vector2i) -> int:
	return cell.y * size.x + cell.x

func settlement_overlay() -> Planning.Plan:
	var result := Planning.Plan.new()
	result.links = plan.links
	result.sites = plan.sites.duplicate(true)
	for entry: Dictionary in settlements:
		var role := Planning.ROLE_NAMES.find(entry.role)
		if role < 0:
			continue
		var position := _vector(entry.position_xz_m)
		var existing := {}
		for site in result.sites:
			if position.distance_squared_to(site.position) < 140.0 * 140.0:
				existing = site
				break
		if not existing.is_empty():
			existing.role = mini(existing.role, role)
			continue
		result.sites.append({
			"id": entry.id, "name": entry.name, "position": position, "role": role,
			"elevation_m": entry.elevation_m, "local_grade_percent": entry.local_grade_percent,
			"flood_exposure": entry.flood_exposure,
		})
	return result

func position_at(cell: Vector2i) -> Vector2:
	return bounds.position + Vector2(cell) * step

func height_at(at: Vector2) -> float:
	var sample := ((at - bounds.position) / step).clamp(Vector2.ZERO, Vector2(size - Vector2i.ONE))
	var cell := Vector2i(sample.floor()).min(size - Vector2i(2, 2))
	var fraction := sample - Vector2(cell)
	var a := index(cell)
	var b := a + size.x
	# Match the diagonal used by the mesh and its collision.
	if fraction.x + fraction.y <= 1.0:
		return heights[a] + (heights[a + 1] - heights[a]) * fraction.x + (heights[b] - heights[a]) * fraction.y
	return heights[b + 1] + (heights[b] - heights[b + 1]) * (1.0 - fraction.x) + (heights[a + 1] - heights[b + 1]) * (1.0 - fraction.y)

func can_stand(at: Vector2) -> bool:
	if not bounds.grow(-3.0).has_point(at) or is_submerged(at):
		return false
	var east_grade := (height_at(at + Vector2(12, 0)) - height_at(at - Vector2(12, 0))) / 24.0
	var south_grade := (height_at(at + Vector2(0, 12)) - height_at(at - Vector2(0, 12))) / 24.0
	return Vector2(east_grade, south_grade).length() <= 0.55

func is_submerged(at: Vector2) -> bool:
	var height := height_at(at)
	if height <= 0.05:
		return true
	var cell := Vector2i(((at - bounds.position) / step).round()).clamp(Vector2i.ZERO, size - Vector2i.ONE)
	var sample := index(cell)
	return dry[sample] == Water.LAKE and height <= float(lake_stages.get(str(sample), height))

func _vector(pair: Array) -> Vector2:
	return Vector2(pair[0], pair[1])

func _read_json(path: String) -> Dictionary:
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return {}
	var value: Variant = JSON.parse_string(file.get_as_text())
	return value if value is Dictionary else {}

func _site_title(id: String) -> String:
	match id:
		"coast_north": return "Coastal North"
		"coast_south": return "Coastal South"
		"east_town": return "East Market"
	return id.capitalize()
