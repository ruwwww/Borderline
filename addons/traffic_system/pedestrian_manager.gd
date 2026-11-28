class_name PedestrianManager
extends Node3D

## Standalone ambient sidewalk/district NPC pedestrian streamer + ejected driver handler.
## Batches ALL pedestrians into 3 MultiMeshInstance3D nodes (bodies/heads, legs, parcels)
## for 3 total draw calls, shadow-off, 85m visibility culling, and staggered far AI.

const TrafficNetScript := preload("res://addons/traffic_system/traffic_network.gd")

const FAR_AI_DIST_SQ := 45.0 * 45.0
const PED_VISIBILITY_END := 85.0
const PED_VISIBILITY_MARGIN := 10.0

const SHIRT_COLORS: Array[Color] = [
	Color("#d0a155"),
	Color("#4a7c8c"),
	Color("#b45348"),
	Color("#5d7a58"),
	Color("#cbd5e1"),
	Color("#334155"),
]

class PedAgent:
	extends RefCounted
	var position: Vector3 = Vector3.ZERO
	var yaw: float = 0.0
	var shirt_color: Color = Color("#d0a155")
	var has_parcel: bool = false
	var edge_idx: int = -1
	var s: float = 0.0
	var dir_sign: float = 1.0
	var shoulder_offset: float = 2.4
	var walk_speed: float = 1.55
	var stride: float = 0.0
	var is_ejected: bool = false
	var flee_vel_xz: Vector2 = Vector2.ZERO
	var flee_timer: float = 0.0
	var accum_delta: float = 0.0

var network: TrafficNetScript = null
var observer_fn: Callable = Callable()
var ground_height_fn: Callable = Callable()

var max_active_peds: int = 12
var spawn_min_dist: float = 18.0
var spawn_max_dist: float = 85.0
var despawn_dist: float = 115.0
var parcel_chance: float = 0.28

var active_peds: Array[PedAgent] = []
var _rng := RandomNumberGenerator.new()
var _spawn_cooldown: float = 0.0
var _tick_counter: int = 0

var _mm_bodies: MultiMeshInstance3D = null
var _mm_legs: MultiMeshInstance3D = null
var _mm_parcels: MultiMeshInstance3D = null


func _ready() -> void:
	_rng.seed = 90210
	_init_multimeshes()


func setup(
	net: TrafficNetScript,
	obs_fn: Callable,
	ground_fn: Callable = Callable()
) -> void:
	network = net
	observer_fn = obs_fn
	ground_height_fn = ground_fn


func set_npcs_enabled(enabled: bool) -> void:
	visible = enabled
	set_physics_process(enabled)


func _physics_process(delta: float) -> void:
	step_pedestrians(delta)


func step_pedestrians(delta: float) -> void:
	if not observer_fn.is_valid():
		return
	if _mm_bodies == null:
		_init_multimeshes()
	_tick_counter += 1
	var obs_pos: Vector3 = observer_fn.call()
	var obs_xz := Vector2(obs_pos.x, obs_pos.z)

	# 1. Recycle & update pedestrians (staggered 1/4 rate beyond 45m)
	for i in range(active_peds.size() - 1, -1, -1):
		var ped := active_peds[i]
		var p_xz := Vector2(ped.position.x, ped.position.z)
		if p_xz.distance_to(obs_xz) > despawn_dist:
			active_peds.remove_at(i)
			continue
		if ped.position.distance_squared_to(obs_pos) > FAR_AI_DIST_SQ:
			ped.accum_delta += delta
			if (_tick_counter + i) % 4 == 0:
				var dt := ped.accum_delta
				ped.accum_delta = 0.0
				_update_ped(ped, dt)
		else:
			var dt := delta + ped.accum_delta
			ped.accum_delta = 0.0
			_update_ped(ped, dt)

	# 2. Stream new ambient pedestrians along road shoulders
	_spawn_cooldown -= delta
	if _spawn_cooldown <= 0.0 and active_peds.size() < max_active_peds and network != null:
		_spawn_cooldown = 0.35
		_try_spawn_ambient_ped(obs_xz)

	# 3. Sync batched MultiMesh buffers (3 draw calls total)
	_sync_multimeshes()


## Spawns a fleeing NPC driver onto the curb when their car is stolen.
func spawn_ejected_driver(world_pos: Vector3, flee_dir: Vector3, parent_node: Node = null) -> Node3D:
	var ped := _create_ped_agent(false)
	ped.is_ejected = true
	ped.flee_timer = 5.5
	ped.walk_speed = 3.2
	var f2 := Vector2(flee_dir.x, flee_dir.z)
	if f2.length_squared() < 0.01:
		f2 = Vector2(1.0, 0.0)
	else:
		f2 = f2.normalized()
	ped.flee_vel_xz = f2 * ped.walk_speed

	var gx := world_pos.x
	var gz := world_pos.z
	var gy := _sample_ground(Vector2(gx, gz), world_pos.y)
	ped.position = Vector3(gx, gy + 0.02, gz)
	ped.yaw = atan2(-f2.x, -f2.y)
	active_peds.append(ped)
	_sync_multimeshes()

	var marker := Node3D.new()
	marker.name = "EjectedDriver"
	marker.position = ped.position
	var host := parent_node if parent_node != null else self
	host.add_child(marker)
	return marker


func _try_spawn_ambient_ped(obs_xz: Vector2) -> void:
	var slots := network.get_shoulder_slots_near(obs_xz, spawn_min_dist, spawn_max_dist, 2.4, 34.0)
	if slots.is_empty():
		return
	var slot: Dictionary = slots[_rng.randi() % slots.size()]
	var pos_xz: Vector2 = slot["pos_xz"]
	for existing in active_peds:
		if Vector2(existing.position.x, existing.position.z).distance_squared_to(pos_xz) < 36.0:
			return

	var ped := _create_ped_agent(_rng.randf() < parcel_chance)
	ped.edge_idx = int(slot["edge_idx"])
	ped.s = float(slot["s"])
	ped.dir_sign = 1.0 if (_rng.randi() % 2 == 0) else -1.0
	ped.shoulder_offset = 2.1 + _rng.randf_range(0.0, 0.6)
	ped.walk_speed = _rng.randf_range(1.25, 1.85) * (0.72 if ped.has_parcel else 1.0)

	_place_ped_on_edge(ped)
	active_peds.append(ped)


func _update_ped(ped: PedAgent, delta: float) -> void:
	if ped.is_ejected:
		ped.flee_timer -= delta
		var next_xz := Vector2(ped.position.x, ped.position.z) + ped.flee_vel_xz * delta
		var gy := _sample_ground(next_xz, ped.position.y)
		ped.position = Vector3(next_xz.x, gy + 0.02, next_xz.y)
		ped.stride = fmod(ped.stride + delta * (ped.walk_speed * 5.2), TAU)
		if ped.flee_timer <= 0.0:
			ped.is_ejected = false
			ped.walk_speed = 1.45
		return

	if network == null or ped.edge_idx < 0 or ped.edge_idx >= network.edges.size():
		return
	var edge := network.edges[ped.edge_idx]
	ped.s += ped.dir_sign * ped.walk_speed * delta
	if ped.s >= edge.total_length - 1.0:
		var nxt := network.pick_next_edge(ped.edge_idx, _rng)
		if nxt >= 0:
			ped.edge_idx = nxt
			ped.s = 1.0
			ped.dir_sign = 1.0
		else:
			ped.dir_sign = -1.0
			ped.s = edge.total_length - 1.0
	elif ped.s <= 1.0:
		ped.dir_sign = 1.0
		ped.s = 1.0

	_place_ped_on_edge(ped)
	ped.stride = fmod(ped.stride + delta * (ped.walk_speed * 5.2), TAU)


func _place_ped_on_edge(ped: PedAgent) -> void:
	var sample := network.sample_edge(ped.edge_idx, ped.s)
	if sample.is_empty():
		return
	var lane_p: Vector2 = sample["pos_xz"]
	var dir: Vector2 = sample["dir_xz"]
	var right := Vector2(-dir.y, dir.x)
	var pos_xz := lane_p + right * ped.shoulder_offset
	var gy := _sample_ground(pos_xz, 0.0)
	ped.position = Vector3(pos_xz.x, gy + 0.02, pos_xz.y)
	var travel := dir * ped.dir_sign
	ped.yaw = atan2(-travel.x, -travel.y)


func _create_ped_agent(with_parcel: bool) -> PedAgent:
	var ped := PedAgent.new()
	ped.shirt_color = SHIRT_COLORS[_rng.randi() % SHIRT_COLORS.size()]
	ped.has_parcel = with_parcel
	return ped


func _sync_multimeshes() -> void:
	var cap := maxi(max_active_peds + 8, active_peds.size())
	_ensure_mm_capacity(_mm_bodies.multimesh, cap)
	_ensure_mm_capacity(_mm_legs.multimesh, cap * 2)
	_ensure_mm_capacity(_mm_parcels.multimesh, cap)

	var body_count := 0
	var leg_count := 0
	var parcel_count := 0

	for ped in active_peds:
		var root_basis := Basis(Vector3.UP, ped.yaw)
		var root_xf := Transform3D(root_basis, ped.position)
		_mm_bodies.multimesh.set_instance_transform(body_count, root_xf)
		_mm_bodies.multimesh.set_instance_color(body_count, ped.shirt_color)
		body_count += 1

		for i in range(2):
			var lx := -0.11 if i == 0 else 0.11
			var swing := sin(ped.stride + float(i) * PI)
			var leg_local_pos := Vector3(lx, 0.43 + maxf(0.0, swing) * 0.08, swing * 0.12)
			var leg_local_basis := Basis(Vector3.RIGHT, swing * 0.34)
			var leg_xf := root_xf * Transform3D(leg_local_basis, leg_local_pos)
			_mm_legs.multimesh.set_instance_transform(leg_count, leg_xf)
			_mm_legs.multimesh.set_instance_color(leg_count, Color("#303944"))
			leg_count += 1

		if ped.has_parcel:
			var parcel_xf := root_xf * Transform3D(Basis.IDENTITY, Vector3(0.0, 1.10, -0.26))
			_mm_parcels.multimesh.set_instance_transform(parcel_count, parcel_xf)
			_mm_parcels.multimesh.set_instance_color(parcel_count, Color("#b98e5b"))
			parcel_count += 1

	_mm_bodies.multimesh.visible_instance_count = body_count
	_mm_legs.multimesh.visible_instance_count = leg_count
	_mm_parcels.multimesh.visible_instance_count = parcel_count


func _ensure_mm_capacity(mm: MultiMesh, needed: int) -> void:
	if mm.instance_count < needed:
		mm.instance_count = needed


func _init_multimeshes() -> void:
	var mat := StandardMaterial3D.new()
	mat.vertex_color_use_as_albedo = true
	mat.roughness = 0.70

	# 1. Merged torso + head mesh (instance color tints torso; head tinted warm neutral)
	var body_st := SurfaceTool.new()
	body_st.begin(Mesh.PRIMITIVE_TRIANGLES)
	_append_box(body_st, Vector3(0.0, 1.14, 0.0), Vector3(0.42, 0.68, 0.25), Color.WHITE)
	_append_box(body_st, Vector3(0.0, 1.62, 0.0), Vector3(0.26, 0.27, 0.26), Color("#d6b49c"))
	var body_mesh := body_st.commit()
	body_mesh.surface_set_material(0, mat)

	var leg_mesh := BoxMesh.new()
	leg_mesh.size = Vector3(0.16, 0.78, 0.17)
	leg_mesh.material = mat

	var parcel_mesh := BoxMesh.new()
	parcel_mesh.size = Vector3(0.32, 0.24, 0.28)
	parcel_mesh.material = mat

	_mm_bodies = _make_mm_node("PedBodiesMM", body_mesh, max_active_peds + 8)
	_mm_legs = _make_mm_node("PedLegsMM", leg_mesh, (max_active_peds + 8) * 2)
	_mm_parcels = _make_mm_node("PedParcelsMM", parcel_mesh, max_active_peds + 8)


func _make_mm_node(node_name: String, mesh: Mesh, count: int) -> MultiMeshInstance3D:
	var mmi := MultiMeshInstance3D.new()
	mmi.name = node_name
	mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mmi.visibility_range_end = PED_VISIBILITY_END
	mmi.visibility_range_end_margin = PED_VISIBILITY_MARGIN
	mmi.visibility_range_fade_mode = GeometryInstance3D.VISIBILITY_RANGE_FADE_DISABLED
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = true
	mm.instance_count = count
	mm.visible_instance_count = 0
	mm.mesh = mesh
	mmi.multimesh = mm
	add_child(mmi)
	return mmi


static func _append_box(st: SurfaceTool, center: Vector3, size: Vector3, col: Color) -> void:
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
	_append_quad(st, p001, p101, p111, p011, Vector3.BACK, col)
	_append_quad(st, p000, p100, p110, p010, Vector3.FORWARD, col)
	_append_quad(st, p100, p101, p111, p110, Vector3.RIGHT, col)
	_append_quad(st, p000, p001, p011, p010, Vector3.LEFT, col)
	_append_quad(st, p010, p110, p111, p011, Vector3.UP, col)
	_append_quad(st, p000, p100, p101, p001, Vector3.DOWN, col)


static func _append_quad(st: SurfaceTool, a: Vector3, b: Vector3, c: Vector3, d: Vector3, n: Vector3, col: Color) -> void:
	_append_tri(st, a, b, c, n, col)
	_append_tri(st, a, c, d, n, col)


static func _append_tri(st: SurfaceTool, a: Vector3, b: Vector3, c: Vector3, n: Vector3, col: Color) -> void:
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


func _sample_ground(xz: Vector2, fallback: float) -> float:
	if ground_height_fn.is_valid():
		return float(ground_height_fn.call(xz))
	return fallback
