shader_type spatial;

uniform sampler2D weather_surface : hint_default_black, filter_linear, repeat_disable;
uniform vec4 weather_rect = vec4(0.0, 0.0, 1.0, 1.0);
uniform float water_time;
varying vec2 world_xz;

void vertex() {
	world_xz = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xz;
}

void fragment() {
	float rain = texture(weather_surface, (world_xz - weather_rect.xy) / weather_rect.zw).g;
	float swell = sin(dot(world_xz, vec2(0.75, 1.12)) + water_time * 1.7);
	float chop = sin(dot(world_xz, vec2(-2.4, 2.2)) - water_time * 2.6);
	float disturbance = sin(dot(world_xz, vec2(15.9, -22.3)) + water_time * 8.0);
	vec3 slope = vec3(swell * 0.042 + chop * 0.024, 0.0, chop * 0.038 + rain * disturbance * 0.044);
	NORMAL = normalize(NORMAL + mat3(VIEW_MATRIX) * slope);
	float bank = smoothstep(0.47, 0.99, length(UV * 2.0 - 1.0));
	ALBEDO = mix(vec3(0.037, 0.096, 0.094), vec3(0.123, 0.164, 0.096), bank);
	ROUGHNESS = 0.18 + 0.22 * rain + 0.14 * bank;
	SPECULAR = 0.52;
}
