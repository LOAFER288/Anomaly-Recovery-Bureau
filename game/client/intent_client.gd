# intent_client.gd
# 职责：T5-S1-INTENT 集成测试客户端。按 sessionId 执行脚本：
#   s_01（探针）：合法 recover / cooldown / 重复 seq / 越距 / 不可见 / 不存在 / notOwner / 同 tick 超频 / 越区 extract / 结算后 invalidState；
#   s_02（撤离者）：合法 recover → 到 tick 阈值后 extract → 重放同一意图验证幂等缓存 → 校验 settled 事件。
# 依赖：res://game/shared/protocol.gd；不引用 server/。
# 纯函数：否（SceneTree 网络会话）。
# 单测：tests/integration/run_intent_settle_poc.sh。
# 用法：godot --headless --path . -s res://game/client/intent_client.gd

extends SceneTree

const PORT: int = 8930
const EVAL_AFTER_SECONDS: float = 6.5
const EXTRACT_AT_TICK: int = 45

const ArbProtocol = preload("res://game/shared/protocol.gd")

const PROBER_STEPS: Array = [
	{"id": 101, "kind": "recover", "seq": 1, "extra": {"itemId": "e_near"}, "ok": true, "reason": ""},
	{"id": 102, "kind": "recover", "seq": 2, "extra": {"itemId": "e_near2"}, "ok": false, "reason": "cooldown"},
	{"id": 103, "kind": "recover", "seq": 2, "extra": {"itemId": "e_near2"}, "ok": false, "reason": "rateLimited"},
	{"id": 104, "kind": "recover", "seq": 3, "extra": {"itemId": "e_far"}, "ok": false, "reason": "outOfRange"},
	{"id": 105, "kind": "recover", "seq": 4, "extra": {"itemId": "e_hidden"}, "ok": false, "reason": "outOfRange"},
	{"id": 106, "kind": "recover", "seq": 5, "extra": {"itemId": "e_missing"}, "ok": false, "reason": "outOfRange"},
	{"id": 107, "kind": "recover", "seq": 6, "extra": {"itemId": "e_owned"}, "ok": false, "reason": "notOwner"},
	{"id": 110, "kind": "extract", "seq": 9, "extra": {"zoneId": "z1"}, "ok": false, "reason": "outOfRange"},
]

var connected: bool = false
var session_id: String = ""
var retry_clock: float = 0.0
var retries: int = 0
var elapsed: float = 0.0
var server_tick: int = -1
var phase: String = ""

var acks: Dictionary = {}
var ack_counts: Dictionary = {}
var recovered_events: Array = []
var extracted_events: Array = []
var settled_events: Array = []

var waiting_ack: int = -1
var earliest_send_tick: int = 0

var prober_step: int = 0
var prober_phase: String = "steps"
var extractor_step: int = 0
var extractor_extraction_id: String = ""
var extractor_replay_sent: bool = false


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
		print("[CLIENT] WELCOME session=", session_id, " spawn=(%.1f,%.1f)" % [
			float(data.get("spawnX", 0.0)), float(data.get("spawnY", 0.0))])
		return
	if kind == ArbProtocol.MSG_ACK:
		var id: int = int(data.get("id", -1))
		acks[id] = data
		ack_counts[id] = int(ack_counts.get(id, 0)) + 1
		print("[CLIENT] ACK session=", session_id, " id=", id, " ok=", data.get("ok", false),
			" reason=", str(data.get("reason", "")), " extractionId=", str(data.get("extractionId", "")),
			" count=", ack_counts[id])
		if waiting_ack == id:
			waiting_ack = -1
			earliest_send_tick = max(earliest_send_tick, server_tick + 1)
		return
	if kind == ArbProtocol.MSG_STATE:
		server_tick = int(data.get("tick", -1))
		phase = str(data.get("phase", ""))
		return
	if kind == ArbProtocol.MSG_RECOVERED:
		recovered_events.append(data)
		print("[CLIENT] EVENT recovered session=", session_id, " itemId=", str(data.get("itemId", "")),
			" by=", str(data.get("by", "")))
		return
	if kind == ArbProtocol.MSG_EXTRACTED:
		extracted_events.append(data)
		print("[CLIENT] EVENT extracted session=", session_id, " by=", str(data.get("by", "")),
			" extractionId=", str(data.get("extractionId", "")))
		return
	if kind == ArbProtocol.MSG_SETTLED:
		settled_events.append(data)
		var payload: Dictionary = data.get("payload", {})
		print("[CLIENT] EVENT settled session=", session_id, " extractionId=", str(payload.get("extractionId", "")),
			" total=", int(payload.get("total", -1)))
		return


func _send_intent(id: int, kind: String, seq: int, extra: Dictionary) -> void:
	var intent: Dictionary = ArbProtocol.make_intent(kind, id, seq, extra)
	var bytes: PackedByteArray = JSON.stringify(intent).to_utf8_buffer()
	var api: SceneMultiplayer = get_multiplayer() as SceneMultiplayer
	api.send_bytes(bytes, ArbProtocol.SERVER_PEER_ID, MultiplayerPeer.TRANSFER_MODE_RELIABLE, 1)
	print("[CLIENT] SEND session=", session_id, " id=", id, " kind=", kind, " seq=", seq, " extra=", str(extra))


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
	if session_id == "s_01":
		_tick_prober()
	elif session_id == "s_02":
		_tick_extractor()
	if elapsed >= EVAL_AFTER_SECONDS:
		var ok: bool = _evaluate()
		print("[CLIENT] RESULT ", "PASS" if ok else "FAIL")
		quit(0 if ok else 1)
	return false


func _tick_prober() -> void:
	if prober_phase == "steps":
		if prober_step >= PROBER_STEPS.size():
			prober_phase = "burst"
			return
		if waiting_ack >= 0 or server_tick < 5 or server_tick < earliest_send_tick:
			return
		var st: Dictionary = PROBER_STEPS[prober_step]
		_send_intent(int(st["id"]), str(st["kind"]), int(st["seq"]), st["extra"])
		waiting_ack = int(st["id"])
		prober_step += 1
		return
	if prober_phase == "burst":
		if waiting_ack >= 0 or server_tick < earliest_send_tick:
			return
		# 同一 tick 连发两条：第一条按具体原因失败，第二条必须被每 tick 速率上限拒绝。
		_send_intent(120, "recover", 10, {"itemId": "e_far"})
		_send_intent(121, "recover", 11, {"itemId": "e_far"})
		prober_phase = "burst_wait"
		return
	if prober_phase == "burst_wait":
		if acks.has(120) and acks.has(121):
			prober_phase = "wait_settled"
		return
	if prober_phase == "wait_settled":
		if settled_events.size() > 0:
			var settled_tick: int = int(settled_events[0].get("tick", 0))
			if server_tick >= settled_tick + 1 and waiting_ack < 0:
				_send_intent(130, "recover", 12, {"itemId": "e_near2"})
				waiting_ack = 130
				prober_phase = "invalid_wait"
		return
	if prober_phase == "invalid_wait":
		if acks.has(130):
			prober_phase = "done"
		return


func _tick_extractor() -> void:
	if extractor_step == 0:
		if server_tick < 3 or server_tick < earliest_send_tick or waiting_ack >= 0:
			return
		_send_intent(201, "recover", 1, {"itemId": "e_s02"})
		waiting_ack = 201
		extractor_step = 1
		return
	if extractor_step == 1:
		if acks.has(201) and waiting_ack < 0 and server_tick >= EXTRACT_AT_TICK and server_tick >= earliest_send_tick:
			_send_intent(202, "extract", 2, {"zoneId": "z1"})
			waiting_ack = 202
			extractor_step = 2
		return
	if extractor_step == 2:
		if acks.has(202) and waiting_ack < 0:
			extractor_extraction_id = str(acks[202].get("extractionId", ""))
			if server_tick >= earliest_send_tick:
				# 重放同一 intent id/seq：服务端应返回缓存 ack（同 extractionId），不重复结算。
				_send_intent(202, "extract", 2, {"zoneId": "z1"})
				extractor_replay_sent = true
				extractor_step = 3
		return
	if extractor_step == 3:
		if extractor_replay_sent and int(ack_counts.get(202, 0)) >= 2 and settled_events.size() > 0:
			extractor_step = 4
		return


func _report(ok: bool, label: String) -> void:
	print("[CLIENT] ", "PASS" if ok else "FAIL", " ", label)


func _evaluate() -> bool:
	if session_id == "s_01":
		return _evaluate_prober()
	if session_id == "s_02":
		return _evaluate_extractor()
	_report(false, "未获得 sessionId")
	return false


func _evaluate_prober() -> bool:
	var all_ok: bool = true
	for st in PROBER_STEPS:
		var id: int = int(st["id"])
		var ack: Dictionary = acks.get(id, {})
		var ok: bool = not ack.is_empty() and bool(ack.get("ok", false)) == bool(st["ok"])
		if not bool(st["ok"]):
			ok = ok and str(ack.get("reason", "")) == str(st["reason"])
		_report(ok, "intent id=%d kind=%s 期望 %s/%s 实际 %s/%s" % [
			id, str(st["kind"]), str(st["ok"]), str(st["reason"]),
			str(ack.get("ok", "missing")), str(ack.get("reason", "")),
		])
		all_ok = all_ok and ok
	var hidden_ack: Dictionary = acks.get(105, {})
	var missing_ack: Dictionary = acks.get(106, {})
	var same_code: bool = not hidden_ack.is_empty() and not missing_ack.is_empty() \
		and str(hidden_ack.get("reason", "")) == str(missing_ack.get("reason", ""))
	_report(same_code, "不可见物品与不存在物品返回同一原因码（无存在性泄露）")
	var burst_ok: bool = acks.has(120) and not bool(acks[120].get("ok", true)) \
		and acks.has(121) and str(acks[121].get("reason", "")) == "rateLimited"
	_report(burst_ok, "同 tick 超频：第二条被 rateLimited 拒绝")
	var invalid_ack: Dictionary = acks.get(130, {})
	var invalid_ok: bool = not invalid_ack.is_empty() and not bool(invalid_ack.get("ok", true)) \
		and str(invalid_ack.get("reason", "")) == "invalidState"
	_report(invalid_ok, "结算后 phase=settled：新意图被 invalidState 拒绝")
	var recovered_ok: bool = false
	for ev in recovered_events:
		if str(ev.get("itemId", "")) == "e_near" and str(ev.get("by", "")) == "s_01":
			recovered_ok = true
	_report(recovered_ok, "合法回收广播 recovered 事件（itemId=e_near, by=s_01）")
	return all_ok and same_code and burst_ok and invalid_ok and recovered_ok


func _evaluate_extractor() -> bool:
	var ack201: Dictionary = acks.get(201, {})
	var ok_recover: bool = not ack201.is_empty() and bool(ack201.get("ok", false))
	_report(ok_recover, "s_02 合法回收 e_s02 → ok:true")
	var ack202: Dictionary = acks.get(202, {})
	var ok_extract: bool = not ack202.is_empty() and bool(ack202.get("ok", false)) \
		and str(ack202.get("extractionId", "")) != ""
	_report(ok_extract, "撤离 z1 → ok:true 且生成 extractionId（%s）" % str(ack202.get("extractionId", "")))
	var replay_ok: bool = int(ack_counts.get(202, 0)) >= 2 \
		and str(ack202.get("extractionId", "")) == extractor_extraction_id
	_report(replay_ok, "重放同一 extract 意图 → 返回同一 extractionId（幂等缓存，count=%d）" % int(ack_counts.get(202, 0)))
	var settled_ok: bool = false
	var settled_total: int = -1
	if settled_events.size() > 0:
		var payload: Dictionary = settled_events[0].get("payload", {})
		settled_total = int(payload.get("total", -1))
		settled_ok = str(payload.get("sessionId", "")) == "s_02" \
			and str(payload.get("extractionId", "")) == extractor_extraction_id \
			and settled_total == 10
	_report(settled_ok, "settled 事件携带 SettlementSummary：session=s_02 / total=10（实际 %d）" % settled_total)
	var extracted_ok: bool = extracted_events.size() >= 1 \
		and str(extracted_events[0].get("extractionId", "")) == extractor_extraction_id
	_report(extracted_ok, "extracted 事件携带同一 extractionId")
	return ok_recover and ok_extract and replay_ok and settled_ok and extracted_ok
