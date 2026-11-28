extends Node3D
## Interactive doors for enterable buildings.

var door_id := ""
var kind := "door"
var mechanic := "hinged"
var axis := "x"
var width := 1.28
var height := 2.40
var thickness := 0.055
var is_open := false
var anim_duration := 0.32

var _pivot: Node3D
var _opposite_pivot: Node3D
var _anim_t := 0.0
var _target_t := 0.0
var _swing_sign := 1.0
var _built := false


func setup(cfg: Dictionary) -> void:
	door_id = str(cfg.get("id", ""))
	kind = str(cfg.get("kind", "door"))
	mechanic = str(cfg.get("mechanic", "hinged"))
	axis = str(cfg.get("axis", "x"))
	width = maxf(0.65, float(cfg.get("width", 1.28)))
	height = maxf(1.80, float(cfg.get("height", 2.40)))
	var start_open := bool(cfg.get("default_open", kind == "entry"))
	if is_inside_tree():
		_rebuild()
		set_open(start_open, true)
	else:
		is_open = start_open


func _ready() -> void:
	if not _built:
		_rebuild()
		set_open(is_open, true)


func _process(delta: float) -> void:
	if absf(_anim_t - _target_t) <= 0.0001:
		return
	var step := delta / maxf(0.05, anim_duration)
	_anim_t = move_toward(_anim_t, _target_t, step)
	_apply_pose()


func prompt_label() -> String:
	if mechanic == "double_hinged":
		return "Close Entrance Doors" if is_open else "Open Entrance Doors"
	if mechanic == "sliding" or kind == "balcony":
		return "Close Balcony Door" if is_open else "Slide Balcony Door"
	return "Close Door" if is_open else "Open Door"


func interaction_point() -> Vector3:
	return to_global(Vector3(0.0, minf(1.15, height * 0.5), 0.0))


func toggle(actor_pos: Vector3 = Vector3.INF) -> bool:
	var swing := _swing_sign
	if not is_open and actor_pos != Vector3.INF:
		var local_actor := to_local(actor_pos)
		swing = 1.0 if local_actor.z < 0.0 else -1.0
		if mechanic == "double_hinged":
			swing = -swing
	set_open(not is_open, false, swing)
	return is_open


func set_open(open: bool, instant: bool = false, swing_dir: float = 1.0) -> void:
	is_open = open
	if open:
		_swing_sign = 1.0 if swing_dir >= 0.0 else -1.0
	_target_t = 1.0 if open else 0.0
	if instant:
		_anim_t = _target_t
	_apply_pose()


func _apply_pose() -> void:
	if _pivot == null:
		return
	var eased := smoothstep(0.0, 1.0, _anim_t)
	if mechanic == "sliding":
		var closed_x := width * 0.24
		var open_x := -width * 0.23
		_pivot.position.x = lerpf(closed_x, open_x, eased)
	else:
		_pivot.rotation.y = _swing_sign * deg_to_rad(92.0) * eased
		if _opposite_pivot != null:
			_opposite_pivot.rotation.y = -_pivot.rotation.y


func _rebuild() -> void:
	for c in get_children():
		c.queue_free()
	_built = true
	rotation.y = PI * 0.5 if axis == "z" else 0.0
	_opposite_pivot = null

	match mechanic:
		"sliding":
			_build_sliding_door()
		"double_hinged":
			_pivot = _build_entry_leaf(-1.0)
			_opposite_pivot = _build_entry_leaf(1.0)
		_:
			_build_hinged_door()
	_apply_pose()


func _build_hinged_door() -> void:
	_pivot = Node3D.new()
	_pivot.name = "HingePivot"
	var leaf_w := width - 0.05
	var leaf_h := height - 0.04
	_pivot.position = Vector3(-leaf_w * 0.5, 0.0, 0.0)
	add_child(_pivot)

	var body := StaticBody3D.new()
	body.name = "DoorLeaf"
	body.position = Vector3(leaf_w * 0.5, leaf_h * 0.5, 0.0)
	_pivot.add_child(body)

	var leaf_color := Color("#78583e") if kind != "bathroom" else Color("#8fa19a")
	_add_box_mesh(body, Vector3.ZERO, Vector3(leaf_w, leaf_h, thickness), leaf_color)
	_add_box_collider(body, Vector3.ZERO, Vector3(leaf_w, leaf_h, thickness))

	# Handles on both sides near latch edge
	var handle_color := Color("#d1b26f")
	for hz in [-thickness * 0.5 - 0.02, thickness * 0.5 + 0.02]:
		_add_box_mesh(body, Vector3(leaf_w * 0.38, -0.05, hz), Vector3(0.11, 0.035, 0.04), handle_color)


func _build_entry_leaf(side: float) -> Node3D:
	var hinge := Node3D.new()
	hinge.name = "LeftEntryHinge" if side < 0.0 else "RightEntryHinge"
	var leaf_w := width * 0.5 - 0.069
	var leaf_h := height - 0.05
	hinge.position.x = side * (leaf_w + 0.002)
	add_child(hinge)
	var body := StaticBody3D.new()
	body.position = Vector3(-side * leaf_w * 0.5, leaf_h * 0.5, 0.0)
	hinge.add_child(body)
	_build_framed_glass(body, leaf_w, leaf_h)
	for face in [-0.065, 0.065]:
		_add_box_mesh(body, Vector3(-side * (leaf_w * 0.5 - 0.09), -0.07, face),
			Vector3(0.033, 0.27, 0.037), Color("#c1aa73"))
	return hinge


func _build_sliding_door() -> void:
	var panel_w := width * 0.50
	var panel_h := height - 0.05

	# Fixed glass panel on -X half
	var fixed_body := StaticBody3D.new()
	fixed_body.name = "FixedPanel"
	fixed_body.position = Vector3(-width * 0.25, panel_h * 0.5, -0.025)
	add_child(fixed_body)
	_build_framed_glass(fixed_body, panel_w, panel_h)

	# Sliding glass panel on +X half (glides to -X when opened)
	_pivot = Node3D.new()
	_pivot.name = "SlidePivot"
	_pivot.position = Vector3(width * 0.24, panel_h * 0.5, 0.03)
	add_child(_pivot)

	var slide_body := StaticBody3D.new()
	slide_body.name = "SlidingPanel"
	_pivot.add_child(slide_body)
	_build_framed_glass(slide_body, panel_w, panel_h)


func _build_framed_glass(body: StaticBody3D, pw: float, ph: float) -> void:
	var frame_c := Color("#404c4e")
	var ft := 0.05
	_add_box_mesh(body, Vector3(0.0, ph * 0.5 - ft * 0.5, 0.0), Vector3(pw, ft, 0.045), frame_c)
	_add_box_mesh(body, Vector3(0.0, -ph * 0.5 + ft * 0.5, 0.0), Vector3(pw, ft, 0.045), frame_c)
	_add_box_mesh(body, Vector3(-pw * 0.5 + ft * 0.5, 0.0, 0.0), Vector3(ft, ph, 0.045), frame_c)
	_add_box_mesh(body, Vector3(pw * 0.5 - ft * 0.5, 0.0, 0.0), Vector3(ft, ph, 0.045), frame_c)

	var glass_mesh := MeshInstance3D.new()
	var box := BoxMesh.new()
	box.size = Vector3(maxf(0.1, pw - ft * 2.0), maxf(0.1, ph - ft * 2.0), 0.018)
	glass_mesh.mesh = box
	var mat := StandardMaterial3D.new()
	mat.albedo_color = Color(0.62, 0.80, 0.84, 0.42)
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.roughness = 0.12
	glass_mesh.material_override = mat
	body.add_child(glass_mesh)

	_add_box_collider(body, Vector3.ZERO, Vector3(pw, ph, 0.045))


func _add_box_mesh(parent: Node3D, pos: Vector3, dims: Vector3, color: Color) -> void:
	var mi := MeshInstance3D.new()
	mi.position = pos
	var box := BoxMesh.new()
	box.size = dims
	mi.mesh = box
	var mat := StandardMaterial3D.new()
	mat.albedo_color = color
	mat.roughness = 0.65
	mi.material_override = mat
	parent.add_child(mi)


func _add_box_collider(parent: StaticBody3D, pos: Vector3, dims: Vector3) -> void:
	var col := CollisionShape3D.new()
	col.position = pos
	var shape := BoxShape3D.new()
	shape.size = dims
	col.shape = shape
	parent.add_child(col)
