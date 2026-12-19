# net_client.gd
# 职责：headless 集成测试客户端。真实连接 ENet 服务端、30Hz 发输入、接收逐客户端 payload，
#   断言位置收敛、clamp 限速、band=0 无实体字段、恢复可见；FAIL 退出码非 0。
# 依赖：res://game/shared/protocol.gd；不引用 server/。仅集成测试用，非正式表现层。
# 纯函数：否（SceneTree 网络会话）。
# 单测：tests/integration/run_net_poc.sh（1 服务端 + 2 客户端）。
# 未实现（TODO）：本地预测/和解/远端插值（S1-6）、正式 HUD/场景（T5-S2-CLIENT）。
# 用法：godot --headless --path . -s res://game/client/net_client.gd [-- --input=oversize]

extends SceneTree

const PORT: int = 8920
const MAX_SEND_TICKS: int = 120
const EVAL_AFTER_SECONDS: float = 5.5
const MAX_SPEED_PER_TICK: float = 4.0001  # 120 世界单位/秒 ÷ 30Hz

const ArbProtocol = preload("res://game/shared/protocol.gd")

var input_mode: String = "normal"
var connected: bool = false
var session_id: String = ""
var retry_clock: float = 0.0
var retries: int = 0
var elapsed: float = 0.0
var input_seq: int = 0
var send_ticks: int = 0
var snapshots: Array = []
var last_other_pos: Dictionary = {}
var last_other_tick: int = -1
var max_other_delta: float = 0.0
var self_present: bool = false
var snap_logged: Dictionary = {}


func _initialize() -> void:
	for arg in OS.get_cmdline_user_args():
		if str(arg).begins_with("--input="):
			input_mode = str(arg).split("=")[1]
	_connect_peer()
	get_multiplayer().peer_packet.connect(_on_packet)
	get_multiplayer().connected_to_server.connect(_on_connected)
	print("[CLIENT] START pid=", OS.get_process_id(), " input_mode=", input_mode)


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


func _on_packet(peer_id: int, bytes: PackedByteArray) -> void:
	var parsed: Variant = JSON.parse_string(bytes.get_string_from_utf8())
	if not (parsed is Dictionary):
		return
	var data: Dictionary = parsed
	var kind: String = str(data.get("t", ""))
	if kind == "welcome":
		session_id = str(data.get("sessionId", ""))
		print("[CLIENT] WELCOME session=", session_id, " tickRate=", data.get("tickRate", 0))
		return
	if kind != ArbProtocol.MSG_STATE:
		return
	if session_id == "":
		return
	var snap: Dictionary = {"tick": int(data.get("tick", 0)), "players": data.get("players", {})}
	snapshots.append(snap)
	if snap["players"].has(session_id):
		self_present = true
	_track_other_delta(snap)
	_log_snapshot(snap)


func _other_id() -> String:
	if session_id == "s_01":
		return "s_02"
	if session_id == "s_02":
		return "s_01"
	return ""


func _track_other_delta(snap: Dictionary) -> void:
	var other: String = _other_id()
	if other == "":
		return
	var players: Dictionary = snap["players"]
	if not players.has(other):
		return
	var tick: int = int(snap["tick"])
	if tick > 55:
		return  # 只统计阶段 A（无墙、band=2）的位移
	var pos: Dictionary = players[other]
	var current: Dictionary = {"x": float(pos.get("x", 0.0)), "y": float(pos.get("y", 0.0))}
	if not last_other_pos.is_empty() and tick > last_other_tick:
		var dx: float = float(current["x"]) - float(last_other_pos["x"])
		var dy: float = float(current["y"]) - float(last_other_pos["y"])
		var distance: float = Vector2(dx, dy).length()
		var per_tick: float = distance / float(tick - last_other_tick)
		if per_tick > max_other_delta:
			max_other_delta = per_tick
	last_other_pos = current
	last_other_tick = tick


func _log_snapshot(snap: Dictionary) -> void:
	var tick: int = int(snap["tick"])
	if tick % 15 != 0 or snap_logged.has(tick):
		return
	snap_logged[tick] = true
	print("[CLIENT] SNAP tick=", tick, " ", _format_players(snap["players"]))


func _format_players(players: Dictionary) -> String:
	var ids: Array = players.keys()
	ids.sort()
	var parts: Array = []
	for pid in ids:
		var p: Dictionary = players[pid]
		parts.append("%s=(%.2f,%.2f)" % [str(pid), float(p.get("x", 0.0)), float(p.get("y", 0.0))])
	return " ".join(parts)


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
	if session_id != "" and send_ticks < MAX_SEND_TICKS:
		_send_input()
	if elapsed >= EVAL_AFTER_SECONDS:
		var ok: bool = _evaluate()
		quit(0 if ok else 1)
	return false


func _send_input() -> void:
	send_ticks += 1
	var aim_x: float = 1.0 if session_id == "s_01" else -1.0
	var move_y: float = 0.25
	if input_mode == "oversize":
		# 故意发非法超大值测试服务端 clamp；前 20 tick 后归零，避免走出可见范围。
		move_y = 9999.0 if send_ticks <= 20 else 0.0
	# 故意不调用 ArbProtocol.make_input（它会客户端侧 clamp）：模拟不可信客户端发原始超大值，
	# 由服务端自行 clamp 并记审计。
	var input: Dictionary = {
		"t": ArbProtocol.MSG_INPUT, "seq": input_seq, "tick": send_ticks,
		"moveX": 0.0, "moveY": move_y, "aimX": aim_x, "aimY": 0.0, "flags": 0,
	}
	input_seq += 1
	var bytes: PackedByteArray = JSON.stringify(input).to_utf8_buffer()
	var api: SceneMultiplayer = get_multiplayer() as SceneMultiplayer
	api.send_bytes(bytes, ArbProtocol.SERVER_PEER_ID, MultiplayerPeer.TRANSFER_MODE_UNRELIABLE_ORDERED, 1)


func _evaluate() -> bool:
	var other: String = _other_id()
	var other_in_phase_a: bool = false
	var other_absent_phase_b: bool = false
	var other_in_phase_c: bool = false
	var phase_b_samples: int = 0
	for s in snapshots:
		var tick: int = int(s["tick"])
		var players: Dictionary = s["players"]
		var other_present: bool = players.has(other)
		if tick >= 5 and tick <= 55 and other_present:
			other_in_phase_a = true
		if tick >= 65 and tick <= 85:
			phase_b_samples += 1
			if not other_present:
				other_absent_phase_b = true
		if tick >= 95 and tick <= 115 and other_present:
			other_in_phase_c = true

	var ok_welcome: bool = session_id != ""
	var ok_a: bool = other_in_phase_a and self_present
	var ok_b: bool = phase_b_samples > 0 and other_absent_phase_b
	var ok_c: bool = other_in_phase_c
	var ok_speed: bool = max_other_delta > 0.0 and max_other_delta <= MAX_SPEED_PER_TICK

	print("[CLIENT] EVAL session=", session_id, " snapshots=", snapshots.size(),
		" phase_b_samples=", phase_b_samples, " max_other_delta_per_tick=", "%.4f" % max_other_delta)
	print("[CLIENT] ", "PASS" if ok_welcome else "FAIL", " welcome/sessionId")
	print("[CLIENT] ", "PASS" if ok_a else "FAIL", " 阶段A：收到对方位置且自身权威位置存在")
	print("[CLIENT] ", "PASS" if ok_b else "FAIL", " 阶段B(band=0)：payload 中不含对方实体")
	print("[CLIENT] ", "PASS" if ok_c else "FAIL", " 阶段C：恢复可见，再次收到对方")
	print("[CLIENT] ", "PASS" if ok_speed else "FAIL",
		" 服务端权威限速：对方每 tick 位移 <= %.4f（实测 %.4f）" % [MAX_SPEED_PER_TICK, max_other_delta])
	var overall: bool = ok_welcome and ok_a and ok_b and ok_c and ok_speed
	print("[CLIENT] RESULT ", "PASS" if overall else "FAIL")
	return overall
