shader_type spatial;
render_mode specular_disabled;

uniform vec2 world_origin_m;
uniform sampler2D ground_detail : filter_linear_mipmap, repeat_enable;
varying vec2 terrain_xz;

void vertex() {
	terrain_xz = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xz + world_origin_m;
}

void fragment() {
	float macro = texture(ground_detail, terrain_xz / 44000.0).r - 0.5;
	float medium = texture(ground_detail, terrain_xz / 530.0).r - 0.5;
	float fine = texture(ground_detail, terrain_xz / 19.0).r - 0.5;
	ALBEDO = COLOR.rgb * (1.0 + macro * 0.26 + medium * 0.18 + fine * 0.16);
	ROUGHNESS = 0.96;
}
