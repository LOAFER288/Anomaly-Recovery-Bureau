# combat_shop_probe.gd
# 职责（Sprint12，ADR-022）：真实 game_client.tscn（headless）+ 真服务端 战斗/商店端到端探针。
#   启动参数（经 -- 传给脚本与客户端）：--host=127.0.0.1 --port=<p> --nickname=试玩员 --aim-dir=-1,0 --quit-after=32
#   前置：sqlite 已为昵称「试玩员」预置钱包 200 货币（shell 用 settle.py 预置）；服务端 --seed=7 --enemy-at=148,144。
#   流程：
#     A 入局：欢迎携带 profile（货币 200、新兵装 5 件）；state.self 初始装备（布甲 2 / 铁管 / 钉枪 6 发 / 燃烧瓶 2 / 绷带 1）；
#     A2 姿态：按住 Ctrl（注入按下）→ state 自身 stance=1（潜行）；松开后按住 Shift → stance=2（奔跑）；松开恢复 0；
#     B 按 B 开商店 → 按 4 购买消防斧（90 货币）→ 收到 profile 货币 110、gear 含 melee_axe、购买音效；Esc 关店；
#     C 按 J 近战命中听伥（铁管 40）→ 按 K 远程 4 发（22×4）击杀（总伤害 128 ≥ 120）→ state.enemies.e_01.dead=true；
#     D 满血按 R 请求治疗（服务端应回 invalidState；由 shell 断言日志）；等待关窗失败结算与客户端 --quit-after 自行退出。
#   打印 [COMBAT_PROBE] CHECK <name> ok=<bool> / [COMBAT_PROBE] SEND checks=<n> fails=<m>。
extends SceneTree

var elapsed: float = 0.0
var step_t: float = 0.0
var step: int = 0
var checks: int = 0
var fails: int = 0
var client: Node = null
var shots_sent: int = 0


func _initialize() -> void:
	var scene: PackedScene = load("res://game/client/game_client.tscn")
	client = scene.instantiate()
	root.add_child(client)
	print("[COMBAT_PROBE] START client=", client != null)


func _check(name: String, ok: bool, detail: String = "") -> void:
	checks += 1
	if not ok:
		fails += 1
	print("[COMBAT_PROBE] CHECK ", name, " ok=", ("true" if ok else "false"), (" detail=" + detail) if detail != "" else "")


func _send_key(keycode: int) -> void:
	var ev := InputEventKey.new()
	ev.keycode = keycode
	ev.physical_keycode = keycode
	ev.pressed = true
	Input.parse_input_event(ev)


func _send_key_state(keycode: int, pressed: bool) -> void:
	var ev := InputEventKey.new()
	ev.keycode = keycode
	ev.physical_keycode = keycode
	ev.pressed = pressed
	Input.parse_input_event(ev)


func _my_stance() -> int:
	var ls: Dictionary = client.get("last_state")
	var me: Dictionary = (ls.get("players", {}) as Dictionary).get(str(client.get("session_id")), {})
	return int(me.get("stance", -1))


func _pool_has(cue: String) -> bool:
	var audio = client.get("game_audio")
	if audio == null:
		return false
	var stream: AudioStreamWAV = audio.get_stream(cue)
	if stream == null:
		return false
	var pool: Array = audio.get("_pool")
	if pool == null:
		return false
	for p in pool:
		if (p as AudioStreamPlayer).stream == stream:
			return true
	return false


func _gear_list() -> Array:
	var prof_v: Variant = client.get("profile")
	if not (prof_v is Dictionary):
		return []
	var g: Variant = (prof_v as Dictionary).get("gear", [])
	return g if g is Array else []


func _process(delta: float) -> bool:
	elapsed += delta
	step_t += delta
	if elapsed > 48.0:
		print("[COMBAT_PROBE] FAIL WALL_TIMEOUT step=", step, " elapsed=%.1f" % elapsed)
		quit(1)
		return true
	if client == null or not is_instance_valid(client):
		print("[COMBAT_PROBE] FAIL client_freed_before_done step=", step)
		quit(1)
		return true
	match step:
		0:
			if str(client.get("session_id")) != "" and bool(client.get("static_ready")) and int(client.get("state_count")) > 0:
				var prof: Dictionary = client.get("profile")
				var last_state: Dictionary = client.get("last_state")
				var sv: Dictionary = last_state.get("self", {})
				var gear: Array = _gear_list()
				_check("welcome_currency_200", int(prof.get("currency", -1)) == 200, str(prof.get("currency")))
				var starter_ok: bool = gear.size() == 5
				for g in ["armor_padded", "melee_pipe", "ranged_nailgun", "throwable_bottle", "medkit_small"]:
					if not gear.has(g):
						starter_ok = false
				_check("starter_gear_5", starter_ok, str(gear))
				var equip_ok: bool = int(sv.get("ammo", -1)) == 6 and int(sv.get("ammoMax", -1)) == 6 \
					and int(sv.get("throws", -1)) == 2 and int(sv.get("throwsMax", -1)) == 2 \
					and int(sv.get("meds", -1)) == 1 and int(sv.get("medsMax", -1)) == 1 \
					and int(sv.get("armor", -1)) == 2 and int(sv.get("armorMax", -1)) == 2 \
					and str(sv.get("melee", "")) == "melee_pipe" and str(sv.get("ranged", "")) == "ranged_nailgun" \
					and str(sv.get("throwable", "")) == "throwable_bottle" and str(sv.get("medkit", "")) == "medkit_small"
				_check("self_equip_starter", equip_ok, str(sv))
				var me: Dictionary = (last_state.get("players", {}) as Dictionary).get(str(client.get("session_id")), {})
				_check("player_stance_armor_fields", int(me.get("stance", -1)) == 0 and int(me.get("armorBand", -1)) == 2,
					"stance=%s armorBand=%s" % [str(me.get("stance")), str(me.get("armorBand"))])
				step = 1
				step_t = 0.0
		1:
			if str(client.get("phase")) == "active" and step_t >= 0.25:
				_send_key_state(KEY_CTRL, true)
				step = 11
				step_t = 0.0
		11:
			if step_t >= 0.35:
				_check("stance_crouch", _my_stance() == 1, str(_my_stance()))
				_send_key_state(KEY_CTRL, false)
				_send_key_state(KEY_SHIFT, true)
				step = 12
				step_t = 0.0
		12:
			if step_t >= 0.35:
				_check("stance_sprint", _my_stance() == 2, str(_my_stance()))
				_send_key_state(KEY_SHIFT, false)
				step = 13
				step_t = 0.0
		13:
			if step_t >= 0.30:
				_check("stance_walk_after_release", _my_stance() == 0, str(_my_stance()))
				_send_key(KEY_B)
				step = 2
				step_t = 0.0
		2:
			if step_t >= 0.30:
				_check("shop_opened", bool(client.get("shop_open")) == true)
				_send_key(KEY_4)
				step = 3
				step_t = 0.0
		3:
			if _gear_list().has("melee_axe") or step_t >= 4.0:
				var prof3: Dictionary = client.get("profile")
				_check("bought_axe", _gear_list().has("melee_axe"), str(_gear_list()))
				_check("currency_after_buy_110", int(prof3.get("currency", -1)) == 110, str(prof3.get("currency")))
				_check("gear_count_6", _gear_list().size() == 6, str(_gear_list().size()))
				step = 4
				step_t = 0.0
		4:
			if step_t >= 0.35:
				_check("shop_msg_success", "购买成功" in str(client.get("shop_msg")), str(client.get("shop_msg")))
				_check("buy_cue_played", _pool_has("buy"))
				_send_key(KEY_ESCAPE)
				step = 5
				step_t = 0.0
		5:
			if step_t >= 0.30:
				_check("shop_closed", bool(client.get("shop_open")) == false)
				_send_key(KEY_J)
				step = 6
				step_t = 0.0
		6:
			if step_t >= 0.70:
				_check("swing_cue_played", _pool_has("swing"))
				_send_key(KEY_K)
				shots_sent = 1
				step = 7
				step_t = 0.0
		7:
			# 远程 4 发，每发间隔 0.5s（冷却 0.35s；发送后重置计时避免同帧连发被服务端 rateLimited）
			if shots_sent < 4:
				if step_t >= 0.5:
					_send_key(KEY_K)
					shots_sent += 1
					step_t = 0.0
			elif step_t >= 0.9:
				var last_state2: Dictionary = client.get("last_state")
				var en: Dictionary = (last_state2.get("enemies", {}) as Dictionary).get("e_01", {})
				var sv2: Dictionary = last_state2.get("self", {})
				_check("enemy_dead", bool(en.get("dead", false)) == true, str(en))
				_check("ammo_2_after_4_shots", int(sv2.get("ammo", -1)) == 2, str(sv2.get("ammo")))
				_check("shot_cue_played", _pool_has("shot"))
				_send_key(KEY_R)
				step = 8
				step_t = 0.0
		8:
			if step_t >= 0.5:
				step = 9
				step_t = 0.0
		9:
			var settled: Variant = client.get("settled_payload")
			if settled is Dictionary and not (settled as Dictionary).is_empty():
				_check("settled_failed_no_wallet", not (settled as Dictionary).has("wallet"),
					str((settled as Dictionary).keys()))
				print("[COMBAT_PROBE] SEND checks=", checks, " fails=", fails)
				step = 10
				step_t = 0.0
		10:
			pass
	return false
