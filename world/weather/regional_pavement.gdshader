shader_type spatial;

uniform sampler2D weather_surface : hint_default_black, filter_linear, repeat_disable;
uniform vec4 weather_rect = vec4(0.0, 0.0, 1.0, 1.0);
uniform vec2 weather_origin;
varying vec2 map_xz;

void vertex() {
	map_xz = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xz + weather_origin;
}

void fragment() {
	float wetness = texture(weather_surface, (map_xz - weather_rect.xy) / weather_rect.zw).r;
	// Pale road paint stays legible. The darker asphalt collects more visible water film.
	float pavement = 1.0 - smoothstep(0.26, 0.41, max(COLOR.r, max(COLOR.g, COLOR.b)));
	float mottling = sin(map_xz.x * 1.47 + sin(map_xz.y * 0.49)) * sin(map_xz.y * 1.12);
	float film = smoothstep(0.24, 0.9, wetness * (0.93 + mottling * 0.16));
	ALBEDO = COLOR.rgb * mix(1.0, 0.93 - pavement * 0.24, wetness);
	ROUGHNESS = mix(0.92, 0.23, film * mix(0.30, 1.0, pavement));
	SPECULAR = mix(0.5, 0.7, film * pavement);
}
