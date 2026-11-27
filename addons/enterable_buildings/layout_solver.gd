extends RefCounted
## DPLL CNF SAT solver and multi-story architectural layout solver
## supporting office, hotel, apartment, shophouse, and civic archetypes.

const WALL := 0.22
const PARTITION := 0.16
const SLAB_THICKNESS := 0.18
const MIN_HEADROOM := 2.05
const MIN_STAIR_WIDTH := 1.10
const MIN_LANDING := 1.10
const MIN_RISER := 0.145
const MAX_RISER := 0.195
const MIN_TREAD := 0.25
const BLONDEL_MIN := 0.57
const BLONDEL_MAX := 0.67


## Solves a CNF formula using DPLL with unit propagation and backtracking.
static func solve_cnf(clauses: Array, var_count: int, order: Array[int] = []) -> Dictionary:
	var stats := {"decisions": 0, "propagations": 0, "backtracks": 0}
	var assign := PackedInt32Array()
	assign.resize(var_count + 1)
	assign.fill(0)
	var decision_order: Array[int] = order.duplicate()
	if decision_order.is_empty():
		for v in range(1, var_count + 1):
			decision_order.append(v)
	var result := _dpll_search(clauses, assign, decision_order, stats)
	return {
		"sat": not result.is_empty(),
		"assignment": result,
		"stats": stats,
	}


static func _dpll_search(clauses: Array, assign: PackedInt32Array, order: Array[int], stats: Dictionary) -> PackedInt32Array:
	var changed := true
	while changed:
		changed = false
		for clause in clauses:
			var unknown := 0
			var last_lit := 0
			var satisfied := false
			for lit in clause:
				var val := assign[abs(lit)]
				var sign_lit := 1 if lit > 0 else -1
				if val == sign_lit:
					satisfied = true
					break
				if val == 0:
					unknown += 1
					last_lit = lit
			if satisfied:
				continue
			if unknown == 0:
				return PackedInt32Array()
			if unknown == 1:
				assign[abs(last_lit)] = 1 if last_lit > 0 else -1
				stats.propagations += 1
				changed = true

	var active := {}
	var all_satisfied := true
	for clause in clauses:
		var sat := false
		for lit in clause:
			var val := assign[abs(lit)]
			var sign_lit := 1 if lit > 0 else -1
			if val == sign_lit:
				sat = true
				break
		if not sat:
			all_satisfied = false
			for lit in clause:
				if assign[abs(lit)] == 0:
					active[abs(lit)] = true
	if all_satisfied:
		return assign

	var choice := 0
	for v in order:
		if assign[v] == 0 and active.has(v):
			choice = v
			break
	if choice == 0:
		return PackedInt32Array()

	stats.decisions += 1
	for branch in [1, -1]:
		var copy := assign.duplicate()
		copy[choice] = branch
		var res := _dpll_search(clauses, copy, order, stats)
		if not res.is_empty():
			return res
		stats.backtracks += 1
	return PackedInt32Array()


static func add_exactly_one(clauses: Array, group: Array[int]) -> void:
	if group.is_empty():
		clauses.append([])
		return
	clauses.append(group.duplicate())
	add_at_most_one(clauses, group)


static func add_at_most_one(clauses: Array, group: Array[int]) -> void:
	for i in group.size():
		for j in range(i + 1, group.size()):
			clauses.append([-group[i], -group[j]])


## Returns preset proportions for Cambodia x Thailand + scratchpad studio archetypes.
static func preset_config(style: String, overrides: Dictionary = {}) -> Dictionary:
	var cfg: Dictionary
	match style:
		"office":
			cfg = {
				"style": "office",
				"label": "Commercial Office",
				"front_label": "Lobby & Reception",
				"back_label": "Open Office",
				"size": Vector2(20.0, 18.0),
				"stories": 3,
				"story_height": 3.40,
				"entrance_width": 2.6,
				"passage_width": 2.0,
				"veranda_depth": 2.0,
				"balcony_depth": 0.0,
				"roof_style": "flat",
				"include_stairs": true,
				"seed": 1,
			}
		"hotel":
			cfg = {
				"style": "hotel",
				"label": "Boutique Hotel",
				"front_label": "Hotel Lobby",
				"back_label": "Lounge & Service",
				"size": Vector2(22.0, 16.0),
				"stories": 3,
				"story_height": 3.20,
				"entrance_width": 2.6,
				"passage_width": 2.0,
				"veranda_depth": 2.0,
				"balcony_depth": 1.1,
				"roof_style": "hip_sea",
				"include_stairs": true,
				"seed": 1,
			}
		"apartment":
			cfg = {
				"style": "apartment",
				"label": "Apartment Block",
				"front_label": "Entry Hall",
				"back_label": "Courtyard Hall",
				"size": Vector2(18.0, 15.0),
				"stories": 3,
				"story_height": 3.10,
				"entrance_width": 2.2,
				"passage_width": 1.8,
				"veranda_depth": 1.6,
				"balcony_depth": 1.2,
				"roof_style": "flat",
				"include_stairs": true,
				"seed": 1,
			}
		"shophouse":
			cfg = {
				"style": "shophouse",
				"label": "Shophouse",
				"front_label": "Shopfront",
				"back_label": "Back hall",
				"size": Vector2(8.4, 14.0),
				"stories": 2,
				"story_height": 3.40,
				"entrance_width": 2.2,
				"passage_width": 1.8,
				"veranda_depth": 2.0,
				"balcony_depth": 0.0,
				"roof_style": "gable_sea",
				"include_stairs": true,
				"seed": 1,
			}
		"shophouse_single":
			cfg = {
				"style": "shophouse_single",
				"label": "Narrow Shophouse",
				"front_label": "Shopfront",
				"back_label": "Kitchen & stair",
				"size": Vector2(4.5, 14.0),
				"stories": 3,
				"story_height": 3.30,
				"entrance_width": 1.8,
				"passage_width": 1.4,
				"veranda_depth": 1.8,
				"balcony_depth": 0.0,
				"roof_style": "gable_sea",
				"include_stairs": true,
				"seed": 1,
			}
		"civic":
			cfg = {
				"style": "civic",
				"label": "Civic Hall",
				"front_label": "Public Lobby",
				"back_label": "Archive",
				"size": Vector2(16.0, 13.0),
				"stories": 2,
				"story_height": 3.20,
				"entrance_width": 2.4,
				"passage_width": 2.0,
				"veranda_depth": 1.6,
				"balcony_depth": 0.0,
				"roof_style": "hip_sea",
				"include_stairs": true,
				"seed": 1,
			}
		_:
			cfg = {
				"style": style,
				"label": "Building",
				"front_label": "Lobby",
				"back_label": "Back room",
				"size": Vector2(12.0, 10.0),
				"stories": 1,
				"story_height": 3.20,
				"entrance_width": 2.4,
				"passage_width": 2.0,
				"veranda_depth": 0.0,
				"balcony_depth": 0.0,
				"roof_style": "flat",
				"include_stairs": false,
				"seed": 1,
			}
	for k in overrides:
		cfg[k] = overrides[k]
	return cfg


## Computes optimal step count, riser, tread, and stairwell opening for a given height and run.
static func compute_stair_metrics(story_height: float, available_depth: float, stair_width: float) -> Dictionary:
	var best := {"ok": false}
	var best_score := 1e9
	for steps in range(12, 27):
		var riser := story_height / float(steps)
		if riser < MIN_RISER or riser > MAX_RISER:
			continue
		var ideal_tread := clampf(0.63 - 2.0 * riser, MIN_TREAD, 0.32)
		var min_flight_run := float(steps) * MIN_TREAD
		if min_flight_run + 2.0 * MIN_LANDING > available_depth + 0.001:
			continue
		var max_tread := (available_depth - 2.0 * MIN_LANDING) / float(steps)
		var tread := minf(ideal_tread, max_tread)
		if tread < MIN_TREAD - 0.0001:
			continue
		var blondel := 2.0 * riser + tread
		if blondel < BLONDEL_MIN or blondel > BLONDEL_MAX:
			continue
		var score := absf(blondel - 0.63) + absf(riser - 0.17) * 0.5
		if score < best_score:
			best_score = score
			best = {
				"ok": true,
				"step_count": steps,
				"riser": riser,
				"tread": tread,
				"flight_run": float(steps) * tread,
				"blondel": blondel,
				"width": stair_width,
			}
	return best


## Solves a multi-story building layout using CNF SAT + geometric, room-graph, and stair verification.
static func solve_building(config: Dictionary) -> Dictionary:
	var style: String = str(config.get("style", "shophouse"))
	var size: Vector2 = config.get("size", Vector2(8.4, 14.0))
	var stories: int = maxi(1, int(config.get("stories", 1)))
	var story_height: float = float(config.get("story_height", 3.20))
	var entrance_w: float = float(config.get("entrance_width", 2.2))
	var passage_w: float = float(config.get("passage_width", 1.8))
	var include_stairs: bool = bool(config.get("include_stairs", stories > 1))
	var seed_val: int = int(config.get("seed", 1))
	var locked_entrance: String = str(config.get("locked_entrance", ""))
	var locked_stair: String = str(config.get("locked_stair", ""))

	var usable := Rect2(-size * 0.5, size).grow(-WALL)
	if usable.size.x < 3.2 or usable.size.y < 6.0:
		return {"ok": false, "reason": "Building footprint too small for usable interior.", "diagnostics": {"status": "UNSAT"}}

	var half_x := usable.size.x * 0.5
	var ent_margin := entrance_w * 0.5 + 0.25
	var ent_candidates: Array[Dictionary] = []
	for slot in [
		{"id": "center", "x": 0.0},
		{"id": "left", "x": clampf(-usable.size.x * 0.25, -half_x + ent_margin, half_x - ent_margin)},
		{"id": "right", "x": clampf(usable.size.x * 0.25, -half_x + ent_margin, half_x - ent_margin)},
	]:
		if absf(slot.x) + entrance_w * 0.5 < half_x - 0.05:
			if not ent_candidates.any(func(e: Dictionary) -> bool: return absf(e.x - slot.x) < 0.2):
				ent_candidates.append(slot)

	var part_candidates: Array[Dictionary] = []
	var ratios := [0.14, 0.05, -0.08] if include_stairs else [-0.08, 0.05, -0.18]
	for p_ratio in ratios:
		var pz := clampf(size.y * p_ratio, usable.position.y + 3.2, usable.end.y - 3.2)
		if absf(pz) + PARTITION * 0.5 < usable.size.y * 0.5 - 2.5:
			part_candidates.append({"id": "p_%d" % part_candidates.size(), "z": pz})
	if part_candidates.is_empty():
		part_candidates.append({"id": "p_0", "z": 0.0})

	var pass_margin := passage_w * 0.5 + 0.2
	var pass_candidates: Array[Dictionary] = []
	for slot in [
		{"id": "center", "x": 0.0},
		{"id": "left", "x": clampf(-usable.size.x * 0.22, -half_x + pass_margin, half_x - pass_margin)},
		{"id": "right", "x": clampf(usable.size.x * 0.22, -half_x + pass_margin, half_x - pass_margin)},
	]:
		if absf(slot.x) + passage_w * 0.5 < half_x - 0.05:
			if not pass_candidates.any(func(p: Dictionary) -> bool: return absf(p.x - slot.x) < 0.2):
				pass_candidates.append(slot)

	var stair_w := clampf(usable.size.x * 0.24, MIN_STAIR_WIDTH + 0.15, 2.0)
	var stair_candidates: Array[Dictionary] = []
	if include_stairs:
		var metrics := compute_stair_metrics(story_height, usable.size.y - 1.5, stair_w)
		if not metrics.ok:
			return {
				"ok": false,
				"reason": "Cannot fit ergonomic stairs (Blondel + headroom) in building depth %.2fm." % usable.size.y,
				"diagnostics": {"status": "UNSAT"},
			}
		var total_stair_d := float(metrics.flight_run) + 2.0 * MIN_LANDING
		var stair_z_start := usable.position.y + 0.15
		if stair_z_start + total_stair_d > usable.end.y - 1.2:
			return {
				"ok": false,
				"reason": "Stair length %.2fm exceeds usable depth %.2fm." % [total_stair_d, usable.size.y],
				"diagnostics": {"status": "UNSAT"},
			}
		var left_x := usable.position.x + 0.12
		var right_x := usable.end.x - stair_w - 0.12
		var center_x := -stair_w * 0.5
		for s_cand in [
			{"id": "back_left", "x": left_x, "z": stair_z_start, "w": stair_w, "d": total_stair_d, "dir": Vector2(0, -1), "metrics": metrics},
			{"id": "back_right", "x": right_x, "z": stair_z_start, "w": stair_w, "d": total_stair_d, "dir": Vector2(0, -1), "metrics": metrics},
			{"id": "back_center", "x": center_x, "z": stair_z_start, "w": stair_w, "d": total_stair_d, "dir": Vector2(0, -1), "metrics": metrics},
		]:
			if s_cand.x >= usable.position.x and s_cand.x + s_cand.w <= usable.end.x:
				stair_candidates.append(s_cand)

	var clauses: Array = []
	var var_meta: Array = [null]
	var ent_vars: Array[int] = []
	var part_vars: Array[int] = []
	var pass_vars: Array[int] = []
	var stair_vars: Array[int] = []

	for e in ent_candidates:
		var v := var_meta.size()
		var_meta.append({"kind": "entrance", "val": e})
		ent_vars.append(v)
		if not locked_entrance.is_empty() and e.id != locked_entrance:
			clauses.append([-v])
	add_exactly_one(clauses, ent_vars)

	for p in part_candidates:
		var v := var_meta.size()
		var_meta.append({"kind": "partition", "val": p})
		part_vars.append(v)
	add_exactly_one(clauses, part_vars)

	for ps in pass_candidates:
		var v := var_meta.size()
		var_meta.append({"kind": "passage", "val": ps})
		pass_vars.append(v)
	add_exactly_one(clauses, pass_vars)

	if include_stairs:
		for st in stair_candidates:
			var v := var_meta.size()
			var_meta.append({"kind": "stair", "val": st})
			stair_vars.append(v)
			if not locked_stair.is_empty() and st.id != locked_stair:
				clauses.append([-v])
		add_exactly_one(clauses, stair_vars)

		for si in stair_candidates.size():
			var st: Dictionary = stair_candidates[si]
			var s_rect := Rect2(st.x, st.z, st.w, st.d).grow(0.15)
			for ei in ent_candidates.size():
				var e: Dictionary = ent_candidates[ei]
				var e_rect := Rect2(e.x - entrance_w * 0.5, usable.end.y - 1.5, entrance_w, 1.5)
				if s_rect.intersects(e_rect):
					clauses.append([-stair_vars[si], -ent_vars[ei]])
			for psi in pass_candidates.size():
				var ps: Dictionary = pass_candidates[psi]
				var ps_rect := Rect2(ps.x - passage_w * 0.5, usable.position.y, passage_w, usable.size.y)
				for pi in part_candidates.size():
					var pt: Dictionary = part_candidates[pi]
					var stair_crosses_partition: bool = st.z < pt.z + PARTITION * 0.5 and st.z + st.d > pt.z - PARTITION * 0.5
					if stair_crosses_partition and ps_rect.intersects(Rect2(st.x, st.z, st.w, st.d).grow(0.1)):
						clauses.append([-stair_vars[si], -pass_vars[psi], -part_vars[pi]])
					var pass_box := Rect2(ps.x - passage_w * 0.5 - 0.1, pt.z - PARTITION * 0.5 - 0.8, passage_w + 0.2, PARTITION + 1.6)
					if s_rect.intersects(pass_box):
						clauses.append([-stair_vars[si], -pass_vars[psi], -part_vars[pi]])

	var rng := RandomNumberGenerator.new()
	rng.seed = hash(seed_val)
	var order: Array[int] = []
	for group in [stair_vars, ent_vars, part_vars, pass_vars]:
		var shuffled: Array = group.duplicate()
		for i in range(shuffled.size() - 1, 0, -1):
			var j := rng.randi_range(0, i)
			var tmp: int = shuffled[i]
			shuffled[i] = shuffled[j]
			shuffled[j] = tmp
		order.append_array(shuffled)

	var sat_res := solve_cnf(clauses, var_meta.size() - 1, order)
	var diag: Dictionary = sat_res.stats.duplicate()
	diag["variables"] = var_meta.size() - 1
	diag["clauses"] = clauses.size()
	diag["status"] = "SAT" if sat_res.sat else "UNSAT"

	if not sat_res.sat:
		return {
			"ok": false,
			"reason": "SAT constraints unsat: no valid non-overlapping entrance/passage/stair placement.",
			"diagnostics": diag,
		}

	var assign: PackedInt32Array = sat_res.assignment
	var chosen_ent: Dictionary
	var chosen_part: Dictionary
	var chosen_pass: Dictionary
	var chosen_stair: Dictionary = {}
	for v in range(1, var_meta.size()):
		if assign[v] == 1:
			var meta: Dictionary = var_meta[v]
			match meta.kind:
				"entrance": chosen_ent = meta.val
				"partition": chosen_part = meta.val
				"passage": chosen_pass = meta.val
				"stair": chosen_stair = meta.val

	var stairs_out: Array[Dictionary] = []
	var stair_rect := Rect2()
	if include_stairs and not chosen_stair.is_empty():
		var m: Dictionary = chosen_stair.metrics
		stair_rect = Rect2(chosen_stair.x, chosen_stair.z, chosen_stair.w, chosen_stair.d)
		var top_landing := Rect2(stair_rect.position.x, stair_rect.position.y, stair_rect.size.x, MIN_LANDING)
		var bottom_landing := Rect2(stair_rect.position.x, stair_rect.end.y - MIN_LANDING, stair_rect.size.x, MIN_LANDING)
		var flight_start_z := bottom_landing.position.y
		var slab_underside := story_height - SLAB_THICKNESS
		var open_start_z := stair_rect.position.y
		var open_end_z := top_landing.end.y
		for step_i in int(m.step_count):
			var step_top_y := float(step_i + 1) * float(m.riser)
			var step_front_z := flight_start_z - float(step_i) * float(m.tread)
			if step_top_y + MIN_HEADROOM > slab_underside:
				open_end_z = maxf(open_end_z, step_front_z + 0.05)
		open_end_z = minf(open_end_z, bottom_landing.position.y)
		var opening_rect := Rect2(stair_rect.position.x, open_start_z, stair_rect.size.x, open_end_z - open_start_z)

		for f in range(stories - 1):
			stairs_out.append({
				"from_floor": f,
				"to_floor": f + 1,
				"rect": stair_rect,
				"direction": Vector2(0, -1),
				"width": chosen_stair.w,
				"bottom_landing": bottom_landing,
				"top_landing": top_landing,
				"opening": opening_rect,
				"step_count": int(m.step_count),
				"riser": float(m.riser),
				"tread": float(m.tread),
				"blondel": float(m.blondel),
			})

	# Generate rich multi-room per-floor layouts, doorways, windows, balconies, and safe fixtures
	var front_label: String = str(config.get("front_label", "Lobby"))
	var back_label: String = str(config.get("back_label", "Back room"))
	var arch := _build_archetype_program(
		style, usable, stories, story_height, chosen_ent.x, entrance_w,
		chosen_part.z, chosen_pass.x, passage_w, stair_rect, stairs_out,
		front_label, back_label, float(config.get("balcony_depth", 0.0))
	)

	return {
		"ok": true,
		"diagnostics": diag,
		"plan_data": {
			"style": style,
			"size": size,
			"stories": stories,
			"story_height": story_height,
			"entrance_x": chosen_ent.x,
			"entrance_width": entrance_w,
			"partition_z": chosen_part.z,
			"passage_x": chosen_pass.x,
			"passage_width": passage_w,
			"stairs": stairs_out,
			"floor_rooms": arch.floor_rooms,
			"interior_walls": arch.interior_walls,
			"exterior_windows": arch.exterior_windows,
			"balconies": arch.balconies,
			"fixtures": arch.fixtures,
		},
	}


static func _build_archetype_program(
	style: String, usable: Rect2, stories: int, story_h: float,
	ent_x: float, ent_w: float, part_z: float, pass_x: float, pass_w: float,
	stair_rect: Rect2, stairs_out: Array[Dictionary],
	front_label: String, back_label: String, balcony_depth: float
) -> Dictionary:
	var floor_rooms: Array = []
	var interior_walls: Array = []
	var exterior_windows: Array[Dictionary] = []
	var balconies: Array[Dictionary] = []
	var fixtures: Array[Dictionary] = []

	var door_w := 1.28
	var stair_clear := stair_rect.grow(0.18) if stair_rect.size.x > 0.1 else Rect2()
	var ent_clear := Rect2(ent_x - ent_w * 0.5 - 0.15, usable.end.y - 1.3, ent_w + 0.3, 1.3)
	var pass_clear := Rect2(pass_x - pass_w * 0.5 - 0.15, part_z - 0.9, pass_w + 0.3, 1.8)
	var all_doors: Array[Rect2] = [ent_clear, pass_clear]

	for f in stories:
		var y0 := float(f) * story_h
		var rooms_f: Array[Dictionary] = []
		var walls_f: Array[Dictionary] = []

		# Use double-loaded corridor / multi-room program for wide studio buildings (office, hotel, apartment, and upper civic floors)
		var is_wide_studio := usable.size.x >= 11.5 and (style in ["office", "hotel", "apartment"] or (style == "civic" and f > 0))
		if is_wide_studio:
			var corr_h := 2.2
			var corr_z0 := clampf(part_z - corr_h * 0.5, usable.position.y + 3.4, usable.end.y - 3.4 - corr_h)
			var corr_rect := Rect2(usable.position.x, corr_z0, usable.size.x, corr_h)
			rooms_f.append({
				"id": "L%d:corridor" % f,
				"label": "Lobby Spine" if f == 0 else "Corridor",
				"role": "corridor",
				"rect": corr_rect,
				"floor": f,
			})

			# North (back, -Z) and South (front, +Z) wings
			var back_d := corr_z0 - PARTITION * 0.5 - usable.position.y
			var front_z0 := corr_z0 + corr_h + PARTITION * 0.5
			var front_d := usable.end.y - front_z0

			# Split each wing into 2-4 rooms along X, keeping stair_rect clear
			for is_front in [true, false]:
				var wz := front_z0 if is_front else usable.position.y
				var wd := front_d if is_front else back_d
				var wall_z := corr_z0 + corr_h if is_front else corr_z0 - PARTITION
				var split_count := 2 if (f == 0 and is_front) else (3 if usable.size.x >= 16.0 else 2)
				var x_edges: Array[float] = [usable.position.x]
				for k in range(1, split_count):
					var x_cand := lerpf(usable.position.x, usable.end.x, float(k) / float(split_count))
					# Nudge split edge away from stair core X span so stair stays in one room/bay
					if stair_rect.size.x > 0.1 and not is_front and x_cand > stair_rect.position.x - 0.3 and x_cand < stair_rect.end.x + 0.3:
						x_cand = stair_rect.end.x + 0.25 if stair_rect.position.x < 0.0 else stair_rect.position.x - 0.25
					# Nudge ground-floor front split edge away from entrance X span so divider wall never bisects doorway
					if f == 0 and is_front and absf(x_cand - ent_x) < ent_w * 0.5 + 0.35:
						x_cand = ent_x + ent_w * 0.5 + 0.45 if ent_x <= 0.0 else ent_x - ent_w * 0.5 - 0.45
					x_cand = clampf(x_cand, usable.position.x + 2.6, usable.end.x - 2.6)
					if x_cand - x_edges.back() >= 2.4:
						x_edges.append(x_cand)
				x_edges.append(usable.end.x)

				for ri in range(x_edges.size() - 1):
					var rx := x_edges[ri]
					var rw := x_edges[ri + 1] - rx
					var r_rect := Rect2(rx, wz, rw, wd)
					var role_info := _room_role_and_label(style, f, is_front, ri)
					var r_id := "L%d:%s_%d" % [f, "F" if is_front else "B", ri]
					rooms_f.append({
						"id": r_id,
						"label": role_info.label,
						"role": role_info.role,
						"rect": r_rect,
						"floor": f,
					})

					# Horizontal wall between this room and corridor with a centered doorway
					var door_at := rx + rw * 0.5
					if stair_rect.size.x > 0.1 and r_rect.intersects(stair_rect):
						# Put door away from stair flight
						door_at = stair_rect.end.x + 0.85 if stair_rect.end.x + 1.5 < rx + rw else rx + 0.85
					door_at = clampf(door_at, rx + door_w * 0.5 + 0.2, rx + rw - door_w * 0.5 - 0.2)
					var door_rect := Rect2(door_at - door_w * 0.5, wall_z - 0.85, door_w, PARTITION + 1.7)
					all_doors.append(door_rect)
					walls_f.append({
						"axis": "x",
						"line": wall_z + PARTITION * 0.5,
						"start": rx,
						"end": rx + rw,
						"openings": [{"at": door_at, "width": door_w, "kind": "door"}],
					})

					# Vertical divider wall between adjacent rooms in the same wing
					if ri > 0:
						var div_rect := Rect2(rx - PARTITION * 0.5, wz, PARTITION, wd)
						if not stair_clear.intersects(div_rect):
							walls_f.append({
								"axis": "z",
								"line": rx,
								"start": wz,
								"end": wz + wd,
								"openings": [],
							})

					# Upper-floor balconies on apartment/hotel front rooms
					if f > 0 and is_front and balcony_depth > 0.2:
						balconies.append({
							"floor": f,
							"rect": Rect2(rx + 0.4, usable.end.y + WALL, maxf(1.8, rw - 0.8), balcony_depth),
							"railing_height": 1.0,
						})

					# Room-appropriate fixtures (safe from doors, stairs, corridors)
					var room_fix := _fixtures_for_room(role_info.role, r_rect, y0)
					for fx in room_fix:
						var fbox := Rect2(Vector2(fx.center.x, fx.center.z) - Vector2(fx.size.x, fx.size.z) * 0.5, Vector2(fx.size.x, fx.size.z))
						if _is_fixture_safe(fbox, r_rect, stair_clear, all_doors, corr_rect):
							fixtures.append(fx)
		else:
			# Shophouse / narrow / compact 2-zone layout per floor
			var front_edge := part_z + PARTITION * 0.5
			var back_edge := part_z - PARTITION * 0.5
			var f_rect := Rect2(usable.position.x, front_edge, usable.size.x, usable.end.y - front_edge)
			var b_rect := Rect2(usable.position.x, usable.position.y, usable.size.x, back_edge - usable.position.y)
			var f_lbl := front_label if f == 0 else ("Upper Hall" if style.begins_with("shophouse") else "Upper Office")
			var b_lbl := back_label if f == 0 else ("Bedroom" if style.begins_with("shophouse") else "Study & Stair")
			var f_role := "retail" if (f == 0 and style.begins_with("shophouse")) else ("lobby" if f == 0 else "living")
			var b_role := "service" if f == 0 else "bedroom"
			rooms_f.append({"id": "L%d:front" % f, "label": f_lbl, "role": f_role, "rect": f_rect, "floor": f})
			rooms_f.append({"id": "L%d:back" % f, "label": b_lbl, "role": b_role, "rect": b_rect, "floor": f})

			var open_list: Array[Dictionary] = [{"at": pass_x, "width": pass_w, "kind": "door"}]
			walls_f.append({
				"axis": "x",
				"line": part_z,
				"start": usable.position.x,
				"end": usable.end.x,
				"openings": open_list,
			})
			for fx in _fixtures_for_room(f_role, f_rect, y0) + _fixtures_for_room(b_role, b_rect, y0):
				var fbox := Rect2(Vector2(fx.center.x, fx.center.z) - Vector2(fx.size.x, fx.size.z) * 0.5, Vector2(fx.size.x, fx.size.z))
				var target_r := f_rect if f_rect.encloses(fbox) else b_rect
				if _is_fixture_safe(fbox, target_r, stair_clear, all_doors, Rect2()):
					fixtures.append(fx)

		floor_rooms.append(rooms_f)
		interior_walls.append(walls_f)

		# Floorplan-coupled exterior windows along front (+Z) and back (-Z) facades
		_place_facade_windows(
			exterior_windows, f, y0, story_h, usable, rooms_f, walls_f,
			ent_x, ent_w, stair_rect
		)

	return {
		"floor_rooms": floor_rooms,
		"interior_walls": interior_walls,
		"exterior_windows": exterior_windows,
		"balconies": balconies,
		"fixtures": fixtures,
	}


static func _room_role_and_label(style: String, floor_idx: int, is_front: bool, idx: int) -> Dictionary:
	match style:
		"office":
			if floor_idx == 0 and is_front:
				return {"role": "lobby", "label": "Reception" if idx == 0 else "Waiting Lounge"}
			if not is_front and idx == 0:
				return {"role": "washroom", "label": "Restrooms"}
			if is_front and idx == 1:
				return {"role": "meeting", "label": "Meeting Room"}
			return {"role": "office", "label": "Open Office %d" % (idx + 1)}
		"hotel":
			if floor_idx == 0 and is_front:
				return {"role": "lobby", "label": "Hotel Desk" if idx == 0 else "Lounge"}
			if floor_idx == 0 and not is_front:
				return {"role": "service", "label": "Back of House"}
			var kinds := ["King Suite", "Twin Room", "Deluxe Room"]
			return {"role": "guest", "label": kinds[idx % kinds.size()]}
		"apartment":
			if floor_idx == 0 and is_front:
				return {"role": "lobby", "label": "Mail & Lobby" if idx == 0 else "Shop Unit"}
			return {"role": "unit", "label": "Unit %d%s" % [floor_idx + 1, ["A", "B", "C"][idx % 3]]}
		_:
			if floor_idx == 0 and is_front:
				return {"role": "lobby", "label": "Public Hall %d" % (idx + 1)}
			return {"role": "office", "label": "Civic Room %d" % (idx + 1)}


static func _fixtures_for_room(role: String, rect: Rect2, y0: float) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var c := rect.get_center()
	match role:
		"lobby", "retail":
			out.append({"center": Vector3(c.x, y0 + 0.50, c.y), "size": Vector3(minf(2.4, rect.size.x * 0.45), 1.0, 0.78), "color": Color("#947457")})
		"office":
			out.append({"center": Vector3(c.x - rect.size.x * 0.18, y0 + 0.38, c.y), "size": Vector3(1.4, 0.76, 0.75), "color": Color("#d8cbb5")})
			out.append({"center": Vector3(c.x + rect.size.x * 0.18, y0 + 0.38, c.y), "size": Vector3(1.4, 0.76, 0.75), "color": Color("#d8cbb5")})
		"meeting":
			out.append({"center": Vector3(c.x, y0 + 0.38, c.y), "size": Vector3(minf(2.6, rect.size.x * 0.5), 0.76, minf(1.3, rect.size.y * 0.4)), "color": Color("#8b6c50")})
		"guest", "unit", "bedroom":
			out.append({"center": Vector3(c.x, y0 + 0.28, c.y - rect.size.y * 0.15), "size": Vector3(1.65, 0.56, 2.0), "color": Color("#e4ded0")})
		"living":
			out.append({"center": Vector3(c.x, y0 + 0.36, c.y), "size": Vector3(1.5, 0.72, 0.9), "color": Color("#a88b68")})
		"washroom":
			out.append({"center": Vector3(rect.position.x + 0.7, y0 + 0.45, rect.position.y + 0.5), "size": Vector3(0.9, 0.9, 0.55), "color": Color("#dce4df")})
		"service":
			out.append({"center": Vector3(c.x, y0 + 0.72, rect.position.y + 0.8), "size": Vector3(minf(1.8, rect.size.x * 0.4), 1.44, 0.8), "color": Color("#6d7b74")})
	return out


static func _is_fixture_safe(fbox: Rect2, room_rect: Rect2, stair_clear: Rect2, doors: Array[Rect2], corr: Rect2) -> bool:
	if not room_rect.grow(-0.22).encloses(fbox):
		return false
	if stair_clear.size.x > 0.1 and stair_clear.intersects(fbox):
		return false
	if corr.size.x > 0.1 and corr.intersects(fbox):
		return false
	for d in doors:
		if d.intersects(fbox):
			return false
	return true


static func _place_facade_windows(
	out_windows: Array[Dictionary], floor_idx: int, y0: float, story_h: float,
	usable: Rect2, rooms_f: Array[Dictionary], walls_f: Array[Dictionary],
	ent_x: float, ent_w: float, stair_rect: Rect2
) -> void:
	var pier_margin := 0.35
	var corner_margin := 0.50
	var ent_margin := 0.45
	for is_front in [true, false]:
		var facade_z := usable.end.y + WALL * 0.5 if is_front else usable.position.y - WALL * 0.5
		var edge_y := usable.end.y if is_front else usable.position.y
		var blocked: Array[Vector2] = [
			Vector2(usable.position.x - 0.5, usable.position.x + corner_margin),
			Vector2(usable.end.x - corner_margin, usable.end.x + 0.5),
		]
		if floor_idx == 0 and is_front:
			blocked.append(Vector2(ent_x - ent_w * 0.5 - ent_margin, ent_x + ent_w * 0.5 + ent_margin))
		if stair_rect.size.x > 0.1:
			var touches_stair := absf(stair_rect.end.y - edge_y) < 0.6 if is_front else absf(stair_rect.position.y - edge_y) < 0.6
			if touches_stair:
				blocked.append(Vector2(stair_rect.position.x - pier_margin, stair_rect.end.x + pier_margin))
		for w in walls_f:
			if w.axis == "z":
				var touches_face := absf(float(w.end) - edge_y) < 0.35 if is_front else absf(float(w.start) - edge_y) < 0.35
				if touches_face:
					var line_x := float(w.line)
					blocked.append(Vector2(line_x - PARTITION * 0.5 - pier_margin, line_x + PARTITION * 0.5 + pier_margin))

		for room in rooms_f:
			var rr: Rect2 = room.rect
			var touches_room := absf(rr.end.y - edge_y) < 0.05 if is_front else absf(rr.position.y - edge_y) < 0.05
			if not touches_room or room.get("role", "") == "corridor":
				continue
			var clear_spans := _subtract_intervals(rr.position.x, rr.end.x, blocked)
			var role: String = str(room.get("role", "room"))
			if role in ["washroom", "bath", "restroom"]:
				for span in clear_spans:
					var sw := span.y - span.x
					if sw >= 1.05:
						out_windows.append({
							"floor": floor_idx, "axis": "x", "line": facade_z,
							"at": (span.x + span.y) * 0.5, "width": minf(0.75, sw * 0.5),
							"bottom": y0 + 1.55, "top": y0 + minf(story_h - 0.35, 2.20),
						})
						break
			else:
				var win_bottom := y0 + 0.95
				var win_top := y0 + minf(story_h - 0.55, 2.45)
				for span in clear_spans:
					var sw := span.y - span.x
					if sw < 1.65:
						continue
					var count := maxi(1, int(floor(sw / 3.4)))
					var win_w := minf(1.35, (sw - 0.30) / float(count))
					for wi in count:
						var wx := lerpf(span.x, span.y, (float(wi) + 0.5) / float(count))
						out_windows.append({
							"floor": floor_idx, "axis": "x", "line": facade_z,
							"at": wx, "width": win_w, "bottom": win_bottom, "top": win_top,
						})


static func _subtract_intervals(start_x: float, end_x: float, blocks: Array[Vector2]) -> Array[Vector2]:
	var spans: Array[Vector2] = [Vector2(start_x, end_x)]
	for b in blocks:
		var next_spans: Array[Vector2] = []
		for s in spans:
			if b.y <= s.x or b.x >= s.y:
				next_spans.append(s)
			else:
				if b.x > s.x + 0.01:
					next_spans.append(Vector2(s.x, b.x))
				if b.y < s.y - 0.01:
					next_spans.append(Vector2(b.y, s.y))
		spans = next_spans
	return spans
