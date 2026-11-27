extends Node3D

@onready var objective: Label = $HUD/Margin/Guide/Stack/Objective
@onready var interaction: Label = $HUD/Margin/Guide/Stack/Interaction

var _manifest_checked := false


func _ready() -> void:
	$DispatchDesk.proximity_changed.connect(_on_proximity_changed)
	$DispatchDesk.manifest_checked.connect(_on_manifest_checked)


func _on_proximity_changed(near_desk: bool) -> void:
	if _manifest_checked:
		return
	interaction.text = "E  Check manifest" if near_desk else "WASD or arrow keys to move"


func _on_manifest_checked() -> void:
	_manifest_checked = true
	objective.text = "Manifest checked"
	interaction.text = "The delivery is ready for customs."
