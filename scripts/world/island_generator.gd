class_name IslandGenerator
extends RefCounted
## Deterministic, seed-based island generator.
##
## Replaces the baked rhombus PNG (`assets/tiles/background.png`) with an
## organic island computed from a scalar height field:
##
##     h(p) = falloff(p) + noise(p)
##     falloff(p) = 1 - (dx / radius_x)^2 - (dy / radius_y)^2   (elliptical)
##     land  <=>  h(p) > 0
##
## The falloff is *elliptical/Euclidean*, not the old L1 (Manhattan) distance
## that produced the rhombus. Fractal noise roughens the coast into bays and
## coves. The same seed yields an identical island on the server and every
## client, so only the seed has to be shared — the key property for supporting
## ~1000 player-owned islands without baking any images.
##
## Returns a Dictionary:
##   - "image":      RGBA Image (alpha 0 = ocean, 255 = land)
##   - "water_mask": PackedByteArray at gen resolution (1 = water, 0 = land)
##
## When `base_texture` is supplied (the old painted map), the interior samples
## its colour, zoomed in by `base_scale` so it fills the whole island (the new
## shape bulges past the old rhombus). The sand beach always draws on top of it,
## so the old map's own coastline never shows through.


const BEACH_HEIGHT := 0.5      # the island grows outward by this height, rendering as sand
const SAND_EXTENT := 0.6       # sand renders out to here (underwater shelf) so the
                               # water's edge never reveals the transparent (black) ocean
const SAND_WET := Color(0.60, 0.50, 0.40, 1.0)   # wet brown sand at the waterline
const SAND_DRY := Color(0.92, 0.88, 0.77, 1.0)   # light, dry sand inland


static func generate_island_image(
		width: int, height: int, p_seed: int,
		base_texture: Image = null,
		base_scale: float = 1.0,
		gen_scale: float = 0.25,
		radius_x: float = 2400.0, radius_y: float = 1400.0,
		coast_amplitude: float = 0.28) -> Dictionary:
	var noise := FastNoiseLite.new()
	noise.seed = p_seed
	noise.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	noise.fractal_type = FastNoiseLite.FRACTAL_FBM
	noise.fractal_octaves = 2
	noise.fractal_lacunarity = 2.0
	noise.fractal_gain = 0.5
	noise.frequency = 0.0008       # broad shapes (~1250px) before the FBM octaves

	# Generate at gen_scale resolution, then upscale natively — keeps the load
	# fast without a per-pixel noise call over the full image. (gen_scale=1.0
	# for small thumbnails like the minimap.)
	var gw := maxi(1, int(width * gen_scale))
	var gh := maxi(1, int(height * gen_scale))
	var img := Image.create(gw, gh, false, Image.FORMAT_RGBA8)

	# Water mask at generation resolution: 1 = water, 0 = land. Built in the same
	# loop so the world doesn't re-sample the upscaled image pixel-by-pixel later.
	var mask := PackedByteArray()
	mask.resize(gw * gh)
	mask.fill(1)

	var cx := width / 2.0
	var cy := height / 2.0
	var inv_rx := 1.0 / radius_x
	var inv_ry := 1.0 / radius_y
	var inv_scale := 1.0 / gen_scale
	var base_w := base_texture.get_width() if base_texture != null else 0
	var base_h := base_texture.get_height() if base_texture != null else 0

	for gy in gh:
		var wy := (gy + 0.5) * inv_scale   # world-space y at pixel centre
		var ey := (wy - cy) * inv_ry
		var ey2 := ey * ey
		for gx in gw:
			var wx := (gx + 0.5) * inv_scale   # world-space x at pixel centre
			var ex := (wx - cx) * inv_rx
			var falloff := 1.0 - ex * ex - ey2
			var n := noise.get_noise_2d(wx, wy)
			var h := falloff + n * coast_amplitude
			if h > -SAND_EXTENT:
				var col: Color
				if h <= -BEACH_HEIGHT:
					# Underwater sand shelf just past the waterline — opaque so the
					# water edge blends to sand, never the transparent (black) ocean.
					col = SAND_WET
				elif h <= 0.0:
					# Beach band: wet sand near the water, dry sand inland, with grain.
					var sand_t := clampf((h + BEACH_HEIGHT) / BEACH_HEIGHT, 0.0, 1.0)
					col = SAND_WET.lerp(SAND_DRY, sand_t)
					var grain := noise.get_noise_2d(wx * 20.0, wy * 20.0) * 0.05
					col.r = clampf(col.r + grain, 0.0, 1.0)
					col.g = clampf(col.g + grain, 0.0, 1.0)
					col.b = clampf(col.b + grain, 0.0, 1.0)
				else:
					col = _land_color(n)
					if base_texture != null:
						# Zoom into the old map so its terrain fills the whole island.
						var sx := cx + (wx - cx) / base_scale
						var sy := cy + (wy - cy) / base_scale
						var bpx := clampi(int(sx / float(width) * base_w), 0, base_w - 1)
						var bpy := clampi(int(sy / float(height) * base_h), 0, base_h - 1)
						var bcol := base_texture.get_pixel(bpx, bpy)
						if bcol.a > 0.1:
							col = bcol
							col.a = 1.0
				img.set_pixel(gx, gy, col)
				if h > -BEACH_HEIGHT:
					mask[gy * gw + gx] = 0
			# else: leave transparent (ocean)

	var low_res := img.duplicate()  # pre-upscale copy, saved to the disk cache
	if gw != width or gh != height:
		img.resize(width, height, Image.INTERPOLATE_BILINEAR)
	return { "image": img, "low_res_image": low_res, "water_mask": mask }


static func _land_color(n: float) -> Color:
	## Flat green fallback (used only where the old map has no terrain).
	var t := clampf(n * 0.5 + 0.5, 0.0, 1.0)
	return Color(0.30 + t * 0.10, 0.48 + t * 0.10, 0.24 + t * 0.06, 1.0)
