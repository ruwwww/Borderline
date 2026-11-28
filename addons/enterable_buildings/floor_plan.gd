extends RefCounted
## Multi-story floor plan in local X/Z metres. The entrance faces local +Z.

const LayoutSolver = preload("layout_solver.gd")

const WALL := 0.22
const HEIGHT := 3.20
const DOOR_HEIGHT := 2.45
const PARTITION := 0.16
const SLAB_THICKNESS := 0.18
const MIN_HEADROOM := 2.05
const MIN_STAIR_WIDTH := 1.10
const MIN_LANDING_DEPTH := 1.10

var style := "custom"
var label := ""
var size := Vector2(12, 10)
var stories := 1
var story_height := HEIGHT
var entrance_x := 0.0
var entrance_width := 2.4
var partition_z := -1.0
var passage_x := 0.0
var passage_width := 2.0
var front_label := "Lobby"
var back_label := "Back room"
var veranda_depth := 0.0
var balcony_depth := 0.0
var balcony_access := "sliding_door"
var roof_style := "flat"
var fixtures: Array[Dictionary] = []
var stairs: Array[Dictionary] = []
var floor_rooms: Array = []
var interior_walls: Array = []
var floor_doors: Array = []
var exterior_windows: Array[Dictionary] = []
var light_circuits: Array[Dictionary] = []
var balconies: Array[Dictionary] = []
var solver_diagnostics: Dictionary = {}


func bounds() -> Rect2:
	return Rect2(-size * 0.5, size)


func total_height() -> float:
	return float(maxi(1, stories)) * story_height


func floor_elevation(floor_index: int) -> float:
	return float(floor_index) * story_height


func floor_for_height(local_y: float) -> int:
	if stories <= 1:
		return 0
	return clampi(int(floor(maxf(0.0, local_y + 0.1) / story_height)), 0, stories - 1)


func valid() -> bool:
	var usable := bounds().grow(-WALL)
	if not (stories >= 1 and story_height >= 2.6 and usable.size.x > 0.0 and entrance_width > 0.0 and passage_width > 0.0
		and absf(entrance_x) + entrance_width * 0.5 < usable.size.x * 0.5
		and absf(passage_x) + passage_width * 0.5 < usable.size.x * 0.5
		and absf(partition_z) + PARTITION * 0.5 < usable.size.y * 0.5):
		return false
	var entry_clearance := entrance_rect().grow_individual(0, 0.95, 0, 0)
	var passage_clearance := passage_rect().grow_individual(0, 0.95, 0, 0.95)
	var spaces := rooms()
	for fixture in fixtures:
		var dimensions: Vector3 = fixture.size
		var center: Vector3 = fixture.center
		var box := fixture_footprint(fixture)
		if dimensions.x <= 0.0 or dimensions.y <= 0.0 or dimensions.z <= 0.0:
			return false
		if center.y - dimensions.y * 0.5 < -0.001 or center.y + dimensions.y * 0.5 > total_height():
			return false
		if floor_rooms.is_empty() and center.y < story_height:
			if not spaces[0].rect.encloses(box) and not spaces[1].rect.encloses(box):
				return false
			if entry_clearance.intersects(box) or passage_clearance.intersects(box):
				return false
	if stories > 1 or not stairs.is_empty():
		var stair_check := validate_stairs()
		if not stair_check.ok:
			return false
	return true


## Validates stair footprint, Blondel ergonomics, headroom clearance, landing connectivity, and multi-floor alignment.
func validate_stairs() -> Dictionary:
	var errors: Array[String] = []
	var usable := bounds().grow(-WALL)
	var min_headroom_seen := 999.0
	var blondel_seen := 0.0

	if stories > 1 and stairs.size() < stories - 1:
		errors.append("Missing stair flights for %d stories." % stories)
		return {"ok": false, "errors": errors, "min_headroom": 0.0, "blondel": 0.0}

	var first_rect := Rect2()
	for idx in stairs.size():
		var s: Dictionary = stairs[idx]
		var s_rect: Rect2 = s.rect
		var bottom_l: Rect2 = s.bottom_landing
		var top_l: Rect2 = s.top_landing
		var opening: Rect2 = s.opening
		var steps: int = int(s.step_count)
		var riser: float = float(s.riser)
		var tread: float = float(s.tread)
		var from_f: int = int(s.from_floor)
		var to_f: int = int(s.to_floor)

		# 1. Footprint & enclosure (with 2mm float tolerance for Rect2.encloses)
		if not usable.grow(0.002).encloses(s_rect):
			errors.append("Stair %d footprint outside usable interior." % idx)
		if s_rect.size.x < MIN_STAIR_WIDTH - 0.001 or s_rect.size.y < MIN_LANDING_DEPTH * 2.0 + float(steps) * tread - 0.01:
			errors.append("Stair %d footprint too small for landings + run." % idx)
		if not s_rect.grow(0.002).encloses(bottom_l) or not s_rect.grow(0.002).encloses(top_l):
			errors.append("Stair %d landings not enclosed by stair rect." % idx)
		if bottom_l.size.y < MIN_LANDING_DEPTH - 0.001 or top_l.size.y < MIN_LANDING_DEPTH - 0.001:
			errors.append("Stair %d landing depth below minimum %.2fm." % [idx, MIN_LANDING_DEPTH])

		# 2. Ergonomics (Blondel) & vertical rise match
		if absf(float(steps) * riser - story_height) > 0.01:
			errors.append("Stair %d total rise %.3f != story_height %.3f." % [idx, float(steps) * riser, story_height])
		var blondel := 2.0 * riser + tread
		blondel_seen = blondel
		if blondel < LayoutSolver.BLONDEL_MIN or blondel > LayoutSolver.BLONDEL_MAX:
			errors.append("Stair %d Blondel %.3f out of range." % [idx, blondel])

		# 3. Headroom clearance against upper floor slab
		var dir: Vector2 = s.get("direction", Vector2(0, -1))
		var slab_underside := story_height - SLAB_THICKNESS
		var flight_start_z := bottom_l.position.y if dir.y < 0.0 else bottom_l.end.y
		for step_i in steps:
			var step_top_y := float(step_i + 1) * riser
			var step_z := flight_start_z + dir.y * (float(step_i) + 0.5) * tread
			var step_pt := Vector2(s_rect.get_center().x, step_z)
			if not opening.has_point(step_pt):
				var headroom := slab_underside - step_top_y
				min_headroom_seen = minf(min_headroom_seen, headroom)
				if headroom < MIN_HEADROOM - 0.001:
					errors.append("Stair %d step %d headroom %.2fm < %.2fm." % [idx, step_i, headroom, MIN_HEADROOM])

		# 4. Landing connectivity
		var entry_clearance := entrance_rect().grow_individual(0, 0.95, 0, 0)
		if entry_clearance.intersects(bottom_l):
			errors.append("Stair %d bottom landing blocks main entrance clearance." % idx)
		for fixture in fixtures:
			var f_box := fixture_footprint(fixture)
			var fy: float = fixture.center.y
			if absf(fy - floor_elevation(from_f)) < story_height * 0.8 and bottom_l.intersects(f_box):
				errors.append("Stair %d bottom landing blocked by fixture." % idx)
		var upper_slabs := slab_rects_for_floor(to_f)
		var top_connected := upper_slabs.any(func(r: Rect2) -> bool:
			return r.grow(0.05).intersects(top_l)
		)
		if not top_connected:
			errors.append("Stair %d top landing has no connected upper floor slab." % idx)

		# 5. Multi-floor alignment
		if idx == 0:
			first_rect = s_rect
		else:
			if absf(s_rect.position.x - first_rect.position.x) > 0.01 or absf(s_rect.position.y - first_rect.position.y) > 0.01:
				errors.append("Stair %d misaligned with ground stair stack." % idx)

	return {
		"ok": errors.is_empty(),
		"errors": errors,
		"min_headroom": min_headroom_seen,
		"blondel": blondel_seen,
	}


## Validates that exterior windows sit cleanly inside single-room clear spans
## without intersecting partition wall T-junctions, corners, entrances, or stairs.
func validate_windows() -> Dictionary:
	var errors: Array[String] = []
	var usable := bounds().grow(-WALL)
	for wi in exterior_windows.size():
		var win: Dictionary = exterior_windows[wi]
		var f_idx := int(win.get("floor", 0))
		var wx := float(win.get("at", 0.0))
		var ww := float(win.get("width", 0.0))
		var wz := float(win.get("line", 0.0))
		var wb := float(win.get("bottom", 0.0))
		var wt := float(win.get("top", 0.0))
		if ww <= 0.0 or wt <= wb:
			errors.append("Window %d has invalid dimensions." % wi)
			continue
		var w0 := wx - ww * 0.5
		var w1 := wx + ww * 0.5
		if w0 < usable.position.x + 0.40 or w1 > usable.end.x - 0.40:
			errors.append("Window %d too close to building corner." % wi)
		var is_front := wz > 0.0
		var edge_y := usable.end.y if is_front else usable.position.y
		if f_idx == 0 and is_front:
			if w1 > entrance_x - entrance_width * 0.5 - 0.35 and w0 < entrance_x + entrance_width * 0.5 + 0.35:
				errors.append("Window %d overlaps ground entrance clearance." % wi)
		if f_idx < interior_walls.size():
			for wall in interior_walls[f_idx]:
				if wall.axis == "z":
					var touches := absf(float(wall.end) - edge_y) < 0.35 if is_front else absf(float(wall.start) - edge_y) < 0.35
					if touches:
						var lx := float(wall.line)
						if w1 > lx - PARTITION * 0.5 - 0.25 and w0 < lx + PARTITION * 0.5 + 0.25:
							errors.append("Window %d intersects partition wall pier at x=%.2f." % [wi, lx])
		for st in stairs:
			var sr: Rect2 = st.rect
			var touches_st := absf(sr.end.y - edge_y) < 0.6 if is_front else absf(sr.position.y - edge_y) < 0.6
			if touches_st and w1 > sr.position.x - 0.25 and w0 < sr.end.x + 0.25:
				errors.append("Window %d overlaps stair core." % wi)
		# Must belong strictly to one room on that floor
		var rooms_f := rooms_for_floor(f_idx)
		var enclosing := 0
		for r in rooms_f:
			var rr: Rect2 = r.rect
			var touches_r := absf(rr.end.y - edge_y) < 0.05 if is_front else absf(rr.position.y - edge_y) < 0.05
			if touches_r and w0 >= rr.position.x - 0.001 and w1 <= rr.end.x + 0.001:
				enclosing += 1
		if enclosing != 1:
			errors.append("Window %d does not belong to a single room span (count=%d)." % [wi, enclosing])
	return {"ok": errors.is_empty(), "errors": errors}


func entrance() -> Vector2:
	return entrance_rect().get_center()


func entrance_rect() -> Rect2:
	return Rect2(entrance_x - entrance_width * 0.5, bounds().end.y - WALL, entrance_width, WALL)


func passage_rect() -> Rect2:
	return Rect2(passage_x - passage_width * 0.5, partition_z - PARTITION * 0.5, passage_width, PARTITION)


func rooms() -> Array[Dictionary]:
	return rooms_for_floor(0)


func rooms_for_floor(floor_index: int) -> Array[Dictionary]:
	if floor_index >= 0 and floor_index < floor_rooms.size():
		var out: Array[Dictionary] = []
		for r in floor_rooms[floor_index]:
			out.append(r)
		return out
	var usable := bounds().grow(-WALL)
	var front_edge := partition_z + PARTITION * 0.5
	var back_edge := partition_z - PARTITION * 0.5
	return [
		{"id": "L%d:front" % floor_index, "label": front_label, "role": "lobby", "rect": Rect2(usable.position.x, front_edge, usable.size.x, usable.end.y - front_edge), "floor": floor_index},
		{"id": "L%d:back" % floor_index, "label": back_label, "role": "service", "rect": Rect2(usable.position.x, usable.position.y, usable.size.x, back_edge - usable.position.y), "floor": floor_index},
	]


func corridors_for_floor(floor_index: int) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for r in rooms_for_floor(floor_index):
		if r.get("role", "") == "corridor":
			out.append(r)
	return out


func doors_for_floor(floor_index: int) -> Array[Dictionary]:
	if floor_index >= 0 and floor_index < floor_doors.size():
		var cached: Array[Dictionary] = []
		for d in floor_doors[floor_index]:
			cached.append(d)
		return cached
	var out: Array[Dictionary] = []
	if floor_index == 0:
		out.append({
			"id": "L0:entry", "kind": "entry", "axis": "x",
			"at": entrance_x, "line": bounds().end.y - WALL * 0.5,
			"width": entrance_width, "height": DOOR_HEIGHT,
			"mechanic": "hinged", "default_open": true,
			"rect": entrance_rect(),
		})
	if floor_index >= 0 and floor_index < interior_walls.size():
		for w in interior_walls[floor_index]:
			for o in w.openings:
				var o_at := float(o.at)
				var o_w := float(o.width)
				var o_line := float(w.line)
				var o_kind := str(o.get("kind", "door"))
				var r := Rect2(o_at - o_w * 0.5, o_line - PARTITION * 0.5, o_w, PARTITION) if w.axis == "x" else Rect2(o_line - PARTITION * 0.5, o_at - o_w * 0.5, PARTITION, o_w)
				out.append({
					"id": "L%d:%s:%.2f" % [floor_index, w.axis, o_at],
					"kind": o_kind, "axis": w.axis,
					"at": o_at, "line": o_line,
					"width": o_w, "height": DOOR_HEIGHT,
					"mechanic": "hinged", "default_open": false,
					"rect": r,
				})
	else:
		out.append({
			"id": "L%d:passage" % floor_index, "kind": "door", "axis": "x",
			"at": passage_x, "line": partition_z,
			"width": passage_width, "height": DOOR_HEIGHT,
			"mechanic": "hinged", "default_open": false,
			"rect": passage_rect(),
		})
	return out


func perimeter() -> Array[Rect2]:
	var edge := bounds()
	var result: Array[Rect2] = [
		Rect2(edge.position, Vector2(size.x, WALL)),
		Rect2(edge.position.x, edge.position.y + WALL, WALL, size.y - 2.0 * WALL),
		Rect2(edge.end.x - WALL, edge.position.y + WALL, WALL, size.y - 2.0 * WALL),
	]
	result.append_array(_split_wall(edge.position.x, edge.end.x, entrance_rect()))
	return result


func upper_perimeter() -> Array[Rect2]:
	var edge := bounds()
	return [
		Rect2(edge.position, Vector2(size.x, WALL)),
		Rect2(edge.position.x, edge.end.y - WALL, size.x, WALL),
		Rect2(edge.position.x, edge.position.y + WALL, WALL, size.y - 2.0 * WALL),
		Rect2(edge.end.x - WALL, edge.position.y + WALL, WALL, size.y - 2.0 * WALL),
	]


func partition() -> Array[Rect2]:
	return walls_for_floor(0)


## Returns solid interior partition wall rectangles for `floor_index` (already split around doors & stairs).
func walls_for_floor(floor_index: int) -> Array[Rect2]:
	var segments: Array[Rect2] = []
	if floor_index >= 0 and floor_index < interior_walls.size():
		for w in interior_walls[floor_index]:
			var openings: Array = w.openings.duplicate()
			openings.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return float(a.at) < float(b.at))
			var cursor := float(w.start)
			for o in openings:
				var o_start := float(o.at) - float(o.width) * 0.5
				var o_end := float(o.at) + float(o.width) * 0.5
				if o_start > cursor + 0.02:
					segments.append(_wall_rect(w.axis, float(w.line), cursor, o_start))
				cursor = maxf(cursor, o_end)
			if float(w.end) > cursor + 0.02:
				segments.append(_wall_rect(w.axis, float(w.line), cursor, float(w.end)))
	else:
		var edge := bounds().grow(-WALL)
		segments = _split_wall(edge.position.x, edge.end.x, passage_rect())

	for s in stairs:
		var s_rect: Rect2 = s.rect
		var next_segments: Array[Rect2] = []
		for seg in segments:
			if seg.intersects(s_rect.grow(0.05)):
				next_segments.append_array(_subtract_rect(seg, s_rect.grow(0.05)))
			else:
				next_segments.append(seg)
		segments = next_segments
	return segments


func _wall_rect(axis: String, line: float, start_pos: float, end_pos: float) -> Rect2:
	if axis == "x":
		return Rect2(start_pos, line - PARTITION * 0.5, end_pos - start_pos, PARTITION)
	return Rect2(line - PARTITION * 0.5, start_pos, PARTITION, end_pos - start_pos)


func stair_openings_for_floor(floor_index: int) -> Array[Rect2]:
	var openings: Array[Rect2] = []
	for s in stairs:
		if int(s.to_floor) == floor_index:
			openings.append(s.opening)
	return openings


func slab_rects_for_floor(floor_index: int) -> Array[Rect2]:
	var rects: Array[Rect2] = [bounds().grow(-WALL)]
	if floor_index == 0:
		return rects
	for opening in stair_openings_for_floor(floor_index):
		var next_rects: Array[Rect2] = []
		for r in rects:
			next_rects.append_array(_subtract_rect(r, opening))
		rects = next_rects
	return rects


func add_fixture(center: Vector3, dimensions: Vector3, color: Color) -> void:
	fixtures.append({"center": center, "size": dimensions, "color": color})


static func fixture_footprint(fixture: Dictionary) -> Rect2:
	var center: Vector3 = fixture.center
	var fsize: Vector3 = fixture.size
	var extents := Vector2(fsize.x, fsize.z)
	return Rect2(Vector2(center.x, center.z) - extents * 0.5, extents)


static func create_office(overrides: Dictionary = {}) -> RefCounted:
	return from_solver(LayoutSolver.preset_config("office", overrides))


static func create_hotel(overrides: Dictionary = {}) -> RefCounted:
	return from_solver(LayoutSolver.preset_config("hotel", overrides))


static func create_apartment(overrides: Dictionary = {}) -> RefCounted:
	return from_solver(LayoutSolver.preset_config("apartment", overrides))


static func create_shophouse(overrides: Dictionary = {}) -> RefCounted:
	return from_solver(LayoutSolver.preset_config("shophouse", overrides))


static func create_civic(overrides: Dictionary = {}) -> RefCounted:
	return from_solver(LayoutSolver.preset_config("civic", overrides))


static func from_solver(config: Dictionary) -> RefCounted:
	var solved := LayoutSolver.solve_building(config)
	var plan := new()
	plan.style = str(config.get("style", "custom"))
	plan.label = str(config.get("label", "Building"))
	plan.front_label = str(config.get("front_label", "Lobby"))
	plan.back_label = str(config.get("back_label", "Back room"))
	plan.veranda_depth = float(config.get("veranda_depth", 0.0))
	plan.balcony_depth = float(config.get("balcony_depth", 0.0))
	plan.roof_style = str(config.get("roof_style", "flat"))
	plan.solver_diagnostics = solved.get("diagnostics", {})
	if not solved.get("ok", false):
		return plan
	var d: Dictionary = solved.plan_data
	plan.size = d.size
	plan.stories = d.stories
	plan.story_height = d.story_height
	plan.entrance_x = d.entrance_x
	plan.entrance_width = d.entrance_width
	plan.partition_z = d.partition_z
	plan.passage_x = d.passage_x
	plan.passage_width = d.passage_width
	plan.stairs = d.stairs
	plan.floor_rooms = d.get("floor_rooms", [])
	plan.interior_walls = d.get("interior_walls", [])
	plan.exterior_windows = d.get("exterior_windows", [])
	plan.balconies = d.get("balconies", [])
	for fx in d.get("fixtures", []):
		plan.fixtures.append(fx)
	return plan


## Loads a FloorPlan from a Blender Building Forge `*_plan.json` file.
static func from_plan_json(path: String) -> RefCounted:
	var plan := new()
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		push_error("FloorPlan.from_plan_json: failed to open %s" % path)
		return plan
	var parsed: Variant = JSON.parse_string(file.get_as_text())
	if not (parsed is Dictionary):
		push_error("FloorPlan.from_plan_json: invalid JSON in %s" % path)
		return plan
	var data: Dictionary = parsed
	plan.style = str(data.get("style", "custom"))
	plan.label = str(data.get("label", "Building"))
	plan.front_label = str(data.get("front_label", "Lobby"))
	plan.back_label = str(data.get("back_label", "Back room"))
	plan.size = _json_vec2(data.get("size", [12.0, 10.0]))
	plan.stories = maxi(1, int(data.get("stories", 1)))
	plan.story_height = float(data.get("story_height", HEIGHT))
	var ent: Dictionary = data.get("entrance", {}) if data.get("entrance") is Dictionary else {}
	plan.entrance_x = float(ent.get("x", data.get("entrance_x", 0.0)))
	plan.entrance_width = float(ent.get("width", data.get("entrance_width", 2.4)))
	plan.partition_z = float(data.get("partition_z", -1.0))
	var pas: Dictionary = data.get("passage", {}) if data.get("passage") is Dictionary else {}
	plan.passage_x = float(pas.get("x", data.get("passage_x", 0.0)))
	plan.passage_width = float(pas.get("width", data.get("passage_width", 2.0)))
	plan.veranda_depth = float(data.get("veranda_depth", 0.0))
	plan.balcony_depth = float(data.get("balcony_depth", 0.0))
	plan.balcony_access = str(data.get("balcony_access", "sliding_door"))
	plan.roof_style = str(data.get("roof_style", "flat"))

	if data.has("stairs") and data.stairs is Array:
		for s in data.stairs:
			if s is Dictionary:
				plan.stairs.append({
					"from_floor": int(s.get("from_floor", 0)),
					"to_floor": int(s.get("to_floor", 1)),
					"rect": _json_rect2(s.get("rect", [0, 0, 1.5, 4.0])),
					"direction": _json_vec2(s.get("direction", [0, -1])),
					"width": float(s.get("width", 1.5)),
					"bottom_landing": _json_rect2(s.get("bottom_landing", [0, 0, 1.5, 1.1])),
					"top_landing": _json_rect2(s.get("top_landing", [0, 0, 1.5, 1.1])),
					"opening": _json_rect2(s.get("opening", [0, 0, 1.5, 3.0])),
					"step_count": int(s.get("step_count", 18)),
					"riser": float(s.get("riser", 0.18)),
					"tread": float(s.get("tread", 0.28)),
					"blondel": float(s.get("blondel", 0.64)),
				})

	if data.has("floors") and data.floors is Array:
		for f_entry in data.floors:
			if not (f_entry is Dictionary):
				continue
			var f_idx := int(f_entry.get("floor", plan.floor_rooms.size()))
			var f_rooms: Array[Dictionary] = []
			for r in f_entry.get("rooms", []):
				if r is Dictionary:
					f_rooms.append({
						"id": str(r.get("id", "")),
						"label": str(r.get("label", "Room")),
						"role": str(r.get("role", "room")),
						"rect": _json_rect2(r.get("rect", [0, 0, 2, 2])),
						"floor": f_idx,
					})
			plan.floor_rooms.append(f_rooms)
			var f_walls: Array[Dictionary] = []
			for w in f_entry.get("interior_walls", f_entry.get("walls", [])):
				if w is Dictionary:
					f_walls.append(w)
			plan.interior_walls.append(f_walls)
			var f_doors: Array[Dictionary] = []
			for d_entry in f_entry.get("doors", []):
				if d_entry is Dictionary:
					f_doors.append({
						"id": str(d_entry.get("id", "")),
						"kind": str(d_entry.get("kind", "door")),
						"axis": str(d_entry.get("axis", "x")),
						"at": float(d_entry.get("at", 0.0)),
						"line": float(d_entry.get("line", 0.0)),
						"width": float(d_entry.get("width", 1.28)),
						"height": float(d_entry.get("height", DOOR_HEIGHT)),
						"mechanic": str(d_entry.get("mechanic", "hinged")),
						"room_id": str(d_entry.get("room_id", "")),
						"treatment": str(d_entry.get("treatment", "")),
						"default_open": bool(d_entry.get("default_open", str(d_entry.get("kind", "")) == "entry")),
						"rect": _json_rect2(d_entry.get("rect", [0, 0, 1.28, PARTITION])),
					})
			plan.floor_doors.append(f_doors)
	elif data.has("floor_rooms") and data.floor_rooms is Array:
		for f_idx in data.floor_rooms.size():
			var f_rooms: Array[Dictionary] = []
			for r in data.floor_rooms[f_idx]:
				if r is Dictionary:
					f_rooms.append({
						"id": str(r.get("id", "")),
						"label": str(r.get("label", "Room")),
						"role": str(r.get("role", "room")),
						"rect": _json_rect2(r.get("rect", [0, 0, 2, 2])),
						"floor": f_idx,
					})
			plan.floor_rooms.append(f_rooms)
		if data.has("interior_walls") and data.interior_walls is Array:
			plan.interior_walls = data.interior_walls

	for bal in data.get("balconies", []):
		if bal is Dictionary:
			plan.balconies.append({
				"floor": int(bal.get("floor", 1)),
				"rect": _json_rect2(bal.get("rect", [0, 0, 2, 1])),
				"railing_height": float(bal.get("railing_height", 1.0)),
			})
	for fx in data.get("fixtures", []):
		if fx is Dictionary:
			plan.fixtures.append({
				"center": _json_vec3(fx.get("center", [0, 0.5, 0])),
				"size": _json_vec3(fx.get("size", [1, 1, 1])),
				"color": Color(str(fx.get("color", "#a09078"))),
			})
	for window in data.get("windows", []):
		if window is Dictionary:
			plan.exterior_windows.append(window)
	for circuit in data.get("light_circuits", []):
		if not circuit is Dictionary:
			continue
		var item: Dictionary = circuit.duplicate()
		item.control = _json_vec3(circuit.control)
		item.control_normal = _json_vec3(circuit.get("control_normal", [0, 0, 0]))
		var emitters: Array[Vector3] = []
		for point in circuit.emitters:
			emitters.append(_json_vec3(point))
		item.emitters = emitters
		plan.light_circuits.append(item)
	return plan


static func _json_vec2(v: Variant) -> Vector2:
	if v is Array and v.size() >= 2:
		return Vector2(float(v[0]), float(v[1]))
	if v is Dictionary:
		return Vector2(float(v.get("x", 0.0)), float(v.get("y", v.get("z", 0.0))))
	return Vector2.ZERO


static func _json_vec3(v: Variant) -> Vector3:
	if v is Array and v.size() >= 3:
		return Vector3(float(v[0]), float(v[1]), float(v[2]))
	if v is Dictionary:
		return Vector3(float(v.get("x", 0.0)), float(v.get("y", 0.0)), float(v.get("z", 0.0)))
	return Vector3.ZERO


static func _json_rect2(v: Variant) -> Rect2:
	if v is Array and v.size() >= 4:
		return Rect2(float(v[0]), float(v[1]), float(v[2]), float(v[3]))
	if v is Dictionary:
		return Rect2(float(v.get("x", 0.0)), float(v.get("z", v.get("y", 0.0))), float(v.get("w", v.get("width", 0.0))), float(v.get("d", v.get("height", 0.0))))
	return Rect2()


func _split_wall(left: float, right: float, opening: Rect2) -> Array[Rect2]:
	return [
		Rect2(left, opening.position.y, opening.position.x - left, opening.size.y),
		Rect2(opening.end.x, opening.position.y, right - opening.end.x, opening.size.y),
	]


func _subtract_rect(base: Rect2, hole: Rect2) -> Array[Rect2]:
	var inter := base.intersection(hole)
	if inter.size.x <= 0.001 or inter.size.y <= 0.001:
		return [base]
	var out: Array[Rect2] = []
	if inter.position.y > base.position.y + 0.001:
		out.append(Rect2(base.position.x, base.position.y, base.size.x, inter.position.y - base.position.y))
	if inter.end.y < base.end.y - 0.001:
		out.append(Rect2(base.position.x, inter.end.y, base.size.x, base.end.y - inter.end.y))
	if inter.position.x > base.position.x + 0.001:
		out.append(Rect2(base.position.x, inter.position.y, inter.position.x - base.position.x, inter.size.y))
	if inter.end.x < base.end.x - 0.001:
		out.append(Rect2(inter.end.x, inter.position.y, base.end.x - inter.end.x, inter.size.y))
	return out
