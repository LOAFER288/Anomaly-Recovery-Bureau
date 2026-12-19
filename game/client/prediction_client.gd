# prediction_client.gd
# 职责：headless 预测/和解/插值集成测试客户端。30Hz 发输入并本地预测；人为延迟处理权威快照
#   模拟网络延迟；收到快照后和解；远端实体走 100ms 插值缓冲；输出 PASS/FAIL 与真实数值。
# 依赖：res://game/client/prediction.gd、res://game/client/remote_interpolator.gd、
#   res://game/shared/protocol.gd；不引用 server/。
# 纯函数：否（SceneTree 网络会话）。
# 单测：tests/integration/run_prediction_poc.sh。
# 用法：godot --headless --path . -s res://game/client/prediction_client.gd \
#         [-- --input=normal] [--delay-ticks=3] [--inject-error-tick=40]

extends SceneTree

const PORT: int = 8920
const MAX_SEND_TICKS: int = 90
const EVAL_AFTER_SECONDS: float = 5.5
const MAX_SPEED_PER_TICK: float = 4.0001
const INTERP_DELAY: float = 0.1

const ArbProtocol = preload("res://game/shared/protocol.gd")
const ArbPrediction = preload("res://game/client/prediction.gd")
const ArbRemoteInterp = preload("res://game/client/remote_interpolator.gd")

var input_mode: String = "normal"
var delay_ticks: int = 3
var inject_error_tick: int = 40

var connected: bool = false
var session_id: String = ""
var retry_clock: float = 0.0
var retries: int = 0
var elapsed: float = 0.0
var input_seq: int = 0
var send_ticks: int = 0
var injected: bool = false
var pending_packets: Array = []

var predictor
var interpolator

# 断言统计
var determinism_ok: bool = false
var reconcile_events: int = 0
var normal_max_diff: float = 0.0
var global_max_diff: float = 0.0
var last_pred_pos: Vector2 = Vector2.ZERO
var last_auth_pos: Vector2 = Vector2.ZERO
var last_pending: int = -1
var remote_snapshots: int = 0
var last_remote_tick: int = -1
var last_remote_pos: Vector2 = Vector2.ZERO
var max_consecutive_jump: float = 0.0
var interp_samples: int = 0
var interp_strict_between: int = 0
var interp_out_of_range: int = 0


func _initialize() -> void:
	for arg in OS.get_cmdline_user_args():
		var text: String = str(arg)
		if text.begins_with("--input="):
			input_mode = text.split("=")[1]
		elif text.begins_with("--delay-ticks="):
			delay_ticks = int(text.split("=")[1])
		elif text.begins_with("--inject-error-tick="):
			inject_error_tick = int(text.split("=")[1])
	determinism_ok = _run_determinism_check()
	print("[CLIENT] START pid=", OS.get_process_id(), " input_mode=", input_mode,
		" delay_ticks=", delay_ticks, " inject_error_tick=", inject_error_tick,
		" determinism=", determinism_ok)
	_connect_peer()
	get_multiplayer().peer_packet.connect(_on_packet)
	get_multiplayer().connected_to_server.connect(_on_connected)


func _run_determinism_check() -> bool:
	# 同输入序列两次预测结果逐点一致（共享 ArbStep.step 确定性的直接验证）。
	var p1 = ArbPrediction.new("s_det", 0.0, 0.0, 7)
	var p2 = ArbPrediction.new("s_det", 0.0, 0.0, 7)
	var ok: bool = true
	for i in range(30):
		var mx: float = float((i % 5) - 2) / 2.0
		var my: float = 0.5
		var inp: Dictionary = ArbProtocol.make_input(i, i, mx, my, 1.0, 0.0, 0)
		var a: Vector2 = p1.apply_input(inp)
		var b: Vector2 = p2.apply_input(inp)
		if a.distance_to(b) > 0.000001:
			ok = false
	print("[CLIENT] DETERMINISM ", "PASS" if ok else "FAIL",
		" p1_end=", p1.local_position(), " p2_end=", p2.local_position())
	return ok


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
		var sx: float = float(data.get("spawnX", 0.0))
		var sy: float = float(data.get("spawnY", 0.0))
		predictor = ArbPrediction.new(session_id, sx, sy, 20261219)
		interpolator = ArbRemoteInterp.new(INTERP_DELAY)
		print("[CLIENT] WELCOME session=", session_id, " spawn=(%.1f,%.1f)" % [sx, sy])
		return
	if kind == ArbProtocol.MSG_STATE:
		pending_packets.append({"arrival": elapsed, "payload": data})


func _other_id() -> String:
	if session_id == "s_01":
		return "s_02"
	if session_id == "s_02":
		return "s_01"
	return ""


func _now() -> float:
	return float(Time.get_ticks_msec()) / 1000.0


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
	if session_id != "" and predictor != null:
		if send_ticks < MAX_SEND_TICKS:
			_send_and_predict()
		_process_delayed_packets()
		predictor.decay_visual_offset()
	if elapsed >= EVAL_AFTER_SECONDS:
		var ok: bool = _evaluate()
		quit(0 if ok else 1)
	return false


func _send_and_predict() -> void:
	send_ticks += 1
	var aim_x: float = 1.0 if session_id == "s_01" else -1.0
	var move_y: float = 0.5
	if input_mode == "oversize":
		move_y = 9999.0 if send_ticks <= 20 else 0.0
	# 本地预测用 make_input（与服务端 clamp 后值一致）；发往服务端用原始值，验证服务端自行 clamp。
	var predicted_input: Dictionary = ArbProtocol.make_input(input_seq, send_ticks, 0.0, move_y, aim_x, 0.0, 0)
	predictor.apply_input(predicted_input)
	var raw_input: Dictionary = {
		"t": ArbProtocol.MSG_INPUT, "seq": input_seq, "tick": send_ticks,
		"moveX": 0.0, "moveY": move_y, "aimX": aim_x, "aimY": 0.0, "flags": 0,
	}
	input_seq += 1
	if not injected and send_ticks == inject_error_tick:
		injected = true
		predictor.inject_prediction_error(Vector2(10.0, 0.0))
		print("[CLIENT] INJECT_PREDICTION_ERROR tick=", send_ticks, " offset=(10.0,0.0) at pos=",
			predictor.local_position())
	var bytes: PackedByteArray = JSON.stringify(raw_input).to_utf8_buffer()
	var api: SceneMultiplayer = get_multiplayer() as SceneMultiplayer
	api.send_bytes(bytes, ArbProtocol.SERVER_PEER_ID, MultiplayerPeer.TRANSFER_MODE_UNRELIABLE_ORDERED, 1)


func _process_delayed_packets() -> void:
	if pending_packets.is_empty():
		return
	var delay_sec: float = float(delay_ticks) * ArbProtocol.FIXED_DT
	var keep: Array = []
	for q in pending_packets:
		if elapsed - float(q["arrival"]) >= delay_sec:
			_process_state(q["payload"])
		else:
			keep.append(q)
	pending_packets = keep


func _process_state(payload: Dictionary) -> void:
	var tick: int = int(payload.get("tick", 0))
	var players: Dictionary = payload.get("players", {})
	var ack_seq: int = int(payload.get("ackSeq", -1))
	if predictor != null and players.has(session_id):
		var res: Dictionary = predictor.on_authority(tick, players, ack_seq)
		reconcile_events += 1
		var diff: float = float(res["diff"])
		if diff > global_max_diff:
			global_max_diff = diff
		if str(res["mode"]) == "smooth" and diff > normal_max_diff:
			normal_max_diff = diff
		last_pred_pos = res["predicted"]
		last_auth_pos = res["authority"]
		last_pending = int(res["pending"])
		if str(res["mode"]) == "hard" or reconcile_events % 15 == 0:
			print("[CLIENT] RECON tick=", tick, " ackSeq=", ack_seq,
				" diff=%.4f" % diff, " mode=", res["mode"], " pending=", res["pending"],
				" pred=", res["predicted"], " auth=", res["authority"])
	if interpolator != null:
		var other: String = _other_id()
		if other != "" and players.has(other):
			var p: Dictionary = players[other]
			var rx: float = float(p.get("x", 0.0))
			var ry: float = float(p.get("y", 0.0))
			interpolator.push_snapshot(tick, rx, ry, _now())
			remote_snapshots += 1
			if last_remote_tick >= 0 and tick == last_remote_tick + 1:
				var jump: float = Vector2(rx, ry).distance_to(last_remote_pos)
				if jump > max_consecutive_jump:
					max_consecutive_jump = jump
			last_remote_tick = tick
			last_remote_pos = Vector2(rx, ry)
		elif other != "":
			interpolator.clear()  # 对方 band=0：不在插值缓冲中保留旧样本


func _process(_delta: float) -> bool:
	if session_id == "" or interpolator == null or elapsed < 0.3:
		return false
	var res: Dictionary = interpolator.sample(_now())
	if not bool(res.get("valid", false)):
		return false
	interp_samples += 1
	if bool(res.get("interpolated", false)):
		var x: float = float(res["x"])
		var y: float = float(res["y"])
		var ax: float = float(res["a_x"])
		var ay: float = float(res["a_y"])
		var bx: float = float(res["b_x"])
		var by: float = float(res["b_y"])
		var eps: float = 0.000001
		var out_of_range: bool = x < min(ax, bx) - eps or x > max(ax, bx) + eps \
			or y < min(ay, by) - eps or y > max(ay, by) + eps
		if out_of_range:
			interp_out_of_range += 1
		var strict: bool = (x > min(ax, bx) + eps and x < max(ax, bx) - eps) \
			or (y > min(ay, by) + eps and y < max(ay, by) - eps)
		if strict:
			interp_strict_between += 1
	return false


func _evaluate() -> bool:
	var ok_welcome: bool = session_id != "" and predictor != null
	var ok_determinism: bool = determinism_ok
	var hard_count: int = 0
	var smooth_count: int = 0
	if predictor != null:
		hard_count = predictor.hard_count
		smooth_count = predictor.smooth_count
	var final_diff: float = last_pred_pos.distance_to(last_auth_pos)
	var ok_reconcile: bool = reconcile_events > 0 \
		and hard_count >= 1 and smooth_count >= 1 \
		and normal_max_diff <= 0.05 \
		and last_pending == 0 and final_diff <= 0.05
	var ok_interp: bool = remote_snapshots >= 10 and interp_samples > 0 \
		and interp_strict_between > 0 and interp_out_of_range == 0 \
		and max_consecutive_jump <= MAX_SPEED_PER_TICK

	print("[CLIENT] EVAL session=", session_id, " reconcile_events=", reconcile_events,
		" smooth=", smooth_count, " hard=", hard_count,
		" normal_max_diff=%.5f" % normal_max_diff, " global_max_diff=%.5f" % global_max_diff,
		" last_pending=", last_pending, " final_pred_vs_auth=%.5f" % final_diff)
	print("[CLIENT] EVAL interp remote_snapshots=", remote_snapshots, " interp_samples=", interp_samples,
		" strict_between=", interp_strict_between, " out_of_range=", interp_out_of_range,
		" max_consecutive_jump=%.4f" % max_consecutive_jump)
	print("[CLIENT] ", "PASS" if ok_welcome else "FAIL", " welcome/sessionId")
	print("[CLIENT] ", "PASS" if ok_determinism else "FAIL", " 确定性：同输入序列两次预测一致")
	print("[CLIENT] ", "PASS" if ok_reconcile else "FAIL", " 和解收敛：smooth/hard 生效、最终与权威差 <= 0.05 且无 pending")
	print("[CLIENT] ", "PASS" if ok_interp else "FAIL", " 远端插值：严格中间值存在、无越界、无跳变")
	var overall: bool = ok_welcome and ok_determinism and ok_reconcile and ok_interp
	print("[CLIENT] RESULT ", "PASS" if overall else "FAIL")
	return overall
