shader_type canvas_item;

// The match sky (Materials/Shaders/sky.gdshader) behind the menu, on one full-screen ColorRect. The settings have the
// same names and do the same things there, and start from the values in Materials/Environments/env.tscn, except for a
// tighter cloud pattern. No sun or moon. "saturation" and "brightness" at the end tone it all down for the menu.

uniform vec3 sky_top_color : source_color = vec3(0.180, 0.230, 0.420);
uniform vec3 sky_horizon_color : source_color = vec3(0.940, 0.540, 0.290);
uniform vec3 ground_color : source_color = vec3(0.227, 0.149, 0.149);
// Where the horizon sits, from the top (0) to the bottom (1) of the screen.
uniform float horizon : hint_range(0.0, 1.0) = 0.78;

uniform sampler2D noise_texture : repeat_enable, filter_linear_mipmap;
uniform float cloud_density : hint_range(0.0, 1.0) = 0.954;
// Below 1 stretches the clouds sideways, and they stream faster that way.
uniform float cloud_aspect : hint_range(0.02, 2.0) = 0.2;
// Higher = smaller, tighter clouds.
uniform vec2 cloud_scale_1 = vec2(1.5, 1.5);
uniform vec2 cloud_scale_2 = vec2(3.0, 3.0);
uniform float cloud_speed_1 : hint_range(0.0, 0.2) = 0.025;
uniform float cloud_speed_2 : hint_range(0.0, 0.2) = 0.05;
uniform vec2 cloud_dir_1 = vec2(1.0, 1.0);
uniform vec2 cloud_dir_2 = vec2(-1.0, 1.0);
uniform vec3 cloud_color_1 : source_color = vec3(0.0);
uniform vec3 cloud_color_2 : source_color = vec3(0.0);

uniform vec2 ground_texture_scale = vec2(0.25, 0.25);
uniform vec2 ground_texture_speed = vec2(0.01, 0.02);
uniform float ground_texture_strength : hint_range(0.0, 1.0) = 1.0;
uniform vec3 ground_texture_color : source_color = vec3(0.0);

uniform bool stars_enabled = true;
uniform float star_scale : hint_range(10.0, 200.0) = 100.0;
uniform float star_density : hint_range(0.9, 0.999) = 0.98;
uniform float star_brightness : hint_range(0.0, 3.0) = 0.8;
uniform vec3 star_color : source_color = vec3(1.0);

uniform float saturation : hint_range(0.0, 1.0) = 0.6;
uniform float brightness : hint_range(0.0, 1.0) = 0.5;

float hash13(vec3 p) {
	p = fract(p * 0.1031);
	p += dot(p, p.yzx + 33.33);
	return fract((p.x + p.y) * p.z);
}

vec3 get_stars(vec3 dir, float visibility) {
	vec3 grid = dir * star_scale;
	float h = hash13(floor(grid));
	if (h < star_density) {
		return vec3(0.0);
	}
	float dot_size = mix(0.05, 0.35, fract(h * 17.0));
	float dot_mask = 1.0 - smoothstep(0.0, dot_size, length(fract(grid) - 0.08));
	float twinkle = 0.7 + 0.3 * sin(TIME * (1.0 + h * 5.0) + h * TAU);
	return star_color * dot_mask * twinkle * star_brightness * visibility;
}

// The 3D sky mixes its colours in linear light, a menu doesn't, so they are converted here and back at the end.
vec3 linear(vec3 color) {
	return pow(color, vec3(2.2));
}

float cloud_mask(vec2 plane, vec2 scale, float speed, vec2 direction) {
	vec2 uv = plane * scale;
	uv.x *= cloud_aspect;
	uv += TIME * speed * direction;
	return smoothstep(1.0 - cloud_density, 1.0, texture(noise_texture, uv).r);
}

void fragment() {
	float aspect = SCREEN_PIXEL_SIZE.y / SCREEN_PIXEL_SIZE.x;
	vec3 dir = normalize(vec3((UV.x - 0.5) * aspect * 1.07, (horizon - UV.y) * 1.1, -1.0));

	float blend = smoothstep(-0.1, 0.2, dir.y);
	vec3 base = mix(linear(ground_color), mix(linear(sky_horizon_color), linear(sky_top_color), blend), blend);
	float visibility = smoothstep(-0.05, 0.15, dir.y);

	vec2 ground_uv = dir.xz / min(dir.y - 0.5, -0.01) * ground_texture_scale + TIME * ground_texture_speed;
	base = mix(base, linear(ground_texture_color), texture(noise_texture, ground_uv).r * ground_texture_strength * (1.0 - visibility));

	vec2 plane = dir.xz / max(dir.y + 0.5, 0.01);
	float mask_1 = cloud_mask(plane, cloud_scale_1, cloud_speed_1, cloud_dir_1) * visibility;
	float mask_2 = cloud_mask(plane, cloud_scale_2, cloud_speed_2, cloud_dir_2) * visibility;
	vec3 color = max(mix(base, linear(cloud_color_1), mask_1 * 0.6), mix(base, linear(cloud_color_2), mask_2 * 0.6));
	if (stars_enabled) {
		color += get_stars(dir, visibility * (1.0 - max(mask_1, mask_2)));
	}

	color = pow(color, vec3(1.0 / 2.2));
	color = mix(vec3(dot(color, vec3(0.299, 0.587, 0.114))), color, saturation) * brightness;
	// A trace of grain, or gradients this dark show as bands.
	color += (hash13(vec3(FRAGCOORD.xy, 1.0)) - 0.5) / 255.0;
	COLOR = vec4(color, 1.0) * COLOR;
}
