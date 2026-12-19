# visibility_poc.gd
# 职责：Godot 4.8 headless 可见性裁剪 PoC 服务端。用真实 ENet + MultiplayerSpawner +
#   双 MultiplayerSynchronizer 验证 band=0/1/2 与切换后残留。
# 依赖：res://game/shared/visibility.gd（compute_band 纯函数）、
#   res://tests/integration/vp_entity.tscn（实体场景）。仅 PoC，不是正式服务端。
# 纯函数：否（SceneTree 网络会话）。
# 单测：tests/integration/visibility_poc_client.gd（两个 headless 客户端实测）。
# 用法：godot --headless --path . -s res://game/server/visibility_poc.gd [-- --use-update-visibility] [-- --fallback]

extends SceneTree

const PORT: int = 8910
const ENTITY_SCENE = preload("res://tests/integration/vp_entity.tscn")
const ArbVisibility = preload("res://game/shared/visibility.gd")

var spawner: MultiplayerSpawner
var entity: Node2D
var phase: int = -1
var total_time: float = 0.0
var phase_elapsed: float = 0.0
var started: bool = false
var use_update: bool = false
var fallback: bool = false
var current_band: int = 0
var current_payload: Dictionary = {}
var payload_clock: float = 0.0
var sent_this_phase: bool = false


func _initialize() -> void:
	var args: Array = OS.get_cmdline_user_args()
	use_update = args.has("--use-update-visibility")
	fallback = args.has("--fallback")
	var peer := ENetMultiplayerPeer.new()
	var err: int = peer.create_server(PORT, 4)
	if err != OK:
		print("[SERVER] FATAL create_server err=", err)
		quit(1)
		return
	get_multiplayer().multiplayer_peer = peer
	get_multiplayer().peer_connected.connect(_on_peer_connected)
	if not fallback:
		spawner = MultiplayerSpawner.new()
		spawner.name = "Spawner"
		spawner.spawn_path = NodePath(".")
		spawner.spawn_function = Callable(self, "_spawn_entity")
		root.add_child(spawner)
	print("[SERVER] READY port=", PORT, " use_update=", use_update, " fallback=", fallback)


func _on_peer_connected(peer_id: int) -> void:
	print("[SERVER] PEER_CONNECTED ", peer_id)


func _spawn_entity(_data: Variant) -> Node:
	var e: Node2D = ENTITY_SCENE.instantiate()
	e.name = "VPEntity"
	if get_multiplayer().is_server():
		_set_server_values(e)
	return e


func _set_server_values(e: Node2D) -> void:
	# 服务端权威值，必须与客户端 spawn_function 的默认值明显不同。
	e.id = "e_0042"
	e.stub_x = 300.0
	e.stub_y = 0.0
	e.silhouette_id = "pose_stand"
	e.facing_band = 3
	e.identity_mark = 2
	e.band = 0
	e.x = 123.0
	e.y = 456.0
	e.surface = "L2_SURFACE_MARKER"
	e.cue = "drift"
	e.health_band = 2
	e.flashlight_on = true
	e.alert_band = 2
	e.carrying = ["item_a"]


func _process(delta: float) -> bool:
	if not started:
		if get_multiplayer().get_peers().size() >= 2:
			started = true
			if fallback:
				entity = ENTITY_SCENE.instantiate()  # 不入树，仅作权威数据源。
				_set_server_values(entity)
				print("[SERVER] FALLBACK_ENTITY_READY")
			else:
				entity = spawner.spawn(null)
				print("[SERVER] ENTITY_SPAWNED path=", entity.get_path())
			_apply_phase(0)
		return false

	total_time += delta
	phase_elapsed += delta
	var wanted: int = int(total_time / 2.0)
	if wanted != phase and wanted <= 3:
		_apply_phase(wanted)
	if fallback:
		payload_clock += delta
		if payload_clock >= 0.2:
			payload_clock = 0.0
			_send_payloads()
	if total_time >= 9.5:
		print("[SERVER] DONE")
		if entity != null and not entity.is_inside_tree():
			entity.free()  # fallback 实体未入树，必须显式释放，避免 CanvasItem/ObjectDB 泄漏警告。
		quit(0)
	return false


func _apply_phase(next_phase: int) -> void:
	phase = next_phase
	phase_elapsed = 0.0
	# 用同一个 compute_band 纯函数驱动 band，不伪造结果。
	var observer: Dictionary = {
		"id": "s_01", "x": 0.0, "y": 0.0, "angle": 0.0,
		"nearRadius": 60.0, "farRadius": 240.0,
		"aimRange": 400.0, "aimConeDeg": 0.0,
		"flashlightOn": false, "flashlightRange": 400.0, "flashlightConeDeg": 90.0,
	}
	var walls: Array = []
	if phase >= 1:
		observer["farRadius"] = 400.0  # 阶段 1/2 需先放开远距裁剪，否则恒为 band 0。
	match phase:
		0:
			pass  # 超出 farRadius → band 0。
		1:
			observer["aimConeDeg"] = 60.0  # 朝向锥 → band 1。
		2:
			observer["aimConeDeg"] = 60.0
			observer["flashlightOn"] = true  # 手电核心 → band 2。
		3:
			observer["aimConeDeg"] = 60.0
			observer["flashlightOn"] = true
			walls = [[100.0, -150.0, 100.0, 150.0]]  # 墙遮挡 → band 0。
	var target: Dictionary = {"id": entity.id, "x": entity.stub_x, "y": entity.stub_y}
	var band: int = ArbVisibility.compute_band(observer, target, walls, [])
	entity.band = band
	current_band = band
	current_payload = _payload_for_band(band)
	sent_this_phase = false
	print("[SERVER] PHASE ", phase, " computed_band=", band, " walls=", walls.size())
	if fallback:
		_send_payloads()
		return

	for peer_id in get_multiplayer().get_peers():
		var l1: MultiplayerSynchronizer = entity.l1_sync
		var l2: MultiplayerSynchronizer = entity.l2_sync
		if use_update:
			var before1: bool = l1.get_visibility_for(peer_id)
			var before2: bool = l2.get_visibility_for(peer_id)
			l1.update_visibility(peer_id)
			l2.update_visibility(peer_id)
			print("[SERVER] UPDATE_VIS peer=", peer_id,
				" L1 ", before1, "->", l1.get_visibility_for(peer_id),
				" L2 ", before2, "->", l2.get_visibility_for(peer_id))
		l1.set_visibility_for(peer_id, band >= 1)
		l2.set_visibility_for(peer_id, band == 2)
		print("[SERVER] VIS peer=", peer_id, " band=", band,
			" L1=", l1.get_visibility_for(peer_id),
			" L2=", l2.get_visibility_for(peer_id))


func _payload_for_band(band: int) -> Dictionary:
	var payload: Dictionary = {
		"t": "state", "tick": phase, "band": band,
		"id": entity.id, "stub_x": entity.stub_x, "stub_y": entity.stub_y,
		"silhouetteId": entity.silhouette_id, "facingBand": entity.facing_band,
		"identityMark": entity.identity_mark,
	}
	if band == 2:
		payload["x"] = entity.x
		payload["y"] = entity.y
		payload["surface"] = entity.surface
		payload["cue"] = entity.cue
		payload["healthBand"] = entity.health_band
		payload["flashlightOn"] = entity.flashlight_on
		payload["alertBand"] = entity.alert_band
		payload["carrying"] = entity.carrying
	return payload


func _send_payloads() -> void:
	for peer_id in get_multiplayer().get_peers():
		if current_band == 0:
			if not sent_this_phase:
				print("[SERVER] PAYLOAD peer=", peer_id, " band=0 bytes=0 (L0 不发任何包)")
			continue
		var bytes: PackedByteArray = JSON.stringify(current_payload).to_utf8_buffer()
		var api: SceneMultiplayer = get_multiplayer() as SceneMultiplayer
		api.send_bytes(bytes, peer_id, MultiplayerPeer.TRANSFER_MODE_RELIABLE, 0)
		if not sent_this_phase:
			print("[SERVER] PAYLOAD peer=", peer_id, " band=", current_band,
				" bytes=", bytes.size(), " keys=", current_payload.keys())
	if not sent_this_phase:
		sent_this_phase = true
