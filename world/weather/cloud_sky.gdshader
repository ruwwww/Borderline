shader_type sky;
#if CURRENT_RENDERER == RENDERER_COMPATIBILITY
render_mode disable_fog;
#else
render_mode use_half_res_pass, disable_fog;
#endif

uniform sampler3D cloud_noise : filter_linear, repeat_enable;
uniform vec3 sun_direction = vec3(0.45, 0.62, 0.64);
uniform vec2 storm_center = vec2(120.0, 16.0);
uniform vec2 storm_inv_radius = vec2(0.012, 0.017);
uniform vec2 cloud_drift;
uniform vec2 weather_origin;
uniform float cloud_scale = 1.0;
uniform float local_storm = 1.0;
uniform float regional_storm = 0.0;
uniform float overcast = 0.0;
uniform float daylight = 1.0;
uniform float sunlight = 1.0;
uniform float twilight = 0.0;
uniform vec4 horizon_haze : source_color = vec4(0.0);
uniform float horizon_haze_strength = 0.0;
uniform bool clouds_enabled = false;
#if CURRENT_RENDERER == RENDERER_COMPATIBILITY
const int CLOUD_STEPS = 19;
#else
const int CLOUD_STEPS = 26;
#endif
const float CLOUD_BASE = 152.0;
const float CLOUD_TOP = 362.0;
const float CLOUD_HORIZON = 3200.0;

vec3 atmosphere(vec3 ray) {
	float up = max(ray.y, 0.0);
	float sun = max(dot(ray, sun_direction), 0.0);
	float gradient = pow(up, 0.45);
	vec3 day_sky = mix(vec3(0.65, 0.76, 0.80), vec3(0.21, 0.43, 0.68), gradient);
	vec3 night_sky = mix(vec3(0.063, 0.082, 0.13), vec3(0.014, 0.024, 0.054), gradient);
	vec3 color = mix(night_sky, day_sky, daylight);
	color += vec3(0.58, 0.38, 0.15) * pow(sun, 14.0) * 0.38 * sunlight;
	color += vec3(0.63, 0.23, 0.075) * twilight * (0.09 + 0.91 * pow(sun, 5.0)) * exp(-7.0 * up);
	float sun_disk = smoothstep(0.9996, 0.99987, sun) * smoothstep(-0.012, 0.012, sun_direction.y);
	color += mix(vec3(2.1, 1.12, 0.53), vec3(1.9, 1.61, 1.16), sunlight) * sun_disk;
	vec3 overcast_color = mix(vec3(0.027, 0.038, 0.065), vec3(0.36, 0.41, 0.47), daylight);
	color = mix(color, overcast_color, overcast * 0.67);
	return mix(color, horizon_haze.rgb, horizon_haze_strength * exp(-16.0 * up));
}

float night_stars(vec2 uv, float elevation) {
	if (daylight > 0.5) {
		return 0.0;
	}
	vec2 grid = uv * vec2(480.0, 240.0);
	vec2 cell = floor(grid);
	vec3 hash = fract(vec3(cell.xyx) * vec3(0.1031, 0.1030, 0.0973));
	hash += dot(hash, hash.yzx + 33.33);
	vec3 random = fract((hash.xxy + hash.yzz) * hash.zyx);
	vec2 center = mix(vec2(0.20), vec2(0.80), random.xy);
	float distance = length(fract(grid) - center);
	float edge = clamp(length(fwidth(grid)) * 0.35, 0.02, 0.14);
	float point = 1.0 - smoothstep(0.035, 0.035 + edge, distance);
	return step(0.951, random.z) * point * (0.35 - daylight * 0.70)
		* smoothstep(0.02, 0.30, elevation) * (1.0 - overcast);
}

float density_at(vec3 p, vec2 storm_at, vec2 drift, float storm_cover, bool detailed) {
	float h = (p.y - CLOUD_BASE) / (CLOUD_TOP - CLOUD_BASE);
	if (h <= 0.0 || h >= 1.0) {
		return 0.0;
	}
	vec2 weather_offset = (p.xz - storm_at) * (storm_inv_radius * cloud_scale);
	float storm = max(storm_cover, local_storm * (1.0 - smoothstep(0.20, 1.08, length(weather_offset))));
	vec3 offset = p - vec3(drift.x, 0.0, drift.y);
	// Slow horizontal density changes leave blue gaps between taller cloud bodies.
	vec2 rotated = mat2(vec2(0.84, 0.54), vec2(-0.54, 0.84)) * offset.xz;
	float coverage = texture(cloud_noise, vec3(rotated * 0.00038, 0.37)).r;
	float top = mix(mix(0.38, 1.0, smoothstep(0.30, 0.66, coverage)), 1.0, storm);
	float layer = smoothstep(0.0, 0.16, h) * (1.0 - smoothstep(top * 0.60, top, h));
	vec3 uv = offset * vec3(0.00078, 0.00185, 0.00078);
	float body = texture(cloud_noise, uv).r;
	float threshold = mix(0.56, 0.35, storm) + (0.48 - coverage) * mix(0.42, 0.12, storm);
	if (body <= threshold) {
		return 0.0;
	}
	float erosion = 0.038;
	if (detailed) {
		erosion = texture(cloud_noise, uv * 4.2 + vec3(0.13, 0.49, 0.21)).r * 0.075;
	}
	return max(body - threshold - erosion, 0.0) * layer * 0.082;
}

vec4 march_clouds(vec3 origin, vec3 ray, vec2 uv, vec3 sky_color) {
	if (!clouds_enabled) {
		return vec4(0.0);
	}
	origin /= cloud_scale;
	origin.xz += weather_origin / cloud_scale;
	float entry = 0.0;
	float exit = CLOUD_HORIZON;
	if (abs(ray.y) > 0.0001) {
		float bottom = (CLOUD_BASE - origin.y) / ray.y;
		float top = (CLOUD_TOP - origin.y) / ray.y;
		entry = max(0.0, min(bottom, top));
		exit = min(CLOUD_HORIZON, max(bottom, top));
	} else if (origin.y < CLOUD_BASE || origin.y > CLOUD_TOP) {
		return vec4(0.0);
	}
	if (exit <= entry) {
		return vec4(0.0);
	}
	float ds = (exit - entry) / float(CLOUD_STEPS);
	vec2 storm_at = storm_center / cloud_scale;
	vec2 drift = cloud_drift / cloud_scale;
	vec3 grain = fract(vec3(uv.xyx) * 531.3721);
	grain += dot(grain, grain.yzx + 19.19);
	float jitter = fract((grain.x + grain.y) * grain.z);
	float transmittance = 1.0;
	vec3 scattered = vec3(0.0);
	float phase = pow(max(0.0, dot(ray, sun_direction)), 8.0);
	vec3 ambient = mix(vec3(0.033, 0.043, 0.070), vec3(0.34, 0.39, 0.45), daylight);
	vec3 direct = mix(vec3(0.91, 0.49, 0.27), vec3(0.90, 0.86, 0.79), sunlight)
		* sunlight * (1.0 - 0.46 * regional_storm);
	for (int i = 0; i < CLOUD_STEPS; i++) {
		if (transmittance < 0.025) {
			break;
		}
		float distance = entry + (float(i) + 0.46 + jitter * 0.08) * ds;
		vec3 p = origin + ray * distance;
		float haze = smoothstep(850.0, CLOUD_HORIZON, distance);
		float density = density_at(p, storm_at, drift, regional_storm, true) * (1.0 - haze);
		if (density > 0.00008) {
			float alpha = 1.0 - exp(-density * ds);
			vec3 lighting = ambient;
			if (sunlight > 0.002) {
				float shadow = exp(-88.0 * density_at(p + sun_direction * 49.0, storm_at, drift, regional_storm, false));
				lighting += direct * shadow * (0.76 + 0.25 * phase);
			}
			scattered += transmittance * alpha * mix(lighting, sky_color, haze * 0.78);
			transmittance *= 1.0 - alpha;
		}
	}
	return vec4(scattered, 1.0 - transmittance);
}

void sky() {
	vec3 sky_color = atmosphere(EYEDIR);
	if (AT_CUBEMAP_PASS) {
		COLOR = sky_color;
#if CURRENT_RENDERER == RENDERER_COMPATIBILITY
	} else {
		vec4 clouds = march_clouds(POSITION, EYEDIR, SCREEN_UV, sky_color);
		COLOR = (sky_color + night_stars(SKY_COORDS, EYEDIR.y)) * (1.0 - clouds.a) + clouds.rgb;
#else
	} else if (AT_HALF_RES_PASS) {
		vec4 clouds = march_clouds(POSITION, EYEDIR, SCREEN_UV, sky_color);
		COLOR = clouds.rgb;
		ALPHA = clouds.a;
	} else {
		COLOR = (sky_color + night_stars(SKY_COORDS, EYEDIR.y)) * (1.0 - HALF_RES_COLOR.a) + HALF_RES_COLOR.rgb;
#endif
	}
}
