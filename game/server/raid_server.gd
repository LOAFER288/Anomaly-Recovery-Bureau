# raid_server.gd
# 职责：dedicated server 权威骨架（headless 可跑）。ENet 接入、peer↔session、30Hz 固定 tick、
#   输入缓冲与 sanitize、ArbStep.step 权威推进、ADR-001 逐客户端 payload（send_bytes）下发。
# 依赖：res://game/shared/{protocol,world_state,step,visibility,rng}.gd；不引用 client。
# 纯函数：否（SceneTree 网络会话）。
# 单测：tests/integration/run_net_poc.sh（1 服务端 + 2 headless 客户端真实 ENet）。
# 对齐方式：使用 SceneTree._physics_process 作为固定 tick，project.godot 已设 30Hz；
#   step 使用 ArbProtocol.FIXED_DT（1/30），与渲染帧率解耦。
# 未实现（明确 TODO，不写假逻辑）：
#   - 客户端预测/和解/远端插值：TODO(engineering-lead, S1-6)
#   - 意图 RPC（回收/撤离/交易/手势）与校验链：TODO(engineering-lead, T5-S2-INTENT)
#   - 异常/AI/任务/结算：TODO(engineering-lead, T5-S2/T5-S3)
#   - 重连宽限期/令牌：TODO(engineering-lead, S1-7)
# 用法：godot --headless --path . -s res://game/server/raid_server.gd

extends SceneTree

const PORT: int = 8920
const MAX_CLIENTS: int = 4
const INPUT_BUFFER_MAX: int = 64
const TICK_LIMIT: int = 135
const WALL_PHASE_START: int = 61
const WALL_PHASE_END: int = 90
const SPAWN_POINTS: Array = [Vector2(-100.0, 0.0), Vector2(100.0, 0.0), Vector2(-100.0, 120.0), Vector2(100.0, 120.0)]

const ArbProtocol = preload("res://game/shared/protocol.gd")
const ArbWorldState = preload("res://game/shared/world_state.gd")
const ArbStep = preload("res://game/shared/step.gd")
const ArbVisibility = preload("res://game/shared/visibility.gd")
const ArbRng = preload("res://game/shared/rng.gd")

var world: Dictionary
var rng: ArbRng
var peer_to_session: Dictionary = {}
var session_to_peer: Dictionary = {}
var session_order: Array = []
var next_session_index: int = 0
var input_buffers: Dictionary = {}
var last_seq: Dictionary = {}
var last_processed_seq: Dictionary = {}
var tick: int = 0
var _delta_logged: bool = false


func _initialize() -> void:
	var peer := ENetMultiplayerPeer.new()
	var err: int = peer.create_server(PORT, MAX_CLIENTS)
	if err != OK:
		print("[SERVER] FATAL create_server err=", err)
		quit(1)
		return
	var api: SceneMultiplayer = get_multiplayer() as SceneMultiplayer
	api.multiplayer_peer = peer
	api.peer_connected.connect(_on_peer_connected)
	api.peer_disconnected.connect(_on_peer_disconnected)
	api.peer_packet.connect(_on_peer_packet)
	world = ArbWorldState.make_world(20261219)
	rng = ArbRng.new(20261219)
	print("[SERVER] READY port=", PORT, " tickRate=", ArbProtocol.TICK_RATE,
		" protocolVersion=", ArbProtocol.PROTOCOL_VERSION)


func _on_peer_connected(peer_id: int) -> void:
	var index: int = next_session_index
	next_session_index += 1
	var sid: String = "s_%02d" % (index + 1)
	peer_to_session[peer_id] = sid
	session_to_peer[sid] = peer_id
	session_order.append(sid)
	var spawn: Vector2 = SPAWN_POINTS[index % SPAWN_POINTS.size()]
	var player: Dictionary = ArbWorldState.make_player(sid, spawn.x, spawn.y)
	player["flashlightOn"] = true
	world["players"][sid] = player
	input_buffers[sid] = []
	last_seq[sid] = -1
	last_processed_seq[sid] = -1
	print("[SERVER] PEER_CONNECTED peer=", peer_id, " session=", sid, " spawn=(%.1f,%.1f)" % [spawn.x, spawn.y])
	_send_json(peer_id, {
		"t": "welcome", "sessionId": sid, "tickRate": ArbProtocol.TICK_RATE,
		"protocolVersion": ArbProtocol.PROTOCOL_VERSION,
		"spawnX": spawn.x, "spawnY": spawn.y,
	}, MultiplayerPeer.TRANSFER_MODE_RELIABLE, 0)


func _on_peer_disconnected(peer_id: int) -> void:
	var sid: String = str(peer_to_session.get(peer_id, ""))
	if sid == "":
		return
	print("[SERVER] PEER_DISCONNECTED peer=", peer_id, " session=", sid)
	peer_to_session.erase(peer_id)
	session_to_peer.erase(sid)
	session_order.erase(sid)
	world["players"].erase(sid)
	input_buffers.erase(sid)
	last_seq.erase(sid)
	last_processed_seq.erase(sid)


func _on_peer_packet(peer_id: int, bytes: PackedByteArray) -> void:
	# 只信任 get_remote_sender_id()/peer_connected 映射出的 session，不信任包内自称身份。
	var sid: String = str(peer_to_session.get(peer_id, ""))
	if sid == "":
		_audit(peer_id, "unknownPeer")
		return
	var parsed: Variant = JSON.parse_string(bytes.get_string_from_utf8())
	if not (parsed is Dictionary):
		_audit(peer_id, "malformed")
		return
	var data: Dictionary = parsed
	if str(data.get("t", "")) != ArbProtocol.MSG_INPUT:
		_audit(peer_id, "wrongType")
		return
	var seq: int = int(data.get("seq", -1))
	if seq <= int(last_seq.get(sid, -1)):
		_audit(peer_id, "duplicateSeq")
		return
	last_seq[sid] = seq
	var raw_mx: float = float(data.get("moveX", 0.0))
	var raw_my: float = float(data.get("moveY", 0.0))
	var raw_ax: float = float(data.get("aimX", 0.0))
	var raw_ay: float = float(data.get("aimY", 0.0))
	var clamped: bool = abs(raw_mx) > 1.0 or abs(raw_my) > 1.0 or abs(raw_ax) > 1.0 or abs(raw_ay) > 1.0
	var input: Dictionary = ArbProtocol.make_input(
		seq, int(data.get("tick", 0)), raw_mx, raw_my, raw_ax, raw_ay, int(data.get("flags", 0))
	)
	var buf: Array = input_buffers.get(sid, [])
	if buf.size() >= INPUT_BUFFER_MAX:
		buf.pop_front()
		_audit(peer_id, "bufferOverflow")
	buf.append(input)
	input_buffers[sid] = buf
	if clamped:
		print("[SERVER] AUDIT clamp peer=", peer_id, " session=", sid,
			" raw=(%.1f,%.1f) -> (%.1f,%.1f)" % [raw_mx, raw_my, float(input["moveX"]), float(input["moveY"])])


func _audit(peer_id: int, reason: String) -> void:
	print("[SERVER] AUDIT reject peer=", peer_id, " reason=", reason)


func _physics_process(delta: float) -> bool:
	if not _delta_logged:
		_delta_logged = true
		print("[SERVER] PHYSICS delta=%.5f expected=%.5f" % [delta, ArbProtocol.FIXED_DT])
	if session_order.size() < 2:
		return false  # 等待 2 名玩家就绪再开始 tick，保证双客户端相位对齐
	tick += 1
	# 每 tick 每玩家至多消费一条输入；无输入则不移动。
	var inputs: Dictionary = {}
	for sid in session_order:
		var buf: Array = input_buffers.get(sid, [])
		if buf.size() > 0:
			var consumed: Dictionary = buf.pop_front()
			last_processed_seq[sid] = int(consumed.get("seq", -1))
			inputs[sid] = consumed
	# 阶段 1 移动由共享 ArbStep.step 实现；阶段 2-5 为 TODO hook（见 step.gd）。
	world = ArbStep.step(world, inputs, ArbProtocol.FIXED_DT, rng)
	var wall_on: bool = tick >= WALL_PHASE_START and tick <= WALL_PHASE_END
	var walls: Array = [[0.0, -300.0, 0.0, 300.0]] if wall_on else []
	_broadcast_states(walls)
	if tick % 15 == 0:
		print("[SERVER] TICK ", tick, " wall=", wall_on, " ", _snapshot(world))
	if tick >= TICK_LIMIT:
		print("[SERVER] DONE tick=", tick)
		quit(0)
	return false


func _broadcast_states(walls: Array) -> void:
	for sid in session_order:
		var peer_id: int = int(session_to_peer.get(sid, 0))
		if peer_id == 0:
			continue
		var visible_players: Dictionary = {}
		for other_sid in session_order:
			var entity: Dictionary = world["players"][other_sid]
			var band: int
			if other_sid == sid:
				band = ArbProtocol.BAND_FULL  # 自身实体恒在视图内
			else:
				band = ArbVisibility.compute_band(_observer_from_player(world["players"][sid]), entity, walls, [])
			if band == ArbProtocol.BAND_HIDDEN:
				continue  # band=0：不进入该 peer 的 payload，不发送任何该实体字段。
			visible_players[other_sid] = _fields_for_band(entity, band, other_sid)
		_send_json(peer_id, {
			"t": ArbProtocol.MSG_STATE, "tick": tick,
			"ackSeq": int(last_processed_seq.get(sid, -1)),
			"players": visible_players,
		}, MultiplayerPeer.TRANSFER_MODE_RELIABLE, 0)


func _observer_from_player(player: Dictionary) -> Dictionary:
	return {
		"id": str(player.get("id", "")), "x": float(player.get("x", 0.0)), "y": float(player.get("y", 0.0)),
		"angle": float(player.get("angle", 0.0)),
		"nearRadius": 60.0, "farRadius": 240.0,
		"aimRange": 160.0, "aimConeDeg": 60.0,
		"flashlightOn": bool(player.get("flashlightOn", false)),
		"flashlightRange": 240.0, "flashlightConeDeg": 90.0,
	}


func _fields_for_band(entity: Dictionary, band: int, session_id: String) -> Dictionary:
	# stub 七字段（L1/L2 共用）；band=2 追加 L2 完整可观察字段。
	var facing: float = float(entity.get("angle", 0.0))
	var facing_band: int = int(round(facing / (PI / 4.0))) % 8
	if facing_band < 0:
		facing_band += 8
	var out: Dictionary = {
		"id": str(entity.get("id", "")),
		"x": float(entity.get("x", 0.0)),
		"y": float(entity.get("y", 0.0)),
		"silhouetteId": "pose_stand",
		"facingBand": facing_band,
		"identityMark": _identity_mark(session_id),
		"band": band,
	}
	if band == ArbProtocol.BAND_FULL:
		out["surface"] = "floor"
		out["cue"] = ""
		out["healthBand"] = int(entity.get("healthBand", 2))
		out["flashlightOn"] = bool(entity.get("flashlightOn", false))
		out["alertBand"] = 0
		out["carrying"] = entity.get("carrying", [])
		out["angle"] = float(entity.get("angle", 0.0))
	return out


func _identity_mark(session_id: String) -> int:
	var index: int = session_order.find(session_id)
	if index < 0:
		return 0
	return index + 1  # 1..4 对应圆/方/三角/横杠


func _snapshot(w: Dictionary) -> String:
	var parts: Array = []
	var ids: Array = w.get("players", {}).keys()
	ids.sort()
	for sid in ids:
		var p: Dictionary = w["players"][sid]
		parts.append("%s=(%.2f,%.2f)" % [str(sid), float(p["x"]), float(p["y"])])
	return " ".join(parts)


func _send_json(peer_id: int, payload: Dictionary, mode: int, channel: int) -> void:
	var bytes: PackedByteArray = JSON.stringify(payload).to_utf8_buffer()
	var api: SceneMultiplayer = get_multiplayer() as SceneMultiplayer
	api.send_bytes(bytes, peer_id, mode, channel)
