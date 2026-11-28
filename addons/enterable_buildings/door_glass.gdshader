shader_type spatial;
render_mode blend_mix, depth_draw_never;

uniform vec3 doorway_origin;
uniform vec3 viewing_normal;
uniform float glow_amount : hint_range(0.0, 1.0) = 0.0;
uniform vec4 clear_glass : source_color = vec4(0.62, 0.80, 0.84, 0.32);
uniform vec4 warm_glass : source_color = vec4(1.0, 0.73, 0.43, 0.52);
uniform vec3 warm_light : source_color = vec3(1.0, 0.73, 0.45);

void fragment() {
	float distance_to_doorway = dot(CAMERA_POSITION_WORLD - doorway_origin, viewing_normal);
	float glow = glow_amount * smoothstep(0.0, 0.18, distance_to_doorway);
	vec4 glass = mix(clear_glass, warm_glass, glow);
	ALBEDO = glass.rgb;
	ALPHA = glass.a;
	ROUGHNESS = 0.12;
	EMISSION = warm_light * glow * 0.52;
}
