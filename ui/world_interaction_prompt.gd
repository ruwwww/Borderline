extends PanelContainer
## One screen-space prompt anchored to the active interaction in the world.

var _action: Label
var _anchor := Vector3.INF


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	var panel := StyleBoxFlat.new()
	panel.bg_color = Color("#131d24e8")
	panel.border_color = Color("#788775")
	panel.set_border_width_all(1)
	panel.set_corner_radius_all(7)
	panel.set_content_margin_all(8)
	add_theme_stylebox_override("panel", panel)

	var row := HBoxContainer.new()
	row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_theme_constant_override("separation", 9)
	add_child(row)

	var key := Label.new()
	key.text = "E"
	key.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	key.mouse_filter = Control.MOUSE_FILTER_IGNORE
	key.custom_minimum_size = Vector2(27, 0)
	key.add_theme_font_size_override("font_size", 15)
	var cap := StyleBoxFlat.new()
	cap.bg_color = Color("#334038")
	cap.set_corner_radius_all(4)
	cap.set_content_margin_all(3)
	key.add_theme_stylebox_override("normal", cap)
	row.add_child(key)

	_action = Label.new()
	_action.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_action.add_theme_font_size_override("font_size", 14)
	row.add_child(_action)
	hide()


func set_target(point: Vector3, action: String) -> void:
	_anchor = point
	if _action.text != action:
		_action.text = action


func clear_target() -> void:
	_anchor = Vector3.INF


func _process(_delta: float) -> void:
	var camera := get_viewport().get_camera_3d()
	if not _anchor.is_finite() or camera == null or camera.is_position_behind(_anchor):
		hide()
		return
	var screen := camera.unproject_position(_anchor)
	var region := get_viewport_rect().grow(-9.0)
	if not region.has_point(screen):
		hide()
		return
	if not visible:
		show()
	# Shrink if the previous action label was longer.
	size = get_combined_minimum_size()
	position = (screen - Vector2(size.x * 0.5, size.y + 8.0)).clamp(region.position, region.end - size)
