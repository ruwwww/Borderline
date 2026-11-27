shader_type spatial;

uniform sampler2D asphalt : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D asphalt_normal : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D asphalt_roughness : filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D weather_surface : hint_default_black, filter_linear, repeat_disable;
uniform vec4 weather_rect = vec4(0.0, 0.0, 1.0, 1.0);
uniform bool terrain_corridor = false;
uniform sampler2D road_mask : hint_default_black, filter_linear, repeat_disable;
uniform vec4 terrain_rect = vec4(0.0, 0.0, 1.0, 1.0);
varying vec2 world_xz;

void vertex() {
	world_xz = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xz;
}

void fragment() {
	vec2 field_uv = (world_xz - weather_rect.xy) / weather_rect.zw;
	vec2 weather = texture(weather_surface, field_uv).rg;
	float wet = weather.r;
	vec2 paving_uv = world_xz * 0.27;
	vec3 stone = texture(asphalt, paving_uv).rgb;
	float depression = sin(world_xz.x * 0.49 + sin(world_xz.y * 0.68)) * sin(world_xz.y * 0.61);
	float film = smoothstep(0.2, 0.8, wet + depression * 0.28);
	vec2 masks = vec2(1.0, 0.0);
	if (terrain_corridor) {
		vec2 uv = (world_xz - terrain_rect.xy) / terrain_rect.zw;
		masks = texture(road_mask, uv).rg;
	}
	float paved = smoothstep(0.12, 0.88, masks.r);
	float gravel = masks.g;
	vec2 paving_normal = texture(asphalt_normal, paving_uv).xy * 2.0 - 1.0;
	vec3 perturbation = mat3(VIEW_MATRIX) * vec3(paving_normal.x, 0.0, paving_normal.y);
	NORMAL = normalize(NORMAL + perturbation * (mix(0.55, 0.12, film) * paved + gravel * (1.0 - paved) * 0.20));
	vec3 shoulder = COLOR.rgb * (0.68 + stone.r * 0.57) * mix(0.98, 0.71, wet);
	vec3 land = mix(COLOR.rgb, shoulder, gravel);
	ALBEDO = mix(land, stone * mix(0.84, 0.47, wet), paved);
	float roughness = mix(0.69, 0.99, texture(asphalt_roughness, paving_uv).r);
	ROUGHNESS = mix(0.93 - gravel * 0.12, mix(roughness, 0.20, max(film, wet * 0.68)), paved);
	SPECULAR = mix(0.20, mix(0.28, 0.49, wet), paved);
}
