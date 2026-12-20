# game_client.gd
# 职责：Sprint2 可玩窗口客户端（project.godot run/main_scene）。真实 ENet 客户端：
#   hello → welcome → roomStatic（lighting.configure + 灰盒几何）→ 30Hz input（WASD/方向 + 鼠标瞄准 + F 手电）
#   → 每 state 组 view_model 喂 ArbGrayboxDraw、set_lights 喂 ArbLightingLayer、Camera2D 跟随本地玩家
#   → 意图：E 最近可见物品 recover / Q drop / 1–6 gesture / T speak / 撤离区+开窗自动 extract（周期 0.5s ≤2Hz）
#   → settled 结算面板（Enter/Esc 退出）。
#   → 退出保护（S5-2，ADR-012）：行动中关窗（NOTIFICATION_WM_CLOSE_REQUEST）或按 Esc 不直接退出，而是打开
#     退出确认浮层（menu_open：Enter 确认放弃本局不结算 / Esc 返回）；已结算（settled）时 Enter/Esc 正常退出。
# 依赖：res://game/shared/{protocol,balance}.gd、res://game/client/{game_hud,remote_interpolator}.gd、
#   res://game/client/view/lighting_layer.tscn（ArbLightingLayer, layer 10）、ArbGrayboxDraw（class_name, layer 0）。
# 不引用 server/；HUD 在 CanvasLayer layer=20。
# 移动表现（S3-1 起，见 ADR-005）：phase=="active" 时本地玩家走 prediction.gd
#   （ArbStep 同函数推进 + colliders 注入 + 负重移速本地重算；收到 state 按 ackSeq 和解，
#   my_pos = render_position()（预测位置 + 平滑残差），相机继续 lerp）；prepare/extracting/settled
#   阶段不预测，reset_to 跟随权威坐标。远端玩家 = remote_interpolator.gd 100ms 插值。
# CLI（`--` 之后）：--host=127.0.0.1 --port=8920 --nickname=player
#   [--shot-path=<png> --shot-after=<sec>] [--quit-after=<sec>] [--auto-walk=1] [--connect-wait=<sec>]
# S9-1（ADR-017）：主菜单进入时从 SceneTree meta "arb_launch"（host/port/nickname/from_menu）取连接参数（CLI 覆盖）；
#   连接超时（connect_wait，默认 15s）或对局中服务器断开时，from_menu 的客户端不再默默退出，而是切回主菜单并
#   通过 meta "arb_menu_error" / "arb_menu_prefill" 传回「无法连接」原因与刚才填的地址；直接 CLI 启动仍 _quit(1)。
#   H / F1 开关游戏内帮助浮层（help_open → HUD _draw_help；开启时 Esc 先关帮助，不弹退出确认）。
# S11（ADR-020）：程序化占位音效层（game_audio 子节点，零外部资产）——from_menu 进局 ui_start、F 手电 torch、
#   recover/threat/settle_ok|settle_fail/ACK(drop|speak)、撤离窗开/关与 30s 警示、自身倒地/恢复（读 state healthBand）；
#   M 任意阶段开/关静音（--mute=1 初值静音）；HUD model.muted 显示。
# CLI 追加：--mute=1（初始静音；START 行末尾追加 mute=<bool>）。
# S12（ADR-022）：Ctrl 潜行（蹲伏）/ Shift 奔跑；左键或 J 近战、右键或 K 远程、G 投掷、R 医疗；B 补给商店
#   （数字键 1–9 与 0=第 10 项购买，Esc/B 关闭）；欢迎包含 profile（货币/已拥有装备），MSG_PROFILE 刷新，MSG_COMBAT 播报/音效；
#   结算摘要含 wallet/currencyEarned/newGear（成功撤离入账）。
# CLI 追加：--aim-dir=x,y（QA/自动化：锁定瞄准方向，忽略鼠标位置；默认 0,0 不启用）。
extends Node2D

const Protocol = preload("res://game/shared/protocol.gd")
const BAL = preload("res://game/shared/balance.gd")
const Interp = preload("res://game/client/remote_interpolator.gd")
const Pred = preload("res://game/client/prediction.gd")
const HudScript = preload("res://game/client/game_hud.gd")
const GameAudio = preload("res://game/client/game_audio.gd")
const Equipment = preload("res://game/shared/equipment.gd")
const LightingScene = preload("res://game/client/view/lighting_layer.tscn")

const DIR_NAMES: Array = ["右", "右下", "下", "左下", "左", "左上", "上", "右上"]
const NOISE_NAMES: Dictionary = {
	"step": "脚步", "replay": "回放", "burst": "爆音", "resonance": "共振",
	"trip": "跳闸", "tide": "声潮", "impact": "撞击", "rescue": "救援", "voice": "喊话",
}

# ---- CLI ----
var host: String = "127.0.0.1"
var port: int = 8920
var transport_mode: String = "enet"
var nickname: String = "player"
var shot_path: String = ""
var shot_after: float = -1.0
var quit_after: float = -1.0
var auto_walk: bool = false
var connect_wait: float = 15.0
# S9-1（ADR-017）
var from_menu: bool = false
var help_open: bool = false
# S11（ADR-020）：音效层与事件边沿状态
var mute_init: bool = false
var _prev_extraction_open: bool = false
var _warned_this_window: bool = false
var _prev_health_band: int = -1
var _intent_kinds: Dictionary = {}
var _intent_meta: Dictionary = {}
# S12（ADR-022）
var my_stance: int = 0
var profile: Dictionary = {}
var shop_open: bool = false
var shop_msg: String = ""
var aim_lock: Vector2 = Vector2.ZERO

# ---- 网络/会话 ----
var peer: MultiplayerPeer
var connected: bool = false
var hello_sent: bool = false
var retry_clock: float = 0.0
var elapsed: float = 0.0
var session_id: String = ""
var room_seed_v: int = -1
var spawn: Vector2 = Vector2.ZERO
var battery_init: float = 100.0
var rejoin_token: String = ""
var room_static: Dictionary = {}
var static_ready: bool = false
var server_tick: int = -1
var phase: String = "prepare"
var mission: Dictionary = {}
var last_state: Dictionary = {}
var state_count: int = 0

# ---- 本地表现状态（仅呈现/输入，不是权威）----
var my_pos: Vector2 = Vector2.ZERO
var my_pos_valid: bool = false
var cam_pos: Vector2 = Vector2.ZERO
var input_seq: int = 0
var torch_on: bool = false
var battery: float = 100.0
var carrying: Array = []
var last_aim: Vector2 = Vector2.RIGHT
var intent_id: int = 0
var intent_seq: int = 0
var last_extract_at: float = -100.0
var settled_payload: Dictionary = {}
var menu_open: bool = false   # S5-2：退出确认浮层（Esc / 关窗触发；不暂停联机，仅本地拦截退出）
var captions: Array = []
var interps: Dictionary = {}
var remote_last_seen: Dictionary = {}

# ---- 本地预测（S3-1）----
var pred = null
var _pred_accum: float = 0.0
var pred_mode: String = ""
var pred_smooth: int = 0
var pred_hard: int = 0
var pred_max_diff: float = 0.0
# S8（ADR-016）：受击威胁提示（threatConfirmed 唯一可触发红晕；1.2s 衰减）
var threat_count: int = 0
var threat_flash_t: float = -100.0
var threat_flash_dir: int = 0

# ---- 节点 ----
var graybox: ArbGrayboxDraw
var lighting: ArbLightingLayer
var camera: Camera2D
var hud_layer: CanvasLayer
var hud: Control
var game_audio = null

var _shot_taken: bool = false
var _hud_accum: float = 0.0
var _quitting: bool = false


func _ready() -> void:
	# S5-2（ADR-012）：关窗不再直接退出——改由 _notification(NOTIFICATION_WM_CLOSE_REQUEST) 进退出确认。
	get_tree().auto_accept_quit = false
	# Web 导出（浏览器）只能走 WebSocketMultiplayerPeer，且默认连页面同主机的 8920 端口；命令行参数仍可覆盖。
	if OS.has_feature("web"):
		transport_mode = "ws"
		var page_host = JavaScriptBridge.eval("window.location.hostname", true)
		if page_host != null and str(page_host) != "":
			host = str(page_host)
	# S9-1：先读主菜单传来的连接参数（一次性 meta），CLI 参数随后可覆盖。
	if get_tree().has_meta("arb_launch"):
		var launch: Variant = get_tree().get_meta("arb_launch")
		if launch is Dictionary:
			var ld: Dictionary = launch
			host = str(ld.get("host", host))
			port = int(ld.get("port", port))
			nickname = str(ld.get("nickname", nickname))
			from_menu = bool(ld.get("from_menu", false))
		get_tree().remove_meta("arb_launch")
	for arg in OS.get_cmdline_user_args():
		var text: String = str(arg)
		if text.begins_with("--host="):
			host = text.substr(7)
		elif text.begins_with("--port="):
			port = int(text.substr(7))
		elif text.begins_with("--nickname="):
			nickname = text.substr(11)
		elif text.begins_with("--connect-wait="):
			connect_wait = float(text.substr(15))
		elif text.begins_with("--shot-path="):
			shot_path = text.substr(12)
		elif text.begins_with("--shot-after="):
			shot_after = float(text.substr(13))
		elif text.begins_with("--quit-after="):
			quit_after = float(text.substr(13))
		elif text.begins_with("--auto-walk="):
			auto_walk = text.substr(12) == "1"
		elif text.begins_with("--transport="):
			transport_mode = text.substr(12)
		elif text.begins_with("--mute="):
			mute_init = text.substr(7) == "1"
		elif text.begins_with("--aim-dir="):
			var ap: PackedStringArray = text.substr(10).split(",", true)
			if ap.size() == 2 and ap[0].is_valid_float() and ap[1].is_valid_float():
				var av := Vector2(float(ap[0]), float(ap[1]))
				if av.length() > 0.001:
					aim_lock = av.normalized()
	# 节点：灰盒绘制（layer 0）→ 光照层（layer 10）→ HUD（layer 20）→ 相机
	graybox = ArbGrayboxDraw.new()
	add_child(graybox)
	lighting = LightingScene.instantiate()
	add_child(lighting)
	camera = Camera2D.new()
	add_child(camera)
	camera.make_current()
	hud_layer = CanvasLayer.new()
	hud_layer.layer = 20
	add_child(hud_layer)
	hud = HudScript.new()
	hud_layer.add_child(hud)
	# S11-2：音效层（先设初值再入树，_ready 的 READY 行即反映 --mute=1；不重复打 MUTE）
	game_audio = GameAudio.new()
	game_audio.muted = mute_init
	add_child(game_audio)
	if auto_walk:
		torch_on = true
	var api: MultiplayerAPI = get_multiplayer()
	api.peer_packet.connect(_on_packet)
	api.connected_to_server.connect(_on_connected)
	api.server_disconnected.connect(_on_disconnected)
	print("[CLIENT] START pid=", OS.get_process_id(), " host=", host, " port=", port, " nick=", nickname,
		" window=", get_viewport_rect().size, " auto_walk=", auto_walk, " from_menu=", from_menu,
		" connect_wait=%.1f" % connect_wait, " mute=", mute_init)
	_connect()
	if from_menu:
		game_audio.play("ui_start")


func _connect() -> void:
	# S3-3：enet（默认）或 ws（WebSocket，Web 导出/浏览器走此传输；端口仍为 --port）
	if transport_mode == "ws":
		var ws := WebSocketMultiplayerPeer.new()
		var scheme: String = "ws"
		if OS.has_feature("web"):
			var is_https = JavaScriptBridge.eval("window.location.protocol === 'https:'", true)
			if is_https != null and bool(is_https):
				scheme = "wss"
		var url: String = "%s://%s:%d" % [scheme, host, port]
		var werr: int = ws.create_client(url)
		if werr != OK:
			print("[CLIENT] FATAL create_client(ws) err=", werr, " url=", url)
			_quit(1)
			return
		peer = ws
	else:
		var enet := ENetMultiplayerPeer.new()
		var err: int = enet.create_client(host, port)
		if err != OK:
			print("[CLIENT] FATAL create_client err=", err)
			_quit(1)
			return
		peer = enet
	get_multiplayer().multiplayer_peer = peer
	connected = false
	hello_sent = false


func _on_connected() -> void:
	connected = true
	hello_sent = true
	_send_json({"t": "hello", "protocolVersion": Protocol.PROTOCOL_VERSION, "nickname": nickname})
	print("[CLIENT] CONNECTED peer=", get_multiplayer().get_unique_id())


func _on_disconnected() -> void:
	connected = false
	if _quitting:
		return
	if not settled_payload.is_empty():
		# S12 修复：已收到结算后服务端宽限保持结束/关服——保持结算面板，不回到重连超时分支（否则 15s 后跳回菜单）。
		print("[CLIENT] SERVER_DISCONNECTED tick=", server_tick, " phase=", phase, " settled=1 keep_panel")
		return
	if session_id != "":
		print("[CLIENT] SERVER_DISCONNECTED tick=", server_tick, " phase=", phase)
		if from_menu:
			_return_to_menu("与服务器的连接已断开（%s:%d）——服务器可能已结束本局或重启。" % [host, port], "disconnected")
		else:
			_quit(1)


func _send_json(d: Dictionary) -> void:
	var api: SceneMultiplayer = get_multiplayer() as SceneMultiplayer
	api.send_bytes(JSON.stringify(d).to_utf8_buffer(), Protocol.SERVER_PEER_ID, MultiplayerPeer.TRANSFER_MODE_RELIABLE, 0)


func _send_intent(kind: String, extra: Dictionary) -> int:
	intent_id += 1
	intent_seq += 1
	var msg: Dictionary = Protocol.make_intent(kind, intent_id, intent_seq, extra)
	_send_json(msg)
	# S11-2：记录 intent id → kind 供 ACK ok 时触发音效（drop/speak）；只留最近 32 条
	_intent_kinds[intent_id] = kind
	_intent_meta[intent_id] = extra.duplicate(true)
	while _intent_kinds.size() > 32:
		_intent_kinds.erase(_intent_kinds.keys()[0])
	print("[CLIENT] INTENT id=", intent_id, " kind=", kind, " extra=", str(extra), " tick=", server_tick)
	return intent_id


func _quit(code: int) -> void:
	if _quitting:
		return
	_quitting = true
	print("[CLIENT] QUIT code=", code, " phase=", phase, " tick=", server_tick, " states=", state_count,
		" elapsed=%.1f" % elapsed)
	get_tree().quit(code)


# S9-1（ADR-017）：从主菜单进入的客户端连接失败/被断开时切回主菜单（带原因与预填），而不是窗口一闪而过。
func _return_to_menu(msg: String, reason: String) -> void:
	if _quitting:
		return
	_quitting = true
	print("[CLIENT] RETURN_MENU reason=", reason, " host=", host, " port=", port, " elapsed=%.1f" % elapsed)
	var api: MultiplayerAPI = get_tree().get_multiplayer()
	if api.multiplayer_peer != null:
		api.multiplayer_peer = OfflineMultiplayerPeer.new()
	get_tree().set_meta("arb_menu_error", msg)
	get_tree().set_meta("arb_menu_prefill", {"nickname": nickname, "address": "%s:%d" % [host, port]})
	var menu: Node = load("res://game/client/main_client.tscn").instantiate()
	get_tree().root.add_child(menu)
	if get_tree().current_scene == self:
		get_tree().current_scene = menu
	queue_free()


# S5-2（ADR-012）：关窗/退出保护。已结算或尚未入局直接退出；行动中（含 prepare/extracting）只打开确认浮层。
func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_CLOSE_REQUEST:
		_on_close_request()


func _on_close_request() -> void:
	if _quitting:
		return
	if not settled_payload.is_empty() or session_id == "":
		_quit(0)
		return
	menu_open = true
	print("[CLIENT] EXIT_GUARD window_close_blocked phase=", phase, " tick=", server_tick,
		" carrying=", carrying.size(), " menu=1")


# =========================================================================
# 收包
# =========================================================================

func _on_packet(_peer_id: int, bytes: PackedByteArray) -> void:
	var parsed: Variant = JSON.parse_string(bytes.get_string_from_utf8())
	if not (parsed is Dictionary):
		return
	var data: Dictionary = parsed
	var t: String = str(data.get("t", ""))
	if t == "welcome":
		session_id = str(data.get("sessionId", ""))
		room_seed_v = int(data.get("roomSeed", -1))
		spawn = Vector2(float(data.get("spawnX", 0.0)), float(data.get("spawnY", 0.0)))
		my_pos = spawn
		cam_pos = spawn
		camera.position = cam_pos
		battery_init = float(data.get("batteryInit", BAL.FLASHLIGHT_BATTERY_INIT))
		battery = battery_init
		rejoin_token = str(data.get("rejoinToken", ""))
		pred = Pred.new(session_id, spawn.x, spawn.y, 1)
		_pred_accum = 0.0
		var prof_v: Variant = data.get("profile", null)
		profile = prof_v.duplicate(true) if prof_v is Dictionary else {}
		print("[CLIENT] WELCOME session=", session_id, " mark=", int(data.get("identityMark", 0)),
			" seed=", room_seed_v, " spawn=(%.1f,%.1f)" % [spawn.x, spawn.y], " batteryInit=", battery_init,
			" currency=", int(profile.get("currency", 0)), " gear=", profile.get("gear", []))
	elif t == Protocol.MSG_ROOM_STATIC:
		room_static = data
		static_ready = true
		if pred != null:
			pred.set_colliders(room_static.get("colliders", []))
		lighting.configure({
			"rooms": room_static.get("rooms", []),
			"walls": room_static.get("walls", []),
			"colliders": room_static.get("colliders", []),
			"size": room_static.get("size", {}),
			"wall_thickness": 16.0,   # 与 mapgen colliders 厚 16 一致（occluder 与灰盒墙零偏差）
			"blocksSight": true,
		})
		print("[CLIENT] ROOMSTATIC rooms=", room_static.get("rooms", []).size(),
			" walls=", room_static.get("walls", []).size(), " colliders=", room_static.get("colliders", []).size())
	elif t == Protocol.MSG_STATE:
		_on_state(data)
	elif t == Protocol.MSG_ACK:
		var ack_id: int = int(data.get("id", -1))
		var ack_ok: bool = bool(data.get("ok", false))
		var ack_kind: String = str(_intent_kinds.get(ack_id, ""))
		_intent_kinds.erase(ack_id)
		_intent_meta.erase(ack_id)
		print("[CLIENT] ACK id=", ack_id, " ok=", ack_ok,
			" reason=", str(data.get("reason", "")), " extractionId=", str(data.get("extractionId", "")))
		# S11-2：drop/speak 意图被服务端接受（ACK ok）时的确认音；S12：heal/buy
		if ack_kind == "buy":
			shop_msg = "购买成功" if ack_ok else ("购买失败：" + str(data.get("reason", "")))
		if ack_ok:
			if ack_kind == "drop":
				game_audio.play("drop")
			elif ack_kind == "speak":
				game_audio.play("speak")
			elif ack_kind == "heal":
				game_audio.play("heal")
			elif ack_kind == "buy":
				game_audio.play("buy")
	elif t == Protocol.MSG_SETTLED:
		settled_payload = data.get("payload", {})
		print("[CLIENT] SETTLED total=", int(settled_payload.get("total", 0)),
			" recovered=", settled_payload.get("recovered", []), " unlocks=", settled_payload.get("unlocks", []),
			" wallet=", int(settled_payload.get("wallet", -1)), " newGear=", settled_payload.get("newGear", []))
		# S11-2：有带出收益（total>0 或 recovered 非空）→ settle_ok，否则 settle_fail
		var settled_positive: bool = int(settled_payload.get("total", 0)) > 0 \
			or not (settled_payload.get("recovered", []) as Array).is_empty()
		game_audio.play("settle_ok" if settled_positive else "settle_fail")
	elif t == Protocol.MSG_RECOVERED:
		print("[CLIENT] EVENT recovered itemId=", str(data.get("itemId", "")), " by=", str(data.get("by", "")))
		if str(data.get("by", "")) == session_id:
			game_audio.play("recover")
	elif t == Protocol.MSG_EXTRACTED:
		print("[CLIENT] EVENT extracted by=", str(data.get("by", "")), " extractionId=", str(data.get("extractionId", "")))
	elif t == Protocol.MSG_PROFILE:
		profile = data.duplicate(true)
		profile.erase("t")
		print("[CLIENT] PROFILE currency=", int(profile.get("currency", 0)), " gear=", profile.get("gear", []),
			" hv=", int(profile.get("highValueExtractions", 0)))
	elif t == Protocol.MSG_COMBAT:
		var cby: String = str(data.get("by", ""))
		var cw: String = str(data.get("weapon", ""))
		print("[CLIENT] COMBAT by=", cby, " weapon=", cw, " enemyId=", str(data.get("enemyId", "")),
			" killed=", bool(data.get("killed", false)), " tick=", int(data.get("tick", -1)))
		if cw == "melee":
			game_audio.play("swing")
		elif cw == "ranged":
			game_audio.play("shot")
		elif cw == "throwable":
			game_audio.play("boom")
	elif t == "notice":
		print("[CLIENT] NOTICE ", str(data.get("text", "")), " level=", str(data.get("level", "")))
	elif t == Protocol.MSG_THREAT_CONFIRMED:
		threat_count += 1
		threat_flash_t = elapsed
		threat_flash_dir = clampi(int(data.get("directionBand", 0)), 0, 7)
		print("[CLIENT] THREAT_CONFIRMED id=", int(data.get("id", -1)), " tick=", int(data.get("tick", -1)),
			" directionBand=", threat_flash_dir)
		game_audio.play("threat")


func _on_state(data: Dictionary) -> void:
	state_count += 1
	server_tick = int(data.get("tick", server_tick))
	phase = str(data.get("phase", phase))
	mission = data.get("mission", {})
	last_state = data
	if state_count == 1:
		print("[CLIENT] STATE_FIRST tick=", server_tick, " phase=", phase, " mission=", mission)
	# S11-2：撤离窗音效（只读服务端 mission：开/关边沿 + 倒计时 ≤30s 单次警示）
	var ext_open: bool = bool(mission.get("extractionOpen", false))
	var ext_cd: float = float(mission.get("countdown", 0.0))
	if ext_open and not _prev_extraction_open:
		game_audio.play("extract_open")
		if ext_cd <= 30.0:
			_warned_this_window = true
			game_audio.play("extract_warn")
		else:
			_warned_this_window = false
	elif ext_open and ext_cd <= 30.0 and not _warned_this_window:
		_warned_this_window = true
		game_audio.play("extract_warn")
	elif not ext_open and _prev_extraction_open:
		game_audio.play("extract_close")
		_warned_this_window = false
	_prev_extraction_open = ext_open
	var players: Dictionary = data.get("players", {})
	var me: Dictionary = players.get(session_id, {})
	if not me.is_empty():
		# S11-2：自身倒地/恢复音（只读服务端 healthBand 档位：>0 → 0 为倒地，0 → >0 为恢复；首帧不触发）
		var hb: int = int(me.get("healthBand", -1))
		if hb >= 0:
			if _prev_health_band >= 0:
				if _prev_health_band > 0 and hb <= 0:
					game_audio.play("downed")
				elif _prev_health_band == 0 and hb > 0:
					game_audio.play("revive")
			_prev_health_band = hb
		if pred != null:
			# S3-1：active 阶段按 ackSeq 回滚重放（带 colliders）；其余阶段跟随权威。
			var ack: int = int(data.get("ackSeq", -1))
			if phase == "active":
				var rres: Dictionary = pred.on_authority(server_tick, players, ack)
				pred_mode = str(rres.get("mode", ""))
				if pred_mode == "hard":
					pred_hard += 1
				elif pred_mode == "smooth":
					pred_smooth += 1
				pred_max_diff = maxf(pred_max_diff, float(rres.get("diff", 0.0)))
				my_pos = pred.render_position()
			else:
				pred.reset_to(float(me.get("x", my_pos.x)), float(me.get("y", my_pos.y)), ack)
				my_pos = pred.local_position()
		else:
			my_pos = Vector2(float(me.get("x", my_pos.x)), float(me.get("y", my_pos.y)))
		my_pos_valid = true
		carrying = me.get("carrying", [])
		if not bool(me.get("flashlightOn", false)) and torch_on and battery <= 0.0:
			torch_on = false
	# 远端插值缓冲（100ms）
	for pid_v in players.keys():
		var pid: String = str(pid_v)
		if pid == session_id:
			continue
		var pl: Dictionary = players[pid]
		var ip = interps.get(pid)
		if ip == null:
			ip = Interp.new(0.1)
			interps[pid] = ip
		if elapsed - float(remote_last_seen.get(pid, -100.0)) > 1.0:
			ip.clear()
		ip.push_snapshot(server_tick, float(pl.get("x", 0.0)), float(pl.get("y", 0.0)), elapsed)
		remote_last_seen[pid] = elapsed
	# 灯（全量刷新；angle 已是弧度；正式 kind 仅 flashlight/fluorescent/emergency）
	var lights_dict: Dictionary = data.get("lights", {})
	var light_arr: Array = []
	for lid_v in lights_dict.keys():
		light_arr.append(lights_dict[lid_v])
	lighting.set_lights(light_arr)
	# 噪声字幕（directionBand→方位 + kind + 失真模糊；无身份）
	for n_v in data.get("noises", []):
		if not (n_v is Dictionary):
			continue
		var n: Dictionary = n_v
		var dir_i: int = clampi(int(n.get("directionBand", 0)), 0, 7)
		var kind: String = str(n.get("kind", ""))
		var distort: bool = float(n.get("distortion", 0.0)) > 0.01
		var txt: String = "%s %s" % [DIR_NAMES[dir_i], str(NOISE_NAMES.get(kind, kind))]
		if distort:
			txt = "~ " + txt + "（失真）"
		captions.append({"text": txt, "distort": distort, "t": elapsed})
	while captions.size() > 5:
		captions.pop_front()


# =========================================================================
# 每帧：相机 / 视图
# =========================================================================

func _process(delta: float) -> void:
	elapsed += delta
	# S12 修复：仅在尚未入局（session_id 为空）时做连接重试/超时；已入局后断线由 _on_disconnected 处理
	#   （结算后服务端退出不应把结算面板踢回主菜单）。
	if not connected and session_id == "":
		if elapsed < connect_wait:
			retry_clock += delta
			if retry_clock >= 0.5:
				retry_clock = 0.0
				# S11 修复（ADR-021）：上一次连接尝试仍在 CONNECTING 时不要重建 peer/重置 multiplayer_peer——
				# 每 0.5s 重建会打断进行中的 ENet 握手，并在服务端留下半开连接占满 ENet 槽位（最多 4），
				# 表现为第二窗口客户端十几秒连不上、直到超时释放（双窗口同时启动 + 启动变慢时必现）。
				# 交给 ENet 自己完成握手或超时（状态转 DISCONNECTED）后再重试；总超时仍由 connect_wait 兜底。
				var connecting: bool = peer != null and peer.get_connection_status() == MultiplayerPeer.CONNECTION_CONNECTING
				if not connecting:
					_connect()
		else:
			print("[CLIENT] CONNECT_TIMEOUT host=", host, " port=", port, " waited=%.1f" % elapsed,
				" from_menu=", from_menu)
			if from_menu:
				_return_to_menu("无法连接服务器 %s:%d —— 请确认服务端已启动（双击 play.bat 会自动开服），或检查地址后重试。" % [host, port], "connect_timeout")
			else:
				_quit(1)
		return
	if static_ready and my_pos_valid:
		cam_pos = cam_pos.lerp(my_pos, clampf(delta * 14.0, 0.0, 1.0))
		if pred != null and phase == "active":
			pred.decay_visual_offset()
		camera.position = cam_pos
		var vs: Vector2 = get_viewport_rect().size
		lighting.set_view(camera.position, vs / camera.zoom)
		graybox.set_view_model(_build_vm())
		_hud_accum += delta
		if _hud_accum >= 0.1:
			_hud_accum = 0.0
			hud.set_model(_build_hud_model())
	if shot_after >= 0.0 and not _shot_taken and elapsed >= shot_after and static_ready and state_count > 0:
		_shot_taken = true
		_capture_shot()
	if quit_after >= 0.0 and elapsed >= quit_after:
		_quit(0)


func _build_vm() -> Dictionary:
	var players: Array = []
	var pmap: Dictionary = last_state.get("players", {})
	for pid_v in pmap.keys():
		var pid: String = str(pid_v)
		var pl: Dictionary = pmap[pid]
		if pid != session_id:
			var ip = interps.get(pid)
			if ip != null:
				var smp: Dictionary = ip.sample(elapsed)
				if bool(smp.get("valid", false)):
					pl = pl.duplicate()
					pl["x"] = float(smp["x"])
					pl["y"] = float(smp["y"])
		players.append(pl)
	var items: Array = []
	var imap: Dictionary = last_state.get("items", {})
	for iid_v in imap.keys():
		items.append(imap[iid_v])
	var enemies: Array = []
	var emap: Dictionary = last_state.get("enemies", {})
	for eid_v in emap.keys():
		enemies.append(emap[eid_v])
	var ex: Dictionary = room_static.get("extraction", {}).duplicate()
	ex["open"] = bool(mission.get("extractionOpen", false))
	return {
		"self_id": session_id,
		"map": {
			"rooms": room_static.get("rooms", []),
			"colliders": room_static.get("colliders", []),
			"extraction": ex,
		},
		"players": players,
		"enemies": enemies,
		"items": items,
		"mission": {
			"progress": mission.get("progress", 0.0),
			"required": BAL.MISSION_TARGET_TOTAL,
			"extractionOpen": bool(mission.get("extractionOpen", false)),
			"countdown": float(mission.get("countdown", 0.0)),
		},
	}


func _build_hud_model() -> Dictionary:
	var tm: Array = []
	var pmap: Dictionary = last_state.get("players", {})
	for pid_v in pmap.keys():
		var pid: String = str(pid_v)
		if pid == session_id:
			continue
		var pl: Dictionary = pmap[pid]
		var band: int = int(pl.get("band", 1))
		var sil: String = str(pl.get("silhouetteId", ""))
		var entry: Dictionary = {
			"id": pid, "band": band, "identityMark": int(pl.get("identityMark", 0)),
			"silhouetteId": sil, "down": sil == "pose_down",
		}
		if band >= 2:
			entry["detail"] = "携带%d 手电%s 血量%d" % [
				(pl.get("carrying", []) as Array).size(),
				"开" if bool(pl.get("flashlightOn", false)) else "关",
				int(pl.get("healthBand", 2)),
			]
		tm.append(entry)
	var caps: Array = []
	for c_v in captions:
		var c: Dictionary = c_v
		var age: float = elapsed - float(c.get("t", 0.0))
		if age < 4.0:
			caps.append({"text": str(c.get("text", "")), "distort": bool(c.get("distort", false)), "age": age})
	var mid: String = str(mission.get("id", ""))
	var target: String = mid.split(":")[1] if ":" in mid else ""
	var weight: float = 0.0
	for iid in carrying:
		weight += float(BAL.ITEM_MASS.get(_item_kind(str(iid)), 0.0))
	var b: int = 0
	if battery >= BAL.FLASHLIGHT_BAND_HIGH:
		b = 3
	elif battery >= BAL.FLASHLIGHT_BAND_MID:
		b = 2
	elif battery > 0.0:
		b = 1
	var settled_out: Variant = null
	if not settled_payload.is_empty():
		settled_out = settled_payload
	return {
		"phase": phase,
		"mission": {
			"id": mid, "target": target, "progress": float(mission.get("progress", 0.0)),
			"extractionOpen": bool(mission.get("extractionOpen", false)),
			"countdown": float(mission.get("countdown", 0.0)),
		},
		"self": {
			"sessionId": session_id, "battery": battery, "batteryInit": battery_init, "batteryBand": b,
			"torchOn": torch_on, "carrying": carrying, "weight": weight, "inZone": _in_extraction(my_pos),
			"stance": my_stance, "equip": _self_state(),
			"healthBand": int((last_state.get("players", {}) as Dictionary).get(session_id, {}).get("healthBand", BAL.PLAYER_MAX_HEALTH_BAND)),
		},
		"profile": profile.duplicate(true),
		"shop": {"open": shop_open, "msg": shop_msg},
		"teammates": tm,
		"threat": {"age": elapsed - threat_flash_t, "dir": threat_flash_dir} if threat_count > 0 else null,
		"captions": caps,
		"help": help_open,
		"muted": game_audio != null and bool(game_audio.muted),
		"settled": settled_out,
		"menu": menu_open,
	}


# =========================================================================
# 30Hz 输入
# =========================================================================

func _physics_process(delta: float) -> void:
	if not connected or not hello_sent or session_id == "" or not static_ready:
		return
	const TICK_DT_C: float = 1.0 / float(Protocol.TICK_RATE)
	if torch_on:
		battery = maxf(0.0, battery - BAL.FLASHLIGHT_DRAIN_PER_S * delta)
		if battery <= 0.0:
			torch_on = false
	# S3-1：输入与预测统一按服务端 30Hz 节拍产出（原 60Hz 每帧发送会与 30Hz 步长失配）。
	_pred_accum += delta
	if _pred_accum < TICK_DT_C:
		return
	_pred_accum -= TICK_DT_C
	if _pred_accum > TICK_DT_C:
		_pred_accum = 0.0
	var mv: Vector2 = _read_move()
	var aim: Vector2 = _read_aim()
	var stance: int = _read_stance()
	if stance != my_stance:
		my_stance = stance
		print("[CLIENT] STANCE stance=", my_stance, " tick=", server_tick)
	input_seq += 1
	var flags: int = 0
	if torch_on:
		flags |= BAL.INPUT_FLAG_TORCH
	if my_stance == BAL.STANCE_CROUCH:
		flags |= BAL.INPUT_FLAG_CROUCH
	elif my_stance == BAL.STANCE_SPRINT:
		flags |= BAL.INPUT_FLAG_SPRINT
	var msg: Dictionary = Protocol.make_input(
		input_seq, maxi(server_tick, 0), mv.x, mv.y, aim.x, aim.y, flags
	)
	_send_json(msg)
	if pred != null and phase == "active":
		pred.apply_input(msg)
		my_pos = pred.render_position()
	# 撤离区 + 窗口开启 → 周期 0.5s（≤2Hz）请求 extract（服务端权威校验登载协议）
	if bool(mission.get("extractionOpen", false)) and _in_extraction(my_pos) and elapsed - last_extract_at >= 0.5:
		last_extract_at = elapsed
		_send_intent("extract", {})


func _read_move() -> Vector2:
	if auto_walk:
		var a: float = elapsed * 0.8
		return Vector2(cos(a), sin(a * 1.7))
	var m: Vector2 = Vector2.ZERO
	if Input.is_physical_key_pressed(KEY_A) or Input.is_physical_key_pressed(KEY_LEFT):
		m.x -= 1.0
	if Input.is_physical_key_pressed(KEY_D) or Input.is_physical_key_pressed(KEY_RIGHT):
		m.x += 1.0
	if Input.is_physical_key_pressed(KEY_W) or Input.is_physical_key_pressed(KEY_UP):
		m.y -= 1.0
	if Input.is_physical_key_pressed(KEY_S) or Input.is_physical_key_pressed(KEY_DOWN):
		m.y += 1.0
	if m.length() > 1.0:
		m = m.normalized()
	return m


func _read_stance() -> int:
	# S12（ADR-022）：按住左 Ctrl 潜行（慢而静），按住 Shift 奔跑（快而吵）；潜行优先，自动行走不切姿态。
	if auto_walk:
		return BAL.STANCE_WALK
	if Input.is_physical_key_pressed(KEY_CTRL) or Input.is_key_pressed(KEY_CTRL):
		return BAL.STANCE_CROUCH
	if Input.is_physical_key_pressed(KEY_SHIFT) or Input.is_key_pressed(KEY_SHIFT):
		return BAL.STANCE_SPRINT
	return BAL.STANCE_WALK


func _self_state() -> Dictionary:
	var sv: Variant = last_state.get("self", {})
	return sv if sv is Dictionary else {}


func _read_aim() -> Vector2:
	if aim_lock != Vector2.ZERO:
		last_aim = aim_lock
		return last_aim
	if auto_walk:
		return Vector2(cos(elapsed * 1.9), sin(elapsed * 1.9))
	var vs: Vector2 = get_viewport_rect().size
	var ms: Vector2 = get_viewport().get_mouse_position()
	var world: Vector2 = cam_pos + (ms - vs * 0.5)
	var d: Vector2 = world - my_pos
	if d.length() > 1.0:
		last_aim = d.normalized()
	return last_aim


func _in_extraction(p: Vector2) -> bool:
	var ex: Dictionary = room_static.get("extraction", {})
	if ex.is_empty():
		return false
	var x: float = float(ex.get("x", 0.0))
	var y: float = float(ex.get("y", 0.0))
	return p.x >= x and p.x <= x + float(ex.get("w", 0.0)) and p.y >= y and p.y <= y + float(ex.get("h", 0.0))


func _item_kind(iid: String) -> String:
	for k in BAL.ITEM_MASS.keys():
		var ks: String = str(k)
		if iid == "item_" + ks or iid.begins_with("item_" + ks + "_"):
			return ks
	return ""


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		var mb: InputEventMouseButton = event
		if not mb.pressed:
			return
		if not settled_payload.is_empty() or session_id == "" or not static_ready:
			return
		if menu_open or help_open or shop_open:
			return
		if mb.button_index == MOUSE_BUTTON_LEFT:
			_action_attack("melee")
		elif mb.button_index == MOUSE_BUTTON_RIGHT:
			_action_attack("ranged")
		return
	if not (event is InputEventKey):
		return
	var ke: InputEventKey = event
	if not ke.pressed or ke.echo:
		return
	var key: int = ke.keycode
	# S11-2：M 静音开关（任何阶段含结算页都可切；不与其他键冲突）
	if key == KEY_M:
		if game_audio != null:
			game_audio.toggle_mute()
		return
	if not settled_payload.is_empty():
		if key == KEY_ENTER or key == KEY_KP_ENTER or key == KEY_ESCAPE:
			_quit(0)
		return
	if session_id == "" or not static_ready:
		return
	# S5-2：退出确认浮层打开时只响应 Enter（确认退出，不结算）/ Esc（返回继续），屏蔽其余按键。
	if menu_open:
		if key == KEY_ENTER or key == KEY_KP_ENTER:
			print("[CLIENT] EXIT_CONFIRM phase=", phase, " tick=", server_tick, " carrying=", carrying.size())
			menu_open = false
			_quit(0)
		elif key == KEY_ESCAPE:
			menu_open = false
			print("[CLIENT] EXIT_MENU open=false phase=", phase, " tick=", server_tick)
		return
	# S9-1（ADR-017）：H / F1 开关帮助浮层；帮助开着时 Esc 先关帮助（不弹退出确认）。
	if key == KEY_H or key == KEY_F1:
		help_open = not help_open
		print("[CLIENT] HELP open=", help_open, " phase=", phase)
		return
	if help_open and key == KEY_ESCAPE:
		help_open = false
		print("[CLIENT] HELP open=false phase=", phase, " via=esc")
		return
	# S12（ADR-022）：B 开关补给商店；商店开着时数字键 1–9 购买 / Esc 或 B 关闭，屏蔽其余按键。
	if key == KEY_B and not menu_open:
		shop_open = not shop_open
		if shop_open:
			help_open = false
			shop_msg = ""
		print("[CLIENT] SHOP open=", shop_open, " phase=", phase)
		return
	if shop_open:
		if key == KEY_ESCAPE:
			shop_open = false
			print("[CLIENT] SHOP open=false phase=", phase, " via=esc")
			return
		if key >= KEY_1 and key <= KEY_9:
			_action_buy_index(key - KEY_1)
		elif key == KEY_0:
			_action_buy_index(9)
		return
	if key == KEY_ESCAPE:
		menu_open = true
		help_open = false
		shop_open = false
		print("[CLIENT] EXIT_MENU open=true phase=", phase, " tick=", server_tick)
		return
	if key == KEY_F:
		if battery > 0.0:
			torch_on = not torch_on
			print("[CLIENT] TORCH on=", torch_on)
			game_audio.play("torch")
	elif key == KEY_E:
		_action_recover()
	elif key == KEY_Q:
		if carrying.size() > 0:
			_send_intent("drop", {"itemId": str(carrying[carrying.size() - 1])})
	elif key == KEY_T:
		_send_intent("speak", {})
	elif key >= KEY_1 and key <= KEY_6:
		var gi: int = clampi(key - KEY_1, 0, Protocol.GESTURE_IDS.size() - 1)
		_send_intent("gesture", {"gesture": str(Protocol.GESTURE_IDS[gi])})
	elif key == KEY_J:
		_action_attack("melee")
	elif key == KEY_K:
		_action_attack("ranged")
	elif key == KEY_G:
		_action_attack("throwable")
	elif key == KEY_R:
		_send_intent("heal", {})


func _action_attack(weapon: String) -> void:
	# S12（ADR-022）：左键/J 近战、右键/K 远程、G 投掷；本地先看自状态余量避免空发，最终以服务端校验为准。
	var sv: Dictionary = _self_state()
	if weapon == "ranged" and int(sv.get("ammo", 0)) <= 0:
		print("[CLIENT] ATTACK weapon=ranged empty=ammo")
		return
	if weapon == "throwable" and int(sv.get("throws", 0)) <= 0:
		print("[CLIENT] ATTACK weapon=throwable empty=throws")
		return
	_send_intent("attack", {"weapon": weapon})


func _action_buy_index(idx: int) -> void:
	var order: Array = Equipment.ORDER
	if idx < 0 or idx >= order.size():
		return
	var gid: String = str(order[idx])
	shop_msg = "请求购买：" + Equipment.gear_name(gid)
	print("[CLIENT] SHOP BUY_INDEX idx=", idx + 1, " gear=", gid)
	_send_intent("buy", {"itemId": gid})


func _action_recover() -> void:
	var best_id: String = ""
	var best_d: float = INF
	var imap: Dictionary = last_state.get("items", {})
	for iid_v in imap.keys():
		var iid: String = str(iid_v)
		var it: Dictionary = imap[iid]
		if int(it.get("band", 0)) < 1:
			continue
		var d: float = my_pos.distance_to(Vector2(float(it.get("x", 0.0)), float(it.get("y", 0.0))))
		if d < best_d:
			best_d = d
			best_id = iid
	if best_id == "":
		print("[CLIENT] RECOVER none_in_view")
		return
	_send_intent("recover", {"itemId": best_id})


# =========================================================================
# 截图
# =========================================================================

func _capture_shot() -> void:
	await RenderingServer.frame_post_draw
	var vp_tex: ViewportTexture = get_viewport().get_texture()
	if vp_tex == null:
		print("[CLIENT] SHOT_ERROR no viewport texture")
		return
	var img: Image = vp_tex.get_image()
	if img == null:
		print("[CLIENT] SHOT_ERROR null image")
		return
	var w: int = img.get_width()
	var h: int = img.get_height()
	var sum_l: float = 0.0
	var nonblack: int = 0
	var samples: int = 0
	var step_px: int = 6
	for y in range(0, h, step_px):
		for x in range(0, w, step_px):
			var c: Color = img.get_pixel(x, y)
			var l: float = 0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b
			sum_l += l
			samples += 1
			if l > 0.02:
				nonblack += 1
	var mean: float = sum_l / maxf(1.0, float(samples))
	var ratio: float = float(nonblack) / maxf(1.0, float(samples))
	var rc: int = img.save_png(shot_path)
	var bytes: int = 0
	var f := FileAccess.open(shot_path, FileAccess.READ)
	if f != null:
		bytes = int(f.get_length())
		f.close()
	print("[CLIENT] SHOT path=", shot_path, " rc=", rc, " size=%dx%d" % [w, h],
		" mean=%.4f" % mean, " nonblack=%.4f" % ratio, " bytes=", bytes,
		" phase=", phase, " tick=", server_tick, " torch=", torch_on)
