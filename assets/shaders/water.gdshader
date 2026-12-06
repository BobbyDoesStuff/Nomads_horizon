shader_type canvas_item;
// Water for the map's transparent edges: directional waves + specular glint + shoreline foam.
// All procedural — one fragment shader, no extra textures, runs on the GPU.

// Fishing highlight — a brightening glow on the water near a world-space point.
uniform vec2 highlight_pos = vec2(0.0, 0.0);   // in UV space (0-1)
uniform float highlight_radius = 0.0;          // in world pixels
uniform vec2 world_size = vec2(7000.0, 4083.0);

// Caustics — drifting light-web pattern (procedural, no texture).
uniform float caustic_scale = 240.0;           // world px per caustic cell
uniform float caustic_speed = 0.1;             // drift, in cells per second
uniform float caustic_strength = 0.016;        // how much it brightens the water
uniform vec4 caustic_color : source_color = vec4(0.45, 0.72, 0.78, 1.0);

// Tides — the waterline washes in/out using the shore distance field.
uniform sampler2D shore_sdf;                   // signed distance to shore (world px: +land, -water)
uniform float tide_amplitude = 16.0;           // how far the tide washes inland (world px)
uniform float tide_speed = 0.25;               // tide cycle speed

float hash(vec2 p) {
	p = fract(p * vec2(123.34, 345.45));
	p += dot(p, p + 34.345);
	return fract(p.x * p.y);
}

float value_noise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	vec2 u = f * f * (3.0 - 2.0 * f);
	return mix(
		mix(hash(i), hash(i + vec2(1.0, 0.0)), u.x),
		mix(hash(i + vec2(0.0, 1.0)), hash(i + vec2(1.0, 1.0)), u.x),
		u.y
	);
}

vec2 hash2(vec2 p) {
	p = vec2(dot(p, vec2(127.1, 311.7)), dot(p, vec2(269.5, 183.3)));
	return fract(sin(p) * 43758.5453);
}

// Worley/cellular distance (F2 - F1): ~0 on cell edges, larger inside cells.
float cellular(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	float m1 = 8.0;
	float m2 = 8.0;
	for (int y = -1; y <= 1; y++) {
		for (int x = -1; x <= 1; x++) {
			vec2 o = hash2(i + vec2(float(x), float(y)));
			vec2 r = vec2(float(x), float(y)) + o - f;
			float d = dot(r, r);
			if (d < m1) { m2 = m1; m1 = d; }
			else if (d < m2) { m2 = d; }
		}
	}
	return sqrt(m2) - sqrt(m1);
}

void fragment() {
	vec4 tex = texture(TEXTURE, UV);
	float sdf = texture(shore_sdf, UV).r;   // signed distance to shore (world px: +land, -water)

	// Tide: the waterline advances onto the beach and recedes back to the base
	// shoreline (the island texture's transparent edge). Uses the shore distance
	// so the wash is smooth and moves in/out instead of being a fixed hard edge.
	float tide = (0.5 + 0.5 * sin(TIME * tide_speed)) * tide_amplitude;

	float ocean = step(tex.a, 0.5);   // base ocean (transparent island pixels)
	float flood = (1.0 - smoothstep(tide - 3.0, tide + 3.0, sdf)) * (1.0 - ocean);
	float in_water = max(ocean, flood);

	if (in_water < 0.5) {
		COLOR = tex;
	} else {
		float t = TIME;

		// Two layers of anisotropic (stretched) noise -> directional wave streaks.
		vec2 q1 = vec2(UV.x * 45.0 + t * 1.2, UV.y * 150.0 - t * 0.9);
		vec2 q2 = vec2(UV.x * 75.0 - t * 0.9, UV.y * 220.0 + t * 0.7);
		float n1 = value_noise(q1);
		float n2 = value_noise(q2);
		float n = n1 * 0.6 + n2 * 0.4;

		// Tide wash: waves rolling toward the shore, travelling along the shore-normal.
		float wash = sin(sdf * 0.045 - t * 1.8) * 0.5 + 0.5;
		n = mix(n, wash, 0.2);

		// Fake normal from the first layer -> moving sun glint.
		float e = 0.02;
		float hx = value_noise(q1 + vec2(e, 0.0));
		float hy = value_noise(q1 + vec2(0.0, e));
		vec3 nrm = normalize(vec3(n1 - hx, n1 - hy, 1.0));
		vec3 light = normalize(vec3(0.55, -0.35, 0.75));
		float spec = pow(max(dot(nrm, light), 0.0), 20.0);

		// Ocean colours — lighter and more teal than the old dark navy.
		vec3 deep = vec3(0.02, 0.30, 0.47);
		vec3 shallow = vec3(0.20, 0.55, 0.66);
		vec3 water = mix(deep, shallow, n);

		// Shallower (and lighter) water near the shore.
		float near_shore = 1.0 - smoothstep(0.0, 160.0, abs(sdf));
		water = mix(water, shallow, near_shore * 0.55);

		water += vec3(0.85, 0.92, 1.0) * spec * 0.7;

		// Shoreline foam where water meets land (neighbour alpha).
		float a0 = texture(TEXTURE, UV + vec2(0.0015, 0.0)).a;
		float a1 = texture(TEXTURE, UV - vec2(0.0015, 0.0)).a;
		float a2 = texture(TEXTURE, UV + vec2(0.0, 0.0015)).a;
		float a3 = texture(TEXTURE, UV - vec2(0.0, 0.0015)).a;
		float shore = step(0.5, max(max(a0, a1), max(a2, a3)));
		float foam = shore * (0.55 + 0.45 * sin(TIME * 2.5 + n * 8.0));
		water = mix(water, vec3(0.85, 0.92, 0.95), foam * 0.5);

		// Foam at the advancing tide line (washes up the beach).
		float tide_foam = (1.0 - smoothstep(0.0, 6.0, abs(sdf - tide))) * flood;
		water = mix(water, vec3(0.9, 0.95, 0.96), tide_foam * 0.6);

		// Fishing highlight: brighten the water around the highlighted world point.
		vec2 world_delta = (UV - highlight_pos) * world_size;
		float hd = length(world_delta);
		float glow = (1.0 - smoothstep(0.0, max(highlight_radius, 0.001), hd)) * step(0.5, highlight_radius);
		water += vec3(0.20, 0.42, 0.58) * glow * 0.55;

		// Caustics: a drifting light-web, domain-warped so the cells look organic.
		vec2 cp = UV * world_size / caustic_scale + vec2(TIME * caustic_speed, TIME * caustic_speed * 0.6);
		cp += vec2(
			(value_noise(cp * 0.4) - 0.5) * 1.2,
			(value_noise(cp * 0.4 + 137.0) - 0.5) * 1.2
		);
		float caustic = exp(-cellular(cp) * 6.0);
		water += caustic_color.rgb * caustic * caustic_strength;

		COLOR = vec4(water, 1.0);
	}
}
