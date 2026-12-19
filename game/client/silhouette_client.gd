# silhouette_client.gd
# 职责：T5-S1-SILHOUETTE 集成测试客户端。
#   s_01（演员）：在服务端 down/trapped 相位试探手势应被拒；stand 后逐一验证六类手势、冷却、非法手势、
#     伪造 silhouetteId 字段、同 tick 刷屏。
#   s_02（观察者）：逐 tick 收集 s_01 的 L1 stub，断言 stub 仅七字段、无 L2 字段、姿态时间线正确、
#     六类手势逐一出现、identityMark 恒为 1（正交）、伪造值从未出现。
# 依赖：res://game/shared/protocol.gd；不引用 server/。
# 纯函数：否（SceneTree 网络会话）。
# 单测：tests/integration/run_silhouette_poc.sh。
# 用法：godot --headless --path . -s res://game/client/silhouette_client.gd

extends SceneTree

const PORT: int = 8940
const EVAL_AFTER_SECONDS: float = 8.0
const STUB_KEYS: Array = ["id", "x", "y", "silhouetteId", "facingBand", "identityMark", "band"]

const ArbProtocol = preload("res://game/shared/protocol.gd")

var connected: bool = false
var session_id: String = ""
var retry_clock: float = 0.0
var retries: int = 0
var elapsed: float = 0.0
var server_tick: int = -1
var input_seq: int = 0
var send_ticks: int = 0

var acks: Dictionary = {}
var samples: Array = []

var actor_phase: String = "down_send"
var gesture_index: int = 0
var last_valid_send_tick: int = 0
var next_allowed_tick: int = 0


func _initialize() -> void:
	_connect_peer()
	get_multiplayer().peer_packet.connect(_on_packet)
	get_multiplayer().connected_to_server.connect(_on_connected)
	print("[CLIENT] START pid=", OS.get_process_id())


func _connect_peer() -> void:
	var peer := ENetMultiplayerPeer.new()
	var err: int = peer.create_client("127.0.0.1", PORT)
	if err != OK:
		print("[CLIENT] FATAL create_client err=", err)
		quit(1)
		return
	get_multiplayer().multiplayer_peer = peer
	retry_clock = 0.0


func _on_connected() -> void:
	connected = true
	elapsed = 0.0
	print("[CLIENT] CONNECTED peer_id=", get_multiplayer().get_unique_id())


func _on_packet(_peer_id: int, bytes: PackedByteArray) -> void:
	var parsed: Variant = JSON.parse_string(bytes.get_string_from_utf8())
	if not (parsed is Dictionary):
		return
	var data: Dictionary = parsed
	var kind: String = str(data.get("t", ""))
	if kind == "welcome":
		session_id = str(data.get("sessionId", ""))
		print("[CLIENT] WELCOME session=", session_id)
		return
	if kind == ArbProtocol.MSG_ACK:
		var id: int = int(data.get("id", -1))
		acks[id] = data
		print("[CLIENT] ACK session=", session_id, " id=", id, " ok=", data.get("ok", false),
			" reason=", str(data.get("reason", "")))
		return
	if kind == ArbProtocol.MSG_STATE:
		server_tick = int(data.get("tick", -1))
		if session_id == "s_02":
			var players: Dictionary = data.get("players", {})
			if players.has("s_01"):
				samples.append({"tick": server_tick, "entity": players["s_01"].duplicate(true)})
		return


func _physics_process(delta: float) -> bool:
	if not connected:
		retry_clock += delta
		if retry_clock >= 0.5:
			retries += 1
			if retries > 12:
				print("[CLIENT] FATAL 连接服务端超时")
				quit(1)
			else:
				_connect_peer()
		return false
	elapsed += delta
	if session_id != "":
		_send_input()
		if session_id == "s_01":
			_tick_actor()
	if elapsed >= EVAL_AFTER_SECONDS:
		var ok: bool = _evaluate()
		print("[CLIENT] RESULT ", "PASS" if ok else "FAIL")
		quit(0 if ok else 1)
	return false


func _send_input() -> void:
	send_ticks += 1
	var aim_x: float = 1.0 if session_id == "s_01" else -1.0
	var input: Dictionary = ArbProtocol.make_input(input_seq, send_ticks, 0.0, 0.0, aim_x, 0.0, 0)
	input_seq += 1
	var bytes: PackedByteArray = JSON.stringify(input).to_utf8_buffer()
	var api: SceneMultiplayer = get_multiplayer() as SceneMultiplayer
	api.send_bytes(bytes, ArbProtocol.SERVER_PEER_ID, MultiplayerPeer.TRANSFER_MODE_UNRELIABLE_ORDERED, 1)


func _send_intent(id: int, gesture: String, seq: int, extra: Dictionary = {}) -> void:
	var intent: Dictionary = {"t": ArbProtocol.MSG_INTENT, "id": id, "kind": "gesture", "gesture": gesture, "seq": seq}
	for key in extra.keys():
		intent[key] = extra[key]
	var bytes: PackedByteArray = JSON.stringify(intent).to_utf8_buffer()
	var api: SceneMultiplayer = get_multiplayer() as SceneMultiplayer
	api.send_bytes(bytes, ArbProtocol.SERVER_PEER_ID, MultiplayerPeer.TRANSFER_MODE_RELIABLE, 1)
	print("[CLIENT] SEND session=", session_id, " id=", id, " gesture=", gesture, " seq=", seq, " extra=", str(extra))


func _tick_actor() -> void:
	if actor_phase == "down_send":
		if server_tick >= 31:
			_send_intent(301, "gesture_rescue", 1)
			actor_phase = "down_wait"
	elif actor_phase == "down_wait":
		if acks.has(301):
			actor_phase = "trapped_send"
	elif actor_phase == "trapped_send":
		if server_tick >= 46:
			_send_intent(302, "gesture_follow", 2)
			actor_phase = "trapped_wait"
	elif actor_phase == "trapped_wait":
		if acks.has(302):
			actor_phase = "gesture_send"
	elif actor_phase == "gesture_send":
		if gesture_index >= 6:
			if server_tick >= next_allowed_tick:
				actor_phase = "invalid_send"
		elif server_tick >= 65 and server_tick >= next_allowed_tick:
			_send_intent(400 + gesture_index, str(ArbProtocol.GESTURE_IDS[gesture_index]), 10 + gesture_index)
			last_valid_send_tick = server_tick
			actor_phase = "gesture_wait"
	elif actor_phase == "gesture_wait":
		if acks.has(400 + gesture_index):
			next_allowed_tick = last_valid_send_tick + 1
			actor_phase = "cooldown_send"
	elif actor_phase == "cooldown_send":
		if server_tick >= next_allowed_tick:
			_send_intent(450 + gesture_index, "gesture_stop", 20 + gesture_index)
			actor_phase = "cooldown_wait"
	elif actor_phase == "cooldown_wait":
		if acks.has(450 + gesture_index):
			gesture_index += 1
			next_allowed_tick = last_valid_send_tick + 16  # 冷却 15 ticks + 1（graybox spec §9.2）
			actor_phase = "gesture_send"
	elif actor_phase == "invalid_send":
		if server_tick >= next_allowed_tick:
			_send_intent(460, "gesture_dance", 30)
			actor_phase = "invalid_wait"
	elif actor_phase == "invalid_wait":
		if acks.has(460):
			next_allowed_tick = server_tick + 1
			actor_phase = "forged_send"
	elif actor_phase == "forged_send":
		if server_tick >= next_allowed_tick:
			_send_intent(461, "gesture_rescue", 31, {"silhouetteId": "pose_down"})
			actor_phase = "forged_wait"
	elif actor_phase == "forged_wait":
		if acks.has(461):
			next_allowed_tick = server_tick + 1
			actor_phase = "rate_send"
	elif actor_phase == "rate_send":
		if server_tick >= next_allowed_tick:
			# 重复 seq 的刷屏式重放：跨 tick 去重，确定性返回 rateLimited（不依赖两包是否落入同一 tick）。
			_send_intent(470, "gesture_dance", 32)
			_send_intent(471, "gesture_dance", 32)
			actor_phase = "rate_wait"
	elif actor_phase == "rate_wait":
		if acks.has(470) and acks.has(471):
			actor_phase = "done"


func _report(ok: bool, label: String) -> void:
	print("[CLIENT] ", "PASS" if ok else "FAIL", " ", label)


func _ack_check(id: int, expect_ok: bool, expect_reason: String = "") -> bool:
	var ack: Dictionary = acks.get(id, {})
	var ok: bool = not ack.is_empty() and bool(ack.get("ok", false)) == expect_ok
	if not expect_ok:
		ok = ok and str(ack.get("reason", "")) == expect_reason
	_report(ok, "ack id=%d 期望 %s/%s 实际 %s/%s" % [
		id, str(expect_ok), expect_reason, str(ack.get("ok", "missing")), str(ack.get("reason", ""))])
	return ok


func _evaluate() -> bool:
	if session_id == "s_01":
		return _evaluate_actor()
	if session_id == "s_02":
		return _evaluate_observer()
	_report(false, "未获得 sessionId")
	return false


func _evaluate_actor() -> bool:
	var all_ok: bool = true
	all_ok = _ack_check(301, false, "invalidState") and all_ok
	all_ok = _ack_check(302, false, "invalidState") and all_ok
	for i in range(6):
		all_ok = _ack_check(400 + i, true) and all_ok
		all_ok = _ack_check(450 + i, false, "cooldown") and all_ok
	all_ok = _ack_check(460, false, "invalidState") and all_ok
	all_ok = _ack_check(461, false, "invalidState") and all_ok
	all_ok = _ack_check(470, false, "invalidState") and all_ok
	all_ok = _ack_check(471, false, "rateLimited") and all_ok
	_report(all_ok, "演员端：六手势通过；down/trapped/冷却/非法手势/伪造字段/重复 seq 刷屏均被正确拒绝")
	return all_ok


func _evaluate_observer() -> bool:
	var stub_ok: bool = samples.size() > 0
	var identity_ok: bool = samples.size() > 0
	var facing_ok: bool = samples.size() > 0
	var saw_stand_early: bool = false
	var saw_down: bool = false
	var saw_trapped: bool = false
	var saw_stand_after: bool = false
	var gesture_seen: Dictionary = {}
	var forged_after_stand: bool = false
	var rejected_gesture_leaked: bool = false
	for s in samples:
		var tick: int = int(s["tick"])
		var e: Dictionary = s["entity"]
		var keys: Array = e.keys()
		keys.sort()
		var expected_keys: Array = STUB_KEYS.duplicate()
		expected_keys.sort()
		if keys != expected_keys or int(e.get("band", -1)) != 1:
			stub_ok = false
		if int(e.get("identityMark", -1)) != 1:
			identity_ok = false
		var fb: int = int(e.get("facingBand", -1))
		if fb < 0 or fb > 7:
			facing_ok = false
		var sil: String = str(e.get("silhouetteId", ""))
		if tick >= 5 and tick <= 29 and sil == "pose_stand":
			saw_stand_early = true
		if tick >= 31 and tick <= 44 and sil == "pose_down":
			saw_down = true
		if tick >= 46 and tick <= 59 and sil == "pose_trapped":
			saw_trapped = true
		if tick >= 61 and tick <= 64 and sil == "pose_stand":
			saw_stand_after = true
		if sil in ArbProtocol.GESTURE_IDS:
			gesture_seen[sil] = true
		if tick > 60 and sil == "pose_down":
			forged_after_stand = true  # 客户端伪造的 pose_down 从未被服务端采纳
		if tick >= 30 and tick <= 59 and (sil == "gesture_rescue" or sil == "gesture_follow"):
			rejected_gesture_leaked = true
	_report(stub_ok, "观察者：s_01 stub 恰好七字段且 band=1、无 L2 字段（样本 %d）" % samples.size())
	_report(identity_ok, "观察者：identityMark 全程恒为 1（姿态/手势切换正交不变）")
	_report(facing_ok, "观察者：facingBand 取值在 0..7（仅剪影朝向）")
	_report(saw_stand_early and saw_down and saw_trapped and saw_stand_after,
		"观察者：姿态时间线 stand→down→trapped→stand 均在 stub 中体现")
	var all_gestures: bool = true
	for g in ArbProtocol.GESTURE_IDS:
		if not gesture_seen.has(g):
			all_gestures = false
	_report(all_gestures, "观察者：六类手势逐一在 stub 中出现（%s）" % str(gesture_seen.keys()))
	_report(not forged_after_stand, "观察者：伪造 pose_down 从未写入 stub")
	_report(not rejected_gesture_leaked, "观察者：被拒手势（down/trapped 相位）未泄露到 stub")
	return stub_ok and identity_ok and facing_ok and saw_stand_early and saw_down and saw_trapped \
		and saw_stand_after and all_gestures and not forged_after_stand and not rejected_gesture_leaked
