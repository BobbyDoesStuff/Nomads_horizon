extends RefCounted
## Shared helpers for sprites with transparent backgrounds.
##
## - `opaque_hull` builds a convex hull of the opaque pixels (used for collision).
## - `make_highlight` builds a shader-driven highlight overlay that traces the
##   sprite's exact silhouette (concave edges included) instead of a rectangle or
##   convex hull.
##
## Referenced via preload (see resource_node.gd / raft.gd / stick.gd) so it never
## depends on the editor's global class-name cache.

const OUTLINE_SHADER := preload("res://assets/shaders/outline_highlight.gdshader")


## Convex hull of a sprite's opaque pixels, in "base-centre" local space:
## origin at the horizontal centre of the sprite's base (y = 0), with the sprite
## extending upward to y = -height. This matches how world objects place their
## sprites (Sprite2D.centered = false, position = (-w/2, -h)).
##
## The returned hull is in raw image pixels; callers scale it to match their
## sprite's world scale.
static func opaque_hull(img: Image) -> PackedVector2Array:
	var points := PackedVector2Array()
	var w := img.get_width()
	var h := img.get_height()
	var data := img.get_data()
	if img.get_format() == Image.FORMAT_RGBA8:
		for y in range(0, h, 4):
			for x in range(0, w, 4):
				if data[(y * w + x) * 4 + 3] > 25:  # alpha > ~0.1
					points.append(Vector2(x - w / 2.0, y - h))
	else:
		for y in range(0, h, 4):
			for x in range(0, w, 4):
				if img.get_pixel(x, y).a > 0.1:
					points.append(Vector2(x - w / 2.0, y - h))
	if points.size() < 3:
		# Degenerate / fully transparent image — fall back to the full canvas.
		return PackedVector2Array([
			Vector2(-w / 2.0, -h),
			Vector2( w / 2.0, -h),
			Vector2( w / 2.0, 0.0),
			Vector2(-w / 2.0, 0.0),
		])
	return Geometry2D.convex_hull(points)


## A highlight Node2D holding a copy of the sprite with an outline shader. Pass
## the same texture / scale / position / z_index used for the sprite so the
## overlay lines up exactly. Toggle `visible` on the returned node to show/hide.
static func make_highlight(texture: Texture2D, scale: Vector2, position: Vector2, z_index: int = 0) -> Node2D:
	var root := Node2D.new()
	root.name = "Highlight"

	var overlay := Sprite2D.new()
	overlay.texture = texture
	overlay.centered = false
	overlay.scale = scale
	overlay.position = position
	overlay.z_index = z_index
	var mat := ShaderMaterial.new()
	mat.shader = OUTLINE_SHADER
	mat.set_shader_parameter("pixel_scale", 1.0 / maxf(scale.x, scale.y))
	overlay.material = mat
	root.add_child(overlay)

	return root
