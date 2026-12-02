extends Node
## Minimal headless load-test client.
##
## Connects to a running dedicated server and simulates a player: 20 Hz position
## updates plus occasional attacks/tool switches. It never renders a frame — it
## only generates the network traffic a real client would.
##
## The @rpc methods below are declared in the SAME ORDER as game_world.gd, because
## Godot's RPC ids are positional within a script.

const MAP_W := 7000.0
const MAP_H := 4083.0

var _pos := Vector2(3500, 2041)
var _dir := Vector2.RIGHT.rotated(randf() * TAU)
var _sync := 0.0
var _connected := false
var _rng := RandomNumberGenerator.new()

# --- RPC stubs, in the exact order game_world.gd declares them ---
@rpc("any_peer", "call_remote", "reliable")
func recv_house_spawn(house_id: String, pos: Vector2) -> void: pass

@rpc("authority", "call_remote", "reliable")
func _broadcast_house_spawn(house_id: String, pos: Vector2) -> void: pass

@rpc("any_peer", "call_remote", "reliable")
func recv_build_start(peer_id: int, facing: int = 0) -> void: pass

@rpc("authority", "call_remote", "reliable")
func _broadcast_build_start(peer_id: int, facing: int = 0) -> void: pass

@rpc("any_peer", "call_remote", "reliable")
func recv_build_stop(peer_id: int) -> void: pass

@rpc("authority", "call_remote", "reliable")
func _broadcast_build_stop(peer_id: int) -> void: pass

@rpc("any_peer", "call_remote", "reliable")
func recv_tool(peer_id: int, tool: int) -> void: pass

@rpc("authority", "call_remote", "reliable")
func _broadcast_tool(peer_id: int, tool: int) -> void: pass

@rpc("any_peer", "call_remote", "reliable")
func _new_client_ready(new_name: String = "") -> void: pass

@rpc("authority", "call_remote", "reliable")
func _spawn_on_client(peer_id: int, pos: Vector2, player_name: String = "") -> void: pass

@rpc("authority", "call_remote", "reliable")
func _tell_clients_to_spawn(peer_id: int, pos: Vector2, player_name: String = "") -> void: pass

@rpc("authority", "call_remote", "reliable")
func _remove_player(peer_id: int) -> void: pass

@rpc("any_peer", "call_remote", "unreliable")
func recv_position(peer_id: int, pos: Vector2, vel: Vector2, facing: int = 0) -> void: pass

@rpc("authority", "call_remote", "unreliable")
func _broadcast_position(peer_id: int, pos: Vector2, vel: Vector2, facing: int = 0) -> void: pass

@rpc("any_peer", "call_remote", "reliable")
func recv_attack(peer_id: int, facing: int = 0) -> void: pass

@rpc("authority", "call_remote", "reliable")
func _broadcast_attack(peer_id: int, facing: int = 0) -> void: pass

@rpc("any_peer", "call_remote", "reliable")
func recv_resource_depleted(node_id: String) -> void: pass

@rpc("authority", "call_remote", "reliable")
func _remove_resource(node_id: String) -> void: pass

@rpc("any_peer", "call_remote", "reliable")
func recv_damage(victim_id: int, damage: float) -> void: pass

@rpc("authority", "call_remote", "reliable")
func _broadcast_damage(victim_id: int, damage: float, health: float) -> void: pass

@rpc("authority", "call_remote", "reliable")
func _broadcast_health(victim_id: int, health: float) -> void: pass


func _ready() -> void:
	_rng.seed = Time.get_ticks_usec() + get_instance_id()
	# Spread players across the island so they don't all stack on the spawn point.
	_pos = Vector2(3500, 2041) + Vector2(_rng.randf_range(-2000, 2000), _rng.randf_range(-1200, 1200))
	_dir = Vector2.RIGHT.rotated(_rng.randf_range(0.0, TAU))
	multiplayer.connected_to_server.connect(_on_connected)
	multiplayer.connection_failed.connect(func(): get_tree().quit(1))
	multiplayer.server_disconnected.connect(func(): get_tree().quit(0))
	var peer := ENetMultiplayerPeer.new()
	var err := peer.create_client("127.0.0.1", 27015)
	if err != OK:
		get_tree().quit(1)
	multiplayer.multiplayer_peer = peer


func _on_connected() -> void:
	_connected = true
	_new_client_ready.rpc_id(1, "bench_%d" % _rng.randi())


func _physics_process(delta: float) -> void:
	if not _connected:
		return
	_sync += delta
	if _sync < 0.05:
		return
	_sync = 0.0
	# Random walk.
	_pos += _dir * 260.0 * 0.05
	if _rng.randf() < 0.02:
		_dir = _dir.rotated(_rng.randf_range(-1.2, 1.2))
	_pos.x = clampf(_pos.x, 0.0, MAP_W)
	_pos.y = clampf(_pos.y, 0.0, MAP_H)
	var id := multiplayer.get_unique_id()
	recv_position.rpc_id(1, id, _pos, _dir * 260.0, 0)
	# Occasional actions (reliable RPCs).
	if _rng.randf() < 0.004:   # ~0.08/s per client
		recv_attack.rpc_id(1, id, _rng.randi_range(0, 7))
	if _rng.randf() < 0.002:   # ~0.04/s per client
		recv_tool.rpc_id(1, id, _rng.randi_range(0, 7))
