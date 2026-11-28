extends RefCounted
## Deterministic binary min-heap keyed by `(time_delay: float, seq_id: int)`
## with strict total tie-breaking: `a.t < b.t or (a.t == b.t and a.seq < b.seq)`.

var _heap: Array[Dictionary] = []
var _next_seq: int = 0


func push(item: Variant, time_delay: float, seq_id: int = -1) -> int:
	var assigned_seq := seq_id
	if assigned_seq < 0:
		assigned_seq = _next_seq
		_next_seq += 1
	else:
		_next_seq = maxi(_next_seq, assigned_seq + 1)
	_heap.append({"t": time_delay, "seq": assigned_seq, "item": item})
	_sift_up(_heap.size() - 1)
	return assigned_seq


func pop() -> Variant:
	if _heap.is_empty():
		return null
	var top: Variant = _heap[0]["item"]
	_pop_root()
	return top


func pop_entry() -> Dictionary:
	if _heap.is_empty():
		return {}
	var top := _heap[0]
	_pop_root()
	return top


func peek() -> Variant:
	if _heap.is_empty():
		return null
	return _heap[0]["item"]


func peek_priority() -> float:
	if _heap.is_empty():
		return INF
	return float(_heap[0]["t"])


func is_empty() -> bool:
	return _heap.is_empty()


func size() -> int:
	return _heap.size()


func clear() -> void:
	_heap.clear()
	_next_seq = 0


func _pop_root() -> void:
	var last := _heap.size() - 1
	if last == 0:
		_heap.clear()
		return
	_heap[0] = _heap[last]
	_heap.resize(last)
	_sift_down(0)


func _sift_up(index: int) -> void:
	var idx := index
	while idx > 0:
		var parent := (idx - 1) >> 1
		if _less(_heap[idx], _heap[parent]):
			var tmp := _heap[idx]
			_heap[idx] = _heap[parent]
			_heap[parent] = tmp
			idx = parent
		else:
			break


func _sift_down(index: int) -> void:
	var idx := index
	var count := _heap.size()
	while true:
		var left := (idx << 1) + 1
		if left >= count:
			break
		var smallest := left
		var right := left + 1
		if right < count and _less(_heap[right], _heap[left]):
			smallest = right
		if _less(_heap[smallest], _heap[idx]):
			var tmp := _heap[idx]
			_heap[idx] = _heap[smallest]
			_heap[smallest] = tmp
			idx = smallest
		else:
			break


static func _less(a: Dictionary, b: Dictionary) -> bool:
	var at: float = a["t"]
	var bt: float = b["t"]
	if at < bt:
		return true
	if at > bt:
		return false
	return int(a["seq"]) < int(b["seq"])
