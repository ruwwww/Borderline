extends Area3D

signal proximity_changed(near_desk: bool)
signal manifest_checked

var _player_nearby := false
var _checked := false


func _ready() -> void:
	body_entered.connect(_on_body_entered)
	body_exited.connect(_on_body_exited)


func _unhandled_input(event: InputEvent) -> void:
	if _checked or not _player_nearby or not event.is_action_pressed("interact"):
		return
	_checked = true
	manifest_checked.emit()
	get_viewport().set_input_as_handled()


func _on_body_entered(body: Node3D) -> void:
	if body.is_in_group("player"):
		_player_nearby = true
		proximity_changed.emit(true)


func _on_body_exited(body: Node3D) -> void:
	if body.is_in_group("player"):
		_player_nearby = false
		proximity_changed.emit(false)
