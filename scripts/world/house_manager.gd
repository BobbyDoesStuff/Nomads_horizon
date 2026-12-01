extends Node2D
## House building system (replaces the old block placement).
##
## Loads the 4 construction-stage images from res://house/ and exposes them so the
## player can show a ghost preview and place a house that builds over ~20 seconds.
## Each stage image is drawn at a different resolution, so every one is scaled to
## a common world footprint.

const HOUSE_SCRIPT := preload("res://scripts/world/house.gd")

const STAGE_PATHS := [
	"res://house/1-stage.png",
	"res://house/2-stage.png",
	"res://house/3-stage.png",
	"res://house/4-stage.png",
]

## World width (px) of the finished house. The stage images differ in resolution,
## so each is scaled to this footprint; this is also the collision base width.
const HOUSE_WORLD_WIDTH := 640.0

var _textures: Array = []   # Array[Texture2D] per stage
var _scales: Array = []     # Array[float] per stage
var _offsets: Array = []    # Array[Vector2] sprite offset so the base centre sits at the node origin
var _heights: Array = []    # Array[float] rendered content height in world px (for the progress bar)


func _ready() -> void:
	add_to_group("build")
	_load_stages()


func _load_stages() -> void:
	for path in STAGE_PATHS:
		var img := _load_image(path)
		if img == null:
			_textures.append(null)
			_scales.append(1.0)
			_offsets.append(Vector2.ZERO)
			_heights.append(0.0)
			continue
		var used := img.get_used_rect()
		if used.size.x <= 0 or used.size.y <= 0:
			used = Rect2i(0, 0, img.get_width(), img.get_height())
		var scale := HOUSE_WORLD_WIDTH / float(used.size.x)
		# The bottom-centre of the opaque content is the house's ground contact point.
		var base := Vector2(used.get_center().x, used.position.y + used.size.y)
		_textures.append(ImageTexture.create_from_image(img))
		_scales.append(scale)
		_offsets.append(Vector2(-base.x * scale, -base.y * scale))
		_heights.append(used.size.y * scale)


func get_stage_count() -> int:
	return _textures.size()


func stage_texture(stage: int) -> Texture2D:
	return _textures[clampi(stage, 0, _textures.size() - 1)]


func stage_scale(stage: int) -> float:
	return _scales[clampi(stage, 0, _scales.size() - 1)]


func stage_offset(stage: int) -> Vector2:
	return _offsets[clampi(stage, 0, _offsets.size() - 1)]


func stage_height(stage: int) -> float:
	return _heights[clampi(stage, 0, _heights.size() - 1)]


func place_house(world_pos: Vector2) -> Node2D:
	var house: Node2D = HOUSE_SCRIPT.new()
	get_parent().add_child(house)  # add to the y-sorted world, not this manager
	house.setup(_textures, _scales, _offsets, _heights, world_pos, HOUSE_WORLD_WIDTH)
	return house


func _load_image(path: String) -> Image:
	if not FileAccess.file_exists(path):
		push_error("[House] Missing: " + path)
		return null
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return null
	var bytes := file.get_buffer(file.get_length())
	var img := Image.new()
	if img.load_png_from_buffer(bytes) != OK:
		return null
	return img
