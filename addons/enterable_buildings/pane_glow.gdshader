shader_type spatial;
render_mode unshaded, blend_mix, depth_draw_never, cull_back, shadows_disabled, fog_disabled;

uniform vec4 pane_tint : source_color = vec4(1.0, 0.72, 0.4, 0.0);

void fragment() {
	float distance_fade = smoothstep(6.0, 31.0, length(VERTEX));
	ALBEDO = pane_tint.rgb;
	ALPHA = pane_tint.a * mix(0.43, 1.0, distance_fade);
}
