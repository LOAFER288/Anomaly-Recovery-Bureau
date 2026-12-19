# silhouette_server.gd
# 职责：T5-S1-SILHOUETTE 专用 headless 服务端。服务端权威姿态（stand/down/trapped）+ 手势意图校验 +
#   L1 stub 下发（band=1 仅 stub 七字段；band=2 含 L2 字段）。仅 PoC/集成测试用。
# 依赖：game/server/silhouette.gd、game/shared/{protocol,world_state,step,visibility,rng}.gd。
# 纯函数：否（SceneTree 网络会话）。
# 单测：tests/integration/run_silhouette_poc.sh（1 服务端 + 2 headless 客户端）。
# 说明：姿态由服务端 tick 时间线驱动（tick 30-44 s_01 down，45-59 trapped，60+ stand），客户端无法自称倒地。
# TODO(engineering-lead, T5-S2-SILHOUETTE)：正式集成到 raid_server 时，姿态由受伤/被困状态机驱动而非测试时间线；
#   手势意图并入 intents.gd 统一链；被禁言（噤声偶）范围内手势仍可用但语音被抑制。
# 用法：godot --headless --path . -s res://game/server/silhouette_server.gd

extends SceneTree

const PORT: int = 8940
const MAX_CLIENTS: int = 4
const TICK_LIMIT: int = 200
const INPUT_BUFFER_MAX: int = 64
const POSE_DOWN_START: int = 30
const POSE_DOWN_END: int = 44
const POSE_TRAPPED_START: int = 45
const POSE_TRAPPED_END: int = 59

const ArbProtocol = preload("res://game/shared/protocol.gd")
const ArbWorldState = preload("res://game/shared/world_state.gd")
const ArbStep = preload("res://game/shared/step.gd")
const ArbVisibility = preload("res://game/shared/visibility.gd")
const ArbRng = preload("res://game/shared/rng.gd")
const Silhouette = preload("res://game/server/silhouette.gd")

const SPAWN_POINTS: Array = [Vector2(-60.0, 0.0), Vector2(60.0, 0.0), Vector2(-60.0, 80.0), Vector2(60.0, 80.0)]

var world: Dictionary
var rng
var silhouette
var peer_to_session: Dictionary = {}
var session_to_peer: Dictionary = {}
var session_order: Array = []
var next_session_index: int = 0
var input_buffers: Dictionary = {}
var pending_intents: Array = []
var processed_acks: Dictionary = {}
var tick: int = 0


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
	silhouette = Silhouette.new()
	print("[SERVER] READY port=", PORT, " tickRate=", ArbProtocol.TICK_RATE)


func _on_peer_connected(peer_id: int) -> void:
	var index: int = next_session_index
	next_session_index += 1
	var sid: String = "s_%02d" % (index + 1)
	peer_to_session[peer_id] = sid
	session_to_peer[sid] = peer_id
	session_order.append(sid)
	silhouette.add_session(sid)
	input_buffers[sid] = []
	processed_acks[sid] = {}
	var spawn: Vector2 = SPAWN_POINTS[index % SPAWN_POINTS.size()]
	var player: Dictionary = ArbWorldState.make_player(sid, spawn.x, spawn.y)
	player["flashlightOn"] = false  # 本轮用 aim 锥制造 band=1（远于近距半径、在朝向锥内）
	world["players"][sid] = player
	print("[SERVER] PEER_CONNECTED peer=", peer_id, " session=", sid, " spawn=(%.1f,%.1f)" % [spawn.x, spawn.y])
	_send_json(peer_id, {
		"t": "welcome", "sessionId": sid, "spawnX": spawn.x, "spawnY": spawn.y,
		"tickRate": ArbProtocol.TICK_RATE,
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
	processed_acks.erase(sid)


func _on_peer_packet(peer_id: int, bytes: PackedByteArray) -> void:
	var sid: String = str(peer_to_session.get(peer_id, ""))
	if sid == "":
		print("[SERVER] AUDIT unknownPeer peer=", peer_id)
		return
	var parsed: Variant = JSON.parse_string(bytes.get_string_from_utf8())
	if not (parsed is Dictionary):
		print("[SERVER] AUDIT malformed peer=", peer_id)
		return
	var data: Dictionary = parsed
	var kind: String = str(data.get("t", ""))
	if kind == ArbProtocol.MSG_INPUT:
		var input: Dictionary = ArbProtocol.make_input(
			int(data.get("seq", 0)), int(data.get("tick", 0)),
			float(data.get("moveX", 0.0)), float(data.get("moveY", 0.0)),
			float(data.get("aimX", 0.0)), float(data.get("aimY", 0.0)), int(data.get("flags", 0))
		)
		var buf: Array = input_buffers.get(sid, [])
		if buf.size() >= INPUT_BUFFER_MAX:
			buf.pop_front()
		buf.append(input)
		input_buffers[sid] = buf
		return
	if kind == ArbProtocol.MSG_INTENT:
		pending_intents.append({"session": sid, "data": data})
		return
	print("[SERVER] AUDIT wrongType peer=", peer_id, " t=", kind)


func _physics_process(_delta: float) -> bool:
	if session_order.size() < 2:
		return false
	tick += 1
	silhouette.begin_tick(tick)
	_apply_pose_timeline()
	var inputs: Dictionary = {}
	for sid in session_order:
		var buf: Array = input_buffers.get(sid, [])
		if buf.size() > 0:
			inputs[sid] = buf.pop_front()
	world = ArbStep.step(world, inputs, ArbProtocol.FIXED_DT, rng)
	var queue: Array = pending_intents
	pending_intents = []
	for entry in queue:
		_handle_intent(str(entry["session"]), entry["data"])
	_broadcast_state()
	if tick >= TICK_LIMIT:
		print("[SERVER] DONE tick=", tick, " accepted=", silhouette.accepted_total,
			" forged_rejected=", silhouette.rejected_forged,
			" silhouette_s01=", silhouette.silhouette_for("s_01"),
			" silhouette_s02=", silhouette.silhouette_for("s_02"))
		quit(0)
	return false


func _apply_pose_timeline() -> void:
	if not silhouette.poses.has("s_01"):
		return
	if tick >= POSE_DOWN_START and tick <= POSE_DOWN_END:
		silhouette.set_pose("s_01", Silhouette.POSE_DOWN)
	elif tick >= POSE_TRAPPED_START and tick <= POSE_TRAPPED_END:
		silhouette.set_pose("s_01", Silhouette.POSE_TRAPPED)
	else:
		silhouette.set_pose("s_01", Silhouette.POSE_STAND)


func _handle_intent(session: String, data: Dictionary) -> void:
	var intent_id: int = int(data.get("id", -1))
	if processed_acks.get(session, {}).has(intent_id):
		var cached: Dictionary = processed_acks[session][intent_id]
		_send_ack(session, cached.duplicate(true))
		print("[SERVER] GESTURE_REPLAY session=", session, " id=", intent_id,
			" silhouette=", silhouette.silhouette_for(session))
		return
	var forged: bool = data.has("silhouetteId") or data.has("pose") or data.has("sessionId")
	var result: Dictionary = silhouette.process_gesture(data, session, tick)
	var ack: Dictionary = ArbProtocol.make_ack(intent_id, bool(result["ok"]), tick, str(result["reason"]))
	processed_acks[session][intent_id] = ack.duplicate(true)
	_send_ack(session, ack)
	if bool(result["ok"]):
		print("[SERVER] GESTURE session=", session, " id=", intent_id, " gesture=", str(result["gesture"]),
			" ok=true tick=", tick, " silhouette=", silhouette.silhouette_for(session))
	else:
		print("[SERVER] GESTURE session=", session, " id=", intent_id, " gesture=",
			str(data.get("gesture", "")), " ok=false reason=", str(result["reason"]),
			" forged=", forged, " tick=", tick)


func _broadcast_state() -> void:
	for observer_sid in session_order:
		var peer_id: int = int(session_to_peer.get(observer_sid, 0))
		if peer_id == 0:
			continue
		var observer: Dictionary = _observer_from_player(world["players"][observer_sid])
		var players_out: Dictionary = {}
		for entity_sid in session_order:
			var entity: Dictionary = world["players"][entity_sid]
			var band: int = ArbVisibility.compute_band(observer, entity, [], [])
			if band == ArbProtocol.BAND_HIDDEN:
				continue
			players_out[entity_sid] = _fields_for_band(entity_sid, entity, band)
		_send_json(peer_id, {"t": ArbProtocol.MSG_STATE, "tick": tick, "players": players_out},
			MultiplayerPeer.TRANSFER_MODE_RELIABLE, 0)


func _observer_from_player(player: Dictionary) -> Dictionary:
	# 近距 60 / 朝向锥 160@60° / 无手电：距离 120 时恰好 band=1。
	return {
		"id": str(player.get("id", "")), "x": float(player.get("x", 0.0)), "y": float(player.get("y", 0.0)),
		"angle": float(player.get("angle", 0.0)),
		"nearRadius": 60.0, "farRadius": 240.0,
		"aimRange": 160.0, "aimConeDeg": 60.0,
		"flashlightOn": false, "flashlightRange": 0.0, "flashlightConeDeg": 0.0,
	}


func _fields_for_band(session: String, entity: Dictionary, band: int) -> Dictionary:
	# band=1 仅 stub 七字段（id,x,y,silhouetteId,facingBand,identityMark,band）；band=2 追加 L2 字段。
	var out: Dictionary = {
		"id": session,
		"x": float(entity.get("x", 0.0)),
		"y": float(entity.get("y", 0.0)),
		"silhouetteId": silhouette.silhouette_for(session),
		"facingBand": _facing_band(float(entity.get("angle", 0.0))),
		"identityMark": _identity_mark(session),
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


func _facing_band(angle: float) -> int:
	var value: int = int(round(angle / (PI / 4.0))) % 8
	if value < 0:
		value += 8
	return value


func _identity_mark(session: String) -> int:
	var index: int = session_order.find(session)
	if index < 0:
		return 0
	return index + 1  # 1..4 对应圆/方/三角/横杠


func _send_ack(session: String, ack: Dictionary) -> void:
	var peer_id: int = int(session_to_peer.get(session, 0))
	if peer_id != 0:
		_send_json(peer_id, ack, MultiplayerPeer.TRANSFER_MODE_RELIABLE, 0)


func _send_json(peer_id: int, payload: Dictionary, mode: int, channel: int) -> void:
	var bytes: PackedByteArray = JSON.stringify(payload).to_utf8_buffer()
	var api: SceneMultiplayer = get_multiplayer() as SceneMultiplayer
	api.send_bytes(bytes, peer_id, mode, channel)
