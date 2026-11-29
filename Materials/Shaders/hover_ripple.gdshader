// Heat ripple around a craft's hover pads (CraftBuilder._add_hover_ripple). Bends whatever is behind the band -
// ground, the hover gap and the bottom of the hull - with noise rising up it. No colour of its own.
// UV.x = metres along the pad outline, UV.y = 0 at the bottom of the band (below ground) to 1 at the top (on the hull).
shader_type spatial;
render_mode unshaded, cull_disabled, depth_draw_never, shadows_disabled;

uniform sampler2D screen_tex : hint_screen_texture, filter_linear_mipmap;
uniform sampler2D noise_tex : repeat_enable, filter_linear;
// How far the image bends: a fraction of the screen at 1 m away, less with distance so far tanks ripple as little.
uniform float strength = 0.008;
// How fast the ripple rises.
uniform float speed = 0.5;
// Noise scale along the band (per metre) and up it (per band height).
uniform float scale_along = 1.5;
uniform float scale_up = 0.3;
// Where the ripple fades out going up the band (0..1): full below fade_start, gone at 1.
uniform float fade_start = 0.55;

void fragment() {
	float n1 = texture(noise_tex, vec2(UV.x * scale_along, UV.y * scale_up - TIME * speed)).r;
	float n2 = texture(noise_tex, vec2(UV.x * scale_along * 1.7 + 0.37, UV.y * scale_up * 1.3 - TIME * speed * 1.4)).r;
	vec2 offset = (vec2(n1, n2) - 0.5) * 2.0;
	float fade = 1.0 - smoothstep(fade_start, 1.0, UV.y);
	// Edge-on the band would show its outline, so it fades out at grazing angles.
	fade *= smoothstep(0.05, 0.4, abs(dot(NORMAL, VIEW)));
	ALBEDO = textureLod(screen_tex, SCREEN_UV + offset * strength * fade / max(-VERTEX.z, 1.0), 0.0).rgb;
	ALPHA = fade;
}
