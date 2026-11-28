shader_type spatial;
render_mode unshaded, cull_disabled, shadows_disabled, depth_draw_never, blend_mix, skip_vertex_transform;

uniform vec3 fall_direction;

varying vec4 tint;

void vertex() {
	tint = COLOR;
	vec3 center = MODELVIEW_MATRIX[3].xyz;
	vec3 motion = mat3(VIEW_MATRIX) * -fall_direction;
	float depth = max(-center.z, 0.05);
	// Project the drop's motion at its position, including off-center perspective.
	vec2 projected = motion.xy + center.xy * (motion.z / depth);
	float speed = length(projected);
	vec2 along = speed > 0.001 ? projected / speed : vec2(0.0, 1.0);
	vec2 across = vec2(along.y, -along.x);
	float width = clamp(depth * 0.0038, 0.012, 0.058);
	float streak = length(MODELVIEW_MATRIX[1].xyz);
	float height = max(width * 1.4, streak * min(speed, 1.4));
	VERTEX = center + vec3(across * VERTEX.x * width + along * (VERTEX.y + 0.5) * height, 0.0);
	// Zero-scale transforms are unused slots in the batch.
	tint.a *= step(0.001, streak) * smoothstep(0.12, 0.60, -center.z);
}

void fragment() {
	float width = 1.0 - smoothstep(0.08, 0.5, abs(UV.x - 0.5));
	float taper = smoothstep(0.02, 0.42, UV.y) * (1.0 - smoothstep(0.78, 1.0, UV.y));
	ALBEDO = tint.rgb;
	ALPHA = tint.a * width * taper;
}
