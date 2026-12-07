class_name BuildMenu
extends Control
## Build selection popup — an ornate frame with House and Raft options side by
## side. Each shows its resource cost (x/x) and is greyed out until the player
## has enough resources to build it.

signal option_selected(kind: String)

# Shared build costs — the player deducts these same values on placement.
const HOUSE_WOOD := 50
const HOUSE_STONE := 50
const RAFT_WOOD := 15

const FRAME_PATH := "res://assets/ui/build_frame.png"
const HOUSE_ICON_PATH := "res://assets/ui/house_icon.png"
const RAFT_ICON_PATH := "res://assets/sprites/raft.png"

const ICON_SIZE := Vector2(180, 120)

var _house_btn: Button
var _raft_btn: Button
var _house_req: Label
var _raft_req: Label


func _ready() -> void:
	visible = false
	_build()


func _build() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP

	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(center)

	# The ornate frame is the panel background; the content sits inside its interior.
	var frame := Control.new()
	frame.custom_minimum_size = Vector2(640, 360)
	frame.mouse_filter = Control.MOUSE_FILTER_IGNORE
	center.add_child(frame)

	var bg := TextureRect.new()
	bg.texture = _load_texture(FRAME_PATH)
	bg.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	bg.stretch_mode = TextureRect.STRETCH_SCALE
	bg.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	frame.add_child(bg)

	var content := MarginContainer.new()
	content.add_theme_constant_override("margin_left", 70)
	content.add_theme_constant_override("margin_right", 70)
	content.add_theme_constant_override("margin_top", 55)
	content.add_theme_constant_override("margin_bottom", 30)
	content.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	content.mouse_filter = Control.MOUSE_FILTER_IGNORE
	frame.add_child(content)

	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 40)
	row.alignment = BoxContainer.ALIGNMENT_CENTER
	row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	content.add_child(row)

	row.add_child(_make_option("house", HOUSE_ICON_PATH))
	row.add_child(_make_option("raft", RAFT_ICON_PATH))

	# Invisible clickable hitbox over the frame's own top-right X, so the drawn
	# close icon stays as the visual and just becomes interactive.
	var close_btn := Button.new()
	close_btn.name = "CloseButton"
	close_btn.flat = true
	close_btn.focus_mode = Control.FOCUS_NONE
	close_btn.custom_minimum_size = Vector2(48, 48)
	close_btn.position = Vector2(640 - 56, 4)
	close_btn.pressed.connect(close)
	frame.add_child(close_btn)


func _make_option(kind: String, icon_path: String) -> VBoxContainer:
	var box := VBoxContainer.new()
	box.custom_minimum_size = Vector2(ICON_SIZE.x, 0)
	box.add_theme_constant_override("separation", 8)
	box.mouse_filter = Control.MOUSE_FILTER_IGNORE

	var btn := Button.new()
	btn.custom_minimum_size = ICON_SIZE
	btn.icon = _load_texture(icon_path)
	btn.expand_icon = true
	btn.icon_alignment = HORIZONTAL_ALIGNMENT_CENTER
	btn.pressed.connect(_on_option.bind(kind))
	box.add_child(btn)

	var req := Label.new()
	req.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	req.add_theme_font_size_override("font_size", 14)
	req.mouse_filter = Control.MOUSE_FILTER_IGNORE
	box.add_child(req)

	if kind == "house":
		_house_btn = btn
		_house_req = req
	else:
		_raft_btn = btn
		_raft_req = req
	return box


func _on_option(kind: String) -> void:
	option_selected.emit(kind)


func _load_texture(path: String) -> Texture2D:
	if not FileAccess.file_exists(path):
		return null
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return null
	var bytes := file.get_buffer(file.get_length())
	var img := Image.new()
	if img.load_png_from_buffer(bytes) != OK:
		return null
	return ImageTexture.create_from_image(img)


func open() -> void:
	visible = true


func close() -> void:
	visible = false


func is_open() -> bool:
	return visible


func refresh(wood: int, stone: int) -> void:
	var house_ok := wood >= HOUSE_WOOD and stone >= HOUSE_STONE
	var raft_ok := wood >= RAFT_WOOD

	_house_btn.disabled = not house_ok
	_raft_btn.disabled = not raft_ok

	_house_req.text = "Wood %d/%d\nStone %d/%d" % [
		mini(wood, HOUSE_WOOD), HOUSE_WOOD, mini(stone, HOUSE_STONE), HOUSE_STONE]
	_raft_req.text = "Wood %d/%d" % [mini(wood, RAFT_WOOD), RAFT_WOOD]

	_house_req.modulate = Color(0.55, 0.95, 0.6) if house_ok else Color(1.0, 0.55, 0.5)
	_raft_req.modulate = Color(0.55, 0.95, 0.6) if raft_ok else Color(1.0, 0.55, 0.5)
