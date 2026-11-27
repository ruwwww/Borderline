extends RefCounted

const ControlIntentScript = preload("res://control/control_intent.gd")

var active_actor: Node = null
var intent_source: RefCounted = null
var current_intent: ControlIntentScript = ControlIntentScript.new()


func attach(actor: Node, source: RefCounted) -> void:
	if active_actor == actor and intent_source == source:
		return
	current_intent.reset()
	active_actor = actor
	intent_source = source


func set_intent_source(source: RefCounted) -> void:
	current_intent.reset()
	intent_source = source


func detach() -> void:
	current_intent.reset()
	active_actor = null
	intent_source = null


func step(delta: float) -> ControlIntentScript:
	if intent_source != null and intent_source.has_method("sample_intent"):
		var sampled: ControlIntentScript = intent_source.sample_intent(delta)
		if sampled != null:
			current_intent = sampled.duplicate_intent()
			return current_intent
	current_intent.reset()
	return current_intent
