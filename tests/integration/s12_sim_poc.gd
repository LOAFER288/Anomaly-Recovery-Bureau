# s12_sim_poc.gd
# 职责（Sprint12，ADR-022）：共享模拟层纯 headless 集成测试（PASS → exit 0 / FAIL → exit 1）。
# 覆盖：
#   1) 姿态：潜行/奔跑移速倍率（0.55× / 1.5×）；脚步噪声强度与间隔（潜行 0.10 < 听觉下限 0.15 完全无声、
#      行走 0.25、奔跑 0.55 更频繁）；听伥视觉对潜行者探测距离 ×0.6；听伥听觉对 0.10 不响应、对 0.55 响应；
#   2) 装备：Equipment.best_loadout 按槽取最高阶；apply_loadout 写 self/armorBand；护甲吸收 2 次受击后才掉血；
#   3) 战斗：近战冷却/弧内命中/3 击击杀（铁管 40×3=120）；远程 6 发击杀（钉枪 22×6≥120）且弹药耗尽后拒绝；
#      投掷落点/范围伤害（燃烧瓶 80×2 击杀）且次数耗尽后拒绝；医疗回 1 档血/次数耗尽拒绝/满血拒绝；
#   4) 听伥可被击杀：dead=true 后不再感知/攻击（state=dead，payload dead=true，alertBand=0）；击杀事件入 timeline。
# 运行：godot --headless --path . -s res://tests/integration/s12_sim_poc.gd
extends SceneTree

const Sim = preload("res://game/shared/raid_sim.gd")
const EnemyAI = preload("res://game/shared/enemy_ai.gd")
const Equipment = preload("res://game/shared/equipment.gd")
const MapGen = preload("res://game/shared/mapgen.gd")
const Rng = preload("res://game/shared/rng.gd")
const BAL = preload("res://game/shared/balance.gd")

const SEED: int = 7
const DT: float = 1.0 / 30.0
const CENTER := Vector2(256.0, 192.0)

var _passed: int = 0
var _failed: int = 0


func _expect(ok: bool, label: String) -> void:
	if ok:
		_passed += 1
		print("[S12SIM] PASS ", label)
	else:
		_failed += 1
		print("[S12SIM] FAIL ", label)


func _initialize() -> void:
	print("[S12SIM] START seed=", SEED)
	_test_stance_speed()
	_test_stance_noise()
	_test_enemy_perception()
	_test_loadout()
	_test_armor()
	_test_melee()
	_test_ranged()
	_test_throwable()
	_test_heal()
	print("[S12SIM] SUMMARY pass=", _passed, " fail=", _failed)
	print("[S12SIM] RESULT ", "PASS" if _failed == 0 else "FAIL")
	quit(0 if _failed == 0 else 1)


func _make_sim(enemy_count: int = 0):
	var sim = Sim.new(SEED, {"enemy_count": enemy_count})
	sim.add_player("s_01")
	return sim


func _activate(sim) -> void:
	sim.raid_time = BAL.PREPARE_S - 0.001
	sim.step(0, {}, DT)


func _place_player(sim, sid: String, pos: Vector2) -> void:
	var p: Dictionary = sim.world["players"][sid]
	p["x"] = pos.x
	p["y"] = pos.y
	p["angle"] = 0.0
	sim.world["players"][sid] = p
	sim.prev_positions[sid] = pos


func _place_enemy(sim, pos: Vector2) -> void:
	var a = sim.enemies[0]
	a.x = pos.x
	a.y = pos.y
	a.home_x = pos.x
	a.home_y = pos.y
	a.anchor_x = pos.x
	a.anchor_y = pos.y
	a.goal_x = pos.x
	a.goal_y = pos.y
	a.state = "patrol"
	a.chase_target = ""
	a.patrol_timer = BAL.ENEMY_PATROL_ROOM_INTERVAL_S
	a.state_timer = 0.0
	sim.enemy_prev_positions[a.id] = pos
	sim.enemy_step_timer[a.id] = 0.0
	sim.world["enemies"][a.id] = {"id": a.id, "x": pos.x, "y": pos.y, "alertBand": 0, "dead": false}


# =========================================================================
# 1) 姿态：移速 / 噪声 / 听伥感知
# =========================================================================

func _move_distance(flags: int, ticks: int = 20) -> float:
	var sim = _make_sim(0)
	var start := Vector2(float(sim.world["players"]["s_01"]["x"]), float(sim.world["players"]["s_01"]["y"]))
	for i in ticks:
		sim.step(i + 1, {"s_01": {"t": "input", "seq": i + 1, "tick": i, "moveX": -1.0, "moveY": 0.0, "aimX": -1.0, "aimY": 0.0, "flags": flags}}, DT)
	return start.distance_to(Vector2(float(sim.world["players"]["s_01"]["x"]), float(sim.world["players"]["s_01"]["y"])))


func _test_stance_speed() -> void:
	var d_walk: float = _move_distance(0)
	var d_crouch: float = _move_distance(BAL.INPUT_FLAG_CROUCH)
	var d_sprint: float = _move_distance(BAL.INPUT_FLAG_SPRINT)
	var d_both: float = _move_distance(BAL.INPUT_FLAG_CROUCH | BAL.INPUT_FLAG_SPRINT)
	_expect(d_walk > 70.0 and d_walk < 90.0, "行走 20 tick（2/3s）位移≈80u（实测 %.2f）" % d_walk)
	_expect(absf(d_crouch / maxf(d_walk, 0.001) - BAL.STANCE_CROUCH_SPEED_MULT) < 0.03,
		"潜行移速 ×0.55（实测比值 %.3f）" % (d_crouch / maxf(d_walk, 0.001)))
	_expect(absf(d_sprint / maxf(d_walk, 0.001) - BAL.STANCE_SPRINT_SPEED_MULT) < 0.03,
		"奔跑移速 ×1.50（实测比值 %.3f）" % (d_sprint / maxf(d_walk, 0.001)))
	_expect(absf(d_both - d_crouch) < 0.01, "同时按潜行+奔跑：潜行优先（%.2f vs %.2f）" % [d_both, d_crouch])


func _collect_step_noise(flags: int, ticks: int = 93) -> Dictionary:
	var sim = _make_sim(0)
	_activate(sim)
	var count: int = 0
	var intensities: Dictionary = {}
	var t: int = 1
	for i in ticks:
		var mx: float = 1.0 if ((i / 10) % 2 == 0) else -1.0
		sim.step(t, {"s_01": {"t": "input", "seq": t, "tick": t, "moveX": mx, "moveY": 0.0, "aimX": 1.0, "aimY": 0.0, "flags": flags}}, DT)
		for ev in sim.payload_for("s_01").get("noises", []):
			if str(ev.get("kind", "")) == "step":
				count += 1
				intensities[snappedf(float(ev.get("intensity", 0.0)), 0.001)] = true
		t += 1
	var vals: Array = intensities.keys()
	vals.sort()
	var only: float = float(vals[0]) if vals.size() == 1 else -1.0
	return {"count": count, "intensity": only, "kinds": vals.size()}


func _test_stance_noise() -> void:
	var w: Dictionary = _collect_step_noise(0)
	var c: Dictionary = _collect_step_noise(BAL.INPUT_FLAG_CROUCH)
	var s: Dictionary = _collect_step_noise(BAL.INPUT_FLAG_SPRINT)
	_expect(int(w["count"]) == 6 and absf(float(w["intensity"]) - BAL.STEP_NOISE_INTENSITY) < 0.002,
		"行走脚步 3.1s=6 次，强度 0.25（实测 count=%d I=%.3f）" % [int(w["count"]), float(w["intensity"])])
	_expect(int(c["count"]) == 4 and absf(float(c["intensity"]) - BAL.STANCE_CROUCH_STEP_INTENSITY) < 0.002,
		"潜行脚步 3.1s=4 次，强度 0.10（实测 count=%d I=%.3f）" % [int(c["count"]), float(c["intensity"])])
	_expect(int(s["count"]) == 9 and absf(float(s["intensity"]) - BAL.STANCE_SPRINT_STEP_INTENSITY) < 0.002,
		"奔跑脚步 3.1s=9 次，强度 0.55（实测 count=%d I=%.3f）" % [int(s["count"]), float(s["intensity"])])
	_expect(float(c["intensity"]) < BAL.ENEMY_HEAR_MIN_INTENSITY and float(s["intensity"]) > float(w["intensity"]),
		"潜行强度低于听觉下限 0.15；奔跑 > 行走 > 潜行")


func _ai_ctx(sim, players: Dictionary, noises: Array, stats: Dictionary) -> Dictionary:
	return {
		"players": players, "colliders": sim.world.get("colliders", []), "lights": [],
		"noises": noises, "walls": [], "map": sim.map, "rng": Rng.new(SEED),
		"awake": true, "lit_rooms": {}, "player_stats": stats,
	}


func _test_enemy_perception() -> void:
	# 视觉：开手电的玩家在 230u（<288、>288×0.6=172.8）→ 行走被发现（chase），潜行不被发现（patrol）
	var base = {"healthBand": 2, "flashlightOn": true, "x": 730.0, "y": 500.0}
	var walk_p: Dictionary = base.duplicate()
	walk_p["stance"] = BAL.STANCE_WALK
	var crouch_p: Dictionary = base.duplicate()
	crouch_p["stance"] = BAL.STANCE_CROUCH
	var sim0 = _make_sim(0)
	var a_walk = EnemyAI.new("e_01", 500.0, 500.0)
	a_walk.step(1, DT, _ai_ctx(sim0, {"s_01": walk_p}, [], {"s_01": {"light_on": true, "f": 0.0}}))
	var a_crouch = EnemyAI.new("e_01", 500.0, 500.0)
	a_crouch.step(1, DT, _ai_ctx(sim0, {"s_01": crouch_p}, [], {"s_01": {"light_on": true, "f": 0.0}}))
	_expect(a_walk.state == "chase", "听伥视觉：230u 开手电行走玩家被看见 → chase（state=%s）" % a_walk.state)
	_expect(a_crouch.state == "patrol", "听伥视觉：230u 开手电潜行玩家超出 0.6× 视距（172.8u）不被看见 → patrol（state=%s）" % a_crouch.state)
	# 听觉：150u 处噪声 0.10（潜行脚步）不触发；0.55（奔跑脚步）触发 investigate
	var noise_low: Dictionary = {"origin": "s_01", "intensity": 0.10, "x": 650.0, "y": 500.0, "kind": "step", "id": 1}
	var noise_high: Dictionary = {"origin": "s_01", "intensity": 0.55, "x": 650.0, "y": 500.0, "kind": "step", "id": 2}
	var p_still: Dictionary = {"s_01": {"healthBand": 2, "flashlightOn": false, "x": 950.0, "y": 500.0, "stance": 0}}
	var stats_dark: Dictionary = {"s_01": {"light_on": false, "f": 0.0}}
	var a_hear_low = EnemyAI.new("e_01", 500.0, 500.0)
	a_hear_low.step(1, DT, _ai_ctx(sim0, p_still, [noise_low], stats_dark))
	var a_hear_high = EnemyAI.new("e_01", 500.0, 500.0)
	a_hear_high.step(1, DT, _ai_ctx(sim0, p_still, [noise_high], stats_dark))
	_expect(a_hear_low.state == "patrol" and a_hear_low.heard_count == 0,
		"听伥听觉：150u 处强度 0.10（潜行脚步）低于 0.15 不响应（state=%s heard=%d）" % [a_hear_low.state, a_hear_low.heard_count])
	_expect(a_hear_high.state == "investigate" and a_hear_high.heard_count >= 1,
		"听伥听觉：150u 处强度 0.55（奔跑脚步）在半径≈201u 内 → investigate（state=%s heard=%d）" % [a_hear_high.state, a_hear_high.heard_count])
	# 听觉边界：奔跑 0.55 在 230u 处（>201u）听不到 → patrol
	var noise_far: Dictionary = {"origin": "s_01", "intensity": 0.55, "x": 730.0, "y": 500.0, "kind": "step", "id": 3}
	var a_hear_far = EnemyAI.new("e_01", 500.0, 500.0)
	a_hear_far.step(1, DT, _ai_ctx(sim0, p_still, [noise_far], stats_dark))
	_expect(a_hear_far.state == "patrol", "听伥听觉：230u 处奔跑脚步超出听觉半径≈201u → 不响应（state=%s）" % a_hear_far.state)


# =========================================================================
# 2) 装备与护甲
# =========================================================================

func _test_loadout() -> void:
	var lo_all: Dictionary = Equipment.best_loadout(Equipment.STARTER_GEAR + [
		"armor_heavy", "melee_axe", "ranged_shotgun", "throwable_canister", "medkit_large",
	])
	_expect(str(lo_all["armor"]) == "armor_heavy" and str(lo_all["melee"]) == "melee_axe"
		and str(lo_all["ranged"]) == "ranged_shotgun" and str(lo_all["throwable"]) == "throwable_canister"
		and str(lo_all["medkit"]) == "medkit_large",
		"best_loadout 按槽选最高阶（%s）" % str(lo_all))
	var lo_starter: Dictionary = Equipment.best_loadout(Equipment.STARTER_GEAR)
	_expect(str(lo_starter["armor"]) == "armor_padded" and str(lo_starter["melee"]) == "melee_pipe"
		and str(lo_starter["ranged"]) == "ranged_nailgun" and str(lo_starter["throwable"]) == "throwable_bottle"
		and str(lo_starter["medkit"]) == "medkit_small",
		"新手装五槽齐全（%s）" % str(lo_starter))
	var sim = _make_sim(0)
	var ok: bool = sim.apply_loadout("s_01", lo_all)
	var sv: Dictionary = sim.payload_for("s_01").get("self", {})
	var p: Dictionary = sim.world["players"]["s_01"]
	_expect(ok and int(sv.get("armor", 0)) == 4 and int(sv.get("armorMax", 0)) == 4
		and int(sv.get("ammo", 0)) == 4 and int(sv.get("ammoMax", 0)) == 4
		and int(sv.get("throws", 0)) == 3 and int(sv.get("meds", 0)) == 2
		and str(sv.get("melee", "")) == "melee_axe" and int(p.get("armorBand", 0)) == 2,
		"apply_loadout：重甲 4 / 霰弹 4 发 / 雷管罐 3 个 / 急救包 2 次 / 斧；armorBand=2")
	var sim2 = _make_sim(0)
	var sv0: Dictionary = sim2.payload_for("s_01").get("self", {})
	var p0: Dictionary = sim2.world["players"]["s_01"]
	_expect(int(sv0.get("ammoMax", -1)) == 0 and int(sv0.get("armorMax", -1)) == 0
		and str(sv0.get("melee", "x")) == "" and int(p0.get("stance", -1)) == 0 and int(p0.get("armorBand", -1)) == 0,
		"未 apply_loadout 的模拟玩家默认空装备（旧单测不受影响）")


func _test_armor() -> void:
	var sim = _make_sim(1)
	_activate(sim)
	sim.apply_loadout("s_01", Equipment.best_loadout(Equipment.STARTER_GEAR))
	var agent = sim.enemies[0]
	sim._apply_enemy_hit(agent, "s_01")
	sim._apply_enemy_hit(agent, "s_01")
	var p1: Dictionary = sim.world["players"]["s_01"]
	var sv1: Dictionary = sim.payload_for("s_01")["self"]
	_expect(int(p1["healthBand"]) == 2 and int(sv1["armor"]) == 0 and int(p1["armorBand"]) == 0,
		"新兵布甲吸收前 2 次受击：血档仍 2、护甲 0、armorBand 0（hp=%d armor=%d）" % [int(p1["healthBand"]), int(sv1["armor"])])
	var armor_hits: int = 0
	for ev in sim.timeline_log:
		if str(ev.get("event", "")) == "armor_hit":
			armor_hits += 1
	_expect(armor_hits == 2 and sim.threat_events.size() == 2,
		"护甲吸收仍产生 threat 事件与 timeline armor_hit（armor_hit=%d threat=%d）" % [armor_hits, sim.threat_events.size()])
	sim._apply_enemy_hit(agent, "s_01")
	_expect(int(sim.world["players"]["s_01"]["healthBand"]) == 1, "第 3 次受击（护甲耗尽）才掉血档 2→1")
	sim._apply_enemy_hit(agent, "s_01")
	_expect(int(sim.world["players"]["s_01"]["healthBand"]) == 0, "第 4 次受击 1→0 倒地（倒地后不再受击）")


# =========================================================================
# 3) 近战 / 远程 / 投掷 / 医疗
# =========================================================================

func _test_melee() -> void:
	var sim = _make_sim(1)
	_activate(sim)
	sim.apply_loadout("s_01", Equipment.best_loadout(Equipment.STARTER_GEAR))
	_place_player(sim, "s_01", CENTER)
	_place_enemy(sim, CENTER + Vector2(50.0, 0.0))
	var agent = sim.enemies[0]
	var r1: Dictionary = sim.melee_attack("s_01")
	var cd_res: Dictionary = sim.melee_attack("s_01")
	_expect(bool(r1["ok"]) and bool(r1["hit"]) and not bool(r1["killed"]) and agent.hp == 80,
		"近战命中：铁管 40 伤害 120→80（hp=%d）" % agent.hp)
	_expect(not bool(cd_res["ok"]) and str(cd_res["reason"]) == "cooldown", "近战冷却中（0.55s）再次攻击被拒 → cooldown")
	_expect(absf(float(sim.payload_for("s_01")["self"]["meleeCd"]) - 0.55) < 0.011, "self.meleeCd 反映剩余冷却 0.55")
	sim.player_equip["s_01"]["melee_cd"] = 0.0
	var r2: Dictionary = sim.melee_attack("s_01")
	_expect(bool(r2["ok"]) and bool(r2["hit"]) and not bool(r2["killed"]) and agent.hp == 40, "第 2 击 80→40")
	sim.player_equip["s_01"]["melee_cd"] = 0.0
	var r3: Dictionary = sim.melee_attack("s_01")
	_expect(bool(r3["ok"]) and bool(r3["hit"]) and bool(r3["killed"]) and agent.dead and agent.state == "dead" and agent.hp == 0,
		"第 3 击 40→0 击杀：agent.dead=true/state=dead（killed=%s）" % str(r3["killed"]))
	var pay: Dictionary = sim.payload_for("s_01")
	var ev: Dictionary = pay["enemies"].get("e_01", {})
	_expect(bool(ev.get("dead", false)) and int(ev.get("alertBand", -1)) == 0,
		"击杀后 payload enemy 含 dead=true 且 alertBand=0")
	# 尸体不再被 AI 推进：step 一次后状态仍 dead、位置不变
	var pos_before := Vector2(agent.x, agent.y)
	sim.step(2, {}, DT)
	_expect(agent.dead and agent.state == "dead" and Vector2(agent.x, agent.y) == pos_before,
		"dead 听伥不再移动/感知（AI step 提前返回）")
	# 已死目标不可再命中
	sim.player_equip["s_01"]["melee_cd"] = 0.0
	var r4: Dictionary = sim.melee_attack("s_01")
	_expect(bool(r4["ok"]) and not bool(r4["hit"]), "对已死亡的听伥近战不再命中（空挥仍消耗冷却）")
	# 弧外不命中：把尸体位置移到玩家背后/远处再来一次（用新 sim 避免尸体）
	var sim2 = _make_sim(1)
	_activate(sim2)
	sim2.apply_loadout("s_01", Equipment.best_loadout(Equipment.STARTER_GEAR))
	_place_player(sim2, "s_01", CENTER)
	_place_enemy(sim2, CENTER + Vector2(-52.0, 0.0))  # 正后方 180°
	var r_behind: Dictionary = sim2.melee_attack("s_01")
	_expect(bool(r_behind["ok"]) and not bool(r_behind["hit"]),
		"近战扇形（±70°）外的目标（正后方）不被命中")
	# 逃跑造成噪声：近战产生 impact 噪声（0.30），下一 tick 进入公开噪声通道
	sim2.step(2, {}, DT)
	var saw_impact: bool = false
	for n in sim2.noise_events_this_tick():
		if str(n.get("kind", "")) == "impact" and float(n.get("intensity", 0.0)) > 0.25:
			saw_impact = true
	_expect(saw_impact, "近战动作产生 impact 噪声（强度≈0.30，可被听伥听到）")


func _test_ranged() -> void:
	var sim = _make_sim(1)
	_activate(sim)
	sim.apply_loadout("s_01", Equipment.best_loadout(Equipment.STARTER_GEAR))
	_place_player(sim, "s_01", CENTER)
	_place_enemy(sim, CENTER + Vector2(150.0, 0.0))
	var agent = sim.enemies[0]
	var hp_trace: Array = []
	var killed_at: int = -1
	var all_ok: bool = true
	for shot in range(6):
		sim.player_equip["s_01"]["ranged_cd"] = 0.0
		var r: Dictionary = sim.ranged_attack("s_01")
		if not bool(r["ok"]):
			all_ok = false
		hp_trace.append(agent.hp)
		if bool(r.get("killed", false)):
			killed_at = shot + 1
	var sv: Dictionary = sim.payload_for("s_01")["self"]
	_expect(all_ok and hp_trace == [98, 76, 54, 32, 10, 0] and killed_at == 6 and agent.dead,
		"钉枪 6 发命中（22×6）：hp 轨迹 %s，第 %d 发击杀" % [str(hp_trace), killed_at])
	_expect(int(sv["ammo"]) == 0 and int(sv["ammoMax"]) == 6, "远程弹药 6→0（self.ammo=0/6）")
	sim.player_equip["s_01"]["ranged_cd"] = 0.0
	var r_empty: Dictionary = sim.ranged_attack("s_01")
	_expect(not bool(r_empty["ok"]) and str(r_empty["reason"]) == "invalidState", "弹药耗尽后射击被拒 → invalidState")
	# 冷却：新 sim 开一枪后立刻再开 → cooldown
	var sim2 = _make_sim(1)
	_activate(sim2)
	sim2.apply_loadout("s_01", Equipment.best_loadout(Equipment.STARTER_GEAR))
	_place_player(sim2, "s_01", CENTER)
	_place_enemy(sim2, CENTER + Vector2(150.0, 0.0))
	var f1: Dictionary = sim2.ranged_attack("s_01")
	var f2: Dictionary = sim2.ranged_attack("s_01")
	_expect(bool(f1["ok"]) and bool(f1["hit"]) and not bool(f2["ok"]) and str(f2["reason"]) == "cooldown",
		"远程冷却中（0.35s）连射被拒 → cooldown")


func _test_throwable() -> void:
	var sim = _make_sim(1)
	_activate(sim)
	sim.apply_loadout("s_01", Equipment.best_loadout(Equipment.STARTER_GEAR))
	_place_player(sim, "s_01", CENTER)
	_place_enemy(sim, CENTER + Vector2(180.0, 0.0))
	var agent = sim.enemies[0]
	var t1: Dictionary = sim.throw_attack("s_01")
	_expect(bool(t1["ok"]) and bool(t1["hit"]) and not bool(t1["killed"]) and agent.hp == 40,
		"燃烧瓶落点 (%.0f,%.0f)，180u 处听伥在 96 半径内受 80 伤害 120→40" % [float(t1["x"]), float(t1["y"])])
	var cd_res: Dictionary = sim.throw_attack("s_01")
	_expect(not bool(cd_res["ok"]) and str(cd_res["reason"]) == "cooldown", "投掷冷却中（0.90s）被拒 → cooldown")
	sim.player_equip["s_01"]["throw_cd"] = 0.0
	var t2: Dictionary = sim.throw_attack("s_01")
	_expect(bool(t2["ok"]) and bool(t2["hit"]) and bool(t2["killed"]) and agent.dead, "第 2 个燃烧瓶 40→0 击杀")
	var sv: Dictionary = sim.payload_for("s_01")["self"]
	_expect(int(sv["throws"]) == 0 and int(sv["throwsMax"]) == 2, "投掷次数 2→0（self.throws=0/2）")
	sim.player_equip["s_01"]["throw_cd"] = 0.0
	var t3: Dictionary = sim.throw_attack("s_01")
	_expect(not bool(t3["ok"]) and str(t3["reason"]) == "invalidState", "投掷物耗尽后被拒 → invalidState")
	# 爆炸噪声：burst 强度 0.95（很吵，会引来听伥）
	sim.step(2, {}, DT)
	var saw_burst: bool = false
	for n in sim.noise_events_this_tick():
		if str(n.get("kind", "")) == "burst" and float(n.get("intensity", 0.0)) > 0.9:
			saw_burst = true
	_expect(saw_burst, "投掷爆炸产生 burst 噪声（强度 0.95）")


func _test_heal() -> void:
	var sim = _make_sim(0)
	_activate(sim)
	sim.apply_loadout("s_01", Equipment.best_loadout(Equipment.STARTER_GEAR))
	var p: Dictionary = sim.world["players"]["s_01"]
	p["healthBand"] = 1
	sim.world["players"]["s_01"] = p
	var h1: Dictionary = sim.heal("s_01")
	var p2: Dictionary = sim.world["players"]["s_01"]
	var sv: Dictionary = sim.payload_for("s_01")["self"]
	_expect(bool(h1["ok"]) and int(p2["healthBand"]) == 2 and int(sv["meds"]) == 0,
		"绷带回 1 档血 1→2、医疗次数 1→0")
	_expect(absf(float(sv["healCd"]) - 0.80) < 0.011, "医疗冷却 0.80s（self.healCd）")
	p2["healthBand"] = 1
	sim.world["players"]["s_01"] = p2
	var h_cd: Dictionary = sim.heal("s_01")
	_expect(not bool(h_cd["ok"]) and str(h_cd["reason"]) == "cooldown", "医疗冷却中再次使用 → cooldown")
	sim.player_equip["s_01"]["heal_cd"] = 0.0
	var h_empty: Dictionary = sim.heal("s_01")
	_expect(not bool(h_empty["ok"]) and str(h_empty["reason"]) == "invalidState", "医疗次数耗尽后再用 → invalidState")
	var sim2 = _make_sim(0)
	_activate(sim2)
	sim2.apply_loadout("s_01", Equipment.best_loadout(Equipment.STARTER_GEAR))
	var h_full: Dictionary = sim2.heal("s_01")
	_expect(not bool(h_full["ok"]) and str(h_full["reason"]) == "invalidState", "满血（2/2）使用医疗被拒 → invalidState")
