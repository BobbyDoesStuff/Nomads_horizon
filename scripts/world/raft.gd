extends Node2D
## A raft parked at the shore that the player can board and sail across water.
##
## Highlights when the local player is close; a left-click boards it, and a
## left-click again (when near land) gets the player off. The raft only moves
## on water — it slides along the shoreline instead of climbing onto land.

const PixelOutline := preload("res://scripts/world/pixel_outline.gd")

const RAFT_SCALE := 0.15   # world scale of the 1536x1024 source image (~230x154 px)
const LANDING_SCAN_STEP := 24.0   # px between sample rings when looking for land
const LANDING_SCAN_RINGS := 14    # max distance to scan = step * rings

var rider: Node = null            # the player currently on board (null = empty)

var _sprite_w: int = 0
var _sprite_h: int = 0
var _highlight: Node2D = null
var _raft_image: Image = null


func setup(img_path: String, pos: Vector2) -> void:
	add_to_group("raft")
	global_position = pos

	var img := _load_image(img_path)
	if img == null:
		push_error("[Raft] Missing: " + img_path)
		return
	_sprite_w = img.get_width()
	_sprite_h = img.get_height()
	_raft_image = img

	var sprite := Sprite2D.new()
	sprite.texture = ImageTexture.create_from_image(img)
	sprite.centered = false
	sprite.scale = Vector2(RAFT_SCALE, RAFT_SCALE)
	sprite.position = Vector2(-_sprite_w / 2.0, -_sprite_h / 2.0) * RAFT_SCALE
	sprite.z_index = -1   # draw beneath the player standing on it
	add_child(sprite)

	_highlight = _make_highlight()
	_highlight.visible = false
	add_child(_highlight)


func world():
	## The game world this raft lives in (untyped so callers can use world helpers).
	return get_parent()


func set_highlighted(on: bool) -> void:
	if _highlight:
		_highlight.visible = on


func distance_to(p: Vector2) -> float:
	return global_position.distance_to(p)


func is_on_raft(point: Vector2) -> bool:
	## Is `point` (world coords) over the raft's sprite?
	var hw := _sprite_w * RAFT_SCALE / 2.0
	var hh := _sprite_h * RAFT_SCALE / 2.0
	return point.x >= global_position.x - hw and point.x <= global_position.x + hw and \
	       point.y >= global_position.y - hh and point.y <= global_position.y + hh


func try_move(offset: Vector2) -> void:
	## Move by `offset`, keeping the raft on water and sliding along the shore.
	var w = world()
	if w == null:
		global_position += offset
		return
	if _can_move(offset):
		global_position += offset
		return
	# Blocked — slide: allow whichever axis is clear so the raft hugs the shoreline.
	if _can_move(Vector2(offset.x, 0.0)):
		global_position.x += offset.x
	if _can_move(Vector2(0.0, offset.y)):
		global_position.y += offset.y


func _can_move(offset: Vector2) -> bool:
	var w = world()
	if w == null or not w.has_method("is_water") or not w.has_method("is_in_bounds"):
		return true
	var target := global_position + offset
	if not w.is_in_bounds(target):
		return false
	if not w.is_water(target):
		return false
	# Probe a little ahead so the raft's nose doesn't climb onto the beach.
	if offset.length_squared() > 0.01:
		var ahead := target + offset.normalized() * (_sprite_w * RAFT_SCALE * 0.35)
		if not w.is_in_bounds(ahead) or not w.is_water(ahead):
			return false
	return true


func find_landing_spot() -> Vector2:
	## Nearest walkable (land) cell to step off onto, or Vector2.INF if none nearby.
	var w = world()
	if w == null or not w.has_method("is_water") or not w.has_method("is_in_bounds"):
		return Vector2.INF
	for ring in range(1, LANDING_SCAN_RINGS + 1):
		for i in 8:
			var p := global_position + Vector2.from_angle(TAU * i / 8.0) * (ring * LANDING_SCAN_STEP)
			if not w.is_in_bounds(p):
				continue
			if not w.is_water(p):
				return p
	return Vector2.INF


func _make_highlight() -> Node2D:
	# Trace the raft's opaque silhouette. The raft sprite is centred on its node
	# origin (base-centre hull shifted up by half its height), then scaled down.
	var hull := PixelOutline.opaque_hull(_raft_image)
	for i in hull.size():
		hull[i] = Vector2(hull[i].x, hull[i].y + _sprite_h / 2.0) * RAFT_SCALE
	return PixelOutline.make_highlight(hull)


func _load_image(path: String) -> Image:
	if not FileAccess.file_exists(path):
		return null
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return null
	var bytes := file.get_buffer(file.get_length())
	var img := Image.new()
	if img.load_png_from_buffer(bytes) != OK:
		return null
	return img
