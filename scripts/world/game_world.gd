extends Node2D
## Game world — spawns players, syncs positions, manages the tile map.

const PLAYER_SCENE := preload("res://scenes/player.tscn")
const TILE_DIR     := "res://assets/tiles"
const HEALTH_SYNC_INTERVAL := 0.5
const CELL := 48
const AGENT := 48
const WATER_RES := 4   # fine water-mask resolution (pixels per cell)
const DIST_RES := 8    # water-distance field resolution (pixels per cell)
const SQRT2 := 1.41421356237
const MAP_WIDTH := 7000
const MAP_HEIGHT := 4083
const ISLAND_SEED_DEFAULT := 12345
const WORLD_CACHE_VERSION := 11   # 11: sand extends past the waterline (underwater shelf)
const WORLD_CACHE_DIR := "user://world_cache"
const INTEREST_RADIUS := 2000.0   # world px — only peers within this range get per-player updates
const WATER_SHADER := preload("res://assets/shaders/water.gdshader")
const RIPPLE_SCRIPT := preload("res://scripts/effects/ripple.gd")
const RESOURCE_SCRIPT := preload("res://scripts/world/resource_node.gd")
const BUILD_SCRIPT := preload("res://scripts/world/house_manager.gd")
const CAMPFIRE_SCRIPT := preload("res://scripts/world/campfire.gd")
const ISLAND_GEN := preload("res://scripts/world/island_generator.gd")
const RAFT_SCRIPT := preload("res://scripts/world/raft.gd")
const STICK_SCRIPT := preload("res://scripts/world/stick.gd")
const STICK_COUNT := 5   # sticks scattered on the island at any time

# Island seed. 0 -> a fixed default so single-player, the dedicated server and
# every client all generate the same island (like the old baked PNG did). In the
# multi-island future this seed comes from each island's metadata instead.
@export var island_seed: int = 0

var _remote_players: Dictionary = {}
var _player_names:   Dictionary = {}   # peer_id -> display name (server only)
var _spawned:         bool      = false
var _map_bounds:      Rect2              # world-coord bounds of the background
var _bg_image:        Image     = null   # for alpha-sampling walkability
var _minimap_image:   Image     = null   # small island thumbnail for the HUD minimap
var _health_sync_timer: float  = 0.0
var _astar_grid: AStarGrid2D = null
var _gc: int = 0
var _gr: int = 0
var _prects: Array = []        # inflated obstacle rects for the grid
var _water_fine: PackedByteArray = PackedByteArray()  # 0=land, 1=water (fine resolution)
var _water_mask: PackedByteArray = PackedByteArray()  # low-res water mask from the island generator
var _low_res_image:  Image     = null   # pre-upscale island image, saved to the disk cache
var _water_w: int = 0
var _water_h: int = 0
var _water_dist: PackedFloat32Array = PackedFloat32Array()  # distance-to-water field (DIST_RES cells)
var _shore_dist: PackedFloat32Array = PackedFloat32Array()  # distance-to-shore field, for water depth (DIST_RES cells)
var _shore_max: float = 1.0          # deepest water distance, used to normalize depth
var _dist_w: int = 0
var _dist_h: int = 0
var _water_mat: ShaderMaterial = null
var _nav_ready: bool = false
var _house_seq: int = 0        # per-peer counter for unique house ids
var _raft_seq: int = 0         # per-peer counter for unique player-built raft ids
var _stick_seq: int = 0        # per-peer counter for unique stick ids (initial spawn)
var _respawn_rng: RandomNumberGenerator = null   # server-side stick respawn positions
var _cached: bool = false      # whether this run's island came from the disk cache
var _loading: CanvasLayer = null
var _loading_label: Label = null
var _loading_bar: ProgressBar = null
var _bench_in: int = 0     # position updates received (benchmark)
var _bench_out: int = 0    # position broadcasts sent (benchmark)
var _bench_log: float = 0.0


func _ready() -> void:
	y_sort_enabled = true   # draw by Y position — lower = behind, higher = in front
	_respawn_rng = RandomNumberGenerator.new()
	_respawn_rng.randomize()
	_set_loading("Preparing world...", 0.0)
	await get_tree().process_frame
	await _setup_map_async()
	_setup_hud()
	_hide_loading()

	await get_tree().process_frame
	_spawn_my_player()

	if multiplayer.multiplayer_peer == null:
		return

	if NetworkManager.is_server:
		multiplayer.peer_connected.connect(_on_peer_connected)
		multiplayer.peer_disconnected.connect(_on_peer_disconnected)


func _physics_process(delta: float) -> void:
	if not NetworkManager.is_server:
		return
	_server_health_tick(delta)


# Server-authoritative health: regen every player + periodic broadcast to clients.
func _server_health_tick(delta: float) -> void:
	for child in get_children():
		if child is CharacterBody2D:
			child.tick_regen(delta)
	_health_sync_timer += delta
	if _health_sync_timer >= HEALTH_SYNC_INTERVAL:
		_health_sync_timer = 0.0
		for child in get_children():
			if child is CharacterBody2D:
				var pid := child.name.to_int()
				for other_id in _nearby_peers(pid):
					_broadcast_health.rpc_id(other_id, pid, child.health)

	# Benchmark logging (only when BENCH env var is set).
	if OS.get_environment("BENCH") != "":
		_bench_log += delta
		if _bench_log >= 5.0:
			var ratio := float(_bench_out) / maxf(1.0, float(_bench_in))
			print("[BENCH] peers=%d  in=%.0f/s  out=%.0f/s  out/in=%.2f" % [
				multiplayer.get_peers().size(), _bench_in / _bench_log, _bench_out / _bench_log, ratio])
			_bench_in = 0
			_bench_out = 0
			_bench_log = 0.0


# ------------------------------------------------------------------ loading screen
func _make_loading_screen() -> void:
	_loading = CanvasLayer.new()
	_loading.name = "LoadingScreen"
	_loading.layer = 100
	add_child(_loading)

	var root := Control.new()
	root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_loading.add_child(root)

	var dim := ColorRect.new()
	dim.color = Color(0.03, 0.03, 0.06, 0.92)
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	root.add_child(dim)

	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	root.add_child(center)

	var vbox := VBoxContainer.new()
	vbox.custom_minimum_size = Vector2(380, 0)
	vbox.add_theme_constant_override("separation", 14)
	center.add_child(vbox)

	_loading_label = Label.new()
	_loading_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_loading_label.add_theme_font_size_override("font_size", 20)
	_loading_label.add_theme_color_override("font_color", Color(0.9, 0.88, 0.82))
	vbox.add_child(_loading_label)

	_loading_bar = ProgressBar.new()
	_loading_bar.min_value = 0.0
	_loading_bar.max_value = 100.0
	_loading_bar.show_percentage = false
	_loading_bar.custom_minimum_size = Vector2(0, 14)
	vbox.add_child(_loading_bar)


func _set_loading(text: String, progress: float) -> void:
	if _is_dedicated_server():
		return
	if _loading == null:
		_make_loading_screen()
	_loading_label.text = text
	_loading_bar.value = progress * 100.0


func _hide_loading() -> void:
	if _loading:
		_loading.queue_free()
		_loading = null
		_loading_label = null
		_loading_bar = null


func _is_dedicated_server() -> bool:
	# True only for the headless authoritative server (server_main.tscn), not for
	# a hosted game or a client.
	return NetworkManager.is_dedicated_server


func _setup_headless_server() -> void:
	# Dedicated server: no island image, no sprites, no nav/pathfinding — only the
	# minimal logical state the relay needs. This avoids generating/holding the
	# ~114 MB background and every rendering asset on a box that never renders.
	_map_bounds = Rect2(0, 0, MAP_WIDTH, MAP_HEIGHT)
	_place_resource("flora/Dense Trees - size 2 - 2x2A.png", Vector2(2000, 1500), Vector2(200, 120), "Tree_0", "wood")
	_place_resource("flora/Dense Trees - size 3 - 3x3A.png", Vector2(5000, 1400), Vector2(260, 160), "Tree_1", "wood")
	_place_resource("flora/Dense Trees - size 2 - 2x2B.png", Vector2(2400, 2700), Vector2(200, 120), "Tree_2", "wood")
	_place_resource("rocks/Rocky Cover - Size 1A.png", Vector2(3000, 900), Vector2(140, 100), "Rock_0", "stone")
	_place_resource("rocks/Rocky Cover - Size 2A.png", Vector2(5200, 2200), Vector2(220, 140), "Rock_1", "stone")
	_place_resource("rocks/Rocky Cover - Size 3A.png", Vector2(1800, 2400), Vector2(280, 180), "Rock_2", "stone")
	# Clients generate STICK_COUNT sticks from the island seed; the headless
	# server only relays collections and respawns, so it reserves those ids so its
	# respawn ids never collide with the clients' initial sticks.
	_stick_seq = STICK_COUNT
	_setup_build()
	print("[World] Dedicated server — headless (skipped island/nav/rendering)")


# ------------------------------------------------------------------ map building
func _setup_map_async() -> void:
	if _is_dedicated_server():
		_setup_headless_server()
		return
	var t0 := Time.get_ticks_msec()

	# Kick off island generation / cache-load on a worker thread.
	_set_loading("Generating island...", 0.05)
	await get_tree().process_frame
	var island_task := WorkerThreadPool.add_task(_island_task)

	# Place fixed-position objects on the main thread while the island generates.
	_set_loading("Placing objects...", 0.35)
	await get_tree().process_frame
	_place_path("Muddy Road NWxSE A.png", Vector2(2500, 1500))
	_place_path("Muddy Road NWxSE B.png", Vector2(4500, 2600))
	_place_path("Muddy Road NExSW A.png", Vector2(4500, 1500))
	_place_path("Muddy Road NExSW B.png", Vector2(2500, 2600))
	_place_path("Muddy Road Xroad.png",    Vector2(3500, 2041))
	_place_path("Muddy Road E Bend.png",   Vector2(5500, 2000))

	_place_resource("flora/Dense Trees - size 2 - 2x2A.png", Vector2(2000, 1500), Vector2(200, 120), "Tree_0", "wood")
	_place_resource("flora/Dense Trees - size 3 - 3x3A.png", Vector2(5000, 1400), Vector2(260, 160), "Tree_1", "wood")
	_place_obstacle("flora/Dense Flora - size 1 - 2x2A.png", Vector2(4500, 2600), Vector2(160, 120))
	_place_resource("flora/Dense Trees - size 2 - 2x2B.png", Vector2(2400, 2700), Vector2(200, 120), "Tree_2", "wood")
	_place_resource("rocks/Rocky Cover - Size 1A.png", Vector2(3000, 900), Vector2(140, 100), "Rock_0", "stone")
	_place_resource("rocks/Rocky Cover - Size 2A.png", Vector2(5200, 2200), Vector2(220, 140), "Rock_1", "stone")
	_place_resource("rocks/Rocky Cover - Size 3A.png", Vector2(1800, 2400), Vector2(280, 180), "Rock_2", "stone")
	_place_obstacle("infrastructure/Small Crates 1A.png",     Vector2(4000, 3200), Vector2(100, 60))
	_place_obstacle("infrastructure/Tent A.a - Green.png",    Vector2(2800, 2000), Vector2(110, 80))
	_place_obstacle("infrastructure/Sandbags E-W - Tan.png",  Vector2(4600, 1900), Vector2(130, 40))
	_place_obstacle("infrastructure/Concrete Foundation A.png", Vector2(3500, 700), Vector2(180, 120))
	_place_obstacle("structures/Prefab Building - Size 1A.png", Vector2(5400, 2000), Vector2(180, 130))
	_place_obstacle("structures/Prefab Wall NW - 2x1 - Size 1.png", Vector2(1600, 2100), Vector2(160, 40))
	_place_obstacle("structures/Rubble 2x2A.png",              Vector2(3700, 3400), Vector2(180, 140))
	_setup_build()

	# The island is needed from here on.
	WorkerThreadPool.wait_for_task_completion(island_task)
	if _bg_image:
		# Render the generated island as a single sprite (ocean is transparent,
		# so the water shader fills it in below the alpha threshold).
		var bg := Sprite2D.new()
		bg.name = "MapBackground"
		bg.texture = ImageTexture.create_from_image(_bg_image)
		bg.centered = false   # top-left at (0,0); world coords = pixel coords
		bg.z_index = -1000
		_water_mat = ShaderMaterial.new()
		_water_mat.shader = WATER_SHADER
		_water_mat.set_shader_parameter("world_size", _map_bounds.size)
		bg.material = _water_mat
		add_child(bg)
		if _cached:
			print("[World] Island loaded from cache — ", _bg_image.get_width(), "x", _bg_image.get_height())
		else:
			print("[World] Island generated — ", _bg_image.get_width(), "x", _bg_image.get_height())

	_set_loading("Building navigation...", 0.8)
	await get_tree().process_frame
	_place_campfire()
	_build_navigation()
	_setup_water_tides()
	if not _cached:
		_save_world_cache()
	_spawn_sticks()
	_bg_image = null  # free the ~114 MB source image now that the grid is built
	_low_res_image = null
	_set_loading("Ready!", 1.0)
	print("[World] Map built (", Time.get_ticks_msec() - t0, " ms)")


func _island_task() -> void:
	## Runs on a worker thread. Computes the island (or loads it from cache) into
	## members. Pure image work only — never touches the scene tree.
	_cached = _load_world_cache()
	if not _cached:
		_bg_image = _generate_island_image()
	if _bg_image:
		_map_bounds = Rect2(0, 0, _bg_image.get_width(), _bg_image.get_height())
		# Minimap from the low-res island (same shape, avoids a 114 MB duplicate).
		if _low_res_image:
			_minimap_image = _low_res_image.duplicate()
		else:
			_minimap_image = _bg_image.duplicate()
		_minimap_image.resize(256, 150, Image.INTERPOLATE_BILINEAR)


func _generate_island_image() -> Image:
	## Seed-based, deterministic island. 0 -> a fixed default so every peer and
	## the server agree on the same map without any network exchange (like the
	## baked PNG). A non-zero island_seed overrides it.
	var seed := _cache_seed()
	# The old painted map supplies the terrain colour; the generated island
	# supplies the (organic) shape. Its rhombus coastline is discarded.
	var base: Image = _load_image(TILE_DIR + "/background.png")
	# gen_scale matches WATER_RES, so the returned water mask is already at the
	# exact resolution the world's is_water() needs.
	var gen_scale := 1.0 / WATER_RES
	var result: Dictionary = ISLAND_GEN.generate_island_image(MAP_WIDTH, MAP_HEIGHT, seed, base, 1.0, gen_scale)
	var img: Image = result.get("image")
	_low_res_image = result.get("low_res_image")
	_water_mask = result.get("water_mask", PackedByteArray())
	if img == null:
		push_warning("[World] Island generation failed — falling back to baked PNG")
		img = _load_image(TILE_DIR + "/background.png")
		_low_res_image = null
		_water_mask = PackedByteArray()
	return img


func _cache_seed() -> int:
	return island_seed if island_seed != 0 else ISLAND_SEED_DEFAULT


func _cache_path() -> String:
	return "%s/seed_%d_%dx%d.bin" % [WORLD_CACHE_DIR, _cache_seed(), MAP_WIDTH, MAP_HEIGHT]


func _load_world_cache() -> bool:
	## Rebuild the island + nav fields from a previous run instead of recomputing.
	var f := FileAccess.open(_cache_path(), FileAccess.READ)
	if f == null:
		return false
	var data: Variant = f.get_var()
	f.close()
	if typeof(data) != TYPE_DICTIONARY:
		return false
	var d: Dictionary = data
	if d.get("version") != WORLD_CACHE_VERSION or d.get("seed") != _cache_seed() \
			or d.get("width") != MAP_WIDTH or d.get("height") != MAP_HEIGHT:
		return false
	var png: PackedByteArray = d.get("low_res_png", PackedByteArray())
	var mask: PackedByteArray = d.get("water_mask", PackedByteArray())
	var wdist: PackedFloat32Array = d.get("water_dist", PackedFloat32Array())
	var sdist: PackedFloat32Array = d.get("shore_dist", PackedFloat32Array())
	if png.is_empty() or mask.is_empty() or wdist.is_empty() or sdist.is_empty():
		return false
	var low := Image.new()
	if low.load_png_from_buffer(png) != OK:
		return false
	_low_res_image = low.duplicate()  # keep the low-res copy for the minimap
	low.resize(MAP_WIDTH, MAP_HEIGHT, Image.INTERPOLATE_BILINEAR)
	# Commit only once everything has validated.
	_bg_image = low
	_water_mask = mask
	_water_dist = wdist
	_shore_dist = sdist
	_shore_max = d.get("shore_max", 1.0)
	_dist_w = d.get("dist_w", 0)
	_dist_h = d.get("dist_h", 0)
	return true


func _save_world_cache() -> void:
	## Persist the deterministic generation outputs so later launches skip the
	## island noise loop and the two distance-field passes.
	if _low_res_image == null or _water_mask.is_empty() or _water_dist.is_empty():
		return
	DirAccess.make_dir_recursive_absolute(WORLD_CACHE_DIR)
	var data := {
		"version": WORLD_CACHE_VERSION,
		"seed": _cache_seed(),
		"width": MAP_WIDTH,
		"height": MAP_HEIGHT,
		"low_res_png": _low_res_image.save_png_to_buffer(),
		"water_mask": _water_mask,
		"water_dist": _water_dist,
		"shore_dist": _shore_dist,
		"shore_max": _shore_max,
		"dist_w": _dist_w,
		"dist_h": _dist_h,
	}
	var f := FileAccess.open(_cache_path(), FileAccess.WRITE)
	if f == null:
		push_warning("[World] Could not write world cache: %s" % _cache_path())
		return
	f.store_var(data)
	f.close()
	print("[World] Cached world to ", _cache_path())


func get_map_size() -> Vector2:
	return _map_bounds.size


func get_minimap_image() -> Image:
	return _minimap_image


func _setup_hud() -> void:
	if _is_dedicated_server():
		return
	# Don't add a second HUD if world_generator already added one
	if get_tree().get_first_node_in_group("hud_group"):
		return
	var hud_scene := load("res://scenes/ui/hud.tscn")
	if hud_scene:
		var hud: Node = hud_scene.instantiate()
		hud.add_to_group("hud_group")
		add_child(hud)


func _add_sprite(img_path: String, pos: Vector2, z: int, center: bool = true) -> Sprite2D:
	var img := _load_image(img_path)
	if img == null:
		return null
	var tex := ImageTexture.create_from_image(img)
	var s := Sprite2D.new()
	s.texture = tex
	s.global_position = pos
	s.centered = center
	s.z_index = z
	add_child(s)
	return s


func _place_path(filename: String, pos: Vector2) -> void:
	_add_sprite(TILE_DIR + "/path_tiles/" + filename, pos, -1)  # below objects so roads never draw over characters


func _place_obstacle(rel_path: String, pos: Vector2, collision_size: Vector2) -> void:
	## Places an obstacle with a StaticBody2D + collision shape.
	## The sprite is non-centered so its origin is at the base for Y-sorting.
	var img := _load_image(TILE_DIR + "/obstacles/" + rel_path)
	if img == null:
		return

	var body := StaticBody2D.new()
	body.name = "Obstacle_" + rel_path.get_file().get_basename()
	body.global_position = pos
	body.collision_layer = 1
	body.collision_mask = 0
	add_child(body)

	# Sprite with origin at base centre (not centred) for correct Y-sorting
	var tex := ImageTexture.create_from_image(img)
	var sprite := Sprite2D.new()
	sprite.texture = tex
	sprite.centered = false
	sprite.position = Vector2(-img.get_width() / 2.0, -img.get_height())
	sprite.z_index = 0
	body.add_child(sprite)

	# Collision matches the sprite's opaque pixels (transparent background is passable).
	_add_collision_polygon(body, img, collision_size)

	# Inflated footprint for the coarse pathfinding grid.
	var inflated := collision_size + Vector2(AGENT * 2, AGENT * 2)
	_prects.append(Rect2(pos + Vector2(0, -collision_size.y / 2.0) - inflated / 2.0, inflated))


func _place_resource(rel_path: String, pos: Vector2, collision_size: Vector2, node_name: String, resource: String) -> void:
	## Places a harvestable resource node (unwalkable, same as an obstacle, but harvestable).
	var node = RESOURCE_SCRIPT.new()
	node.name = node_name
	add_child(node)
	node.setup(TILE_DIR + "/obstacles/" + rel_path, pos, collision_size, node_name, resource)

	# Inflated footprint for the coarse pathfinding grid (same as obstacles).
	var inflated := collision_size + Vector2(AGENT * 2, AGENT * 2)
	_prects.append(Rect2(pos + Vector2(0, -collision_size.y / 2.0) - inflated / 2.0, inflated))


func _place_campfire() -> void:
	## Animated campfire at the centre of the map (decorative, no collision).
	if _map_bounds.size == Vector2.ZERO:
		return
	var campfire = CAMPFIRE_SCRIPT.new()
	add_child(campfire)
	campfire.setup("res://assets/sprites/spr_campfire.png", _map_bounds.get_center())


# ------------------------------------------------------------------ sticks
func _spawn_sticks() -> void:
	## Scatter STICK_COUNT sticks at random walkable spots. Uses the island seed so
	## every peer generates the same set (no network handshake needed for the first
	## batch). Skipped on the headless server — it only relays + respawns.
	if _is_dedicated_server():
		return
	var rng := RandomNumberGenerator.new()
	rng.seed = _cache_seed()
	for i in STICK_COUNT:
		var stick_id := _next_stick_id()
		_spawn_stick(stick_id, _random_land_pos(rng))


func _spawn_stick(stick_id: String, pos: Vector2) -> void:
	if _is_dedicated_server():
		return  # headless server never renders sticks
	if get_node_or_null(stick_id):
		return  # already present (dedupe, e.g. a relayed respawn)
	var stick = STICK_SCRIPT.new()
	stick.name = stick_id
	add_child(stick)
	stick.setup("res://assets/sprites/stick.png", pos, stick_id)


func _next_stick_id() -> String:
	_stick_seq += 1
	return "Stick_%d" % _stick_seq


func _random_land_pos(rng: RandomNumberGenerator) -> Vector2:
	## A random walkable (non-water, non-obstacle) position on the island.
	for _i in 300:
		var pos := Vector2(
			rng.randf_range(80.0, MAP_WIDTH - 80.0),
			rng.randf_range(80.0, MAP_HEIGHT - 80.0))
		if _nav_ready:
			if not is_water(pos) and not _overlaps_obstacle(pos):
				return pos
		elif _is_land_core(pos):
			return pos
	return Vector2(MAP_WIDTH / 2.0, MAP_HEIGHT / 2.0)


func _overlaps_obstacle(pos: Vector2) -> bool:
	for r in _prects:
		if (r as Rect2).has_point(pos):
			return true
	return false


func _is_land_core(pos: Vector2) -> bool:
	## True when `pos` is well inside the island's elliptical core — guaranteed
	## land even at the coast's max noise amplitude. Pure math, so the headless
	## server (no island/nav) and clients agree. Radii/amplitude mirror
	## IslandGenerator.generate_island_image's defaults.
	var cx := MAP_WIDTH / 2.0
	var cy := MAP_HEIGHT / 2.0
	var ex := (pos.x - cx) / 2400.0
	var ey := (pos.y - cy) / 1400.0
	return 1.0 - ex * ex - ey * ey > 0.30   # > 0.28 coast amplitude = always land


func request_collect_stick(stick_id: String) -> void:
	## Called by the local player when they pick a stick up. The counter is the
	## player's own; here we just remove the stick everywhere and respawn one.
	_collect_stick_local(stick_id)  # remove locally first (prevents a double-pickup)
	if multiplayer.multiplayer_peer == null or multiplayer.get_peers().size() == 0:
		_respawn_stick()
		return
	if NetworkManager.is_server:
		_remove_stick.rpc(stick_id)
		_respawn_stick()
	else:
		recv_stick_collected.rpc_id(1, stick_id)


func _collect_stick_local(stick_id: String) -> void:
	var node := get_node_or_null(stick_id)
	if node and node.has_method("collect"):
		node.collect()


func _respawn_stick() -> void:
	## Server-side: replace a collected stick at a fresh random spot and tell
	## every client where it went.
	var stick_id := _next_stick_id()
	var pos := _random_land_pos(_respawn_rng)
	_spawn_stick(stick_id, pos)
	if multiplayer.multiplayer_peer != null and multiplayer.get_peers().size() > 0:
		_broadcast_stick_spawn.rpc(stick_id, pos)


@rpc("any_peer", "call_remote", "reliable")
func recv_stick_collected(stick_id: String) -> void:
	if not NetworkManager.is_server:
		return
	_collect_stick_local(stick_id)
	_remove_stick.rpc(stick_id)
	_respawn_stick()


@rpc("authority", "call_remote", "reliable")
func _remove_stick(stick_id: String) -> void:
	_collect_stick_local(stick_id)


@rpc("authority", "call_remote", "reliable")
func _broadcast_stick_spawn(stick_id: String, pos: Vector2) -> void:
	_spawn_stick(stick_id, pos)


func _setup_build() -> void:
	## Build system (house placement / construction).
	var build = BUILD_SCRIPT.new()
	build.name = "BuildManager"
	add_child(build)


# ------------------------------------------------------------------ house building
func _next_house_id() -> String:
	var pid: int = multiplayer.get_unique_id() if multiplayer.multiplayer_peer != null else 1
	_house_seq += 1
	return "house_%d_%d" % [pid, _house_seq]


func request_place_house(pos: Vector2) -> Node2D:
	## Called by the local player. Spawns the house here (so the builder has a node
	## to walk to) and relays the placement to the other peers.
	var house_id := _next_house_id()
	var house: Node2D = _spawn_house(house_id, pos)
	if house == null:
		return null
	if multiplayer.multiplayer_peer == null or multiplayer.get_peers().size() == 0:
		return house  # singleplayer
	if NetworkManager.is_server:
		_broadcast_house_spawn.rpc(house_id, pos)
	else:
		recv_house_spawn.rpc_id(1, house_id, pos)
	return house


func _spawn_house(house_id: String, pos: Vector2) -> Node2D:
	if get_node_or_null(house_id):
		return null  # already placed here (dedupe on the originating peer)
	var build := get_node_or_null("BuildManager")
	if build == null:
		return null
	var house: Node2D = build.place_house(pos)
	house.name = house_id
	return house


@rpc("any_peer", "call_remote", "reliable")
func recv_house_spawn(house_id: String, pos: Vector2) -> void:
	if not NetworkManager.is_server:
		return
	_spawn_house(house_id, pos)
	_broadcast_house_spawn.rpc(house_id, pos)


@rpc("authority", "call_remote", "reliable")
func _broadcast_house_spawn(house_id: String, pos: Vector2) -> void:
	_spawn_house(house_id, pos)


# ------------------------------------------------------------------ raft building
func _next_raft_id() -> String:
	var pid: int = multiplayer.get_unique_id() if multiplayer.multiplayer_peer != null else 1
	_raft_seq += 1
	return "raft_%d_%d" % [pid, _raft_seq]


func request_place_raft(pos: Vector2) -> Node2D:
	## Called by the local player. Spawns a raft at `pos` and relays it to peers.
	var raft_id := _next_raft_id()
	var raft: Node2D = _spawn_raft(raft_id, pos)
	if raft == null:
		return null
	if multiplayer.multiplayer_peer == null or multiplayer.get_peers().size() == 0:
		return raft  # singleplayer
	if NetworkManager.is_server:
		_broadcast_raft_spawn.rpc(raft_id, pos)
	else:
		recv_raft_spawn.rpc_id(1, raft_id, pos)
	return raft


func _spawn_raft(raft_id: String, pos: Vector2) -> Node2D:
	if get_node_or_null(raft_id):
		return null  # already placed (dedupe on the originating peer)
	var raft = RAFT_SCRIPT.new()
	raft.name = raft_id
	add_child(raft)
	raft.setup("res://assets/sprites/raft.png", pos)
	return raft


@rpc("any_peer", "call_remote", "reliable")
func recv_raft_spawn(raft_id: String, pos: Vector2) -> void:
	if not NetworkManager.is_server:
		return
	_spawn_raft(raft_id, pos)
	_broadcast_raft_spawn.rpc(raft_id, pos)


@rpc("authority", "call_remote", "reliable")
func _broadcast_raft_spawn(raft_id: String, pos: Vector2) -> void:
	_spawn_raft(raft_id, pos)


@rpc("any_peer", "call_remote", "reliable")
func recv_build_start(peer_id: int, facing: int = 0) -> void:
	if not NetworkManager.is_server:
		return
	var p := get_node_or_null(str(peer_id))
	if p:
		p.set_remote_building(true, facing)
	_broadcast_build_start.rpc(peer_id, facing)


@rpc("authority", "call_remote", "reliable")
func _broadcast_build_start(peer_id: int, facing: int = 0) -> void:
	if peer_id == multiplayer.get_unique_id():
		return
	var p := get_node_or_null(str(peer_id))
	if p:
		p.set_remote_building(true, facing)


@rpc("any_peer", "call_remote", "reliable")
func recv_build_stop(peer_id: int) -> void:
	if not NetworkManager.is_server:
		return
	var p := get_node_or_null(str(peer_id))
	if p:
		p.set_remote_building(false)
	_broadcast_build_stop.rpc(peer_id)


@rpc("authority", "call_remote", "reliable")
func _broadcast_build_stop(peer_id: int) -> void:
	if peer_id == multiplayer.get_unique_id():
		return
	var p := get_node_or_null(str(peer_id))
	if p:
		p.set_remote_building(false)


@rpc("any_peer", "call_remote", "reliable")
func recv_tool(peer_id: int, tool: int) -> void:
	if not NetworkManager.is_server:
		return
	var p := get_node_or_null(str(peer_id))
	if p:
		p.set_remote_tool(tool)
	_broadcast_tool.rpc(peer_id, tool)


@rpc("authority", "call_remote", "reliable")
func _broadcast_tool(peer_id: int, tool: int) -> void:
	if peer_id == multiplayer.get_unique_id():
		return
	var p := get_node_or_null(str(peer_id))
	if p:
		p.set_remote_tool(tool)


func _add_collision_polygon(body: StaticBody2D, img: Image, fallback_size: Vector2) -> void:
	# Build a collision outline from the sprite's opaque pixels. Read raw RGBA8
	# bytes in one call instead of per-pixel get_pixel (alpha is every 4th byte).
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
		# Fallback rectangle.
		var shape := CollisionShape2D.new()
		shape.shape = RectangleShape2D.new()
		shape.shape.size = fallback_size
		shape.position = Vector2(0, -fallback_size.y / 2.0)
		body.add_child(shape)
		return
	var hull := Geometry2D.convex_hull(points)
	var cp := CollisionPolygon2D.new()
	cp.polygon = hull
	body.add_child(cp)


func _load_image(path: String) -> Image:
	if not FileAccess.file_exists(path):
		push_error("[World] Missing: " + path)
		return null
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return null
	var bytes := file.get_buffer(file.get_length())
	var img := Image.new()
	if img.load_png_from_buffer(bytes) != OK:
		return null
	return img


# Build the walkable grid once (obstacles are static, so this never changes).
func _build_navigation() -> void:
	var t0 := Time.get_ticks_msec()

	# Finer-resolution water mask so the map edge reads as water, not land.
	# Built first so the distance-field worker can start while the A* grid builds.
	_water_w = ceili(_map_bounds.size.x / WATER_RES)
	_water_h = ceili(_map_bounds.size.y / WATER_RES)
	if _water_mask.size() > 0:
		# The island generator already produced this mask at gen_scale == 1/WATER_RES,
		# so its row width matches _water_w exactly. Copy it in and mark any cells
		# past the generated height (the map height isn't a whole multiple of
		# WATER_RES) as water.
		_water_fine = _water_mask.duplicate()
		if _water_fine.size() < _water_w * _water_h:
			_water_fine.resize(_water_w * _water_h)
			for i in range(_water_mask.size(), _water_fine.size()):
				_water_fine[i] = 1
	else:
		# Fallback: re-sample the full-res image (only used if generation failed).
		_water_fine.resize(_water_w * _water_h)
		for fy in _water_h:
			for fx in _water_w:
				var px := fx * WATER_RES + WATER_RES / 2
				var py := fy * WATER_RES + WATER_RES / 2
				var w := 0
				if _bg_image and px < _bg_image.get_width() and py < _bg_image.get_height():
					if _bg_image.get_pixel(px, py).a < 0.1:
						w = 1
				_water_fine[fy * _water_w + fx] = w

	# Distance fields are pure (they only touch the _water_*/_shore_* members),
	# so on a cache miss run them on a worker while the A* grid builds below.
	var dist_task := -1
	if _water_dist.is_empty():
		dist_task = WorkerThreadPool.add_task(_build_distance_fields)

	# Walkable A* grid (main thread, overlaps with the distance fields).
	_gc = ceili(_map_bounds.size.x / CELL)
	_gr = ceili(_map_bounds.size.y / CELL)
	_astar_grid = AStarGrid2D.new()
	_astar_grid.region = Rect2i(0, 0, _gc, _gr)
	_astar_grid.cell_size = Vector2(CELL, CELL)
	_astar_grid.diagonal_mode = AStarGrid2D.DIAGONAL_MODE_ONLY_IF_NO_OBSTACLES
	_astar_grid.update()
	for gy in _gr:
		for gx in _gc:
			var wx := gx * CELL + CELL / 2.0
			var wy := gy * CELL + CELL / 2.0
			var solid := false
			if _bg_image:
				var px := int(wx)
				var py := int(wy)
				if px < 0 or px >= _bg_image.get_width() or py < 0 or py >= _bg_image.get_height():
					solid = true
				elif _bg_image.get_pixel(px, py).a < 0.1:
					solid = true
			if not solid:
				for r in _prects:
					if (r as Rect2).has_point(Vector2(wx, wy)):
						solid = true
						break
			if solid:
				_astar_grid.set_point_solid(Vector2i(gx, gy), true)

	if dist_task >= 0:
		WorkerThreadPool.wait_for_task_completion(dist_task)

	_nav_ready = true
	print("[Nav] ", _gc, "x", _gr, " grid, ", _prects.size(), " obstacles (", Time.get_ticks_msec() - t0, " ms)")


func _build_distance_fields() -> void:
	_build_water_distance()
	_build_shore_distance()


# Build a distance-to-water field (DIST_RES px/cell) via a two-pass chamfer transform.
func _build_water_distance() -> void:
	_dist_w = ceili(_map_bounds.size.x / DIST_RES)
	_dist_h = ceili(_map_bounds.size.y / DIST_RES)
	var n := _dist_w * _dist_h
	_water_dist.resize(n)
	var inf := 1e9
	var scale := DIST_RES / WATER_RES  # water-mask cells per distance cell
	for j in _dist_h:
		for i in _dist_w:
			var fi := mini(i * scale, _water_w - 1)
			var fj := mini(j * scale, _water_h - 1)
			_water_dist[j * _dist_w + i] = 0.0 if _water_fine[fj * _water_w + fi] == 1 else inf
	# Forward pass (top-left → bottom-right)
	for j in _dist_h:
		for i in _dist_w:
			var idx := j * _dist_w + i
			if _water_dist[idx] == 0.0:
				continue
			var best: float = _water_dist[idx]
			if i > 0:
				best = minf(best, _water_dist[idx - 1] + 1.0)
			if j > 0:
				best = minf(best, _water_dist[idx - _dist_w] + 1.0)
			if i > 0 and j > 0:
				best = minf(best, _water_dist[idx - _dist_w - 1] + SQRT2)
			if i < _dist_w - 1 and j > 0:
				best = minf(best, _water_dist[idx - _dist_w + 1] + SQRT2)
			_water_dist[idx] = best
	# Backward pass (bottom-right → top-left)
	for j in range(_dist_h - 1, -1, -1):
		for i in range(_dist_w - 1, -1, -1):
			var idx := j * _dist_w + i
			if _water_dist[idx] == 0.0:
				continue
			var best: float = _water_dist[idx]
			if i < _dist_w - 1:
				best = minf(best, _water_dist[idx + 1] + 1.0)
			if j < _dist_h - 1:
				best = minf(best, _water_dist[idx + _dist_w] + 1.0)
			if i < _dist_w - 1 and j < _dist_h - 1:
				best = minf(best, _water_dist[idx + _dist_w + 1] + SQRT2)
			if i > 0 and j < _dist_h - 1:
				best = minf(best, _water_dist[idx + _dist_w - 1] + SQRT2)
			_water_dist[idx] = best


# Build a distance-to-land field (DIST_RES px/cell) via a two-pass chamfer transform.
# The inverse of _build_water_distance: water cells hold their distance to the
# nearest shore, which is exactly what water *depth* needs (0 at the shore, max
# at the deepest/most isolated water). Euclidean, so no rhombus artifact.
func _build_shore_distance() -> void:
	_shore_dist.resize(_dist_w * _dist_h)
	var inf := 1e9
	var scale := DIST_RES / WATER_RES  # water-mask cells per distance cell
	for j in _dist_h:
		for i in _dist_w:
			var fi := mini(i * scale, _water_w - 1)
			var fj := mini(j * scale, _water_h - 1)
			# Seed land (water_fine==0) as distance 0 — the shoreline.
			_shore_dist[j * _dist_w + i] = 0.0 if _water_fine[fj * _water_w + fi] == 0 else inf
	# Forward pass (top-left → bottom-right)
	for j in _dist_h:
		for i in _dist_w:
			var idx := j * _dist_w + i
			if _shore_dist[idx] == 0.0:
				continue
			var best: float = _shore_dist[idx]
			if i > 0:
				best = minf(best, _shore_dist[idx - 1] + 1.0)
			if j > 0:
				best = minf(best, _shore_dist[idx - _dist_w] + 1.0)
			if i > 0 and j > 0:
				best = minf(best, _shore_dist[idx - _dist_w - 1] + SQRT2)
			if i < _dist_w - 1 and j > 0:
				best = minf(best, _shore_dist[idx - _dist_w + 1] + SQRT2)
			_shore_dist[idx] = best
	# Backward pass (bottom-right → top-left)
	for j in range(_dist_h - 1, -1, -1):
		for i in range(_dist_w - 1, -1, -1):
			var idx := j * _dist_w + i
			if _shore_dist[idx] == 0.0:
				continue
			var best: float = _shore_dist[idx]
			if i < _dist_w - 1:
				best = minf(best, _shore_dist[idx + 1] + 1.0)
			if j < _dist_h - 1:
				best = minf(best, _shore_dist[idx + _dist_w] + 1.0)
			if i < _dist_w - 1 and j < _dist_h - 1:
				best = minf(best, _shore_dist[idx + _dist_w + 1] + SQRT2)
			if i > 0 and j < _dist_h - 1:
				best = minf(best, _shore_dist[idx + _dist_w - 1] + SQRT2)
			_shore_dist[idx] = best
	# Normalization target: the deepest water (farthest from any land).
	_shore_max = 0.0
	for v in _shore_dist:
		if v > _shore_max and not is_inf(v):
			_shore_max = v
	if _shore_max <= 0.0:
		_shore_max = 1.0


# ------------------------------------------------------------------ walkability / bounds
func is_in_bounds(pos: Vector2) -> bool:
	if _map_bounds.size == Vector2.ZERO:
		return true
	return pos.x >= 0 and pos.y >= 0 and pos.x <= _map_bounds.size.x and pos.y <= _map_bounds.size.y


func is_water(pos: Vector2) -> bool:
	if not _nav_ready:
		return false
	var fx := clampi(int(pos.x / WATER_RES), 0, _water_w - 1)
	var fy := clampi(int(pos.y / WATER_RES), 0, _water_h - 1)
	return _water_fine[fy * _water_w + fx] == 1


func get_water_depth(pos: Vector2) -> float:
	if not _nav_ready or _shore_dist.is_empty():
		return 0.0
	if not is_water(pos):
		return 0.0
	# Euclidean distance from this water cell to the nearest shore, normalized so
	# depth is 0 at the shoreline and 1 at the deepest water.
	var i := clampi(int(pos.x / DIST_RES), 0, _dist_w - 1)
	var j := clampi(int(pos.y / DIST_RES), 0, _dist_h - 1)
	return clampf(_shore_dist[j * _dist_w + i] / _shore_max, 0.0, 1.0)


func distance_to_water(pos: Vector2) -> float:
	## Distance in world pixels from `pos` to the nearest water (0 if in water).
	if not _nav_ready or _water_dist.is_empty():
		return 0.0
	var i := clampi(int(pos.x / DIST_RES), 0, _dist_w - 1)
	var j := clampi(int(pos.y / DIST_RES), 0, _dist_h - 1)
	return _water_dist[j * _dist_w + i] * DIST_RES


func direction_to_water(pos: Vector2) -> Vector2:
	## Normalized direction from `pos` toward the nearest water (ZERO if in water).
	if not _nav_ready or _water_dist.is_empty():
		return Vector2.ZERO
	var i := clampi(int(pos.x / DIST_RES), 0, _dist_w - 1)
	var j := clampi(int(pos.y / DIST_RES), 0, _dist_h - 1)
	if _water_dist[j * _dist_w + i] == 0.0:
		return Vector2.ZERO  # already in water — no outward direction
	var ip := clampi(i + 1, 0, _dist_w - 1)
	var im := clampi(i - 1, 0, _dist_w - 1)
	var jp := clampi(j + 1, 0, _dist_h - 1)
	var jm := clampi(j - 1, 0, _dist_h - 1)
	var gx := _water_dist[j * _dist_w + ip] - _water_dist[j * _dist_w + im]
	var gy := _water_dist[jp * _dist_w + i] - _water_dist[jm * _dist_w + i]
	var dir := Vector2(-gx, -gy)  # toward decreasing distance = toward water
	if dir.length_squared() < 0.0001:
		return Vector2.ZERO
	return dir.normalized()


func set_water_highlight(pos: Vector2, radius: float) -> void:
	if _water_mat:
		_water_mat.set_shader_parameter("highlight_pos", pos / _map_bounds.size)
		_water_mat.set_shader_parameter("highlight_radius", radius)


func _setup_water_tides() -> void:
	## Pass a signed distance-to-shore field to the water shader so it can animate
	## a realistic tide (waterline washing in/out) without any per-frame CPU cost.
	if _water_mat == null:
		return
	var sdf := _make_shore_sdf_texture()
	if sdf != null:
		_water_mat.set_shader_parameter("shore_sdf", sdf)


func _make_shore_sdf_texture() -> ImageTexture:
	## Signed distance to the shoreline (world px): positive on land, negative in
	## water, 0 at the shore. Reuses the distance fields already built for nav.
	if _dist_w <= 0 or _dist_h <= 0 or _water_dist.is_empty() or _shore_dist.is_empty():
		return null
	var img := Image.create(_dist_w, _dist_h, false, Image.FORMAT_RF)
	for j in _dist_h:
		for i in _dist_w:
			var idx := j * _dist_w + i
			var sdf := (_water_dist[idx] - _shore_dist[idx]) * DIST_RES
			img.set_pixel(i, j, Color(sdf, 0.0, 0.0))
	return ImageTexture.create_from_image(img)


func spawn_ripple(pos: Vector2) -> void:
	var ripple: Node2D = RIPPLE_SCRIPT.new() as Node2D
	ripple.position = pos
	add_child(ripple)


# ------------------------------------------------------------------ spawn helpers
func _spawn_my_player() -> void:
	if _spawned:
		return
	_spawned = true

	var id: int = multiplayer.get_unique_id() if multiplayer.multiplayer_peer != null else 1
	var pname: String = GameManager.player_name
	if pname.is_empty():
		pname = "Player"
	if NetworkManager.is_server:
		_player_names[id] = pname
	var player := _make_player(id, pname)
	player.set_multiplayer_authority(id)
	add_child(player)
	player.global_position = _find_spawn_pos()


func _find_spawn_pos() -> Vector2:
	# Spawn at the centre of the map.
	if _map_bounds.size != Vector2.ZERO:
		return _map_bounds.get_center()
	return Vector2(3500, 2041)


func _make_player(peer_id: int, player_name: String = "") -> CharacterBody2D:
	var p := PLAYER_SCENE.instantiate()
	p.name = str(peer_id)
	p.player_name = player_name
	return p


# ------------------------------------------------------------------ peer lifecycle
func _on_peer_connected(id: int) -> void:
	print("[World] Peer %d connected" % id)


func _on_peer_disconnected(id: int) -> void:
	print("[World] Peer %d left" % id)
	_player_names.erase(id)
	_remove_player(id)
	_remove_player.rpc(id)


# ------------------------------------------------------------------ RPC: new client signals ready
@rpc("any_peer", "call_remote", "reliable")
func _new_client_ready(new_name: String = "") -> void:
	if not NetworkManager.is_server:
		return
	var new_id := multiplayer.get_remote_sender_id()
	if new_name.is_empty():
		new_name = "Player"
	_player_names[new_id] = new_name
	print("[World] Client %d ready (%s) — syncing all players" % [new_id, new_name])

	for child in get_children():
		if child is CharacterBody2D:
			var pid := child.name.to_int()
			if pid != new_id:
				_spawn_on_client.rpc_id(new_id, pid, child.global_position, _player_names.get(pid, ""))

	var new_pos := _find_spawn_pos()
	_tell_clients_to_spawn.rpc(new_id, new_pos, new_name)
	_spawn_remote_locally(new_id, new_pos, new_name)


# ------------------------------------------------------------------ RPCs
@rpc("authority", "call_remote", "reliable")
func _spawn_on_client(peer_id: int, pos: Vector2, player_name: String = "") -> void:
	_spawn_remote_locally(peer_id, pos, player_name)


@rpc("authority", "call_remote", "reliable")
func _tell_clients_to_spawn(peer_id: int, pos: Vector2, player_name: String = "") -> void:
	_spawn_remote_locally(peer_id, pos, player_name)


func _spawn_remote_locally(peer_id: int, pos: Vector2, player_name: String = "") -> void:
	if peer_id == multiplayer.get_unique_id():
		return
	if _remote_players.has(peer_id):
		return
	print("[World] Spawning remote player %d (%s)" % [peer_id, player_name])
	var player := _make_player(peer_id, player_name)
	player.set_multiplayer_authority(peer_id)
	player.global_position = pos
	add_child(player)
	_remote_players[peer_id] = player


@rpc("authority", "call_remote", "reliable")
func _remove_player(peer_id: int) -> void:
	if _remote_players.has(peer_id):
		_remote_players[peer_id].queue_free()
		_remote_players.erase(peer_id)
	var node := get_node_or_null(str(peer_id))
	if node:
		node.queue_free()


# ------------------------------------------------------------------ position + facing sync
# Interest management: a peer only receives updates for players within
# INTEREST_RADIUS of them, instead of everyone broadcasting to everyone (O(N²)).
func _nearby_peers(peer_id: int) -> Array:
	var src := get_node_or_null(str(peer_id))
	var result: Array = []
	for other_id in multiplayer.get_peers():
		if other_id == peer_id:
			continue
		var dst := get_node_or_null(str(other_id))
		if src == null or dst == null:
			result.append(other_id)  # unknown position — include to be safe
			continue
		if src.global_position.distance_to(dst.global_position) <= INTEREST_RADIUS:
			result.append(other_id)
	return result


func _broadcast_position_nearby(peer_id: int, pos: Vector2, vel: Vector2, facing: int) -> void:
	for other_id in _nearby_peers(peer_id):
		_broadcast_position.rpc_id(other_id, peer_id, pos, vel, facing)
		_bench_out += 1


@rpc("any_peer", "call_remote", "unreliable")
func recv_position(peer_id: int, pos: Vector2, vel: Vector2, facing: int = 0) -> void:
	if not NetworkManager.is_server:
		return
	_bench_in += 1
	var p := get_node_or_null(str(peer_id))
	if p:
		p.add_snapshot(pos)
		p._remote_vel = vel
		p._facing_dir = facing
	_broadcast_position_nearby(peer_id, pos, vel, facing)


@rpc("authority", "call_remote", "unreliable")
func _broadcast_position(peer_id: int, pos: Vector2, vel: Vector2, facing: int = 0) -> void:
	if peer_id == multiplayer.get_unique_id():
		return
	var p := get_node_or_null(str(peer_id))
	if p:
		p.add_snapshot(pos)
		p._remote_vel = vel
		p._facing_dir = facing


# ------------------------------------------------------------------ attack sync
@rpc("any_peer", "call_remote", "reliable")
func recv_attack(peer_id: int, facing: int = 0) -> void:
	if not NetworkManager.is_server:
		return
	# Play the attack on the server's own copy so the host sees it too.
	var p := get_node_or_null(str(peer_id))
	if p:
		p.play_attack_animation(facing)
	_broadcast_attack.rpc(peer_id, facing)


@rpc("authority", "call_remote", "reliable")
func _broadcast_attack(peer_id: int, facing: int = 0) -> void:
	if peer_id == multiplayer.get_unique_id():
		return
	var p := get_node_or_null(str(peer_id))
	if p:
		p.play_attack_animation(facing)


# ------------------------------------------------------------------ resource harvesting
@rpc("any_peer", "call_remote", "reliable")
func recv_resource_depleted(node_id: String) -> void:
	if not NetworkManager.is_server:
		return
	_remove_resource_node(node_id)
	_remove_resource.rpc(node_id)


@rpc("authority", "call_remote", "reliable")
func _remove_resource(node_id: String) -> void:
	_remove_resource_node(node_id)


func _remove_resource_node(node_id: String) -> void:
	var node := get_node_or_null(node_id)
	if node and node.has_method("chopped"):
		node.chopped()


# ------------------------------------------------------------------ damage + health
@rpc("any_peer", "call_remote", "reliable")
func recv_damage(victim_id: int, damage: float) -> void:
	if not NetworkManager.is_server:
		return
	_apply_damage(victim_id, damage)


func _apply_damage(victim_id: int, damage: float) -> void:
	var p := get_node_or_null(str(victim_id))
	if not p:
		return
	p.take_damage(damage)
	_broadcast_damage.rpc(victim_id, damage, p.health)


@rpc("authority", "call_remote", "reliable")
func _broadcast_damage(victim_id: int, damage: float, health: float) -> void:
	var p := get_node_or_null(str(victim_id))
	if p:
		p.receive_damage(damage, health)


@rpc("authority", "call_remote", "reliable")
func _broadcast_health(victim_id: int, health: float) -> void:
	var p := get_node_or_null(str(victim_id))
	if p:
		p.set_health(health)


# ------------------------------------------------------------------ pathfinding (AStarGrid2D, native)
func request_path(from: Vector2, to: Vector2, on_done: Callable) -> void:
	if not _nav_ready:
		on_done.call([])
		return
	var from_id := Vector2i(clampi(int(from.x / CELL), 0, _gc - 1), clampi(int(from.y / CELL), 0, _gr - 1))
	var to_id := Vector2i(clampi(int(to.x / CELL), 0, _gc - 1), clampi(int(to.y / CELL), 0, _gr - 1))
	if _astar_grid.is_point_solid(from_id) or _astar_grid.is_point_solid(to_id):
		on_done.call([])
		return
	on_done.call(Array(_astar_grid.get_point_path(from_id, to_id)))
