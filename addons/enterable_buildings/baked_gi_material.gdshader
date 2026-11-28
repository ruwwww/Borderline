shader_type spatial;

uniform vec4 albedo_color : source_color = vec4(1.0);
uniform float roughness_val : hint_range(0.0, 1.0) = 0.85;
uniform float metallic_val : hint_range(0.0, 1.0) = 0.0;
uniform sampler2D ao_tex : hint_default_white;
uniform sampler2D gi_tex : source_color, hint_default_black;
uniform float ao_light_affect : hint_range(0.0, 1.0) = 0.62;
uniform float gi_exposure : hint_range(0.0, 2.0) = 0.42;
uniform bool has_ao = false;
uniform bool has_gi = false;
uniform bool ao_on_uv2 = false;
uniform bool gi_on_uv2 = false;

void fragment() {
	ALBEDO = albedo_color.rgb;
	ROUGHNESS = roughness_val;
	METALLIC = metallic_val;
	if (has_ao) {
		vec2 ao_uv = ao_on_uv2 ? UV2 : UV;
		AO = texture(ao_tex, ao_uv).r;
		AO_LIGHT_AFFECT = ao_light_affect;
	}
	if (has_gi) {
		vec2 gi_uv = gi_on_uv2 ? UV2 : UV;
		EMISSION = texture(gi_tex, gi_uv).rgb * gi_exposure;
	}
}
