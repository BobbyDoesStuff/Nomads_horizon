extends RefCounted
## Shared helpers for tracing a sprite's visible (opaque) silhouette.
##
## Sprites with transparent backgrounds used to highlight as a full rectangle.
## These helpers build a convex hull from the opaque pixels so the highlight and
## collision follow the visible asset, not its whole canvas.
##
## Referenced via preload (see resource_node.gd / raft.gd / stick.gd) so it never
## depends on the editor's global class-name cache.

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


## A highlight Node2D that traces `hull`: a faint fill plus a bright outline.
static func make_highlight(hull: PackedVector2Array) -> Node2D:
	var root := Node2D.new()
	root.name = "Highlight"

	var fill := Polygon2D.new()
	fill.polygon = hull
	fill.color = Color(1.0, 0.9, 0.3, 0.06)
	root.add_child(fill)

	var outline := Line2D.new()
	outline.points = hull
	outline.closed = true
	outline.width = 3.0
	outline.default_color = Color(1.0, 0.9, 0.3, 0.95)
	outline.antialiased = true
	root.add_child(outline)

	return root
