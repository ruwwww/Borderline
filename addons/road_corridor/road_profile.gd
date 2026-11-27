extends Resource

const DEFAULT_PAVEMENT_WIDTH := 10.5
const DEFAULT_SHOULDER_WIDTH := 1.6

@export_range(0.5, 80.0, 0.05, "suffix:m") var pavement_width := DEFAULT_PAVEMENT_WIDTH
@export_range(0.0, 20.0, 0.05, "suffix:m") var shoulder_width := DEFAULT_SHOULDER_WIDTH
@export_range(0.0, 0.12, 0.001) var pavement_crossfall := 0.02
@export_range(0.0, 0.25, 0.001) var shoulder_crossfall := 0.04
@export_range(0.1, 50.0, 0.1, "suffix:m") var grading_width := 6.0


func grade(clearance: float, center_height: float, natural_height: float, blend_limit: float = 1.0) -> float:
	var half_width := pavement_width * 0.5
	var distance := absf(clearance)
	var pavement_fall := minf(distance, half_width) * pavement_crossfall
	var shoulder_fall := clampf(distance - half_width, 0.0, shoulder_width) * shoulder_crossfall
	var hinge := half_width + shoulder_width
	var influence := minf(smoothstep(hinge, hinge + grading_width, distance), clampf(blend_limit, 0.0, 1.0))
	return lerpf(center_height - pavement_fall - shoulder_fall, natural_height, influence)
