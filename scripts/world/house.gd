extends Node2D
## A house under construction — 3 stages while building (one every STAGE_TIME
## seconds), then the 4th/final stage once the build completes. A progress bar sits
## on top, exactly like the wood-cutting bar on a resource node, and fills over the
## whole build.

const STAGE_COUNT := 4       # total images (1-stage .. 4-stage)
const BUILD_STAGES := 3      # stages shown during construction (1, 2, 3)
const STAGE_TIME := 7.0      # seconds per construction stage
const BUILD_TIME := BUILD_STAGES * STAGE_TIME  # 21s; the final stage shows at completion

var _textures: Array = []
var _scales: Array = []
var _offsets: Array = []
var _heights: Array = []
var _footprint_width: float = 640.0

var _sprite: Sprite2D
var _bar: ProgressBar
var _elapsed: float = 0.0
var _stage: int = 0
var _built: bool = false


func setup(textures: Array, scales: Array, offsets: Array, heights: Array, world_pos: Vector2, footprint_width: float) -> void:
	_textures = textures
	_scales = scales
	_offsets = offsets
	_heights = heights
	_footprint_width = footprint_width
	global_position = world_pos
	add_to_group("houses")

	_sprite = Sprite2D.new()
	_sprite.name = "Sprite"
	_sprite.centered = false
	_sprite.z_index = 0
	add_child(_sprite)

	_bar = _make_progress_bar()
	add_child(_bar)

	_apply_stage(0)
	_bar.value = 0.0
	_bar.visible = true


func _process(delta: float) -> void:
	if _built or _sprite == null or _bar == null:
		return
	_elapsed += delta
	_bar.value = _elapsed
	# Three construction stages advance every STAGE_TIME; the 4th is the finished
	# house shown once the build completes.
	var stage := mini(int(_elapsed / STAGE_TIME), BUILD_STAGES - 1)
	if stage != _stage:
		_stage = stage
		_apply_stage(stage)
	if _elapsed >= BUILD_TIME:
		_finish()


func _apply_stage(stage: int) -> void:
	if _sprite == null or _textures.is_empty():
		return
	_sprite.texture = _textures[stage]
	var s: float = _scales[stage]
	_sprite.scale = Vector2(s, s)
	_sprite.position = _offsets[stage]


func is_built() -> bool:
	return _built


func _finish() -> void:
	_built = true
	_apply_stage(STAGE_COUNT - 1)  # show the final (4-stage) house
	_bar.visible = false
	_add_collision()


func _add_collision() -> void:
	# A diamond footprint at the base (same shape the old blocks used) so the
	# finished house blocks the player from walking through it. Sized to cover the
	# house's full rendered height, not just the base — otherwise the player could
	# walk into the upper part of the sprite.
	var body := StaticBody2D.new()
	body.collision_layer = 1
	body.collision_mask = 0
	var shape := CollisionShape2D.new()
	var poly := ConvexPolygonShape2D.new()
	var hw := _footprint_width * 0.5
	var height: float = float(_heights[STAGE_COUNT - 1]) if _heights.size() > 0 else _footprint_width
	var mid: float = -height * 0.5
	poly.points = PackedVector2Array([
		Vector2(0.0, -height), Vector2(hw, mid), Vector2(0.0, 0.0), Vector2(-hw, mid),
	])
	shape.shape = poly
	body.add_child(shape)
	add_child(body)


func _make_progress_bar() -> ProgressBar:
	var bar := ProgressBar.new()
	bar.name = "BuildProgress"
	bar.min_value = 0
	bar.max_value = BUILD_TIME
	bar.value = 0
	bar.show_percentage = false
	bar.custom_minimum_size = Vector2(80, 10)
	# Place it above the tallest stage so it stays visible for the whole build.
	var top := 0.0
	for h in _heights:
		top = maxf(top, h)
	bar.position = Vector2(-40, -top - 26)
	bar.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var fill := StyleBoxFlat.new()
	fill.bg_color = Color(0.55, 0.35, 0.15, 1.0)  # wood-brown, matching resource bars
	bar.add_theme_stylebox_override("fill", fill)
	var bg := StyleBoxFlat.new()
	bg.bg_color = Color(0.0, 0.0, 0.0, 0.6)
	bg.set_border_width_all(1)
	bg.border_color = Color(1.0, 1.0, 1.0, 0.5)
	bar.add_theme_stylebox_override("background", bg)
	return bar
