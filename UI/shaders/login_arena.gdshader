shader_type canvas_item;

// An arena on the login screen: fades out toward the edges of its picture (the arenas run right up to the top and
// bottom), and floats up and down a little.

uniform float edge_fade : hint_range(0.0, 0.5) = 0.13;
uniform float drift_pixels = 8.0;
uniform float drift_seconds = 48.0;

void vertex() {
	VERTEX.y += sin(TIME * TAU / drift_seconds) * drift_pixels;
}

void fragment() {
	vec2 edge = smoothstep(vec2(0.0), vec2(edge_fade), min(UV, 1.0 - UV));
	COLOR.a *= edge.x * edge.y;
}
