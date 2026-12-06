extends Node2D
## A stick lying on the island. Highlights when the local player is near, and a
## left-click picks it up (+1 stick to that player's inventory).

const PixelOutline := preload("res://scripts/world/pixel_outline.gd")

const STICK_SCALE := 0.1   # world scale of the 1536x1024 source image (~132x77 px)

var stick_id: String = ""
var pickup_range: float = 140.0   # how close the player must be to pick it up

var _sprite_w: int = 0
var _sprite_h: int = 0
var _highlight: Node2D = null
var _hull: PackedVector2Array = PackedVector2Array()   # local-space outline (scaled)
var _texture: Texture2D = null


func setup(img_path: String, pos: Vector2, p_stick_id: String) -> void:
	stick_id = p_stick_id
	add_to_group("sticks")
	global_position = pos

	var img := _load_image(img_path)
	if img == null:
		push_error("[Stick] Missing: " + img_path)
		return
	_sprite_w = img.get_width()
	_sprite_h = img.get_height()

	_hull = PixelOutline.opaque_hull(img)
	for i in _hull.size():
		_hull[i] *= STICK_SCALE
	_texture = ImageTexture.create_from_image(img)

	var sprite := Sprite2D.new()
	sprite.texture = _texture
	sprite.centered = false
	sprite.scale = Vector2(STICK_SCALE, STICK_SCALE)
	sprite.position = Vector2(-_sprite_w / 2.0, -_sprite_h) * STICK_SCALE
	sprite.z_index = 0
	add_child(sprite)

	_highlight = PixelOutline.make_highlight(_texture, Vector2(STICK_SCALE, STICK_SCALE), Vector2(-_sprite_w / 2.0, -_sprite_h) * STICK_SCALE, 0)
	_highlight.visible = false
	add_child(_highlight)


func set_highlighted(on: bool) -> void:
	if _highlight:
		_highlight.visible = on


func distance_to(p: Vector2) -> float:
	return global_position.distance_to(p)


func is_on_stick(point: Vector2) -> bool:
	## Is `point` (world coords) over the stick's visible silhouette?
	if _hull.size() < 3:
		return false
	return Geometry2D.is_point_in_polygon(point - global_position, _hull)


func collect() -> void:
	## Picked up — hide and free the node (the world spawns a replacement).
	remove_from_group("sticks")
	set_highlighted(false)
	visible = false
	queue_free()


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
