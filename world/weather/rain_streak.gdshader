shader_type spatial;
render_mode unshaded, cull_disabled, shadows_disabled, depth_draw_never, blend_mix;

varying vec4 tint;

void vertex() {
	tint = COLOR;
}

void fragment() {
	float width = 1.0 - smoothstep(0.08, 0.5, abs(UV.x - 0.5));
	float taper = smoothstep(0.02, 0.42, UV.y) * (1.0 - smoothstep(0.78, 1.0, UV.y));
	ALBEDO = tint.rgb;
	ALPHA = tint.a * width * taper;
}
