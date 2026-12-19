# intent_server.gd
# 职责：T5-S1-INTENT 专用 headless 服务端。ENet 接入 + 30Hz tick + recover/extract 意图校验 +
#   结算幂等（调用 Python sqlite3 旁路）+ ack/事件下发。仅 PoC/集成测试用，不是最终 raid 服务端。
# 依赖：game/server/intents.gd、game/shared/{protocol,world_state,step,rng}.gd、
#   tools/persistence/settle.py（经 OS.execute 调用）。
# 纯函数：否（SceneTree 网络会话 + 持久化子进程）。
# 单测：tests/integration/run_intent_settle_poc.sh（1 服务端 + 2 客户端 + sqlite 断言）。
# TODO(engineering-lead, T5-S2-INTENT)：正式实现应把 settle.py 调用移出 tick（线程/常驻 loopback HTTP），
#   并支持 transfer/toggleLight/gesture 意图与重连令牌；本 PoC 仅覆盖 recover/extract。
# 用法：godot --headless --path . -s res://game/server/intent_server.gd -- --db=<sqlite> [--settle-script=<py>]

extends SceneTree

const PORT: int = 8930
const MAX_CLIENTS: int = 4
const TICK_LIMIT: int = 150
const SPAWN_POINTS: Array = [Vector2(-100.0, 0.0), Vector2(100.0, 0.0), Vector2(-100.0, 120.0), Vector2(100.0, 120.0)]

const ArbProtocol = preload("res://game/shared/protocol.gd")
const ArbWorldState = preload("res://game/shared/world_state.gd")
const ArbStep = preload("res://game/shared/step.gd")
const ArbRng = preload("res://game/shared/rng.gd")
const Intents = preload("res://game/server/intents.gd")

var world: Dictionary
var rng
var intents
var peer_to_session: Dictionary = {}
var session_to_peer: Dictionary = {}
var session_order: Array = []
var next_session_index: int = 0
var pending_intents: Array = []  # [{session, data}]
var processed_acks: Dictionary = {}  # session -> {intent_id: ack}
var tick: int = 0
var phase: String = "active"
var settle_counter: int = 0

var db_path: String = ""
var settle_script_path: String = ""


func _initialize() -> void:
	for arg in OS.get_cmdline_user_args():
		var text: String = str(arg)
		if text.begins_with("--db="):
			db_path = text.substr(5)
		elif text.begins_with("--settle-script="):
			settle_script_path = text.substr(16)
	if db_path == "":
		db_path = OS.get_temp_dir().path_join("arb_intent_poc/settle.sqlite3")
	if settle_script_path == "":
		settle_script_path = ProjectSettings.globalize_path("res://tools/persistence/settle.py")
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
	intents = Intents.new()
	_setup_items()
	print("[SERVER] READY port=", PORT, " db=", db_path, " settle_script=", settle_script_path)


func _setup_items() -> void:
	# 测试用物品布局（s_01 在 (-100,0)，s_02 在 (100,0)）：
	#   e_near/e_near2: 可达；e_far: 可见但超出交互半径；e_hidden: L0（远距外）；e_owned: 可见但归 s_02；e_s02: s_02 可达。
	world["items"]["e_near"] = ArbWorldState.make_item("e_near", -80.0, 10.0, "shelf")
	world["items"]["e_near2"] = ArbWorldState.make_item("e_near2", -70.0, -20.0, "shelf")
	world["items"]["e_far"] = ArbWorldState.make_item("e_far", -10.0, 0.0, "floor")
	world["items"]["e_hidden"] = ArbWorldState.make_item("e_hidden", 2000.0, 0.0, "floor")
	world["items"]["e_owned"] = ArbWorldState.make_item("e_owned", -80.0, -10.0, "shelf")
	world["items"]["e_owned"]["carriedBy"] = "s_02"
	world["items"]["e_s02"] = ArbWorldState.make_item("e_s02", 80.0, 10.0, "shelf")


func _on_peer_connected(peer_id: int) -> void:
	var index: int = next_session_index
	next_session_index += 1
	var sid: String = "s_%02d" % (index + 1)
	peer_to_session[peer_id] = sid
	session_to_peer[sid] = peer_id
	session_order.append(sid)
	processed_acks[sid] = {}
	var spawn: Vector2 = SPAWN_POINTS[index % SPAWN_POINTS.size()]
	var player: Dictionary = ArbWorldState.make_player(sid, spawn.x, spawn.y)
	player["flashlightOn"] = true
	world["players"][sid] = player
	print("[SERVER] PEER_CONNECTED peer=", peer_id, " session=", sid, " spawn=(%.1f,%.1f)" % [spawn.x, spawn.y])
	_send_json(peer_id, {
		"t": "welcome", "sessionId": sid, "spawnX": spawn.x, "spawnY": spawn.y,
		"phase": phase, "tickRate": ArbProtocol.TICK_RATE,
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
	# 不信任包内自称 sessionId；session 只来自 peer→session 映射。
	data.erase("sessionId")
	if str(data.get("t", "")) == ArbProtocol.MSG_INTENT:
		pending_intents.append({"session": sid, "data": data})
	else:
		print("[SERVER] AUDIT wrongType peer=", peer_id, " t=", str(data.get("t", "")))


func _physics_process(_delta: float) -> bool:
	if session_order.size() < 2:
		return false
	tick += 1
	intents.begin_tick(tick)
	var queue: Array = pending_intents
	pending_intents = []
	for entry in queue:
		_handle_intent(str(entry["session"]), entry["data"])
	world = ArbStep.step(world, {}, ArbProtocol.FIXED_DT, rng)
	_broadcast_state()
	if tick >= TICK_LIMIT:
		print("[SERVER] DONE tick=", tick, " phase=", phase)
		quit(0)
	return false


func _handle_intent(session: String, data: Dictionary) -> void:
	var intent_id: int = int(data.get("id", -1))
	# 幂等重放：同 session 同 intent id 且已处理 → 返回缓存 ack，不重复结算/发奖。
	if processed_acks.get(session, {}).has(intent_id):
		var cached: Dictionary = processed_acks[session][intent_id]
		_send_ack(session, cached.duplicate(true))
		print("[SERVER] INTENT_REPLAY session=", session, " id=", intent_id,
			" ok=", cached.get("ok", false), " extractionId=", str(cached.get("extractionId", "")))
		return
	var result: Dictionary = intents.process(data, session, world, phase, [])
	if not bool(result.get("ok", false)):
		var fail_ack: Dictionary = ArbProtocol.make_ack(intent_id, false, tick, str(result.get("reason", "invalidState")))
		_store_ack(session, intent_id, fail_ack)
		_send_ack(session, fail_ack)
		print("[SERVER] INTENT session=", session, " id=", intent_id, " kind=", str(data.get("kind", "")),
			" ok=false reason=", str(result.get("reason", "")), " tick=", tick)
		return
	if str(result.get("kind", "")) == "recover":
		var ok_ack: Dictionary = ArbProtocol.make_ack(intent_id, true, tick)
		_store_ack(session, intent_id, ok_ack)
		_send_ack(session, ok_ack)
		_broadcast({"t": ArbProtocol.MSG_RECOVERED, "tick": tick, "itemId": str(result.get("itemId", "")), "by": session})
		print("[SERVER] INTENT session=", session, " id=", intent_id, " kind=recover ok=true itemId=",
			str(result.get("itemId", "")), " tick=", tick)
		return
	if str(result.get("kind", "")) == "extract":
		_do_extract(session, intent_id, str(result.get("zoneId", "")))
		return


func _do_extract(session: String, intent_id: int, zone_id: String) -> void:
	settle_counter += 1
	var extraction_id: String = "x_%s_%d_%d" % [session, tick, settle_counter]
	var summary: Dictionary = _build_settlement(session, extraction_id)
	var side: Dictionary = _run_settle(summary)
	if not bool(side.get("ok", false)):
		var fail_ack: Dictionary = ArbProtocol.make_ack(intent_id, false, tick, "invalidState")
		_store_ack(session, intent_id, fail_ack)
		_send_ack(session, fail_ack)
		print("[SERVER] SETTLE_ERROR session=", session, " extractionId=", extraction_id, " detail=", str(side.get("error", "")))
		return
	var stored_summary: Dictionary = side.get("summary", summary)
	phase = "settled"
	var ok_ack: Dictionary = ArbProtocol.make_ack(intent_id, true, tick, "", extraction_id)
	_store_ack(session, intent_id, ok_ack)
	_send_ack(session, ok_ack)
	_broadcast({"t": ArbProtocol.MSG_EXTRACTED, "tick": tick, "by": session, "extractionId": extraction_id})
	_broadcast({"t": ArbProtocol.MSG_SETTLED, "tick": tick, "payload": stored_summary})
	print("[SERVER] EXTRACT session=", session, " zoneId=", zone_id, " extractionId=", extraction_id,
		" duplicate=", side.get("duplicate", false), " rows=", side.get("rows", -1),
		" total=", stored_summary.get("total", 0), " tick=", tick)


func _build_settlement(session: String, extraction_id: String) -> Dictionary:
	var recovered: Array = []
	var total: int = 0
	var player: Dictionary = world["players"].get(session, {})
	for item_id in player.get("carrying", []):
		recovered.append({"itemId": str(item_id), "value": 10})
		total += 10
	var penalties: Array = []
	if int(player.get("healthBand", 2)) < 2:
		penalties.append({"reason": "injured", "value": 2})
		total -= 2
	return {
		"extractionId": extraction_id,
		"sessionId": session,
		"missionId": "m_01",
		"recovered": recovered,
		"penalties": penalties,
		"total": total,
		"durabilityChanges": [],
		"serverTime": tick,
	}


func _run_settle(summary: Dictionary) -> Dictionary:
	# OS.execute 没有 stdin 参数：把请求写到临时 JSON 文件再以 --json-file 传给 Python。
	var request_path: String = db_path + ".req.json"
	var file := FileAccess.open(request_path, FileAccess.WRITE)
	if file == null:
		return {"ok": false, "error": "cannot write request file"}
	file.store_string(JSON.stringify({"op": "settle", "summary": summary}))
	file.close()
	var output: Array = []
	var args := PackedStringArray([settle_script_path, "--db", db_path, "--json-file", request_path])
	var code: int = OS.execute("python", args, output, true)
	var stdout: String = ""
	for i in range(output.size()):
		stdout += str(output[i])
	stdout = stdout.strip_edges()
	print("[SERVER] PERSIST rc=", code, " stdout_len=", stdout.length())
	if code != 0:
		print("[SERVER] PERSIST_ERROR rc=", code, " out=", stdout.substr(0, 300))
		return {"ok": false, "error": stdout}
	var parsed: Variant = JSON.parse_string(stdout)
	if not (parsed is Dictionary):
		return {"ok": false, "error": "invalid json from sidecar"}
	return parsed


func _store_ack(session: String, intent_id: int, ack: Dictionary) -> void:
	if not processed_acks.has(session):
		processed_acks[session] = {}
	processed_acks[session][intent_id] = ack.duplicate(true)


func _send_ack(session: String, ack: Dictionary) -> void:
	var peer_id: int = int(session_to_peer.get(session, 0))
	if peer_id != 0:
		_send_json(peer_id, ack, MultiplayerPeer.TRANSFER_MODE_RELIABLE, 0)


func _broadcast(payload: Dictionary) -> void:
	for sid in session_order:
		var peer_id: int = int(session_to_peer.get(sid, 0))
		if peer_id != 0:
			_send_json(peer_id, payload, MultiplayerPeer.TRANSFER_MODE_RELIABLE, 0)


func _broadcast_state() -> void:
	for sid in session_order:
		var peer_id: int = int(session_to_peer.get(sid, 0))
		if peer_id == 0:
			continue
		_send_json(peer_id, {
			"t": ArbProtocol.MSG_STATE, "tick": tick, "phase": phase,
			"players": world.get("players", {}),
		}, MultiplayerPeer.TRANSFER_MODE_RELIABLE, 0)


func _send_json(peer_id: int, payload: Dictionary, mode: int, channel: int) -> void:
	var bytes: PackedByteArray = JSON.stringify(payload).to_utf8_buffer()
	var api: SceneMultiplayer = get_multiplayer() as SceneMultiplayer
	api.send_bytes(bytes, peer_id, mode, channel)
