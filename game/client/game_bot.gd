# game_bot.gd
# 职责：headless 灰盒 bot（真实 ENet 客户端；走 hello → welcome → roomStatic → 30Hz input → intent/ack →
#   extracted/settled 全协议）。两种模式：
#   --mode=raid：角色 A（回收 target 类别 ≥2 件含 target）/ B（回收任意非目标 ≥1 件，含 drop/gesture/speak）
#     → 两人进撤离区 → extract（A 在窗口开+两人在区后周期 0.6s 尝试；B 先单人尝试拿登载协议 invalidState）
#     → 收 extracted/settled；全程收集 band/字段/原因码/事件证据写入 --report=<json> 供
#     tests/integration/graybox_e2e_check.py 断言。
#   --mode=reconnect：取 1 件 → 断线 → 宽限内带 token 重连（期望同 sessionId/rejoined=true/携带物仍在/
#     先 roomStatic 再 state）→ 再断线等宽限过期 → 带同 token 重连（期望 rejoined=false/新 sessionId/空携带）。
# 依赖：res://game/shared/{protocol,balance}.gd、res://game/client/bot_nav.gd；不引用 server/。
# 纯函数：否（SceneTree 网络会话）。不读 Time/全局随机；不使用服务端 sim/mapgen 内部数据（寻路只吃 roomStatic）。
# 用法：godot --headless --path . -s res://game/client/game_bot.gd -- --port=8920 --role=A --nickname=botA \
#         --report=/abs/path/rep_a.json [--mode=raid|reconnect] [--max-wall=150] [--torch=0] [--enemy-mode=victim|rescuer]
#   --enemy-mode（S8，ADR-016，仅联机听伥演练）：victim=站桩（--torch=1 开手电）；rescuer=手电关、见队友倒地走向其 30u 内站定。
#     默认空 = 既有 raid 行为不变。同时记录听伥可见性观测 / 自身 healthBand 轨迹 / threatConfirmed。

extends SceneTree

const Protocol = preload("res://game/shared/protocol.gd")
const BAL = preload("res://game/shared/balance.gd")
const Nav = preload("res://game/client/bot_nav.gd")

const STUB_FIELDS: Array = ["id", "x", "y", "silhouetteId", "facingBand", "identityMark", "band"]
const NOISE_FIELDS: Array = ["t", "id", "tick", "directionBand", "intensity", "kind", "distortion"]
const STATIC_FORBIDDEN: Array = ["items", "enemies", "lights", "players", "noises", "items_state", "world"]

# ---- CLI ----
var host: String = "127.0.0.1"
var port: int = 8920
var role: String = "A"
var mode: String = "raid"
var nickname: String = "bot"
var report_path: String = ""
var max_wall: float = 150.0
var want_torch: bool = false
var item_kinds: Array = []
# S8（ADR-016）：听伥联机演练（默认空=不启用，既有行为不变）
var enemy_mode: String = ""
var my_health_band: int = 2
var last_health_band: int = 2
var health_trace: Array = []
var downed_count: int = 0
var revived_count: int = 0
var threat_events: Array = []
var teammates_obs: Dictionary = {}      # pid -> {x, y, band, down, tick}
var enemies_obs: Dictionary = {}        # eid -> {x, y, band, alertBand, tick}
var enemy_bands_seen: Dictionary = {}
var enemy_alert_seen: Dictionary = {}   # 仅在 band==2 时读取 alertBand
var enemy_field_violations: int = 0
var teammate_down_states: int = 0
var rescue_move_ticks: int = 0

# ---- 网络 ----
var peer: MultiplayerPeer
var transport_mode: String = "enet"   # S3-3：enet（默认）| ws（WebSocket）
var connected: bool = false
var hello_sent: bool = false
var want_connected: bool = false
var intentional: bool = false
var pending_token: String = ""
var retry_clock: float = 0.0
var retries: int = 0
var elapsed: float = 0.0
var _done: bool = false
var notes: Array = []

# ---- 会话 ----
var session_id: String = ""
var identity_mark: int = 0
var room_seed: int = -1
var spawn: Vector2 = Vector2.ZERO
var rejoin_token: String = ""
var tick_rate: int = 0
var protocol_version: int = 0
var battery_init: float = 0.0
var rejoined: bool = false
var join_msgs: Array = []
var room_static: Dictionary = {}
var static_ready: bool = false

# ---- 观测 ----
var server_tick: int = -1
var phase: String = ""
var mission: Dictionary = {}
var target_category: String = ""
var my_pos: Vector2 = Vector2.ZERO
var my_carrying: Array = []
var state_count: int = 0
var noise_count: int = 0
var ack_count: int = 0

# 不变量计数
var band0_count: int = 0
var stub7_violations: int = 0
var noise_field_violations: int = 0
var light_kinds: Dictionary = {}
var noise_kinds: Dictionary = {}
var seen_items: Dictionary = {}       # iid -> {x, y, band, tick}
var item_obs: Dictionary = {}         # iid -> 观测摘要（首见 band / band1 键 / band2 surface）

# 事件
var recovered_events: Array = []
var extracted_events: Array = []
var settled_payload: Dictionary = {}
var settled_at: float = -1.0
var notice_events: Array = []
var msg_log: Array = []

# ---- 意图 ----
var intent_queue: Array = []
var inflight: Dictionary = {}
var intent_log: Array = []
var intent_id_counter: int = 100
var intent_seq_counter: int = 0
var await_carry: Array = []
var carry_checks: Array = []
var recover_fail: Dictionary = {}
var ignored_items: Dictionary = {}
var neg_oob_sent: Dictionary = {}
var intent_msgs: Dictionary = {}     # intent id -> 原样消息（成功后重放验证幂等缓存）
var extract_msg: Dictionary = {}
var replay_id: int = -1
var replay_ack: Dictionary = {}
var replay_sent_at: float = -1.0

# ---- 运动 ----
var nav: Dictionary = {}
var move_cmd: Vector2 = Vector2.ZERO
var aim_cmd: Vector2 = Vector2.RIGHT
var input_seq: int = 0
var path: Array = []
var path_i: int = 0
var path_goal: Vector2 = Vector2.ZERO
var path_valid: bool = false
var path_plan_time: float = -100.0
var stuck_ref: Vector2 = Vector2.ZERO
var stuck_check_t: float = 0.0
var stuck_events: int = 0
# S5-3（ADR-013）：4 人满员压测暴露的机器人鲁棒性——绕航点打转 / 长时间无法接近目标时放弃并换路。
var goal_ref: Vector2 = Vector2(-99999.0, -99999.0)
var goal_best: float = INF
var goal_stall_t: float = 0.0
var scan_goal_t: float = 0.0
var fetch_goal_t: float = 0.0
var nudge_dir: Vector2 = Vector2.RIGHT
var nudge_until: float = -1.0

# ---- 行为状态 ----
var raid_state: String = "wait"
var scanned_rooms: Dictionary = {}
var scan_points: Array = []
var spin_t: float = 0.0
var spin_angle: float = 0.0
var fetch_id: String = ""
var recover_retry_at: float = 0.0
var zone_arrived_at: float = -1.0
var drop_stage: int = 0
var drop_target: String = ""
var drop_ok_at: float = -1.0
var b_alone_sent: bool = false
var next_extract_at: float = 0.0
var extract_ok: Dictionary = {}

# ---- 重连演练状态 ----
var rc_phase: String = "connect1"
var phase_timer: float = 0.0
var rc_have_at: float = -1.0
var rejoin1_state_count: int = 0
var rejoin2_state_count: int = 0
var before1: Dictionary = {}
var before2: Dictionary = {}
var rejoin1: Dictionary = {}
var rejoin2: Dictionary = {}
var rc_token: String = ""


func _initialize() -> void:
	for arg in OS.get_cmdline_user_args():
		var text: String = str(arg)
		if text.begins_with("--host="):
			host = text.substr(7)
		elif text.begins_with("--port="):
			port = int(text.substr(7))
		elif text.begins_with("--role="):
			role = text.substr(7)
		elif text.begins_with("--mode="):
			mode = text.substr(7)
		elif text.begins_with("--nickname="):
			nickname = text.substr(11)
		elif text.begins_with("--report="):
			report_path = text.substr(9)
		elif text.begins_with("--max-wall="):
			max_wall = float(text.substr(11))
		elif text.begins_with("--torch="):
			want_torch = text.substr(8) == "1"
		elif text.begins_with("--enemy-mode="):
			enemy_mode = text.substr(13)
		elif text.begins_with("--transport="):
			transport_mode = text.substr(12)
	item_kinds = BAL.ITEM_MASS.keys()
	item_kinds.sort()
	var api: MultiplayerAPI = get_multiplayer()
	api.peer_packet.connect(_on_packet)
	api.connected_to_server.connect(_on_connected)
	api.server_disconnected.connect(_on_disconnected)
	print("[BOT] START mode=", mode, " role=", role, " nick=", nickname, " pid=", OS.get_process_id())
	want_connected = true
	_connect()


func _connect() -> void:
	if transport_mode == "ws":
		var ws := WebSocketMultiplayerPeer.new()
		var url: String = "ws://%s:%d" % [host, port]
		var werr: int = ws.create_client(url)
		if werr != OK:
			print("[BOT] FATAL create_client(ws) err=", werr, " url=", url)
			_finish(1)
			return
		peer = ws
	else:
		var enet := ENetMultiplayerPeer.new()
		var err: int = enet.create_client(host, port)
		if err != OK:
			print("[BOT] FATAL create_client err=", err)
			_finish(1)
			return
		peer = enet
	get_multiplayer().multiplayer_peer = peer
	connected = false
	hello_sent = false


func _on_connected() -> void:
	connected = true
	print("[BOT] CONNECTED role=", role, " pid=", OS.get_process_id())
	join_msgs = []
	_send_hello()


func _on_disconnected() -> void:
	connected = false
	hello_sent = false
	session_id = ""
	static_ready = false
	room_static = {}
	server_tick = -1
	phase = ""
	move_cmd = Vector2.ZERO
	if not intentional:
		notes.append("unexpected_disconnect t=%.2f" % elapsed)
		print("[BOT] DISCONNECTED(unexpected) role=", role)


func _send_hello() -> void:
	var msg: Dictionary = {
		"t": "hello", "protocolVersion": Protocol.PROTOCOL_VERSION, "nickname": nickname,
	}
	if pending_token != "":
		msg["rejoinToken"] = pending_token
	_send_json(msg)
	hello_sent = true


func _send_json(d: Dictionary) -> void:
	var api: SceneMultiplayer = get_multiplayer() as SceneMultiplayer
	api.send_bytes(JSON.stringify(d).to_utf8_buffer(), Protocol.SERVER_PEER_ID, MultiplayerPeer.TRANSFER_MODE_RELIABLE, 0)


func _send_input() -> void:
	input_seq += 1
	var flags: int = BAL.INPUT_FLAG_TORCH if want_torch else 0
	var msg: Dictionary = Protocol.make_input(
		input_seq, maxi(server_tick, 0), move_cmd.x, move_cmd.y, aim_cmd.x, aim_cmd.y, flags
	)
	_send_json(msg)


# =========================================================================
# 收包
# =========================================================================

func _on_packet(_peer_id: int, bytes: PackedByteArray) -> void:
	var parsed: Variant = JSON.parse_string(bytes.get_string_from_utf8())
	if not (parsed is Dictionary):
		return
	var data: Dictionary = parsed
	var t: String = str(data.get("t", ""))
	if join_msgs.size() < 8 and t in ["welcome", "roomStatic", "state"]:
		join_msgs.append(t)
	if t == "welcome":
		_on_welcome(data)
	elif t == Protocol.MSG_ROOM_STATIC:
		_on_room_static(data)
	elif t == Protocol.MSG_STATE:
		_on_state(data)
	elif t == Protocol.MSG_ACK:
		_on_ack(data)
	elif t == Protocol.MSG_RECOVERED:
		recovered_events.append({"by": str(data.get("by", "")), "itemId": str(data.get("itemId", "")), "tick": int(data.get("tick", -1))})
	elif t == Protocol.MSG_EXTRACTED:
		extracted_events.append({"by": str(data.get("by", "")), "extractionId": str(data.get("extractionId", "")), "tick": int(data.get("tick", -1))})
	elif t == Protocol.MSG_SETTLED:
		settled_payload = data.get("payload", {})
		settled_at = elapsed
		if raid_state == "extract_sent" or raid_state == "zone":
			raid_state = "settled"
	elif t == "notice":
		notice_events.append({"text": str(data.get("text", "")), "tick": int(data.get("tick", -1))})
	elif t == Protocol.MSG_THREAT_CONFIRMED:
		# S8（ADR-016）：只应发给受击者本人；记录 id/tick/directionBand
		threat_events.append({
			"id": int(data.get("id", -1)), "tick": int(data.get("tick", -1)),
			"directionBand": int(data.get("directionBand", -1)), "at": snappedf(elapsed, 0.01),
		})
	msg_log.append(t)


func _on_welcome(data: Dictionary) -> void:
	session_id = str(data.get("sessionId", ""))
	identity_mark = int(data.get("identityMark", 0))
	room_seed = int(data.get("roomSeed", -1))
	spawn = Vector2(float(data.get("spawnX", 0.0)), float(data.get("spawnY", 0.0)))
	rejoin_token = str(data.get("rejoinToken", ""))
	tick_rate = int(data.get("tickRate", 0))
	protocol_version = int(data.get("protocolVersion", 0))
	battery_init = float(data.get("batteryInit", 0.0))
	rejoined = bool(data.get("rejoined", false))
	my_pos = spawn
	my_carrying = []
	print("[BOT] WELCOME role=", role, " session=", session_id, " mark=", identity_mark,
		" rejoined=", rejoined, " spawn=(%.1f,%.1f)" % [spawn.x, spawn.y], " token=", rejoin_token)
	if mode == "reconnect":
		if rc_phase == "waiting_rejoin1":
			rejoin1 = {
				"welcome": {"sessionId": session_id, "identityMark": identity_mark, "rejoined": rejoined,
					"spawn": [spawn.x, spawn.y], "token": rejoin_token},
				"msgOrder": join_msgs, "sessionBefore": str(before1.get("sessionId", "")),
			}
			rc_phase = "rejoined1"
			rejoin1_state_count = 0
			pending_token = rc_token
		elif rc_phase == "waiting_rejoin2":
			rejoin2 = {
				"welcome": {"sessionId": session_id, "identityMark": identity_mark, "rejoined": rejoined,
					"spawn": [spawn.x, spawn.y], "token": rejoin_token},
				"msgOrder": join_msgs, "sessionBefore": str(before2.get("sessionId", "")),
			}
			rc_phase = "rejoined2"
			rejoin2_state_count = 0


func _on_room_static(data: Dictionary) -> void:
	room_static = data
	static_ready = true
	nav = Nav.build(room_static)
	_print_static()


func _print_static() -> void:
	var keys: Array = room_static.keys()
	keys.sort()
	var bad_keys: Array = []
	for k in keys:
		if str(k) in STATIC_FORBIDDEN:
			bad_keys.append(str(k))
	print("[BOT] ROOMSTATIC role=", role, " keys=", keys.size(), " rooms=", room_static.get("rooms", []).size(),
		" colliders=", room_static.get("colliders", []).size(), " walls=", room_static.get("walls", []).size(),
		" forbiddenKeys=", bad_keys)


func _on_state(data: Dictionary) -> void:
	server_tick = int(data.get("tick", server_tick))
	phase = str(data.get("phase", phase))
	state_count += 1
	mission = data.get("mission", {})
	if mission.has("id"):
		var mid: String = str(mission.get("id", ""))
		var parts: PackedStringArray = mid.split(":")
		if parts.size() > 1 and target_category == "":
			target_category = str(parts[1])
	# ---- 不变量：实体 band / stub 七字段 ----
	for group in ["players", "enemies", "items"]:
		var g_variant: Variant = data.get(group, {})
		if not (g_variant is Dictionary):
			continue
		var g: Dictionary = g_variant
		for k in g.keys():
			var ev: Variant = g[k]
			if not (ev is Dictionary):
				continue
			var e: Dictionary = ev
			var band: int = int(e.get("band", -1))
			if band <= 0:
				band0_count += 1
			if band == 1:
				if _keys_sorted(e) != _stub_sorted():
					stub7_violations += 1
	# ---- 自己 ----
	var players: Dictionary = data.get("players", {})
	var me: Dictionary = players.get(session_id, {})
	if not me.is_empty():
		my_pos = Vector2(float(me.get("x", my_pos.x)), float(me.get("y", my_pos.y)))
		my_carrying = me.get("carrying", [])
		if int(me.get("identityMark", 0)) > 0:
			identity_mark = int(me.get("identityMark", 0))
	# ---- S8（ADR-016）：自身 healthBand 轨迹 / 队友倒地观察 / 听伥可见性观察 ----
	if not me.is_empty():
		my_health_band = int(me.get("healthBand", my_health_band))
		if state_count == 1:
			last_health_band = my_health_band
			health_trace.append({"tick": server_tick, "t": snappedf(elapsed, 0.01), "health": my_health_band})
		elif my_health_band != last_health_band:
			health_trace.append({"tick": server_tick, "t": snappedf(elapsed, 0.01), "health": my_health_band})
			if my_health_band <= 0:
				downed_count += 1
			elif last_health_band <= 0:
				revived_count += 1
			last_health_band = my_health_band
	for pid2_v in players.keys():
		var pid2: String = str(pid2_v)
		if pid2 == session_id:
			continue
		var pv: Dictionary = players[pid2]
		var sil2: String = str(pv.get("silhouetteId", ""))
		var down2: bool = sil2 == "pose_down" or (pv.has("healthBand") and int(pv.get("healthBand", 2)) <= 0)
		teammates_obs[pid2] = {"x": float(pv.get("x", 0.0)), "y": float(pv.get("y", 0.0)), "band": int(pv.get("band", 0)), "down": down2, "tick": server_tick}
		if down2:
			teammate_down_states += 1
	var emap: Dictionary = data.get("enemies", {})
	for eid_v in emap.keys():
		var eid: String = str(eid_v)
		var evw: Dictionary = emap[eid]
		var eb: int = int(evw.get("band", 0))
		enemies_obs[eid] = {"x": float(evw.get("x", 0.0)), "y": float(evw.get("y", 0.0)), "band": eb, "alertBand": int(evw.get("alertBand", 0)), "tick": server_tick}
		enemy_bands_seen[eb] = true
		if evw.has("alertBand"):
			if eb == 2:
				enemy_alert_seen[int(evw.get("alertBand", 0))] = true
			else:
				enemy_field_violations += 1
		elif eb == 2:
			enemy_field_violations += 1
	# ---- 携带反映确认 ----
	for iid_v in await_carry.duplicate():
		var iid: String = str(iid_v)
		if my_carrying.has(iid):
			carry_checks.append({"itemId": iid, "tick": server_tick, "carrying": my_carrying.duplicate()})
			await_carry.erase(iid)
	# ---- 物品观测（band 轨迹 / band1 键 / band2 surface）----
	var items: Dictionary = data.get("items", {})
	for iid_v in items.keys():
		var iid: String = str(iid_v)
		var it: Dictionary = items[iid]
		var band: int = int(it.get("band", 0))
		if band < 1:
			continue
		seen_items[iid] = {"x": float(it.get("x", 0.0)), "y": float(it.get("y", 0.0)), "band": band, "tick": server_tick}
		var obs: Dictionary = item_obs.get(iid, {
			"firstBand": band, "sawBand1": false, "sawBand2": false,
			"band1Keys": [], "band1KeysExact": false, "band1HasSurface": false,
			"band2HasSurface": false, "band2Keys": [], "surface": "", "cue": "",
		})
		if band == 1:
			if not bool(obs["sawBand1"]):
				obs["sawBand1"] = true
				obs["band1Keys"] = _keys_sorted(it)
				obs["band1KeysExact"] = _keys_sorted(it) == _stub_sorted()
				obs["band1HasSurface"] = it.has("surface") or it.has("cue") or it.has("carrying") \
					or it.has("healthBand") or it.has("flashlightOn") or it.has("alertBand")
		elif band == 2:
			if not bool(obs["sawBand2"]):
				obs["sawBand2"] = true
				obs["band2Keys"] = _keys_sorted(it)
				obs["band2HasSurface"] = it.has("surface")
				obs["surface"] = str(it.get("surface", ""))
				obs["cue"] = str(it.get("cue", ""))
		item_obs[iid] = obs
	# ---- 灯 / 噪声 ----
	var lights: Dictionary = data.get("lights", {})
	for lid_v in lights.keys():
		var lv: Dictionary = lights[lid_v]
		light_kinds[str(lv.get("kind", ""))] = true
	var noises: Array = data.get("noises", [])
	for n_v in noises:
		if not (n_v is Dictionary):
			continue
		var n: Dictionary = n_v
		noise_count += 1
		if _keys_sorted(n) != _noise_sorted():
			noise_field_violations += 1
		noise_kinds[str(n.get("kind", ""))] = true
	if mode == "reconnect":
		if rc_phase == "rejoined1":
			rejoin1_state_count += 1
			if rejoin1_state_count == 1:
				rejoin1["firstStateCarrying"] = my_carrying.duplicate()
				rejoin1["firstStateTick"] = server_tick
				rejoin1["firstStateHasSelf"] = not me.is_empty()
		elif rc_phase == "rejoined2":
			rejoin2_state_count += 1
			if rejoin2_state_count == 1:
				rejoin2["firstStateCarrying"] = my_carrying.duplicate()
				rejoin2["firstStateTick"] = server_tick
				rejoin2["firstStateHasSelf"] = not me.is_empty()
		if rc_phase == "connect1" and my_carrying.size() >= 1:
			rc_carry_in_state = true


var rc_carry_in_state: bool = false


func _keys_sorted(d: Dictionary) -> Array:
	var out: Array = []
	for k in d.keys():
		out.append(str(k))
	out.sort()
	return out


func _stub_sorted() -> Array:
	var s: Array = STUB_FIELDS.duplicate()
	s.sort()
	return s


func _noise_sorted() -> Array:
	var s: Array = NOISE_FIELDS.duplicate()
	s.sort()
	return s


# =========================================================================
# 意图
# =========================================================================

func _intent_idle() -> bool:
	return inflight.is_empty() and intent_queue.is_empty()


func _queue_intent(kind: String, extra: Dictionary, tag: String, forged: Dictionary = {}) -> void:
	intent_queue.append({"kind": kind, "extra": extra.duplicate(true), "tag": tag, "forged": forged.duplicate(true)})


func _pump_intents() -> void:
	if not inflight.is_empty():
		if elapsed - float(inflight.get("sent_at", 0.0)) > 6.0:
			var rec_to: Dictionary = {
				"tag": str(inflight.get("tag", "")), "kind": str(inflight.get("kind", "")),
				"id": int(inflight.get("id", -1)), "ok": false, "reason": "timeout",
				"tick": server_tick, "extractionId": "", "sentAt": float(inflight.get("sent_at", 0.0)),
				"extra": inflight.get("extra", {}),
			}
			intent_log.append(rec_to)
			inflight = {}
			_on_intent_result(rec_to)
		else:
			return
	if intent_queue.is_empty():
		return
	var job: Dictionary = intent_queue.pop_front()
	intent_id_counter += 1
	intent_seq_counter += 1
	var msg: Dictionary = Protocol.make_intent(str(job["kind"]), intent_id_counter, intent_seq_counter, job["extra"])
	var forged: Dictionary = job.get("forged", {})
	for k in forged.keys():
		msg[k] = forged[k]
	_send_json(msg)
	intent_msgs[intent_id_counter] = msg.duplicate(true)
	inflight = {
		"id": intent_id_counter, "kind": str(job["kind"]), "tag": str(job["tag"]),
		"sent_at": elapsed, "extra": job["extra"],
	}
	print("[BOT] SEND_INTENT role=", role, " id=", intent_id_counter, " kind=", str(job["kind"]),
		" tag=", str(job["tag"]), " extra=", str(job["extra"]), " tick=", server_tick)


func _on_ack(data: Dictionary) -> void:
	ack_count += 1
	var id: int = int(data.get("id", -1))
	if inflight.is_empty() or int(inflight.get("id", -2)) != id:
		if id == replay_id and replay_ack.is_empty():
			replay_ack = data.duplicate(true)
			print("[BOT] REPLAY_ACK role=", role, " id=", id, " ok=", data.get("ok", false),
				" extractionId=", str(data.get("extractionId", "")))
		return
	var rec: Dictionary = {
		"tag": str(inflight.get("tag", "")), "kind": str(inflight.get("kind", "")), "id": id,
		"ok": bool(data.get("ok", false)), "reason": str(data.get("reason", "")),
		"tick": int(data.get("tick", -1)), "extractionId": str(data.get("extractionId", "")),
		"sentAt": float(inflight.get("sent_at", 0.0)), "extra": inflight.get("extra", {}),
		"atServerTick": server_tick,
	}
	intent_log.append(rec)
	inflight = {}
	print("[BOT] ACK role=", role, " id=", id, " kind=", rec["kind"], " tag=", rec["tag"],
		" ok=", rec["ok"], " reason=", rec["reason"], " extractionId=", rec["extractionId"])
	_on_intent_result(rec)


func _on_intent_result(rec: Dictionary) -> void:
	var tag: String = str(rec["tag"])
	var ok: bool = bool(rec["ok"])
	var kind: String = str(rec["kind"])
	var extra: Dictionary = rec.get("extra", {})
	if kind == "recover":
		var iid: String = str(extra.get("itemId", ""))
		if ok:
			await_carry.append(iid)
			recover_fail.erase(iid)
		elif tag == "recover":
			var reason: String = str(rec.get("reason", ""))
			if reason == "outOfRange" or reason == "notOwner":
				recover_fail[iid] = int(recover_fail.get(iid, 0)) + 1
				if reason == "notOwner" or int(recover_fail[iid]) >= 4:
					ignored_items[iid] = true
					if fetch_id == iid:
						fetch_id = ""
	elif tag == "drop_own":
		if ok:
			drop_ok_at = elapsed
	elif kind == "extract" and ok:
		extract_ok = rec
		if intent_msgs.has(int(rec.get("id", -1))):
			extract_msg = intent_msgs[int(rec.get("id", -1))]
		if mode == "raid":
			raid_state = "extract_sent"


# =========================================================================
# 主循环
# =========================================================================

func _physics_process(delta: float) -> bool:
	if _done:
		return false
	elapsed += delta
	if want_connected and not connected:
		retry_clock += delta
		if retry_clock >= 0.5:
			retry_clock = 0.0
			retries += 1
			if retries > 30:
				notes.append("connect_timeout")
				_finish(1)
				return false
			_connect()
	elif not want_connected and mode == "reconnect":
		if (rc_phase == "waiting_rejoin1" or rc_phase == "waiting_rejoin2") and elapsed >= phase_timer:
			want_connected = true
			retries = 0
			retry_clock = 0.0
			_connect()
	if connected and hello_sent:
		if mode == "raid":
			if enemy_mode != "":
				_tick_enemy(delta)
			else:
				_tick_raid(delta)
		else:
			_tick_reconnect(delta)
		_pump_intents()
		_update_stuck(delta)
		if elapsed < nudge_until:
			move_cmd = nudge_dir
		if session_id != "" and static_ready:
			_send_input()
	if mode == "raid" and settled_payload.size() > 0 and settled_at >= 0.0 and elapsed >= settled_at + 0.5 and not _done:
		_finish(0)
		return false
	if elapsed >= max_wall and not _done:
		notes.append("wall_timeout")
		_finish(3)
	return false


func _tick_enemy(delta: float) -> void:
	# S8（ADR-016）：听伥联机演练受控行为（仅 --enemy-mode 非空时走此分支）。
	#   victim：站桩（手电由 --torch 决定），不采集、不撤离；倒地后停手等救，被救起后继续站桩。
	#   rescuer：手电关；观察到队友倒地（band2 healthBand<=0 或剪影 pose_down）→ 走到其 30u 内站定（满足 64u/3s 救援）；
	#     队友被救起后原地待命。不闪避、不撤离（演练目的是把攻击/倒地/救援/团灭结算链路跑通）。
	move_cmd = Vector2.ZERO
	if not static_ready or session_id == "":
		return
	if my_health_band <= 0:
		path_valid = false
		return
	if enemy_mode != "rescuer":
		return
	var bpos := Vector2.ZERO
	var bd: float = INF
	var found: bool = false
	for pid_v in teammates_obs.keys():
		var o: Dictionary = teammates_obs[str(pid_v)]
		if not bool(o.get("down", false)):
			continue
		if server_tick - int(o.get("tick", -99999)) > 45:
			continue
		var tp := Vector2(float(o.get("x", 0.0)), float(o.get("y", 0.0)))
		var d: float = my_pos.distance_to(tp)
		if d < bd:
			bd = d
			bpos = tp
			found = true
	if not found:
		path_valid = false
		return
	if bd > 30.0:
		rescue_move_ticks += 1
		_goto(bpos, 30.0, delta, false)
	else:
		move_cmd = Vector2.ZERO


func _tick_raid(delta: float) -> void:
	if not static_ready or session_id == "":
		move_cmd = Vector2.ZERO
		return
	match raid_state:
		"wait":
			move_cmd = Vector2.ZERO
			if phase == "active":
				raid_state = "work"
				# 负面证据：窗口未开（刚进 active）→ extract 应被拒（invalidState / outOfRange）
				_queue_intent("extract", {}, "neg_extract_closed")
				if role == "B":
					_queue_intent("speak", {}, "speak")
					_queue_intent("gesture", {"gesture": "gesture_ok"}, "neg_gesture_forged", {"silhouetteId": "pose_down"})
					_queue_intent("gesture", {"gesture": "gesture_ok"}, "gesture_ok")
		"work":
			var w: String = _work_tick(delta)
			if w == "goal" or w == "exhausted":
				raid_state = "zone"
				path_valid = false
				notes.append("work_end:" + w)
		"zone":
			_tick_zone(delta)
		"extract_sent":
			move_cmd = Vector2.ZERO
		"settled":
			move_cmd = Vector2.ZERO
			if role == "A" and not extract_msg.is_empty() and replay_id < 0 and elapsed >= settled_at + 0.3:
				replay_id = int(extract_msg.get("id", -1))
				replay_sent_at = elapsed
				_send_json(extract_msg)
				print("[BOT] REPLAY_INTENT role=", role, " id=", replay_id, " t=%.2f" % elapsed)


func _tick_zone(delta: float) -> void:
	var ex: Dictionary = room_static.get("extraction", {})
	var center := Vector2(
		float(ex.get("x", 0.0)) + float(ex.get("w", 0.0)) * 0.5,
		float(ex.get("y", 0.0)) + float(ex.get("h", 0.0)) * 0.5
	)
	if my_pos.distance_to(center) > 24.0:
		_goto(center, 12.0, delta)
		return
	move_cmd = Vector2.ZERO
	if zone_arrived_at < 0.0:
		zone_arrived_at = elapsed
		notes.append("in_zone")
	var win_open: bool = bool(mission.get("extractionOpen", false))
	if role == "B":
		if drop_stage == 0 and my_carrying.size() >= 1 and _intent_idle():
			drop_target = str(my_carrying[my_carrying.size() - 1])
			drop_stage = 1
			_queue_intent("drop", {"itemId": drop_target}, "drop_own")
		elif drop_stage == 1 and drop_ok_at >= 0.0 and elapsed >= drop_ok_at + 0.8 and _intent_idle():
			drop_stage = 2
			_queue_intent("recover", {"itemId": drop_target}, "recover_after_drop")
		if win_open and drop_stage == 2 and my_carrying.size() >= 1 and not b_alone_sent and _intent_idle():
			b_alone_sent = true
			_queue_intent("extract", {}, "neg_extract_alone")
	else:
		if win_open and _intent_idle() and elapsed >= next_extract_at:
			next_extract_at = elapsed + 0.6
			_queue_intent("extract", {}, "extract")


func _mode_goal_met() -> bool:
	if mode == "reconnect":
		return my_carrying.size() >= 1
	if role == "A":
		var targets: int = 0
		for iid in my_carrying:
			if _item_kind(str(iid)) == target_category:
				targets += 1
		return my_carrying.size() >= 2 and targets >= 1
	return my_carrying.size() >= 1


func _item_kind(iid: String) -> String:
	for k in item_kinds:
		var ks: String = str(k)
		if iid == "item_" + ks or iid.begins_with("item_" + ks + "_"):
			return ks
	return ""


func _wants(iid: String) -> bool:
	if mode == "reconnect":
		return _item_kind(iid) != ""
	var k: String = _item_kind(iid)
	if k == "":
		return false
	if role == "A":
		return k == target_category
	return k != target_category


func _pick_fetch() -> void:
	for iid_v in seen_items.keys():
		var iid: String = str(iid_v)
		if not _wants(iid):
			continue
		if my_carrying.has(iid) or ignored_items.has(iid):
			continue
		var s: Dictionary = seen_items[iid]
		if server_tick - int(s.get("tick", 0)) > 60:
			continue
		fetch_id = iid
		return


func _work_tick(delta: float) -> String:
	if _mode_goal_met():
		fetch_id = ""
		return "goal"
	if fetch_id == "":
		_pick_fetch()
		fetch_goal_t = 0.0
	if fetch_id != "":
		if my_carrying.has(fetch_id) or ignored_items.has(fetch_id):
			fetch_id = ""
		else:
			var s: Dictionary = seen_items.get(fetch_id, {})
			if s.is_empty():
				fetch_id = ""
			else:
				var pos := Vector2(float(s["x"]), float(s["y"]))
				var dist: float = my_pos.distance_to(pos)
				if dist > 0.01:
					aim_cmd = (pos - my_pos).normalized()
				if dist > 50.0:
					_goto(pos, 30.0, delta, false)
					fetch_goal_t += delta
					if fetch_goal_t >= 9.0:
						# 9s 仍靠不近目标（被卡/目标在障碍后）→ 放弃该件，换件或继续扫描
						ignored_items[fetch_id] = true
						print("[BOT] ABANDON_FETCH role=", role, " item=", fetch_id, " t=%.1f" % elapsed)
						fetch_id = ""
						fetch_goal_t = 0.0
						path_valid = false
						return "working"
					if dist > 96.0 and not neg_oob_sent.has(fetch_id) and _intent_idle() and elapsed >= recover_retry_at:
						neg_oob_sent[fetch_id] = true
						_queue_intent("recover", {"itemId": fetch_id}, "neg_oob")
					return "working"
				move_cmd = Vector2.ZERO
				if _intent_idle() and elapsed >= recover_retry_at:
					_queue_intent("recover", {"itemId": fetch_id}, "recover")
					recover_retry_at = elapsed + 0.9
				return "working"
	# 扫描房间
	if scan_points.is_empty():
		if not _start_next_room():
			return "exhausted"
	var sp: Vector2 = scan_points[0]
	var dist_sp: float = my_pos.distance_to(sp)
	if dist_sp > 20.0:
		_goto(sp, 14.0, delta, true)
		scan_goal_t += delta
		if scan_goal_t >= 7.0:
			# 7s 到不了该扫描点 → 跳过此角，继续本房其余点 / 下一个房间
			print("[BOT] ABANDON_SCANPT role=", role, " left=", scan_points.size(), " t=%.1f" % elapsed)
			scan_points.pop_front()
			scan_goal_t = 0.0
			path_valid = false
		return "working"
	scan_goal_t = 0.0
	move_cmd = Vector2.ZERO
	spin_t += delta
	aim_cmd = Vector2(cos(spin_angle), sin(spin_angle))
	spin_angle += delta * 13.0
	if spin_t >= 0.52:
		spin_t = 0.0
		scan_points.pop_front()
	return "working"


func _start_next_room() -> bool:
	var spawn_room: String = ""
	var exit_room: String = ""
	var ex: Dictionary = room_static.get("extraction", {})
	var exit_c := Vector2(
		float(ex.get("x", 0.0)) + float(ex.get("w", 0.0)) * 0.5,
		float(ex.get("y", 0.0)) + float(ex.get("h", 0.0)) * 0.5
	)
	var rooms: Array = room_static.get("rooms", [])
	for r_v in rooms:
		var r: Dictionary = r_v
		var rc := Rect2(float(r.get("x", 0.0)), float(r.get("y", 0.0)), float(r.get("w", 0.0)), float(r.get("h", 0.0)))
		if rc.has_point(spawn):
			spawn_room = str(r.get("id", ""))
		if rc.has_point(exit_c):
			exit_room = str(r.get("id", ""))
	var best: Dictionary = {}
	var best_d: float = INF
	for r_v in rooms:
		var r: Dictionary = r_v
		var rid: String = str(r.get("id", ""))
		if rid == spawn_room or rid == exit_room or scanned_rooms.has(rid):
			continue
		var c := Vector2(float(r.get("x", 0.0)) + float(r.get("w", 0.0)) * 0.5, float(r.get("y", 0.0)) + float(r.get("h", 0.0)) * 0.5)
		var d: float = my_pos.distance_to(c)
		if d < best_d:
			best_d = d
			best = r
	if best.is_empty():
		return false
	var bid: String = str(best.get("id", ""))
	scanned_rooms[bid] = true
	var rx: float = float(best.get("x", 0.0))
	var ry: float = float(best.get("y", 0.0))
	var rw: float = float(best.get("w", 0.0))
	var rh: float = float(best.get("h", 0.0))
	var raw: Array = [
		Vector2(rx + rw * 0.25, ry + rh * 0.25), Vector2(rx + rw * 0.75, ry + rh * 0.25),
		Vector2(rx + rw * 0.75, ry + rh * 0.75), Vector2(rx + rw * 0.25, ry + rh * 0.75),
	]
	var pts: Array = []
	for q in raw:
		pts.append(Nav.nearest_free(nav, q))
	# 贪心排序（从当前位置最近优先）
	var ordered: Array = []
	var cur: Vector2 = my_pos
	while pts.size() > 0:
		var bi: int = 0
		var bd: float = INF
		for i in range(pts.size()):
			var dd: float = cur.distance_to(pts[i])
			if dd < bd:
				bd = dd
				bi = i
		ordered.append(pts[bi])
		cur = pts[bi]
		pts.remove_at(bi)
	scan_points = ordered
	spin_t = 0.0
	scan_goal_t = 0.0
	notes.append("scan_room:" + bid)
	print("[BOT] SCAN_ROOM role=", role, " room=", bid, " t=%.1f" % elapsed)
	return true


# =========================================================================
# 寻路
# =========================================================================

func _plan(target: Vector2) -> void:
	path = Nav.find_path(nav, my_pos, target)
	path_i = 0
	path_goal = target
	path_valid = true
	path_plan_time = elapsed


func _goto(target: Vector2, arrive_r: float, delta: float, aim_along: bool = true) -> bool:
	var dist: float = my_pos.distance_to(target)
	if dist <= arrive_r:
		move_cmd = Vector2.ZERO
		return true
	if (not path_valid) or (path_goal - target).length() > 6.0 or (elapsed - path_plan_time) > 1.8:
		_plan(target)
	while path_i < path.size() and my_pos.distance_to(path[path_i]) < 18.0:
		path_i += 1
	# 已越过当前航点（下一航点明显更近）→ 直接推进，避免围绕航点画圈
	while path_i + 1 < path.size() and my_pos.distance_to(path[path_i + 1]) + 4.0 < my_pos.distance_to(path[path_i]):
		path_i += 1
	var wp: Vector2 = target
	if path_i < path.size():
		wp = path[path_i]
	var d: Vector2 = wp - my_pos
	if d.length() < 0.001:
		move_cmd = Vector2.ZERO
		return false
	move_cmd = d.normalized()
	if aim_along:
		aim_cmd = move_cmd
	# 进度看门狗：3s 内距目标没有拉近 6u 以上 → 视为受阻，换路 + 侧移
	if (target - goal_ref).length() > 6.0:
		goal_ref = target
		goal_best = dist
		goal_stall_t = 0.0
	elif dist < goal_best - 6.0:
		goal_best = dist
		goal_stall_t = 0.0
	else:
		goal_stall_t += delta
		if goal_stall_t >= 3.0:
			goal_stall_t = 0.0
			goal_best = dist
			path_valid = false
			stuck_events += 1
			nudge_dir = Vector2(-move_cmd.y, move_cmd.x)
			if stuck_events % 2 == 0:
				nudge_dir = -nudge_dir
			nudge_until = elapsed + 0.4
			notes.append("stuck:%d" % stuck_events)
	return false


func _update_stuck(delta: float) -> void:
	if move_cmd.length() < 0.05:
		stuck_ref = my_pos
		stuck_check_t = 0.0
		return
	stuck_check_t += delta
	if stuck_check_t >= 0.5:
		stuck_check_t = 0.0
		if my_pos.distance_to(stuck_ref) < 1.5:
			stuck_events += 1
			path_valid = false
			nudge_dir = Vector2(-move_cmd.y, move_cmd.x)
			if stuck_events % 2 == 0:
				nudge_dir = -nudge_dir
			nudge_until = elapsed + 0.3
			notes.append("stuck:%d" % stuck_events)
		stuck_ref = my_pos


# =========================================================================
# 重连演练（mode=reconnect）
# =========================================================================

func _tick_reconnect(delta: float) -> void:
	if rc_phase == "connect1":
		if not static_ready or session_id == "":
			move_cmd = Vector2.ZERO
			return
		if my_carrying.size() >= 1:
			move_cmd = Vector2.ZERO
			if rc_have_at < 0.0:
				rc_have_at = elapsed
			if elapsed >= rc_have_at + 0.4 and rc_carry_in_state:
				_rc_disconnect1()
			return
		var w: String = _work_tick(delta)
		if w == "exhausted":
			notes.append("reconnect_no_item")
			_finish(3)
	elif rc_phase == "waiting_rejoin1" or rc_phase == "rejoined1":
		move_cmd = Vector2.ZERO
		if rc_phase == "rejoined1" and rejoin1_state_count >= 3:
			_rc_disconnect2()
	elif rc_phase == "waiting_rejoin2" or rc_phase == "rejoined2":
		move_cmd = Vector2.ZERO
		if rc_phase == "rejoined2" and rejoin2_state_count >= 3:
			_finish(0)


func _rc_disconnect1() -> void:
	before1 = {
		"sessionId": session_id, "identityMark": identity_mark, "carrying": my_carrying.duplicate(),
		"pos": [my_pos.x, my_pos.y], "tick": server_tick,
	}
	rc_token = rejoin_token
	rc_phase = "waiting_rejoin1"
	phase_timer = elapsed + 0.8     # < --rejoin-grace（2s）
	pending_token = rc_token
	notes.append("disconnect1")
	print("[BOT] DISCONNECT1 role=", role, " session=", session_id, " carrying=", my_carrying, " t=%.2f" % elapsed)
	_do_disconnect()


func _rc_disconnect2() -> void:
	before2 = {
		"sessionId": session_id, "identityMark": identity_mark, "carrying": my_carrying.duplicate(),
		"pos": [my_pos.x, my_pos.y], "tick": server_tick,
	}
	rc_phase = "waiting_rejoin2"
	phase_timer = elapsed + 3.0     # > --rejoin-grace（2s）→ 宽限过期
	pending_token = rc_token
	notes.append("disconnect2")
	print("[BOT] DISCONNECT2 role=", role, " session=", session_id, " carrying=", my_carrying, " t=%.2f" % elapsed)
	_do_disconnect()


func _do_disconnect() -> void:
	intentional = true
	want_connected = false
	if peer != null:
		peer.close()
	get_multiplayer().multiplayer_peer = null
	connected = false
	hello_sent = false
	session_id = ""
	static_ready = false
	room_static = {}
	server_tick = -1
	phase = ""
	join_msgs = []
	move_cmd = Vector2.ZERO
	my_carrying = []
	rc_carry_in_state = false
	rc_have_at = -1.0
	intentional = false


# =========================================================================
# 报告 / 收尾
# =========================================================================

func _finish(code: int) -> void:
	if _done:
		return
	_done = true
	_write_report(code)
	print("[BOT] DONE role=", role, " mode=", mode, " code=", code, " states=", state_count,
		" intents=", intent_log.size(), " settled=", not settled_payload.is_empty(), " t=%.1f" % elapsed)
	quit(code)


func _write_report(code: int) -> void:
	var static_keys: Array = []
	for k in room_static.keys():
		static_keys.append(str(k))
	static_keys.sort()
	var intents_out: Array = []
	for rec in intent_log:
		intents_out.append({
			"tag": str(rec.get("tag", "")), "kind": str(rec.get("kind", "")), "id": int(rec.get("id", -1)),
			"ok": bool(rec.get("ok", false)), "reason": str(rec.get("reason", "")),
			"tick": int(rec.get("tick", -1)), "extractionId": str(rec.get("extractionId", "")),
			"extra": rec.get("extra", {}),
		})
	var report: Dictionary = {
		"mode": mode, "role": role, "nickname": nickname, "exitCode": code, "elapsed": elapsed,
		"sessionId": session_id, "identityMark": identity_mark, "roomSeed": room_seed,
		"spawn": [spawn.x, spawn.y], "rejoinToken": rejoin_token, "tickRate": tick_rate,
		"protocolVersion": protocol_version, "batteryInit": battery_init, "rejoined": rejoined,
		"msgOrder": join_msgs.duplicate(),
		"static": {
			"keys": static_keys,
			"roomCount": room_static.get("rooms", []).size(),
			"roomIds": _room_ids(),
			"colliderCount": room_static.get("colliders", []).size(),
			"wallCount": room_static.get("walls", []).size(),
			"extraction": room_static.get("extraction", {}),
			"size": room_static.get("size", {}),
			"protocolVersion": int(room_static.get("protocolVersion", -1)),
			"roomSeed2": int(room_static.get("roomSeed", -1)),
			"tickRate2": int(room_static.get("tickRate", -1)),
			"silhouetteRegistryVersion": int(room_static.get("silhouetteRegistryVersion", -1)),
			"cellSize": float(room_static.get("cellSize", 0.0)),
			"units": float(room_static.get("units", 0.0)),
			"hasBlocksSight": room_static.has("blocksSight"),
			"hasOrigin": room_static.has("origin"),
		},
		"counts": {
			"states": state_count, "intents": intent_log.size(), "acks": ack_count,
			"noises": noise_count, "recoveredEvents": recovered_events.size(),
			"extractedEvents": extracted_events.size(), "settledEvents": 0 if settled_payload.is_empty() else 1,
		},
		"intents": intents_out,
		"extractReplay": {"intentId": replay_id, "ack": replay_ack},
		"recoveredEvents": recovered_events,
		"extractedEvents": extracted_events,
		"settled": settled_payload,
		"carryChecks": carry_checks,
		"items": item_obs,
		"invariants": {
			"band0Count": band0_count, "stub7Violations": stub7_violations,
			"noiseFieldViolations": noise_field_violations,
			"lightKinds": _dict_keys_sorted(light_kinds), "noiseKinds": _dict_keys_sorted(noise_kinds),
		},
		"final": {"phase": phase, "tick": server_tick, "pos": [my_pos.x, my_pos.y], "carrying": my_carrying, "mission": mission},
		"reconnect": {
			"rcPhase": rc_phase, "before1": before1, "rejoin1": rejoin1,
			"before2": before2, "rejoin2": rejoin2,
			"token": rc_token,
		},
		"enemy": {
			"mode": enemy_mode,
			"healthTrace": health_trace,
			"downedCount": downed_count,
			"revivedCount": revived_count,
			"threatEvents": threat_events,
			"enemyBandsSeen": _int_keys_sorted(enemy_bands_seen),
			"enemyAlertBandsSeenAtBand2": _int_keys_sorted(enemy_alert_seen),
			"enemyFieldViolations": enemy_field_violations,
			"teammateDownStates": teammate_down_states,
			"rescueMoveTicks": rescue_move_ticks,
			"threatMsgCount": msg_log.count(Protocol.MSG_THREAT_CONFIRMED),
		},
		"notes": notes,
	}
	if report_path != "":
		var f := FileAccess.open(report_path, FileAccess.WRITE)
		if f != null:
			f.store_string(JSON.stringify(report, "  "))
			f.close()
			print("[BOT] REPORT ", report_path)
		else:
			print("[BOT] REPORT_ERROR cannot write ", report_path)


func _room_ids() -> Array:
	var out: Array = []
	for r_v in room_static.get("rooms", []):
		out.append(str(r_v.get("id", "")))
	return out


func _int_keys_sorted(d: Dictionary) -> Array:
	var out: Array = []
	for k in d.keys():
		out.append(int(k))
	out.sort()
	return out


func _dict_keys_sorted(d: Dictionary) -> Array:
	var out: Array = []
	for k in d.keys():
		out.append(str(k))
	out.sort()
	return out
