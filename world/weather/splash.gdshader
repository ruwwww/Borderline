shader_type spatial;
render_mode unshaded, cull_disabled, shadows_disabled, depth_draw_never, blend_mix;

varying float life;

void vertex() {
	life = INSTANCE_CUSTOM.x;
}

void fragment() {
	float radius = length(UV - vec2(0.5)) * 2.0;
	float ring = 1.0 - smoothstep(0.03, 0.18, abs(radius - mix(0.16, 0.78, life)));
	ALBEDO = vec3(0.66, 0.76, 0.78);
	ALPHA = ring * (1.0 - life) * 0.54;
}
