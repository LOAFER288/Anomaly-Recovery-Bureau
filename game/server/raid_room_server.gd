# raid_room_server.gd
# 职责：Sprint2 正式灰盒房间服务端（T6-S2-RACE）：ENet 4 人房 + 30Hz 权威 tick + ArbRaidSim 编排 +
#   意图校验（recover/drop/speak/extract/gesture）+ 剪影层（silhouette.gd：姿态权威/手势冷却）+ 逐客户端 payload
#   （send_bytes 定向 JSON，band 由 sim 计算）+ 结算（SettlementSummary→tools/persistence/settle.py 幂等落账）
#   + 断线宽限/重连令牌（--rejoin-grace）。
# 依赖：game/shared/**（protocol/world_state/rng/balance/mapgen/raid_sim/anomaly...）、game/server/silhouette.gd、
#   tools/persistence/settle.py（OS.execute --json-file）。
# 运行：godot --headless --path . -s res://game/server/raid_room_server.gd -- --port=8920 --seed=7 [--tick-limit=1800]
#   [--window-open=8 --window-close=45] [--rejoin-grace=30] [--force-blackout=<roomIndex>] [--battery-init=<n>]
#   [--db=<sqlite>] [--settle-script=<py>]
# 消息：hello{t,protocolVersion,nickname?,rejoinToken?} → welcome → roomStatic（仅几何）→ state{t,tick,phase,ackSeq,...}
#   input{t,seq,tick,moveX,moveY,aimX,aimY,flags}；intent{t,id,kind,seq,...} → ack{t,id,ok,reason,tick,extractionId?}
#   事件：recovered / extracted / settled / notice；noise 在 state.noises（仅声学属性）。
# 说明：roomStatic 扩展 rooms/colliders/extraction/size（协议字段同步，PROTOCOL_VERSION=2 未变）；
#   intents.gd 旧 PoC 保留不动；本文件自含意图校验（沿用原因码风格 outOfRange/cooldown/notOwner/invalidState/rateLimited）。
#   S4-2 起 settle.py 已移出 tick（WorkerThreadPool 异步）；S7-1 起入房读 profile_unlocks 也异步（tick 内无同步子进程调用）。

extends SceneTree

const Protocol = preload("res://game/shared/protocol.gd")
const WorldState = preload("res://game/shared/world_state.gd")
const Rng = preload("res://game/shared/rng.gd")
const BAL = preload("res://game/shared/balance.gd")
const MapGen = preload("res://game/shared/mapgen.gd")
const Sim = preload("res://game/shared/raid_sim.gd")
const SilCore = preload("res://game/server/silhouette.gd")
const Equipment = preload("res://game/shared/equipment.gd")

const FIXED_DT: float = 1.0 / 30.0
const MAX_CLIENTS: int = 4
const INPUT_BUFFER_MAX: int = 64

var port: int = 8920
var seed_v: int = 1
var tick_limit: int = 0
var window_open_s: float = -1.0
var window_close_s: float = -1.0
var rejoin_grace_s: float = 30.0
var force_blackout_room: String = ""
var battery_init_opt: float = -1.0
var db_path: String = ""
var settle_script_path: String = ""
var enemy_count_opt: int = -1
# S12（ADR-022）：--starter-gear=0 关闭入局装备（旧听伥受击用例保持裸装口径；默认开启）
var starter_gear_opt: int = -1
var starter_gear_enabled: bool = true
# S8-1（ADR-016）：TEST_OVERRIDE——首只听伥在 sim 初始化后传送到指定世界坐标 "x,y"（仅联机测试定位用）。
var enemy_at_opt: String = ""
var _enemy_at: Vector2 = Vector2.ZERO
var _enemy_at_applied: bool = false
# S8-2（ADR-016）：threatConfirmed 下发游标（sim.threat_events 按序消费，每个事件只向受击者单发一次）。
var _threat_sent: int = 0
var _threat_msg_id: int = 0
# S7-2：旁路进程级硬超时守卫（tools/persistence/sidecar_guard.py 包在 settle.py 外侧，超时 kill 子进程）。
var sidecar_guard_path: String = ""
var sidecar_guard_timeout_opt: float = -1.0
var _sidecar_guard_timeout_s: float = 0.0
const SIDECAR_GUARD_GRACE_S: float = 2.0   # 守卫阈值 = 看门狗阈值 + 2s（默认 10→12s），保证先走看门狗降级路径

var sim
var sil
var tick: int = 0
var _finished: bool = false
var _delta_logged: bool = false
var _force_done: bool = false
var _raid_end_handled: bool = false
var _settled_hold: int = 0
var _settle_call_count: int = 0
# S4-2：结算异步化——settle.py 旁路在 WorkerThreadPool 线程执行，不阻塞 30Hz tick。
var _settle_jobs: Dictionary = {}            # job_id -> {task_id, box, summary, deliver_sid, nick, unlock_requested, enqueued_tick}
var _settle_job_seq: int = 0
var _finish_reason_pending: String = ""
var _sidecar_mutex: Mutex = Mutex.new()
# S5-1（ADR-011）：看门狗——超时未返回的结算任务降级收尾，工作线程 task 记入孤儿表待其自然结束后回收。
var _settle_timeout_s: float = BAL.SETTLE_TIMEOUT_S
var _settle_timeouts: int = 0
var _orphan_settle_tasks: Array = []
var _battery_init: float = BAL.FLASHLIGHT_BATTERY_INIT
# S7-1：异步入房——按昵称读 profile_unlocks 的 pending hello（peer_id -> {peer, nickname, token, job, task_id, box, hello_tick, cancelled}）
var _pending_hellos: Dictionary = {}
var _hello_job_seq: int = 0

var peer_to_session: Dictionary = {}
var session_to_peer: Dictionary = {}
var session_order: Array = []
var session_info: Dictionary = {}     # sid -> {token, nickname, mark, joined_tick}
var grace: Dictionary = {}           # sid -> {snap, token, nickname, deadline_tick}
var token_to_session: Dictionary = {}
var input_buffers: Dictionary = {}
var last_input: Dictionary = {}
var last_seq: Dictionary = {}
var last_processed_seq: Dictionary = {}
var pending_intents: Array = []
var processed_acks: Dictionary = {}
var intent_seq_seen: Dictionary = {}
var intents_this_tick: Dictionary = {}
var cooldown_until: Dictionary = {}
var settled_sessions: Dictionary = {}
var nickname_unlocks: Dictionary = {}
# S12（ADR-022）：sid -> {nickname, currency, extractions, highValueExtractions, lifetimeValue, gear:[], unlocks:[]}
var session_profile: Dictionary = {}

var _rng_net
var _session_seq: int = 0
var session_start_opt: int = 0   # S5-6（ADR-014）：多场共用同一 sqlite 时的会话号段起点（--session-start=N → 首会话 s_N）
var transport_mode: String = "enet"   # S3-3（ADR-006）：enet（默认，UDP）| ws（WebSocket，供浏览器/Web 导出客户端）


func _initialize() -> void:
	for arg in OS.get_cmdline_user_args():
		var text: String = str(arg)
		if text.begins_with("--port="):
			port = int(text.substr(7))
		elif text.begins_with("--seed="):
			seed_v = int(text.substr(7))
		elif text.begins_with("--tick-limit="):
			tick_limit = int(text.substr(13))
		elif text.begins_with("--window-open="):
			window_open_s = float(text.substr(14))
		elif text.begins_with("--window-close="):
			window_close_s = float(text.substr(15))
		elif text.begins_with("--rejoin-grace="):
			rejoin_grace_s = float(text.substr(15))
		elif text.begins_with("--force-blackout="):
			force_blackout_room = text.substr(17)
		elif text.begins_with("--battery-init="):
			battery_init_opt = float(text.substr(15))
		elif text.begins_with("--db="):
			db_path = text.substr(5)
		elif text.begins_with("--settle-script="):
			settle_script_path = text.substr(16)
		elif text.begins_with("--settle-timeout-s="):
			_settle_timeout_s = float(text.substr(19))
		elif text.begins_with("--transport="):
			transport_mode = text.substr(12)
		elif text.begins_with("--enemy-count="):
			enemy_count_opt = int(text.substr(14))
		elif text.begins_with("--starter-gear="):
			starter_gear_opt = int(text.substr(15))
		elif text.begins_with("--enemy-at="):
			enemy_at_opt = text.substr(11)
		elif text.begins_with("--session-start="):
			session_start_opt = int(text.substr(16))
		elif text.begins_with("--sidecar-guard="):
			sidecar_guard_path = text.substr(16)
		elif text.begins_with("--sidecar-guard-timeout-s="):
			sidecar_guard_timeout_opt = float(text.substr(26))
	if db_path == "":
		db_path = OS.get_temp_dir().path_join("arb_raid_room/settle.sqlite3")
	if settle_script_path == "":
		settle_script_path = ProjectSettings.globalize_path("res://tools/persistence/settle.py")
	if sidecar_guard_path == "":
		sidecar_guard_path = ProjectSettings.globalize_path("res://tools/persistence/sidecar_guard.py")
	if sidecar_guard_timeout_opt >= 0.0:
		_sidecar_guard_timeout_s = sidecar_guard_timeout_opt
	elif _settle_timeout_s > 0.0:
		_sidecar_guard_timeout_s = _settle_timeout_s + SIDECAR_GUARD_GRACE_S
	else:
		_sidecar_guard_timeout_s = 0.0
	if battery_init_opt > 0.0:
		_battery_init = battery_init_opt
	if starter_gear_opt == 0:
		starter_gear_enabled = false
	if session_start_opt > 0:
		_session_seq = session_start_opt - 1
		print("[SERVER] SESSION_BLOCK start=", session_start_opt, " first=s_", "%02d" % session_start_opt)

	var opts: Dictionary = {"battery_init": _battery_init}
	if window_open_s >= 0.0:
		opts["window_open_s"] = window_open_s
	if window_close_s >= 0.0:
		opts["window_close_s"] = window_close_s
	if enemy_count_opt >= 0:
		opts["enemy_count"] = enemy_count_opt
	sim = Sim.new(seed_v, opts)
	if enemy_at_opt != "" and not sim.enemies.is_empty():
		# S8-1 TEST_OVERRIDE：把首只听伥摆到指定坐标（与 raid_sim_poc._place_enemy 同口径：落地即 patrol、巡逻计时满）
		var parts: PackedStringArray = enemy_at_opt.split(",")
		if parts.size() == 2:
			_enemy_at = Vector2(float(parts[0]), float(parts[1]))
			var ea = sim.enemies[0]
			ea.x = _enemy_at.x
			ea.y = _enemy_at.y
			ea.home_x = _enemy_at.x
			ea.home_y = _enemy_at.y
			ea.anchor_x = _enemy_at.x
			ea.anchor_y = _enemy_at.y
			ea.goal_x = _enemy_at.x
			ea.goal_y = _enemy_at.y
			ea.state = "patrol"
			ea.chase_target = ""
			ea.patrol_timer = BAL.ENEMY_PATROL_ROOM_INTERVAL_S
			ea.state_timer = 0.0
			ea.state_history.clear()
			sim.enemy_prev_positions[ea.id] = _enemy_at
			sim.enemy_step_timer[ea.id] = 0.0
			sim.world["enemies"][ea.id] = {"id": ea.id, "x": _enemy_at.x, "y": _enemy_at.y, "alertBand": 0}
			_enemy_at_applied = true
	sil = SilCore.new()
	_rng_net = Rng.new(seed_v * 7919 + 17)

	var transport_peer: MultiplayerPeer
	if transport_mode == "ws":
		# S3-3：WebSocket 监听（浏览器/Web 导出客户端无法用 ENet/UDP）。消息层与 ENet 完全一致（send_bytes JSON）。
		var ws := WebSocketMultiplayerPeer.new()
		var werr: int = ws.create_server(port)
		if werr != OK:
			print("[SERVER] FATAL create_server(ws) err=", werr)
			quit(1)
			return
		transport_peer = ws
	else:
		var enet := ENetMultiplayerPeer.new()
		var err: int = enet.create_server(port, MAX_CLIENTS)
		if err != OK:
			print("[SERVER] FATAL create_server err=", err)
			quit(1)
			return
		transport_peer = enet
	var api: SceneMultiplayer = get_multiplayer() as SceneMultiplayer
	api.multiplayer_peer = transport_peer
	print("[SERVER] TRANSPORT mode=", transport_mode)
	api.peer_connected.connect(_on_peer_connected)
	api.peer_disconnected.connect(_on_peer_disconnected)
	api.peer_packet.connect(_on_peer_packet)
	print("[SERVER] READY port=", port, " seed=", seed_v, " protocolVersion=", Protocol.PROTOCOL_VERSION,
		" tickRate=", Protocol.TICK_RATE, " db=", db_path,
		" tickLimit=", tick_limit, " rejoinGrace=", rejoin_grace_s,
		" windowOpen=", (window_open_s if window_open_s >= 0.0 else BAL.EXTRACTION_OPEN_S),
		" windowClose=", (window_close_s if window_close_s >= 0.0 else BAL.EXTRACTION_OPEN_S + BAL.EXTRACTION_WINDOW_S))
	if window_open_s >= 0.0 or window_close_s >= 0.0:
		print("[SERVER] TEST_OVERRIDE window_open=", sim.mission.open_at, " window_close=", sim.mission.close_at)
	if battery_init_opt > 0.0:
		print("[SERVER] TEST_OVERRIDE battery_init=", _battery_init)
	if starter_gear_opt == 0:
		print("[SERVER] TEST_OVERRIDE starter_gear=0")
	if force_blackout_room != "":
		print("[SERVER] TEST_OVERRIDE force_blackout room=r", force_blackout_room)
	if enemy_count_opt >= 0:
		print("[SERVER] TEST_OVERRIDE enemy_count=", enemy_count_opt, " (default ", BAL.ENEMY_COUNT, ")")
	if _enemy_at_applied:
		print("[SERVER] TEST_OVERRIDE enemy_at=(%.1f,%.1f) enemyId=%s" % [_enemy_at.x, _enemy_at.y, str(sim.enemies[0].id)])
	if _settle_timeout_s != BAL.SETTLE_TIMEOUT_S:
		print("[SERVER] TEST_OVERRIDE settle_timeout_s=", _settle_timeout_s)
	if sidecar_guard_timeout_opt >= 0.0:
		print("[SERVER] TEST_OVERRIDE sidecar_guard_timeout_s=", _sidecar_guard_timeout_s)


# =========================================================================
# 网络入口
# =========================================================================

func _on_peer_connected(peer_id: int) -> void:
	print("[SERVER] PEER_CONNECTED peer=", peer_id)


func _on_peer_disconnected(peer_id: int) -> void:
	var sid: String = str(peer_to_session.get(peer_id, ""))
	print("[SERVER] PEER_DISCONNECTED peer=", peer_id, " session=", sid)
	if _pending_hellos.has(peer_id):
		# S7-1：读档中掉线——标记取消，任务完成后由 _poll_pending_hellos 回收并 JOIN_CANCELLED（不分配 session）。
		_pending_hellos[peer_id]["cancelled"] = true
		return
	if sid == "":
		return
	peer_to_session.erase(peer_id)
	session_to_peer.erase(sid)
	session_order.erase(sid)
	input_buffers.erase(sid)
	last_input.erase(sid)
	last_seq.erase(sid)
	last_processed_seq.erase(sid)
	if not session_info.has(sid):
		return
	if rejoin_grace_s > 0.0 and (sim.phase == "prepare" or sim.phase == "active") and sim.world["players"].has(sid):
		var snap: Dictionary = sim.export_player(sid)
		if not snap.is_empty():
			var token: String = str(session_info[sid].get("token", ""))
			var deadline: int = tick + int(round(rejoin_grace_s * Protocol.TICK_RATE))
			grace[sid] = {
				"snap": snap, "token": token,
				"nickname": str(session_info[sid].get("nickname", "")),
				"deadline_tick": deadline,
			}
			if token != "":
				token_to_session[token] = sid
			print("[SERVER] REJOIN_GRACE_OPEN session=", sid, " tick=", tick, " deadline_tick=", deadline)
			_broadcast({"t": Protocol.MSG_NOTICE, "tick": tick, "level": "info", "text": "rejoin_grace", "sessionId": sid})
			return
	# 宽限不可用：直接摘除并掉落
	if sim.world["players"].has(sid):
		sim.remove_player(sid)
	var token2: String = str(session_info[sid].get("token", ""))
	if token2 != "" and str(token_to_session.get(token2, "")) == sid:
		token_to_session.erase(token2)
	session_info.erase(sid)
	session_profile.erase(sid)
	settled_sessions.erase(sid)


func _on_peer_packet(peer_id: int, bytes: PackedByteArray) -> void:
	var parsed: Variant = JSON.parse_string(bytes.get_string_from_utf8())
	if not (parsed is Dictionary):
		print("[SERVER] AUDIT malformed peer=", peer_id)
		return
	var data: Dictionary = parsed
	var t: String = str(data.get("t", ""))
	if t == "hello":
		_handle_hello(peer_id, data)
		return
	if _pending_hellos.has(peer_id):
		# S7-1：读档中的连接尚未分配 session；welcome 之前到达的其他包直接忽略（不刷 AUDIT）。
		return
	var sid: String = str(peer_to_session.get(peer_id, ""))
	if sid == "":
		print("[SERVER] AUDIT unknownPeer peer=", peer_id, " t=", t)
		return
	if t == Protocol.MSG_INPUT:
		_handle_input(peer_id, sid, data)
	elif t == Protocol.MSG_INTENT:
		pending_intents.append({"session": sid, "data": data})
	else:
		print("[SERVER] AUDIT wrongType peer=", peer_id, " session=", sid, " t=", t)


func _handle_hello(peer_id: int, data: Dictionary) -> void:
	if peer_to_session.has(peer_id) or _pending_hellos.has(peer_id):
		print("[SERVER] AUDIT duplicateHello peer=", peer_id)
		return
	var pv: int = int(data.get("protocolVersion", -1))
	if pv != Protocol.PROTOCOL_VERSION:
		print("[SERVER] HELLO_REJECT peer=", peer_id, " protocolVersion=", pv)
		_send_json(peer_id, {"t": Protocol.MSG_NOTICE, "level": "danger", "text": "protocolVersion mismatch"})
		return
	var nickname: String = str(data.get("nickname", "guest")).substr(0, 24)
	var token: String = str(data.get("rejoinToken", ""))
	# 重连（未过期令牌 + 停放快照可恢复）：不读库、同步恢复。
	if token != "" and token_to_session.has(token):
		var tsid: String = str(token_to_session[token])
		if grace.has(tsid) and tick < int(grace[tsid].get("deadline_tick", -1)):
			var rec: Dictionary = grace[tsid]
			if sim.import_player(tsid, rec["snap"]):
				grace.erase(tsid)
				if not nickname.is_empty():
					session_info[tsid]["nickname"] = nickname
				_join_online(peer_id, tsid, nickname, str(session_info[tsid].get("token", token)), true)
				return
		elif not grace.has(tsid):
			# 过期/无效令牌：清理后按新玩家处理
			token_to_session.erase(token)
	# S7-1：新玩家入房需要按昵称读跨局解锁（profile_unlocks）。读库是 sqlite sidecar 子进程调用，
	#   同步跑会卡住 30Hz tick（多人同刻进房会排队阻塞）→ 非空昵称的新入房改走异步：
	#   主线程写请求文件 → WorkerThreadPool 线程读库 → 主线程 _poll_pending_hellos 完成入房。
	#   空昵称（无档案可读）保持同步。
	if nickname == "":
		_complete_new_join(peer_id, nickname, token, {}, -1)
		return
	# 容量预检：在线 + 宽限停放 + 正在读档的 pending 都占坑（读档完才分配 sid）。
	if session_order.size() + grace.size() + _pending_hellos.size() >= MAX_CLIENTS:
		print("[SERVER] JOIN_REJECT peer=", peer_id, " reason=full")
		_send_json(peer_id, {"t": Protocol.MSG_NOTICE, "level": "warn", "text": "room full"})
		return
	var starter_list: Array = Equipment.STARTER_GEAR if starter_gear_enabled else []
	var req_path: String = _write_sidecar_request({"op": "unlocks", "nickname": nickname, "starter": starter_list})
	if req_path == "":
		print("[SERVER] PERSIST_ERROR rc=-2 out=cannot write request file")
		_complete_new_join(peer_id, nickname, token, {"ok": false, "error": "cannot write request file", "code": -2}, -1)
		return
	_hello_job_seq += 1
	var hjid: int = _hello_job_seq
	var box: Dictionary = {"unlocks": null}
	var exec_args: PackedStringArray = _guard_args(PackedStringArray([settle_script_path, "--db", db_path, "--json-file", req_path]))
	var tid: int = WorkerThreadPool.add_task(func() -> void:
		box["unlocks"] = _exec_sidecar_raw(exec_args)
	, false, "arb_profile_%d" % hjid)
	_pending_hellos[peer_id] = {
		"peer": peer_id, "nickname": nickname, "token": token, "job": hjid,
		"task_id": tid, "box": box, "hello_tick": tick, "cancelled": false,
	}
	print("[SERVER] JOIN_DEFER peer=", peer_id, " nick=", nickname, " job=", hjid, " tick=", tick)


func _poll_pending_hellos() -> void:
	# S7-1：收割异步读档的入房请求（只对已完成任务 wait_for_task_completion 恰好一次）。
	if _pending_hellos.is_empty():
		return
	var peers: Array = _pending_hellos.keys()
	peers.sort()
	for peer_v in peers:
		var peer: int = int(peer_v)
		if not _pending_hellos.has(peer):
			continue
		var ent: Dictionary = _pending_hellos[peer]
		var tid: int = int(ent.get("task_id", -1))
		if tid >= 0 and not WorkerThreadPool.is_task_completed(tid):
			continue
		if tid >= 0:
			WorkerThreadPool.wait_for_task_completion(tid)
		_pending_hellos.erase(peer)
		var waited: int = tick - int(ent.get("hello_tick", tick))
		var nick: String = str(ent.get("nickname", ""))
		if bool(ent.get("cancelled", false)) or _finish_reason_pending != "":
			print("[SERVER] JOIN_CANCELLED peer=", peer, " nick=", nick, " job=", int(ent.get("job", -1)),
				" tick=", tick, " waited_ticks=", waited)
			continue
		print("[SERVER] JOIN_RESUME peer=", peer, " nick=", nick, " job=", int(ent.get("job", -1)),
			" tick=", tick, " waited_ticks=", waited)
		var box: Dictionary = ent.get("box", {})
		var res_v: Variant = box.get("unlocks", null)
		var res: Dictionary = res_v if res_v is Dictionary else {"ok": false, "error": "profile_result_missing", "code": -1}
		_complete_new_join(peer, nick, str(ent.get("token", "")), res, waited)


func _complete_new_join(peer_id: int, nickname: String, token: String, unlocks_res: Dictionary, waited_ticks: int) -> void:
	# S7-1：新入房落位（空昵称同步 / 异步读档完成后由 _poll_pending_hellos 调用；waited_ticks>=0 表示异步路径）。
	var sid: String = _alloc_session_id()
	if sid == "":
		print("[SERVER] JOIN_REJECT peer=", peer_id, " reason=full")
		_send_json(peer_id, {"t": Protocol.MSG_NOTICE, "level": "warn", "text": "room full"})
		return
	var add: Dictionary = sim.add_player(sid)
	if not bool(add.get("ok", false)):
		print("[SERVER] JOIN_REJECT peer=", peer_id, " reason=", str(add.get("reason", "")))
		return
	# S3-2：按昵称取跨局解锁（profile_unlocks），battery_pack → 初始电量 100→150。
	# S12（ADR-022）：同一响应带钱包/已拥有装备；入局按 best_loadout 发装备（--starter-gear=0 关闭）。
	session_profile[sid] = {"nickname": nickname, "currency": 0, "extractions": 0,
		"highValueExtractions": 0, "lifetimeValue": 0, "gear": [], "unlocks": []}
	if not nickname.is_empty():
		var prof: Dictionary = {}
		var prof_gear: Array = []
		var prof_unlocks: Array = []
		if bool(unlocks_res.get("ok", false)):
			for u in unlocks_res.get("unlocks", []):
				prof[str(u)] = true
				prof_unlocks.append(str(u))
			var gear_v: Variant = unlocks_res.get("gear", [])
			if gear_v is Array:
				for g in gear_v:
					prof_gear.append(str(g))
			session_profile[sid] = {
				"nickname": nickname,
				"currency": int(unlocks_res.get("currency", 0)),
				"extractions": int(unlocks_res.get("extractions", 0)),
				"highValueExtractions": int(unlocks_res.get("highValueExtractions", 0)),
				"lifetimeValue": int(unlocks_res.get("lifetimeValue", 0)),
				"gear": prof_gear.duplicate(),
				"unlocks": prof_unlocks.duplicate(),
			}
		else:
			print("[SERVER] PERSIST_ERROR rc=", unlocks_res.get("code", -1), " out=", str(unlocks_res.get("error", "")).substr(0, 300))
			print("[SERVER] PROFILE_ERROR op=unlocks nick=", nickname, " detail=", str(unlocks_res.get("error", "")))
		nickname_unlocks[nickname] = prof
		if prof.has(BAL.UNLOCK_BATTERY_PACK_ID):
			sim.apply_unlock_battery(sid, BAL.FLASHLIGHT_BATTERY_INIT_UNLOCKED)
		print("[SERVER] PROFILE nick=", nickname, " unlocks=", prof.keys(),
			" batteryInit=", float(sim.player_battery.get(sid, _battery_init)),
			" currency=", int(session_profile[sid].get("currency", 0)),
			" hv=", int(session_profile[sid].get("highValueExtractions", 0)),
			" gear=", session_profile[sid].get("gear", []))
		if starter_gear_enabled:
			var lo: Dictionary = Equipment.best_loadout(prof_gear)
			if sim.apply_loadout(sid, lo):
				print("[SERVER] LOADOUT session=", sid, " armor=", str(lo.get("armor", "")),
					" melee=", str(lo.get("melee", "")), " ranged=", str(lo.get("ranged", "")),
					" throwable=", str(lo.get("throwable", "")), " medkit=", str(lo.get("medkit", "")))
	token = _make_token()
	token_to_session[token] = sid
	session_info[sid] = {"token": token, "nickname": nickname, "mark": int(add.get("identityMark", 0)), "joined_tick": tick}
	sil.add_session(sid)
	settled_sessions.erase(sid)
	_join_online(peer_id, sid, nickname, token, false, waited_ticks)


func _join_online(peer_id: int, sid: String, nickname: String, token: String, restored: bool, waited_ticks: int = -1) -> void:
	if not session_info.has(sid):
		# 理论上不会发生；防御
		return
	if waited_ticks >= 0:
		print("[SERVER] JOIN_ASYNC_DONE session=", sid, " peer=", peer_id, " nick=", nickname, " waited_ticks=", waited_ticks)
	session_info[sid]["connected"] = true
	peer_to_session[peer_id] = sid
	session_to_peer[sid] = peer_id
	if not (sid in session_order):
		session_order.append(sid)
	session_order.sort()
	cooldown_until.erase(sid + ":recover")
	cooldown_until.erase(sid + ":drop")
	cooldown_until.erase(sid + ":extract")
	var p: Dictionary = sim.world["players"].get(sid, {})
	var mark: int = int(session_info[sid].get("mark", 0))
	if mark <= 0:
		mark = int(sim.player_identity.get(sid, 0))
	var sx: float = float(p.get("x", 0.0))
	var sy: float = float(p.get("y", 0.0))
	session_info[sid]["mark"] = mark
	_send_json(peer_id, {
		"t": "welcome", "sessionId": sid, "identityMark": mark,
		"protocolVersion": Protocol.PROTOCOL_VERSION, "tickRate": Protocol.TICK_RATE,
		"roomSeed": sim.room_seed, "spawnX": sx, "spawnY": sy,
		"rejoinToken": str(session_info[sid].get("token", token)),
		"rejoined": restored, "phase": sim.phase,
		"batteryInit": float(sim.player_battery.get(sid, _battery_init)),
		"profile": _profile_dict(sid),
	}, MultiplayerPeer.TRANSFER_MODE_RELIABLE, 0)
	_send_json(peer_id, _room_static_payload(), MultiplayerPeer.TRANSFER_MODE_RELIABLE, 0)
	if restored:
		print("[SERVER] REJOIN_OK session=", sid, " peer=", peer_id, " tick=", tick, " carrying=", str(p.get("carrying", [])))
	else:
		print("[SERVER] JOIN session=", sid, " peer=", peer_id, " nickname=", nickname, " mark=", mark,
			" spawn=(%.1f,%.1f)" % [sx, sy], " tick=", tick)
	# 重连/首包要求：roomStatic 之后立刻发当前 band 全量 payload
	_send_state_to(sid)


# =========================================================================
# S12（ADR-022）：档案 / 商店购买
# =========================================================================

func _profile_dict(sid: String) -> Dictionary:
	var pr: Dictionary = session_profile.get(sid, {})
	return {
		"nickname": str(pr.get("nickname", "")),
		"currency": int(pr.get("currency", 0)),
		"extractions": int(pr.get("extractions", 0)),
		"highValueExtractions": int(pr.get("highValueExtractions", 0)),
		"lifetimeValue": int(pr.get("lifetimeValue", 0)),
		"gear": (pr.get("gear", []) as Array).duplicate(),
		"unlocks": (pr.get("unlocks", []) as Array).duplicate(),
	}


func _send_profile(sid: String) -> void:
	var peer_id: int = int(session_to_peer.get(sid, 0))
	if peer_id == 0:
		return
	var msg: Dictionary = _profile_dict(sid)
	msg["t"] = Protocol.MSG_PROFILE
	_send_json(peer_id, msg, MultiplayerPeer.TRANSFER_MODE_RELIABLE, 0)


func _profile_credit_for(summary: Dictionary, sid: String) -> Dictionary:
	var pr: Dictionary = session_profile.get(sid, {})
	var nickname: String = str(pr.get("nickname", ""))
	if nickname == "":
		return {}
	var rec_value: int = 0
	for r_v in summary.get("recovered", []):
		if r_v is Dictionary:
			rec_value += int((r_v as Dictionary).get("value", 0))
	return {
		"nickname": nickname,
		"recoveredValue": rec_value,
		"highValue": rec_value >= BAL.HIGH_VALUE_EXTRACTION_VALUE,
		"milestones": Equipment.milestones_for_sidecar(),
	}


func _handle_shop_buy(session: String, intent_id: int, gear_id: String) -> void:
	# 补给商店购买：目录/价格/门槛取自 GDScript Equipment（服务端权威），sidecar 原子校验余额并入档。
	var pr: Dictionary = session_profile.get(session, {})
	var nick: String = str(pr.get("nickname", ""))
	if nick == "":
		_fail_intent(session, intent_id, "invalidState", "buy")
		print("[SERVER] SHOP_BUY session=", session, " gear=", gear_id, " ok=false reason=no_nickname tick=", tick)
		return
	if not Equipment.has_gear(gear_id):
		_fail_intent(session, intent_id, "invalidState", "buy")
		print("[SERVER] SHOP_BUY session=", session, " nick=", nick, " gear=", gear_id, " ok=false reason=unknown_gear tick=", tick)
		return
	var def: Dictionary = Equipment.gear(gear_id)
	var price: int = int(def.get("price", 0))
	if price <= 0:
		_fail_intent(session, intent_id, "invalidState", "buy")
		print("[SERVER] SHOP_BUY session=", session, " nick=", nick, " gear=", gear_id, " ok=false reason=starter_gear tick=", tick)
		return
	var owned_now: Array = pr.get("gear", [])
	if owned_now.has(gear_id):
		_fail_intent(session, intent_id, "invalidState", "buy")
		print("[SERVER] SHOP_BUY session=", session, " nick=", nick, " gear=", gear_id, " ok=false reason=alreadyOwned currency=", int(pr.get("currency", 0)), " tick=", tick)
		return
	var req_path: String = _write_sidecar_request({
		"op": "shop_buy", "nickname": nick, "gearId": gear_id,
		"price": price, "requiresHv": int(def.get("requiresHv", 0)),
	})
	if req_path == "":
		_fail_intent(session, intent_id, "invalidState", "buy")
		print("[SERVER] SHOP_BUY session=", session, " nick=", nick, " gear=", gear_id, " ok=false reason=request_file tick=", tick)
		return
	var args: PackedStringArray = _guard_args(PackedStringArray([settle_script_path, "--db", db_path, "--json-file", req_path]))
	var res: Dictionary = _exec_sidecar_raw(args)
	if not bool(res.get("ok", false)):
		_fail_intent(session, intent_id, "invalidState", "buy")
		print("[SERVER] SHOP_BUY session=", session, " nick=", nick, " gear=", gear_id, " ok=false reason=", str(res.get("error", "sidecar_failed")).substr(0, 60), " tick=", tick)
		return
	pr["currency"] = int(res.get("currency", 0))
	pr["highValueExtractions"] = int(res.get("highValueExtractions", pr.get("highValueExtractions", 0)))
	var new_gear: Array = []
	for g in res.get("gear", []):
		new_gear.append(str(g))
	pr["gear"] = new_gear
	session_profile[session] = pr
	_ok_ack(session, intent_id)
	_send_profile(session)
	print("[SERVER] SHOP_BUY session=", session, " nick=", nick, " gear=", gear_id, " price=", price,
		" ok=true currency=", int(pr.get("currency", 0)), " tick=", tick)


func _handle_input(peer_id: int, sid: String, data: Dictionary) -> void:
	var seq: int = int(data.get("seq", -1))
	if seq < 0:
		print("[SERVER] AUDIT badInputSeq peer=", peer_id, " session=", sid)
		return
	if seq <= int(last_seq.get(sid, -1)):
		print("[SERVER] AUDIT duplicateSeq peer=", peer_id, " session=", sid, " seq=", seq)
		return
	last_seq[sid] = seq
	# S5-3（ADR-013）：world 中已无该玩家（已撤离/未入局）或已结算 → 不再入输入缓冲。
	#   撤离后到收到 SETTLED 之间客户端仍会按 30Hz 发约 1–3s 输入；旧行为只进不出会顶到 INPUT_BUFFER_MAX
	#   刷 bufferOverflow 审计噪声（4 人满员实测 s_04 7 条）。seq 仍推进（不算重复包），缓冲不再堆积。
	if settled_sessions.has(sid) or not sim.world["players"].has(sid):
		return
	var raw_mx: float = float(data.get("moveX", 0.0))
	var raw_my: float = float(data.get("moveY", 0.0))
	var raw_ax: float = float(data.get("aimX", 0.0))
	var raw_ay: float = float(data.get("aimY", 0.0))
	var clamped: bool = absf(raw_mx) > 1.0 or absf(raw_my) > 1.0 or absf(raw_ax) > 1.0 or absf(raw_ay) > 1.0
	var input: Dictionary = Protocol.make_input(
		seq, int(data.get("tick", 0)), raw_mx, raw_my, raw_ax, raw_ay, int(data.get("flags", 0))
	)
	var buf: Array = input_buffers.get(sid, [])
	if buf.size() >= INPUT_BUFFER_MAX:
		buf.pop_front()
		print("[SERVER] AUDIT bufferOverflow session=", sid)
	buf.append(input)
	input_buffers[sid] = buf
	if clamped:
		print("[SERVER] AUDIT clamp peer=", peer_id, " session=", sid,
			" raw=(%.1f,%.1f) -> (%.1f,%.1f)" % [raw_mx, raw_my, float(input["moveX"]), float(input["moveY"])])


# =========================================================================
# 主循环
# =========================================================================

func _physics_process(delta: float) -> bool:
	if not _delta_logged:
		_delta_logged = true
		print("[SERVER] PHYSICS delta=%.5f expected=%.5f" % [delta, FIXED_DT])
	if _finished:
		return false
	tick += 1
	if tick % 15 == 0:
		pass  # 保留节流日志位；关键事件单独打印

	_expire_grace()
	_poll_pending_hellos()
	_poll_settle_jobs()
	if _finished:
		return false

	# 1) 每会话消费一条输入（无输入时保持上次 flags/aim，仅清零移动）
	var inputs: Dictionary = {}
	for sid_v in session_order:
		var sid: String = str(sid_v)
		if not sim.world["players"].has(sid):
			continue
		var inp = _next_input(sid)
		if inp != null:
			inputs[sid] = inp

	# 2) --force-blackout 调试触发（active 后一次）
	if force_blackout_room != "" and not _force_done and sim.phase == "active":
		_force_done = true
		var rid: String = "r%d" % int(force_blackout_room)
		var ok: bool = sim.trigger_blackout(rid)
		print("[SERVER] TEST_OVERRIDE force_blackout rid=", rid, " ok=", ok)

	# 3) 模拟推进
	sil.begin_tick(tick)
	sim.step(tick, inputs, FIXED_DT)

	# 3.5) S8-2（ADR-016）：受击威胁提示——sim.threat_events 每条新事件只向受击者单发一次
	#   {"t":"threatConfirmed","id":N,"tick":T,"directionBand":D}（协议 §3.4：唯一可触发危险红晕的事件；他人不收）
	while _threat_sent < sim.threat_events.size():
		var tev: Dictionary = sim.threat_events[_threat_sent]
		_threat_sent += 1
		_threat_msg_id += 1
		var tsid: String = str(tev.get("sessionId", ""))
		var tdb: int = int(tev.get("directionBand", 0))
		var ttick: int = int(tev.get("tick", tick))
		print("[SERVER] THREAT_CONFIRMED session=", tsid, " id=", _threat_msg_id, " tick=", ttick, " directionBand=", tdb)
		_send_to_session(tsid, {"t": Protocol.MSG_THREAT_CONFIRMED, "id": _threat_msg_id, "tick": ttick, "directionBand": tdb})

	# 4) 姿态权威同步（sim healthBand → silhouette 姿态；倒地清理手势）
	for sid_v in session_order:
		var sid2: String = str(sid_v)
		if sim.world["players"].has(sid2):
			var hp: int = int(sim.world["players"][sid2].get("healthBand", 2))
			sil.set_pose(sid2, "down" if hp <= 0 else "stand")
		else:
			sil.set_pose(sid2, "stand")

	# 5) 意图队列（每 tick 消费）
	intents_this_tick.clear()
	var queue: Array = pending_intents
	pending_intents = []
	for entry in queue:
		_process_intent(str(entry["session"]), entry["data"])

	# 6) 失败/登载结束的结算收尾（windowExpired/teamWiped/宽限内未回）
	_handle_raid_end()

	# 7) 逐客户端 state（逐客户端 payload + 信封）
	for sid_v in session_order:
		_send_state_to(str(sid_v))

	# 8) 退出条件（S4-2：必须等所有异步结算任务完成并下发 SETTLED 后才开始收尾保持计时）
	if sim.phase == "settled":
		if not _settle_jobs.is_empty():
			return false
		_settled_hold += 1
		if _settled_hold == 1:
			print("[SERVER] PHASE_SETTLED tick=", tick, " outcome=", sim.mission.outcome, " complete=", sim.mission.mission_complete)
		if _settled_hold >= int(round(BAL.SETTLED_HOLD_S * Protocol.TICK_RATE)):
			_finish("settled_hold")
			return false
	if tick_limit > 0 and tick >= tick_limit:
		_finish("tick_limit")
		return false
	return false


func _next_input(sid: String):
	var buf: Array = input_buffers.get(sid, [])
	if buf.size() > 0:
		var consumed: Dictionary = buf.pop_front()
		input_buffers[sid] = buf
		last_processed_seq[sid] = int(consumed.get("seq", -1))
		last_input[sid] = consumed.duplicate(true)
		return consumed
	var held = last_input.get(sid, null)
	if held != null:
		var synthetic: Dictionary = held.duplicate(true)
		synthetic["moveX"] = 0.0
		synthetic["moveY"] = 0.0
		return synthetic
	return null


# =========================================================================
# 意图处理
# =========================================================================

func _fail_intent(session: String, intent_id: int, reason: String, kind: String) -> void:
	var ack: Dictionary = Protocol.make_ack(intent_id, false, tick, reason)
	_store_ack(session, intent_id, ack)
	_send_ack(session, ack)
	print("[SERVER] INTENT session=", session, " id=", intent_id, " kind=", kind,
		" ok=false reason=", reason, " tick=", tick)


func _ok_ack(session: String, intent_id: int, extraction_id: String = "") -> void:
	var ack: Dictionary = Protocol.make_ack(intent_id, true, tick, "", extraction_id)
	_store_ack(session, intent_id, ack)
	_send_ack(session, ack)


func _process_intent(session: String, data: Dictionary) -> void:
	var kind: String = str(data.get("kind", ""))
	var intent_id: int = int(data.get("id", -1))
	var seq: int = int(data.get("seq", -1))
	if intent_id < 0 or seq < 0:
		return
	# 幂等：同 session 同 intent id 重放返回缓存 ack（不重复结算/发奖）
	if processed_acks.get(session, {}).has(intent_id):
		var cached: Dictionary = processed_acks[session][intent_id]
		_send_ack(session, cached)
		print("[SERVER] INTENT_REPLAY session=", session, " id=", intent_id,
			" ok=", cached.get("ok", false), " extractionId=", str(cached.get("extractionId", "")))
		return
	# 剪影层：gesture（自带 seq 去重/每 tick 1 条/姿态/冷却/伪造字段拒绝）
	if kind == "gesture":
		var sil_res: Dictionary = sil.process_gesture(data, session, tick)
		var ack_g: Dictionary = Protocol.make_ack(intent_id, bool(sil_res.get("ok", false)), tick, str(sil_res.get("reason", "")))
		_store_ack(session, intent_id, ack_g)
		_send_ack(session, ack_g)
		print("[SERVER] GESTURE session=", session, " id=", intent_id, " ok=", sil_res.get("ok", false),
			" reason=", str(sil_res.get("reason", "")), " gesture=", str(sil_res.get("gesture", "")), " tick=", tick)
		return
	if not (kind in Protocol.INTENT_KINDS) or kind == "transfer" or kind == "toggleLight":
		_fail_intent(session, intent_id, "invalidState", kind)
		return
	# seq 去重
	if not intent_seq_seen.has(session):
		intent_seq_seen[session] = {}
	if intent_seq_seen[session].has(seq):
		_fail_intent(session, intent_id, "rateLimited", kind)
		return
	intent_seq_seen[session][seq] = true
	# 每会话每 tick 至多 1 条
	var count: int = int(intents_this_tick.get(session, 0))
	if count >= 1:
		_fail_intent(session, intent_id, "rateLimited", kind)
		return
	intents_this_tick[session] = count + 1

	if kind == "buy":
		if sim.phase != "prepare" and sim.phase != "active":
			_fail_intent(session, intent_id, "invalidState", kind)
			return
	elif sim.phase != "active":
		_fail_intent(session, intent_id, "invalidState", kind)
		return

	match kind:
		"recover":
			if tick < int(cooldown_until.get(session + ":recover", -1)):
				_fail_intent(session, intent_id, "cooldown", kind)
				return
			var item_id: String = str(data.get("itemId", ""))
			if item_id == "":
				_fail_intent(session, intent_id, "invalidState", kind)
				return
			var res: Dictionary = sim.recover(session, item_id)
			if not bool(res.get("ok", false)):
				_fail_intent(session, intent_id, str(res.get("reason", "invalidState")), kind)
				return
			cooldown_until[session + ":recover"] = tick + BAL.RECOVER_COOLDOWN_TICKS
			_ok_ack(session, intent_id)
			_broadcast({"t": Protocol.MSG_RECOVERED, "tick": tick, "itemId": item_id, "by": session})
			print("[SERVER] INTENT session=", session, " id=", intent_id, " kind=recover ok=true itemId=", item_id, " tick=", tick)
		"drop":
			if tick < int(cooldown_until.get(session + ":drop", -1)):
				_fail_intent(session, intent_id, "cooldown", kind)
				return
			var drop_id: String = str(data.get("itemId", ""))
			if drop_id == "":
				_fail_intent(session, intent_id, "invalidState", kind)
				return
			var dres: Dictionary = sim.drop_item(session, drop_id)
			if not bool(dres.get("ok", false)):
				_fail_intent(session, intent_id, str(dres.get("reason", "invalidState")), kind)
				return
			cooldown_until[session + ":drop"] = tick + BAL.DROP_COOLDOWN_TICKS
			_ok_ack(session, intent_id)
			print("[SERVER] INTENT session=", session, " id=", intent_id, " kind=drop ok=true itemId=", drop_id, " tick=", tick)
		"speak":
			var sres: Dictionary = sim.speak(session)
			if not bool(sres.get("ok", false)):
				_fail_intent(session, intent_id, str(sres.get("reason", "invalidState")), kind)
				return
			_ok_ack(session, intent_id)
			print("[SERVER] INTENT session=", session, " id=", intent_id, " kind=speak ok=true tick=", tick)
		"attack":
			var weapon: String = str(data.get("weapon", ""))
			var ares: Dictionary = {}
			if weapon == "melee":
				ares = sim.melee_attack(session)
			elif weapon == "ranged":
				ares = sim.ranged_attack(session)
			elif weapon == "throwable":
				ares = sim.throw_attack(session)
			else:
				_fail_intent(session, intent_id, "invalidState", kind)
				return
			if not bool(ares.get("ok", false)):
				_fail_intent(session, intent_id, str(ares.get("reason", "invalidState")), kind)
				return
			_ok_ack(session, intent_id)
			_broadcast({
				"t": Protocol.MSG_COMBAT, "tick": tick, "by": session, "weapon": weapon,
				"enemyId": str(ares.get("enemyId", "")), "killed": bool(ares.get("killed", false)),
				"x": float(ares.get("x", 0.0)), "y": float(ares.get("y", 0.0)),
			})
			print("[SERVER] COMBAT session=", session, " weapon=", weapon,
				" enemyId=", str(ares.get("enemyId", "")), " killed=", bool(ares.get("killed", false)), " tick=", tick)
		"heal":
			var hres: Dictionary = sim.heal(session)
			if not bool(hres.get("ok", false)):
				_fail_intent(session, intent_id, str(hres.get("reason", "invalidState")), kind)
				return
			_ok_ack(session, intent_id)
			print("[SERVER] HEAL session=", session, " healthBand=", int(hres.get("healthBand", 0)), " tick=", tick)
		"buy":
			_handle_shop_buy(session, intent_id, str(data.get("itemId", "")))
		"extract":
			if tick < int(cooldown_until.get(session + ":extract", -1)):
				_fail_intent(session, intent_id, "cooldown", kind)
				return
			# 记录撤离前在线玩家携带物（结算按人统计）
			var carrying_before: Dictionary = {}
			var online_ids: Array = sim.world["players"].keys()
			online_ids.sort()
			for osid_v in online_ids:
				var osid: String = str(osid_v)
				var ocarry: Array = sim.world["players"][osid].get("carrying", [])
				carrying_before[osid] = ocarry.duplicate()
			var eres: Dictionary = sim.extract(session)
			if not bool(eres.get("ok", false)):
				_fail_intent(session, intent_id, str(eres.get("reason", "invalidState")), kind)
				return
			cooldown_until[session + ":extract"] = tick + BAL.EXTRACT_COOLDOWN_TICKS
			var my_xid: String = str(eres.get("extractionId", ""))
			_ok_ack(session, intent_id, my_xid)
			_settle_extraction(eres, carrying_before)
			print("[SERVER] EXTRACT session=", session, " id=", intent_id, " extractionId=", my_xid,
				" missionComplete=", eres.get("missionComplete", false), " tick=", tick)
		_:
			_fail_intent(session, intent_id, "invalidState", kind)


# =========================================================================
# 结算
# =========================================================================

func _settle_extraction(eres: Dictionary, carrying_before: Dictionary) -> void:
	var mission_complete: bool = bool(eres.get("missionComplete", false))
	var extraction_ids: Dictionary = eres.get("extractionIds", {})
	var sids: Array = extraction_ids.keys()
	sids.sort()
	# extracted 事件广播（每人一条，含各自 extractionId）
	for sid_v in sids:
		var sid: String = str(sid_v)
		_broadcast({"t": Protocol.MSG_EXTRACTED, "tick": tick, "by": sid, "extractionId": str(extraction_ids[sid])})
	# 逐人 SettlementSummary → 入异步结算队列（S4-2）；落账/解锁/下发 SETTLED 在任务完成后由 _poll_settle_jobs 收尾
	for sid_v in sids:
		var sid: String = str(sid_v)
		var carried: Array = carrying_before.get(sid, [])
		var summary: Dictionary = _build_success_summary(sid, str(extraction_ids[sid]), carried, mission_complete)
		_enqueue_settle(summary, sid, true)


func _build_success_summary(sid: String, extraction_id: String, carried: Array, mission_complete: bool) -> Dictionary:
	var recovered: Array = []
	var sum: int = 0
	for iid in carried:
		var item_id: String = str(iid)
		if not sim.item_meta.has(item_id):
			continue
		var val: int = int(sim.item_meta[item_id].get("economic", 0))
		recovered.append({"itemId": item_id, "value": val})
		sum += val
	var total: int = sum + (BAL.MISSION_BONUS if mission_complete else 0)
	var unlocks: Array = []
	if recovered.size() >= BAL.UNLOCK_BATTERY_PACK_CONDITION_COUNT:
		unlocks.append(BAL.UNLOCK_BATTERY_PACK_ID)
	return {
		"extractionId": extraction_id,
		"sessionId": sid,
		"missionId": sim.mission.mission_id,
		"recovered": recovered,
		"penalties": [],
		"total": total,
		"durabilityChanges": [],
		"serverTime": tick,
		"unlocks": unlocks,
	}


func _build_failed_summary(sid: String, carried: Array) -> Dictionary:
	var lost: int = 0
	for iid in carried:
		var item_id: String = str(iid)
		if sim.item_meta.has(item_id):
			lost += int(sim.item_meta[item_id].get("economic", 0))
	return {
		"extractionId": "x_%s_0_fail" % sid,
		"sessionId": sid,
		"missionId": sim.mission.mission_id,
		"recovered": [],
		"penalties": [{"reason": "lost_cargo", "value": lost}],
		"total": 0,
		"durabilityChanges": [],
		"serverTime": tick,
		"unlocks": [],
	}


# =========================================================================
# S4-2：结算异步化（settle.py 旁路移出 tick）
# =========================================================================

func _write_sidecar_request(request: Dictionary) -> String:
	_settle_call_count += 1
	# S6-2（ADR-014）：多服务端进程可共用同一 sqlite（10 人试玩多场并发/连续落账）→ 请求文件名带 PID，避免互相覆盖。
	var request_path: String = "%s.req_%d_%d.json" % [db_path, OS.get_process_id(), _settle_call_count]
	var file := FileAccess.open(request_path, FileAccess.WRITE)
	if file == null:
		return ""
	file.store_string(JSON.stringify(request))
	file.close()
	return request_path


static func _exec_sidecar_raw(args: PackedStringArray) -> Dictionary:
	# 只做进程调用 + JSON 解析（不访问节点/场景树），可安全在 WorkerThreadPool 线程执行。
	# S5 观察（见 ADR-014）：本机曾出现一次「python 进程启动即失败、stdout/stderr 全空」的瞬时故障
	#   → 这里只对「无任何输出」的失败重试（≤3 次，退避 120ms/240ms）；有输出的失败为业务结果，直接返回。
	#   settle / unlock_grant / unlocks 均幂等，重试不改变语义。
	var code: int = -1
	var stdout: String = ""
	for attempt in range(3):
		var output: Array = []
		code = OS.execute("python", args, output, true)
		stdout = ""
		for i in range(output.size()):
			stdout += str(output[i])
		stdout = stdout.strip_edges()
		if code == 0 or stdout != "":
			break
		OS.delay_msec(120 * (attempt + 1))
	if code != 0:
		# Python traceback 的异常类型与消息在末尾 → 取输出尾部（而不是开头）写入 SETTLE_ERROR/PERSIST_ERROR。
		var err_text: String = stdout.substr(max(0, stdout.length() - 400))
		if err_text == "":
			err_text = "sidecar_spawn_failed code=%d" % code
		return {"ok": false, "error": err_text, "code": code}
	var parsed: Variant = JSON.parse_string(stdout)
	if not (parsed is Dictionary):
		return {"ok": false, "error": "invalid json from sidecar: " + stdout.substr(0, 120), "code": code}
	return parsed


func _guard_args(cmd: PackedStringArray) -> PackedStringArray:
	# S7-2（ADR-015）：旁路命令外包硬超时守卫（python sidecar_guard.py --timeout-s T -- <sidecar…>）。
	#   阈值 <=0、守卫脚本缺失或 `--sidecar-guard-timeout-s=0` 时原样直调（旧行为）。
	if _sidecar_guard_timeout_s <= 0.0 or sidecar_guard_path == "" or not FileAccess.file_exists(sidecar_guard_path):
		return cmd
	var out: PackedStringArray = PackedStringArray([sidecar_guard_path, "--timeout-s", "%.2f" % _sidecar_guard_timeout_s, "--"])
	out.append_array(cmd)
	return out


func _enqueue_settle(summary: Dictionary, deliver_sid: String = "", credit_profile: bool = false) -> void:
	# 主线程写请求文件 → 工作线程跑 settle.py（同一任务串行 unlock_grant）→ _poll_settle_jobs 在主循环收尾。
	#   deliver_sid != ""：完成后给该会话下发 MSG_SETTLED；== ""：离线/宽限没收归档（不发包）。
	#   多个任务用 _sidecar_mutex 串行化对同一 sqlite 的写入，日志顺序按 job_id 稳定。
	#   S12（ADR-022）：credit_profile=true（成功撤离）时同一事务内按昵称入账货币/高价值撤离/里程碑装备（幂等）。
	var req_obj: Dictionary = {"op": "settle", "summary": summary}
	if credit_profile and deliver_sid != "":
		var prof_credit: Dictionary = _profile_credit_for(summary, deliver_sid)
		if not prof_credit.is_empty():
			req_obj["profile"] = prof_credit
	var req_path: String = _write_sidecar_request(req_obj)
	var grants: Array = summary.get("unlocks", [])
	var nick: String = ""
	if grants.size() > 0 and deliver_sid != "":
		nick = str(session_info.get(deliver_sid, {}).get("nickname", ""))
	var grant_path: String = ""
	if grants.size() > 0 and nick != "":
		grant_path = _write_sidecar_request({"op": "unlock_grant", "nickname": nick, "unlocks": grants})
	_settle_job_seq += 1
	var jid: int = _settle_job_seq
	var box: Dictionary = {"settle": null, "grant": null, "io_error": ""}
	if req_path == "":
		box["io_error"] = "cannot write request file"
		_settle_jobs[jid] = {"task_id": -1, "box": box, "summary": summary, "deliver_sid": deliver_sid, "nick": nick, "unlock_requested": false, "enqueued_tick": tick}
		return
	var args_s: PackedStringArray = _guard_args(PackedStringArray([settle_script_path, "--db", db_path, "--json-file", req_path]))
	var args_g: PackedStringArray = _guard_args(PackedStringArray([settle_script_path, "--db", db_path, "--json-file", grant_path])) if grant_path != "" else PackedStringArray()
	var task_id: int = WorkerThreadPool.add_task(func() -> void:
		_sidecar_mutex.lock()
		box["settle"] = _exec_sidecar_raw(args_s)
		if args_g.size() > 0:
			box["grant"] = _exec_sidecar_raw(args_g)
		_sidecar_mutex.unlock()
	, false, "arb_settle_%d" % jid)
	_settle_jobs[jid] = {"task_id": task_id, "box": box, "summary": summary, "deliver_sid": deliver_sid, "nick": nick, "unlock_requested": grant_path != "", "enqueued_tick": tick}


func _poll_settle_jobs() -> void:
	_reap_orphan_settle_tasks()
	if _settle_jobs.is_empty():
		_drain_pending_finish()
		return
	var jids: Array = _settle_jobs.keys()
	jids.sort()
	for jid_v in jids:
		var jid: int = int(jid_v)
		if not _settle_jobs.has(jid):
			continue
		var job: Dictionary = _settle_jobs[jid]
		var tid: int = int(job.get("task_id", -1))
		if tid >= 0 and not WorkerThreadPool.is_task_completed(tid):
			# S5-1（ADR-011）看门狗：sidecar 挂起超阈值 → 降级收尾（不再阻塞 _settled_hold / _finish）。
			#   原任务仍占着工作线程与 _sidecar_mutex，记入孤儿表；其自然结束后由 _reap_orphan_settle_tasks 回收。
			var waited: int = tick - int(job.get("enqueued_tick", tick))
			if _settle_timeout_s > 0.0 and waited >= int(round(_settle_timeout_s * Protocol.TICK_RATE)):
				_settle_timeouts += 1
				_orphan_settle_tasks.append(tid)
				_settle_jobs.erase(jid)
				var tjob: Dictionary = job.duplicate()
				tjob["box"] = {"settle": {"ok": false, "error": "sidecar_timeout after %.1fs" % _settle_timeout_s, "code": -1}, "grant": null}
				print("[SERVER] SETTLE_TIMEOUT jid=", jid, " session=", str(job.get("summary", {}).get("sessionId", "")),
					" tick=", tick, " waited_ticks=", waited, " timeout_s=", _settle_timeout_s)
				_complete_settle_job(tjob)
			continue
		if tid >= 0:
			WorkerThreadPool.wait_for_task_completion(tid)
		_settle_jobs.erase(jid)
		_complete_settle_job(job)
	_drain_pending_finish()


func _reap_orphan_settle_tasks() -> void:
	# S5-1：超时降级后遗留的工作线程任务——自然完成后必须 wait_for_task_completion 恰好一次，否则任务条目泄漏。
	if _orphan_settle_tasks.is_empty():
		return
	var keep: Array = []
	for tid_v in _orphan_settle_tasks:
		var otid: int = int(tid_v)
		if WorkerThreadPool.is_task_completed(otid):
			WorkerThreadPool.wait_for_task_completion(otid)
			print("[SERVER] SETTLE_TIMEOUT_DONE task=", otid, " tick=", tick, " timeouts=", _settle_timeouts)
		else:
			keep.append(otid)
	_orphan_settle_tasks = keep


func _complete_settle_job(job: Dictionary) -> void:
	var summary: Dictionary = job.get("summary", {})
	var box: Dictionary = job.get("box", {})
	var side_v = box.get("settle", null)
	var side: Dictionary = side_v if side_v is Dictionary else {}
	var stored: Dictionary = summary
	if bool(side.get("ok", false)):
		if side.get("summary") is Dictionary:
			stored = side["summary"]
		else:
			stored = summary.duplicate(true)
		if not stored.has("unlocks"):
			stored["unlocks"] = summary.get("unlocks", [])
		print("[SERVER] SETTLE session=", stored.get("sessionId", ""), " extractionId=", stored.get("extractionId", ""),
			" duplicate=", side.get("duplicate", false), " rows=", side.get("rows", -1),
			" total=", stored.get("total", 0), " unlocks=", stored.get("unlocks", []),
			" missionId=", stored.get("missionId", ""))
	else:
		var detail: String = str(side.get("error", box.get("io_error", "settle job failed")))
		if detail == "":
			detail = "sidecar_failed code=%d" % int(side.get("code", -1))
		print("[SERVER] SETTLE_ERROR session=", summary.get("sessionId", ""), " extractionId=", summary.get("extractionId", ""),
			" detail=", detail)
		stored = summary.duplicate(true)
		# S5-1（ADR-011）：落账失败/超时降级时，下发摘要附 settleError 供客户端提示「本局未入账」（正常路径无此键）
		stored["settleError"] = detail
	var sid: String = str(job.get("deliver_sid", ""))
	if sid == "":
		return
	var nick: String = str(job.get("nick", ""))
	var unlocks: Array = summary.get("unlocks", [])
	if unlocks.size() > 0 and nick != "":
		if not nickname_unlocks.has(nick):
			nickname_unlocks[nick] = {}
		for u in unlocks:
			nickname_unlocks[nick][str(u)] = true
		var granted_v = box.get("grant", null)
		var granted: Dictionary = granted_v if granted_v is Dictionary else {}
		print("[SERVER] UNLOCK_GRANT nick=", nick, " unlocks=", unlocks,
			" ok=", bool(granted.get("ok", false)), " persisted=", granted.get("unlocks", []))
	# S12（ADR-022）：成功撤离入账结果（钱包余额/本次收益/里程碑新装备）写入下发摘要并更新会话档案
	if sid != "" and bool(side.get("ok", false)):
		var credit_v: Variant = side.get("credit", null)
		if credit_v is Dictionary:
			var credit: Dictionary = credit_v
			stored["wallet"] = int(credit.get("currency", 0))
			stored["currencyEarned"] = int(summary.get("total", 0))
			var new_gear: Array = []
			for ng in credit.get("newGear", []):
				new_gear.append(str(ng))
			stored["newGear"] = new_gear
			if session_profile.has(sid):
				var pr: Dictionary = session_profile[sid]
				pr["currency"] = int(credit.get("currency", pr.get("currency", 0)))
				pr["highValueExtractions"] = int(credit.get("highValueExtractions", pr.get("highValueExtractions", 0)))
				var gl: Array = (pr.get("gear", []) as Array).duplicate()
				for ng2 in new_gear:
					if not gl.has(ng2):
						gl.append(ng2)
				pr["gear"] = gl
				pr["extractions"] = int(pr.get("extractions", 0)) + 1
				session_profile[sid] = pr
			print("[SERVER] CREDIT session=", sid, " nick=", str(credit.get("nickname", "")),
				" earned=", int(summary.get("total", 0)), " wallet=", int(credit.get("currency", 0)),
				" hv=", int(credit.get("highValueExtractions", 0)), " newGear=", new_gear)
	settled_sessions[sid] = true
	_send_to_session(sid, {"t": Protocol.MSG_SETTLED, "tick": tick, "payload": stored})
	_send_profile(sid)


func _drain_pending_finish() -> void:
	if _finish_reason_pending != "" and _settle_jobs.is_empty() and _pending_hellos.is_empty():
		var reason: String = _finish_reason_pending
		_finish_reason_pending = ""
		_finish(reason)


func _handle_raid_end() -> void:
	if _raid_end_handled:
		return
	if sim.phase != "extracting" and sim.phase != "settled":
		return
	_raid_end_handled = true
	# 失败结局：仍在线玩家逐一失败结算（total=0，penalties 记录）
	if sim.mission.outcome == "failed":
		var sids: Array = sim.world["players"].keys()
		sids.sort()
		for sid_v in sids:
			var sid: String = str(sid_v)
			if settled_sessions.has(sid):
				continue
			var p: Dictionary = sim.world["players"][sid]
			var carrying: Array = p.get("carrying", [])
			var summary: Dictionary = _build_failed_summary(sid, carrying)
			_enqueue_settle(summary, sid)
	# 宽限内未回/或登载时不在线的停放玩家：按失败结算 + 掉落
	var gsids: Array = grace.keys()
	gsids.sort()
	for gsid_v in gsids:
		var gsid: String = str(gsid_v)
		var rec: Dictionary = grace[gsid]
		grace.erase(gsid)
		var snap: Dictionary = rec.get("snap", {})
		var player: Dictionary = snap.get("player", {})
		var carried: Array = player.get("carrying", [])
		if not settled_sessions.has(gsid):
			var fsummary: Dictionary = _build_failed_summary(gsid, carried)
			_enqueue_settle(fsummary, "")
		sim.discard_parked_player(snap)
		var token: String = str(rec.get("token", ""))
		if token != "" and str(token_to_session.get(token, "")) == gsid:
			token_to_session.erase(token)
		session_info.erase(gsid)
		session_profile.erase(gsid)
		print("[SERVER] REJOIN_FORFEIT session=", gsid, " tick=", tick)


# =========================================================================
# 宽限过期
# =========================================================================

func _expire_grace() -> void:
	if grace.is_empty():
		return
	var expired: Array = []
	for sid_v in grace.keys():
		var sid: String = str(sid_v)
		if tick >= int(grace[sid].get("deadline_tick", -1)):
			expired.append(sid)
	expired.sort()
	for sid_v in expired:
		var sid: String = str(sid_v)
		var rec: Dictionary = grace[sid]
		grace.erase(sid)
		sim.discard_parked_player(rec.get("snap", {}))
		var token: String = str(rec.get("token", ""))
		if token != "" and str(token_to_session.get(token, "")) == sid:
			token_to_session.erase(token)
		session_info.erase(sid)
		session_profile.erase(sid)
		print("[SERVER] REJOIN_EXPIRED session=", sid, " tick=", tick)
		_broadcast({"t": Protocol.MSG_NOTICE, "tick": tick, "level": "warn", "text": "rejoin_expired", "sessionId": sid})


# =========================================================================
# 下行消息
# =========================================================================

func _room_static_payload() -> Dictionary:
	return {
		"t": Protocol.MSG_ROOM_STATIC,
		"protocolVersion": Protocol.PROTOCOL_VERSION,
		"roomSeed": sim.room_seed,
		"units": BAL.UNITS_PER_METER,
		"origin": {"x": 0.0, "y": 0.0},
		"cellSize": BAL.CELL_SIZE,
		"walls": MapGen.to_wall_lines(sim.map["walls"]),
		"blocksSight": true,
		"silhouetteRegistryVersion": Protocol.SILHOUETTE_REGISTRY_VERSION,
		"tickRate": Protocol.TICK_RATE,
		"rooms": sim.map["rooms"],
		"colliders": sim.map["colliders"],
		"extraction": sim.map["extraction"],
		"size": sim.map["size"],
	}


func _send_state_to(sid: String) -> void:
	var peer_id: int = int(session_to_peer.get(sid, 0))
	if peer_id == 0:
		return
	var payload: Dictionary = sim.payload_for(sid)
	# 剪影手势叠加：姿态/手势由 silhouette 层权威产出；sim 已按 healthBand 给 pose_down/pose_stand
	var players_view: Dictionary = payload.get("players", {})
	for pid_v in players_view.keys():
		var pid: String = str(pid_v)
		var gesture: String = str(sil.get_gesture(pid))
		if gesture != "" and players_view[pid] is Dictionary:
			var view: Dictionary = players_view[pid]
			if view.has("silhouetteId") and str(view.get("silhouetteId", "")) != "pose_down":
				view["silhouetteId"] = gesture
				players_view[pid] = view
	payload["players"] = players_view
	payload["t"] = Protocol.MSG_STATE
	payload["tick"] = tick
	payload["phase"] = sim.phase
	payload["ackSeq"] = int(last_processed_seq.get(sid, -1))
	_send_json(peer_id, payload, MultiplayerPeer.TRANSFER_MODE_RELIABLE, 0)


func _store_ack(session: String, intent_id: int, ack: Dictionary) -> void:
	if not processed_acks.has(session):
		processed_acks[session] = {}
	processed_acks[session][intent_id] = ack.duplicate(true)


func _send_ack(session: String, ack: Dictionary) -> void:
	var peer_id: int = int(session_to_peer.get(session, 0))
	if peer_id != 0:
		_send_json(peer_id, ack, MultiplayerPeer.TRANSFER_MODE_RELIABLE, 0)


func _send_to_session(sid: String, payload: Dictionary) -> void:
	var peer_id: int = int(session_to_peer.get(sid, 0))
	if peer_id != 0:
		_send_json(peer_id, payload, MultiplayerPeer.TRANSFER_MODE_RELIABLE, 0)


func _broadcast(payload: Dictionary) -> void:
	for sid_v in session_order:
		var sid: String = str(sid_v)
		var peer_id: int = int(session_to_peer.get(sid, 0))
		if peer_id != 0:
			_send_json(peer_id, payload, MultiplayerPeer.TRANSFER_MODE_RELIABLE, 0)


func _send_json(peer_id: int, payload: Dictionary, mode: int = MultiplayerPeer.TRANSFER_MODE_RELIABLE, channel: int = 0) -> void:
	var bytes: PackedByteArray = JSON.stringify(payload).to_utf8_buffer()
	var api: SceneMultiplayer = get_multiplayer() as SceneMultiplayer
	api.send_bytes(bytes, peer_id, mode, channel)


# =========================================================================
# 内部
# =========================================================================

func _alloc_session_id() -> String:
	# 并发上限 MAX_CLIENTS（在线 + 宽限停放）；sessionId 单调递增、永不复用（便于审计/重连后证明是新会话）。
	if session_order.size() + grace.size() >= MAX_CLIENTS:
		return ""
	while _session_seq < 100000:
		_session_seq += 1
		var sid: String = "s_%02d" % _session_seq
		if session_info.has(sid) or grace.has(sid) or sim.world["players"].has(sid):
			continue
		return sid
	return ""


func _make_token() -> String:
	var a: int = _rng_net.next_int() & 0xFFFF
	var b: int = _rng_net.next_int() & 0xFFFF
	return "rt_%04x%04x" % [a, b]


func _finish(reason: String) -> void:
	if _finished:
		return
	if not _settle_jobs.is_empty() or not _pending_hellos.is_empty():
		_finish_reason_pending = reason
		return
	_finished = true
	print("[SERVER] DONE tick=", tick, " reason=", reason, " phase=", sim.phase,
		" outcome=", sim.mission.outcome, " complete=", sim.mission.mission_complete,
		" settled=", settled_sessions.size(), " sessionOrder=", session_order)
	quit(0)
