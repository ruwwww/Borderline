extends Control

const Planning = preload("res://addons/regional_planning/settlement_network.gd")
const MapCanvas = preload("network_canvas.gd")
const MUTED := Color("#a9bdba")
const SITE_NAMES := {
	"coast_north": "Coastal North", "coast_south": "Coastal South",
	"inland_north": "Inland North", "inland_south": "Inland South",
	"east_gate": "East Gate", "inland_hub": "Inland Hub", "river_hub": "River Hub",
	"coastal_market": "Coast Market", "central_market": "Central Market",
	"east_town": "East Market", "gulf_harbor": "Gulf Harbor",
}

@export_dir var terrain_folder := "res://terrain-v4-88807732-ff07e9a6"

var _terrain_texture: ImageTexture
var _bounds: Rect2
var _baseline_map: MapCanvas
var _proposal_map: MapCanvas
var _proposal: Planning.Plan
var _scenario: Dictionary
var _trip: Label
var _cross: CheckButton

func _ready() -> void:
	get_window().title = "Borderline | Backbone Review"
	var background := ColorRect.new()
	background.color = Color("#142229")
	background.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(background)
	var margin := MarginContainer.new()
	margin.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	for side in ["left", "right", "top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 18)
	add_child(margin)
	var content := VBoxContainer.new()
	content.add_theme_constant_override("separation", 8)
	margin.add_child(content)
	_label(content, "Regional road network", 29)
	var metadata := _read_json("terrain.json")
	var baseline := _read_json("settlement-network.json")
	var proposal := _read_json("backbone-proposal.json")
	var image := Image.load_from_file(terrain_folder.path_join("preview.png"))
	if metadata.is_empty() or baseline.is_empty() or proposal.is_empty() or image == null or image.is_empty():
		_label(content, "Couldn't load the selected terrain and route files.", 17, MUTED)
		return
	var settings: Dictionary = metadata.settings
	var extent := Vector2(settings.width_km, settings.depth_km) * 1000.0
	_bounds = Rect2(-extent * 0.5, extent)
	_terrain_texture = ImageTexture.create_from_image(image)
	_proposal = _read_proposal(proposal)
	_scenario = proposal.scenario
	_label(content, "%d × %d km  ·  Seed %d  ·  1 km planning raster" % [settings.width_km, settings.depth_km, settings.seed], 16, MUTED)

	var maps := HBoxContainer.new()
	maps.size_flags_vertical = Control.SIZE_EXPAND_FILL
	maps.add_theme_constant_override("separation", 16)
	content.add_child(maps)
	_baseline_map = _map_panel(maps, "Existing network", "Both trunk roads lead to Gulf Port.", {
		"Trunk": MapCanvas.TRUNK, "Regional road": MapCanvas.ROAD, "Ferry": MapCanvas.FERRY,
	})
	_baseline_map.update_map(_terrain_texture, _read_baseline(baseline), _bounds)
	var lengths: Dictionary = proposal.length_by_role_km
	_proposal_map = _map_panel(maps, "Proposed backbone", "%.0f km coast · %.0f km inland · 5 boundary gateways" % [
		lengths.coastal, lengths.inland,
	], {
		"Coastal": MapCanvas.CORRIDOR_COLORS.coastal, "Inland": MapCanvas.CORRIDOR_COLORS.inland,
		"Cross-region": MapCanvas.CORRIDOR_COLORS.central_cross,
		"South connector": MapCanvas.CORRIDOR_COLORS.southern_link, "Harbor": MapCanvas.FERRY,
	})
	content.add_child(HSeparator.new())
	var toolbar := HFlowContainer.new()
	toolbar.add_theme_constant_override("h_separation", 18)
	content.add_child(toolbar)
	_cross = CheckButton.new()
	_cross.text = "Central cross link"
	_cross.button_pressed = true
	_cross.toggled.connect(_show_proposal)
	toolbar.add_child(_cross)
	_trip = _label(toolbar, "", 17)
	_trip.autowrap_mode = TextServer.AUTOWRAP_OFF
	var fit := Button.new()
	fit.text = "Fit both maps"
	fit.pressed.connect(func() -> void:
		_baseline_map.reset_inspection()
		_proposal_map.reset_inspection()
	)
	toolbar.add_child(fit)
	_show_proposal(true)

func _map_panel(parent: Control, title: String, subtitle: String, colors: Dictionary) -> MapCanvas:
	var panel := VBoxContainer.new()
	panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	panel.add_theme_constant_override("separation", 4)
	parent.add_child(panel)
	_label(panel, title, 22)
	_label(panel, subtitle, 15, MUTED)
	var map := MapCanvas.new()
	map.size_flags_vertical = Control.SIZE_EXPAND_FILL
	map.custom_minimum_size.y = 180.0
	map.scale_km = 40
	panel.add_child(map)
	var legend := HFlowContainer.new()
	legend.add_theme_constant_override("h_separation", 12)
	panel.add_child(legend)
	for title_text in colors:
		_label(legend, "■ %s" % title_text, 13, colors[title_text]).autowrap_mode = TextServer.AUTOWRAP_OFF
	const INSPECTION_HINT := "Click a place or route  ·  Scroll to zoom  ·  Right drag to pan"
	var details := _label(panel, INSPECTION_HINT, 13, MUTED)
	map.inspected.connect(func(description: String) -> void:
		details.text = INSPECTION_HINT if description.is_empty() else description
	)
	return map

func _show_proposal(include_cross: bool) -> void:
	var displayed := Planning.Plan.new()
	displayed.sites = _proposal.sites
	for link in _proposal.links:
		if include_cross or link.class != "central_cross":
			displayed.links.append(link)
	_proposal_map.update_map(_terrain_texture, displayed, _bounds)
	_proposal_map.reset_inspection()
	var distance: float = _scenario.with_central_cross_km if include_cross else _scenario.without_central_cross_km
	_trip.text = "Coastal North → East Gate  ·  %.0f km" % distance

func _read_json(filename: String) -> Dictionary:
	var file := FileAccess.open(terrain_folder.path_join(filename), FileAccess.READ)
	if file == null:
		return {}
	var value: Variant = JSON.parse_string(file.get_as_text())
	return value if value is Dictionary else {}

func _read_baseline(data: Dictionary) -> Planning.Plan:
	var plan := Planning.Plan.new()
	for row in data.settlements:
		var site: Dictionary = row.duplicate()
		site.role = Planning.ROLE_NAMES.find(row.role)
		site.position = _point(row.position_xz_m)
		plan.sites.append(site)
	for row in data.links:
		var link: Dictionary = row.duplicate()
		link.path = _path(row.path_xz_m)
		plan.links.append(link)
	plan.crossings = _path(data.crossings_xz_m)
	plan.disconnected = PackedStringArray(data.disconnected_settlement_ids)
	return plan

func _read_proposal(data: Dictionary) -> Planning.Plan:
	var plan := Planning.Plan.new()
	for id in data.nodes:
		var node: Dictionary = data.nodes[id]
		var role := Planning.Role.TOWN
		if id == "gulf_harbor":
			role = Planning.Role.COAST_DOCK
		plan.sites.append({
			"id": id, "name": SITE_NAMES.get(id, str(id).capitalize()),
			"position": _point(node.xz_km) * 1000.0, "role": role, "gateway": node.gateway,
			"elevation_m": node.elevation_m, "show_label": SITE_NAMES.has(id),
			"label_left": str(id).begins_with("coast_") and not str(node.gateway).is_empty(),
		})
	for row in data.links:
		plan.links.append({
			"id": "%s__%s" % [row.from, row.to], "from_id": row.from, "to_id": row.to,
			"class": row.role, "length_km": row.km, "path": _path(row.path_xz_km, 1000.0),
		})
	return plan

func _point(pair: Array) -> Vector2:
	return Vector2(pair[0], pair[1])

func _path(points: Array, multiplier: float = 1.0) -> PackedVector2Array:
	var result := PackedVector2Array()
	for pair in points:
		result.append(_point(pair) * multiplier)
	return result

func _label(parent: Control, message: String, font_size: int, color: Color = Color("#e9efeb")) -> Label:
	var label := Label.new()
	label.text = message
	label.add_theme_font_size_override("font_size", font_size)
	label.add_theme_color_override("font_color", color)
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	parent.add_child(label)
	return label
