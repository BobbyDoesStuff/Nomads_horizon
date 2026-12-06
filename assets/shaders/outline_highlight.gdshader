shader_type canvas_item;
// Per-pixel silhouette outline. Applied to an overlay copy of a sprite, it draws
// a highlight rim just outside the opaque pixels (and a faint fill on them), so
// the highlight hugs the visible asset's edges instead of a bounding rectangle
// or convex hull. `pixel_scale` converts screen pixels to texture texels so the
// outline stays the same on-screen thickness regardless of the sprite's scale.

uniform vec4 outline_color : source_color = vec4(1.0, 0.9, 0.3, 0.95);
uniform float outline_size : hint_range(0.5, 10.0) = 2.5;   // rim thickness, screen px
uniform float fill_alpha : hint_range(0.0, 0.3) = 0.06;     // faint tint on the silhouette
uniform float pixel_scale = 1.0;                            // texture px per screen px (1 / sprite scale)

void fragment() {
	float a = texture(TEXTURE, UV).a;
	float inside = step(0.05, a);

	// Dilate the silhouette: is any pixel within outline_size opaque?
	float max_a = 0.0;
	vec2 ps = TEXTURE_PIXEL_SIZE * pixel_scale;
	for (int dy = -8; dy <= 8; dy++) {
		for (int dx = -8; dx <= 8; dx++) {
			vec2 d = vec2(float(dx), float(dy));
			if (length(d) <= outline_size) {
				vec2 uv = clamp(UV + d * ps, vec2(0.0), vec2(1.0));
				max_a = max(max_a, texture(TEXTURE, uv).a);
			}
		}
	}

	// Rim just outside the silhouette + a faint fill on the silhouette itself.
	float rim = step(0.05, max_a) * (1.0 - inside);
	float alpha = rim * outline_color.a + inside * fill_alpha;
	COLOR = vec4(outline_color.rgb, alpha);
}
