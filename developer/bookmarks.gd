extends RefCounted

var path := "user://developer_bookmarks.cfg"
var items: Dictionary = {}


func read() -> Error:
	items.clear()
	var config := ConfigFile.new()
	var result := config.load(path)
	if result == ERR_FILE_NOT_FOUND:
		return OK
	if result != OK:
		return result
	var entries: Variant = config.get_value("locations", "poses", {})
	if entries is not Dictionary:
		return ERR_INVALID_DATA
	for name in entries:
		var pose: Variant = entries[name]
		if name is String and not name.is_empty() and pose is Dictionary and _valid_pose(pose):
			items[name] = pose
	return OK


func store_location(label: String, pose: Dictionary) -> Error:
	if label.is_empty() or not _valid_pose(pose):
		return ERR_INVALID_DATA
	var updated := items.duplicate()
	updated[label] = pose
	var config := ConfigFile.new()
	config.set_value("locations", "poses", updated)
	var temp := path + ".tmp"
	var result := config.save(temp)
	if result == OK:
		result = DirAccess.rename_absolute(temp, path)
	if result == OK:
		items = updated
	return result


func _valid_pose(pose: Dictionary) -> bool:
	var position: Variant = pose.get("position")
	var look: Variant = pose.get("look")
	return (position is Vector3 and position.is_finite() and look is Vector2 and look.is_finite()
		and pose.get("flying") is bool)
