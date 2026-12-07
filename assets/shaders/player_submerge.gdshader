shader_type canvas_item;
// Hides the bottom of the sprite as the player submerges in water, and draws a
// soft, thick foam line on the *water* side of the waterline — like the ocean's
// wave foam hugging the body. Uses local vertex position (not UV) so it works
// with AtlasTexture frames. The water line tilts by `water_slope`.

uniform float submersion : hint_range(0.0, 1.0) = 0.0;
uniform float water_slope : hint_range(-1.0, 1.0) = 0.0;
uniform float foam_width : hint_range(0.0, 100.0) = 55.0;

varying float local_x;
varying float local_y;

float hash11(float p) {
	p = fract(p * 0.1031);
	p *= p + 33.33;
	p *= p + p;
	return fract(p);
}

float value_noise1(float p) {
	float i = floor(p);
	float f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	return mix(hash11(i), hash11(i + 1.0), f);
}

void vertex() {
	local_x = VERTEX.x;
	local_y = VERTEX.y;
}

void fragment() {
	// Fade the waterline effect in once the player is actually in water (so a
	// player standing on dry land at the shore has no foam on their feet).
	float in_water = smoothstep(0.0, 0.08, submersion);
	// Subtle animated waviness so the cut + foam edge aren't a hard straight line.
	float wave = (sin(local_x * 0.045 + TIME * 1.6) * 2.5 + sin(local_x * 0.09 - TIME * 1.2) * 1.2) * in_water;

	float water_line = 200.0 - 430.0 * submersion + wave;
	float line_dist = local_y - water_slope * local_x - water_line;

	vec4 tex = texture(TEXTURE, UV);

	if (submersion >= 1.0) {
		discard;   // fully submerged — nothing above water
	}

	if (line_dist <= 0.0) {
		// Character side: the body above the waterline renders normally.
		COLOR = tex;
	} else {
		// Water side: a foam band hugging the body just below the waterline, then
		// it fades out to reveal the ocean.
		float n = value_noise1(local_x * 0.03 + TIME * 0.4);
		float w = foam_width * (0.7 + 0.6 * n);
		float edge = 1.0 - smoothstep(0.0, w, line_dist);
		float shimmer = 0.7 + 0.3 * sin(TIME * 2.5 + n * 8.0);
		float foam = in_water * tex.a * edge * shimmer;
		if (foam <= 0.005) {
			discard;   // deep water — reveal the ocean
		}
		COLOR = vec4(0.9, 0.94, 0.96, foam);
	}
}
