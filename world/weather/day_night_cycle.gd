extends RefCounted
## A 24-hour solar clock. Weather and gameplay can consume the same time independently.

const HOURS_PER_DAY := 24.0
const DEFAULT_DURATION_MINUTES := 24.0
const MIN_DURATION_MINUTES := 0.5
const MAX_DURATION_MINUTES := 180.0

var hour := 9.5:
	set(value):
		if is_finite(value):
			hour = fposmod(value, HOURS_PER_DAY)
var duration_minutes := DEFAULT_DURATION_MINUTES:
	set(value):
		if is_finite(value):
			duration_minutes = clampf(value, MIN_DURATION_MINUTES, MAX_DURATION_MINUTES)
var paused := false
var latitude_degrees := 16.0
var solar_declination_degrees := -8.0


func tick(delta: float) -> void:
	if not paused:
		hour += HOURS_PER_DAY * delta / (duration_minutes * 60.0)


func time_label() -> String:
	var minutes := floori(hour * 60.0)
	return "%02d:%02d" % [floori(hour), minutes % 60]


func sun_direction() -> Vector3:
	var hour_angle := (hour / HOURS_PER_DAY - 0.5) * TAU
	var latitude := deg_to_rad(latitude_degrees)
	var declination := deg_to_rad(solar_declination_degrees)
	var meridian := cos(declination) * cos(hour_angle)
	var north := cos(latitude) * sin(declination) - sin(latitude) * meridian
	var up := sin(latitude) * sin(declination) + cos(latitude) * meridian
	# The world map has east at +X and north at -Z.
	return Vector3(-cos(declination) * sin(hour_angle), up, -north).normalized()
