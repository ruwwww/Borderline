extends RefCounted
## Configures native camera-distance culling. Geometry and physics remain host-owned.


static func near_detail(detail: GeometryInstance3D, distance: float, margin: float) -> void:
	assert(distance == 0.0 or distance > margin and margin >= 0.0)
	detail.visibility_range_fade_mode = GeometryInstance3D.VISIBILITY_RANGE_FADE_DISABLED
	detail.visibility_range_end = distance
	detail.visibility_range_end_margin = margin if distance > 0.0 else 0.0


static func lod_pair(detail: GeometryInstance3D, proxy: GeometryInstance3D, bounds: AABB,
		distance: float, margin: float) -> void:
	# Identical bounds give both representations the same frustum and distance origin.
	# Godot's visibility dependency makes the proxy the sole owner of hysteresis.
	detail.custom_aabb = bounds
	proxy.custom_aabb = bounds
	proxy.visibility_range_fade_mode = GeometryInstance3D.VISIBILITY_RANGE_FADE_DISABLED
	proxy.visibility_range_begin = distance
	proxy.visibility_range_begin_margin = margin if distance > 0.0 else 0.0
	detail.visibility_parent = detail.get_path_to(proxy) if distance > 0.0 else NodePath()
	proxy.visible = distance > 0.0


static func add_box_occluder(parent: Node3D, center: Vector3, size: Vector3,
		label: String = "Occluder") -> OccluderInstance3D:
	assert(size.x > 0.0 and size.y > 0.0 and size.z > 0.0)
	var occluder := BoxOccluder3D.new()
	occluder.size = size
	var node := OccluderInstance3D.new()
	node.name = label
	node.occluder = occluder
	node.position = center
	parent.add_child(node)
	return node
