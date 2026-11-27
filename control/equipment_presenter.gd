extends Node3D

const EquipmentComponentScript = preload("res://control/equipment_component.gd")
const EquipmentProfileScript = preload("res://control/equipment_profile.gd")

var equipment: EquipmentComponentScript
var _mount: Node3D
var _props: Dictionary = {}
var _scope_layer: CanvasLayer
var _scope_root: Control


func setup(equip_comp: EquipmentComponentScript, with_hud_reticle: bool = false) -> void:
	equipment = equip_comp
	if _mount == null:
		_mount = Node3D.new()
		_mount.name = "EquipMount"
		add_child(_mount)
		_build_props()
	if with_hud_reticle and _scope_layer == null:
		_build_scope_overlay()
	if equipment and not equipment.equipment_changed.is_connected(_on_equipment_changed):
		equipment.equipment_changed.connect(_on_equipment_changed)
	_sync_visibility()


func _process(delta: float) -> void:
	if equipment == null:
		return
	var active_id: StringName = equipment.active_profile.id
	var hide_for_scope := equipment.is_scoped and _scope_layer != null
	if _props.has(active_id):
		var active_prop := _props[active_id] as Node3D
		if active_prop.visible == hide_for_scope:
			active_prop.visible = not hide_for_scope

	if _mount:
		var target_pos := Vector3.ZERO
		if active_id == &"ar_rifle" or active_id == &"sniper_rifle":
			target_pos = Vector3(0.08, 1.32, 0.28) if equipment.is_aiming else Vector3(0.16, 1.12, 0.24)
		elif active_id == &"parcel":
			target_pos = Vector3(0.0, 1.06, 0.34)
		if _mount.position.distance_squared_to(target_pos) > 0.00001:
			_mount.position = _mount.position.lerp(target_pos, minf(delta * 14.0, 1.0))

	if _scope_root and _scope_root.visible != equipment.is_scoped:
		_scope_root.visible = equipment.is_scoped


func _on_equipment_changed(_profile: EquipmentProfileScript) -> void:
	_sync_visibility()


func _sync_visibility() -> void:
	if equipment == null:
		return
	var active_id: StringName = equipment.active_profile.id
	for key: StringName in _props:
		(_props[key] as Node3D).visible = (key == active_id)
	if _scope_root:
		_scope_root.visible = equipment.is_scoped


func _build_props() -> void:
	var parcel := Node3D.new()
	parcel.name = "ParcelProp"
	_add_box(parcel, Vector3.ZERO, Vector3(0.42, 0.28, 0.34), Color("#b98e5b"))
	_add_box(parcel, Vector3(0, 0.145, 0), Vector3(0.42, 0.02, 0.07), Color("#d7c097"))
	_mount.add_child(parcel)
	_props[&"parcel"] = parcel

	var ar := Node3D.new()
	ar.name = "AssaultRifleProp"
	_add_box(ar, Vector3(0, 0, 0.10), Vector3(0.06, 0.11, 0.56), Color("#252a30"))
	_add_box(ar, Vector3(0, 0.02, 0.46), Vector3(0.028, 0.028, 0.28), Color("#1a1d22"))
	_add_box(ar, Vector3(0, -0.10, 0.12), Vector3(0.04, 0.14, 0.07), Color("#363d45"))
	_mount.add_child(ar)
	_props[&"ar_rifle"] = ar

	var sniper := Node3D.new()
	sniper.name = "SniperRifleProp"
	_add_box(sniper, Vector3(0, 0, 0.12), Vector3(0.06, 0.10, 0.68), Color("#2d342c"))
	_add_box(sniper, Vector3(0, 0.02, 0.62), Vector3(0.025, 0.025, 0.44), Color("#181b1e"))
	_add_box(sniper, Vector3(0, 0.09, 0.10), Vector3(0.042, 0.042, 0.24), Color("#14171a"))
	_mount.add_child(sniper)
	_props[&"sniper_rifle"] = sniper


func _add_box(parent: Node3D, at: Vector3, size: Vector3, color: Color) -> void:
	var mesh := BoxMesh.new()
	mesh.size = size
	var mat := StandardMaterial3D.new()
	mat.albedo_color = color
	mat.roughness = 0.65
	var inst := MeshInstance3D.new()
	inst.mesh = mesh
	inst.material_override = mat
	inst.position = at
	parent.add_child(inst)


func _build_scope_overlay() -> void:
	_scope_layer = CanvasLayer.new()
	_scope_layer.name = "ScopeReticleLayer"
	_scope_layer.layer = 10
	add_child(_scope_layer)

	_scope_root = Control.new()
	_scope_root.set_anchors_preset(Control.PRESET_FULL_RECT)
	_scope_root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_scope_root.visible = false
	_scope_layer.add_child(_scope_root)

	var h_line := ColorRect.new()
	h_line.color = Color(0.05, 0.05, 0.05, 0.85)
	h_line.set_anchors_preset(Control.PRESET_HCENTER_WIDE)
	h_line.anchor_top = 0.5
	h_line.anchor_bottom = 0.5
	h_line.offset_top = -1.0
	h_line.offset_bottom = 1.0
	h_line.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_scope_root.add_child(h_line)

	var v_line := ColorRect.new()
	v_line.color = Color(0.05, 0.05, 0.05, 0.85)
	v_line.set_anchors_preset(Control.PRESET_VCENTER_WIDE)
	v_line.anchor_left = 0.5
	v_line.anchor_right = 0.5
	v_line.offset_left = -1.0
	v_line.offset_right = 1.0
	v_line.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_scope_root.add_child(v_line)

	var center_dot := ColorRect.new()
	center_dot.color = Color(0.95, 0.25, 0.2, 0.95)
	center_dot.anchor_left = 0.5
	center_dot.anchor_right = 0.5
	center_dot.anchor_top = 0.5
	center_dot.anchor_bottom = 0.5
	center_dot.offset_left = -2.0
	center_dot.offset_right = 2.0
	center_dot.offset_top = -2.0
	center_dot.offset_bottom = 2.0
	center_dot.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_scope_root.add_child(center_dot)
