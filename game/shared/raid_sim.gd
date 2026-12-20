# raid_sim.gd
# 职责：Sprint2 灰盒单局共享模拟核心（RefCounted，纯逻辑，无 Node/SceneTree/Time/randi()/网络）。
#   口径：docs/gdd/graybox-mvp-spec.md（唯一执行口径）§2–§6、§9.2。
# 编排：mapgen → 世界状态 + 权威光源表 → 异常规则引擎 → 环境异常 → 敌意 AI「听伥」→ 任务/撤离/倒地救援。
#   phase 状态机：prepare(10s) → active（t=300s 开窗+首跳闸；t=540s 关窗）→ extracting(1s) → settled。
#   step 固定顺序（active）：
#     1) 输入/移动（ArbStep.step 读取 speedMult；倒地速度 0）
#     2) 手电：输入 flags bit0=期望开灯（状态式）；电量 0.4/s；4 档射程 240/192/132/0；倒地强制灭
#     3) 负重/移速修正：v = 120×(1−0.35×clamp(W_eff,0,10)/10)×(1.2 持浮石)；W_eff=W_raw×0.5（站在静置浮石 64u 内）
#     4) 噪声发射：玩家脚步 step 0.5s/0.25、撤离/喊话/受击等（见 speak / 命中结算）
#     5) 环境异常：连锁停电（12s/跳，逐房间，不恢复）与回声潮（放大/重播排程）
#     6) 异常引擎 step（修改链→记录/反应→on_tick）；以最终信号累积回声潮 N（observe_final_signals）
#     7) 听伥 AI（听觉 R=(96+192I)M、视觉/光感 288u、近身 48u、刺激打分与诱饵优先级、攻击 2.5s 间隔）
#     8) 倒地/救援（自动掉落到脚下、不可再被攻击；队友 2m 内持续 3s 救起 +4s 无敌 + rescue 声）；
#        任务/撤离（进度/开窗/关窗失败/团灭/登载协议）
#   可见性：band_for()/payload_for() 调 ArbVisibility.compute_band；L0 不下发、L1 仅 stub 七字段、L2 stub+L2 可观察字段；
#   对外 payload 的灯 kind 仅 flashlight/fluorescent/emergency（镜苔假光源 kind 映射为 fluorescent，内部仍记 fake 供 AI）。
#   公共噪声事件严格 FIELD_NOISE 七字段（无声源身份/坐标）。
# 依赖：game/shared/**（见 preload）；不引用 server/ 或 client/。
# 单测：tests/integration/raid_sim_poc.gd（纯 headless）。
# 说明：随机来自 _init 中由 room_seed fork 的独立子流（step/anomaly/ai/env/misc），互不扰动。
# 未实现（TODO，下一轮）：结算 SettlementSummary/持久化、断线宽限、重连全量快照（S2-RACE/HARDEN）。

class_name ArbRaidSim
extends RefCounted

const Protocol = preload("res://game/shared/protocol.gd")
const WorldState = preload("res://game/shared/world_state.gd")
const ArbStep = preload("res://game/shared/step.gd")
const Visibility = preload("res://game/shared/visibility.gd")
const Rng = preload("res://game/shared/rng.gd")
const BAL = preload("res://game/shared/balance.gd")
const MapGen = preload("res://game/shared/mapgen.gd")
const SignalBus = preload("res://game/shared/signal_bus.gd")
const AnomalyEngine = preload("res://game/shared/anomaly/anomaly_engine.gd")
const Definitions = preload("res://game/shared/anomaly/definitions/registry.gd")
const AnomalyConstants = preload("res://game/shared/anomaly/anomaly_constants.gd")
const EnvAnomalies = preload("res://game/shared/env_anomalies.gd")
const EnemyAI = preload("res://game/shared/enemy_ai.gd")
const MissionFlow = preload("res://game/shared/mission_flow.gd")
const Equipment = preload("res://game/shared/equipment.gd")

const ANOMALY_KINDS: Array = ["echo_canister", "mirror_moss", "negative_mass_stone", "hush_doll"]
const EPS: float = 0.0001
const PHASE_PREPARE: String = "prepare"
const PHASE_ACTIVE: String = "active"
const PHASE_EXTRACTING: String = "extracting"
const PHASE_SETTLED: String = "settled"

var room_seed: int = 0
var map: Dictionary = {}
var world: Dictionary = {}
var lights: Dictionary = {}
var item_meta: Dictionary = {}
var anomaly_engine
var env
var mission
var enemies: Array = []
var signal_bus
var tick: int = 0
var dt: float = Protocol.FIXED_DT
var raid_time: float = 0.0
var phase: String = PHASE_PREPARE
var extracting_timer: float = 0.0

var timeline_log: Array = []
var threat_events: Array = []
var player_battery: Dictionary = {}
var player_equip: Dictionary = {}
var player_identity: Dictionary = {}
var rescue_progress: Dictionary = {}
var invuln_timer: Dictionary = {}
var step_noise_timer: Dictionary = {}
var prev_positions: Dictionary = {}
var enemy_prev_positions: Dictionary = {}
var enemy_step_timer: Dictionary = {}

var _pending_noise: Array = []
var _noise_full_this_tick: Array = []
var _next_noise_id: int = 1
var _window_opened: bool = false
var _wall_lines: Array = []

var _rng_step
var _rng_anomaly
var _rng_ai
var _rng_env
var _rng_misc


func _init(room_seed_value: int, opts: Dictionary = {}) -> void:
	room_seed = room_seed_value
	var root = Rng.new(room_seed_value)
	root.fork()  # 地图流占位（mapgen 以 room_seed 自建 ArbRng），保持子流顺序固定
	_rng_step = root.fork()
	_rng_anomaly = root.fork()
	_rng_ai = root.fork()
	_rng_env = root.fork()
	_rng_misc = root.fork()

	map = MapGen.generate(room_seed_value)
	_wall_lines = MapGen.to_wall_lines(map["walls"])

	world = WorldState.make_world(room_seed_value)
	world["colliders"] = map["colliders"].duplicate(true)
	phase = PHASE_PREPARE
	world["phase"] = phase

	# ---- 权威光源：房间荧光灯 + 撤离信标应急灯（初始 off，开窗时 on）----
	for rl in map.get("room_lights", []):
		var lid: String = str(rl["id"])
		lights[lid] = {
			"id": lid, "x": float(rl["x"]), "y": float(rl["y"]), "angle": 0.0, "coneDeg": 0.0,
			"range": BAL.ROOM_LIGHT_RANGE, "on": bool(rl.get("on", true)),
			"intensity": BAL.ROOM_LIGHT_INTENSITY, "kind": "fluorescent",
		}
	var ext: Dictionary = map["extraction"]
	var ext_cx: float = float(ext["x"]) + float(ext["w"]) * 0.5
	var ext_cy: float = float(ext["y"]) + float(ext["h"]) * 0.5
	lights["beacon_exit"] = {
		"id": "beacon_exit", "x": ext_cx, "y": ext_cy, "angle": 0.0, "coneDeg": 0.0,
		"range": BAL.EXTRACTION_BEACON_RANGE, "on": false, "intensity": 0.0, "kind": "emergency",
	}

	# ---- 物品与元数据（4 类异常共 5 件；无普通物资）----
	for sp in map.get("item_spawns", []):
		var iid: String = str(sp["id"])
		var kind: String = str(sp["kind"])
		world["items"][iid] = WorldState.make_item(iid, float(sp["x"]), float(sp["y"]), str(BAL.ITEM_SURFACE.get(kind, "floor")))
		var meta: Dictionary = {
			"kind": kind,
			"mass": float(BAL.ITEM_MASS.get(kind, 0.0)),
			"f": float(BAL.ITEM_SIGNAL_FOOTPRINT.get(kind, 0)),
			"economic": int(BAL.ITEM_ECONOMIC_VALUE.get(kind, 0)),
			"surface": str(BAL.ITEM_SURFACE.get(kind, "floor")),
			"cue": str(BAL.ITEM_CUE.get(kind, "")),
			"fake_anchor": null,
		}
		if sp.has("fakeAnchor"):
			var fa: Dictionary = sp["fakeAnchor"]
			meta["fake_anchor"] = Vector2(float(fa["x"]), float(fa["y"]))
		item_meta[iid] = meta

	# ---- 异常规则引擎 + 实例 ----
	anomaly_engine = AnomalyEngine.new(Definitions.all_definitions())
	anomaly_engine.set_host(self)
	for sp in map.get("item_spawns", []):
		if str(sp["kind"]) in ANOMALY_KINDS:
			anomaly_engine.add_instance(str(sp["id"]), str(sp["kind"]), float(sp["x"]), float(sp["y"]))

	signal_bus = SignalBus.new(AnomalyConstants.MAX_SIGNALS_PER_TICK, AnomalyConstants.MAX_CASCADE_DEPTH)
	env = EnvAnomalies.new(map, lights, signal_bus, _rng_env)
	mission = MissionFlow.new(map, item_meta, room_seed_value, opts)

	# ---- 听伥（每局 1 只）----
	var enemy_count: int = int(opts.get("enemy_count", BAL.ENEMY_COUNT))
	if enemy_count > 0:
		var es: Dictionary = map.get("enemy_spawn", {"x": float(map["spawn"]["x"]), "y": float(map["spawn"]["y"])})
		for i in range(enemy_count):
			var ex: float = float(es["x"]) + float(i) * 24.0
			var ey: float = float(es["y"])
			var agent = EnemyAI.new("e_%02d" % (i + 1), ex, ey)
			enemies.append(agent)
			enemy_prev_positions[agent.id] = Vector2(ex, ey)
			enemy_step_timer[agent.id] = 0.0
			world["enemies"][agent.id] = {"id": agent.id, "x": ex, "y": ey, "alertBand": 0, "dead": false}

	_battery_init = float(opts.get("battery_init", BAL.FLASHLIGHT_BATTERY_INIT))
	world["mission"] = mission.to_world_dict()
	world["tick"] = 0
	_sync_world_lights()


var _battery_init: float = BAL.FLASHLIGHT_BATTERY_INIT


# =========================================================================
# 玩家管理
# =========================================================================

func add_player(session_id: String) -> Dictionary:
	if world["players"].has(session_id):
		return {"ok": false, "reason": "invalidState"}
	var mark: int = 1
	for m in range(1, Protocol.MAX_PLAYERS + 1):
		if not _identity_in_use(m):
			mark = m
			break
	var pts: Array = map.get("spawn_points", [map.get("spawn", {"x": 0.0, "y": 0.0})])
	var sp: Dictionary = pts[(mark - 1) % pts.size()]
	var sx: float = float(sp["x"])
	var sy: float = float(sp["y"])
	var player: Dictionary = WorldState.make_player(session_id, sx, sy)
	player["healthBand"] = BAL.PLAYER_MAX_HEALTH_BAND
	player["flashlightOn"] = false
	player["speedMult"] = 1.0
	world["players"][session_id] = player
	player_identity[session_id] = mark
	player_battery[session_id] = _battery_init
	player_equip[session_id] = _empty_equip()
	player["stance"] = BAL.STANCE_WALK
	player["armorBand"] = 0
	world["players"][session_id] = player
	step_noise_timer[session_id] = 0.0
	prev_positions[session_id] = Vector2(sx, sy)
	rescue_progress[session_id] = 0.0
	invuln_timer[session_id] = 0.0
	lights["fl_%s" % session_id] = {
		"id": "fl_%s" % session_id, "x": sx, "y": sy, "angle": 0.0,
		"coneDeg": BAL.FLASHLIGHT_CONE_DEG, "range": 0.0, "on": false,
		"intensity": 0.0, "kind": "flashlight",
	}
	timeline_log.append({"tick": tick, "event": "player_added", "sessionId": session_id, "identityMark": mark})
	return {
		"ok": true, "reason": "", "sessionId": session_id, "x": sx, "y": sy,
		"identityMark": mark, "spawn": {"x": sx, "y": sy},
	}


func apply_unlock_battery(session_id: String, value: float) -> bool:
	# S3-2：跨局解锁 battery_pack 生效（初始电量上限提高，例如 100→150）。仅对已加入玩家生效。
	if not world["players"].has(session_id):
		return false
	player_battery[session_id] = value
	return true


func apply_loadout(session_id: String, loadout: Dictionary) -> bool:
	# S12（ADR-022）：按槽位装备（由 server 按昵称已拥有装备 best_loadout 得出）；数值取自 Equipment.CATALOG。
	if not world["players"].has(session_id):
		return false
	var eq: Dictionary = _empty_equip()
	var armor_id: String = str(loadout.get("armor", ""))
	if Equipment.has_gear(armor_id):
		var ad: Dictionary = Equipment.gear(armor_id)
		eq["armor_id"] = armor_id
		eq["armor_max"] = int(ad.get("armor", 0))
		eq["armor"] = int(eq["armor_max"])
	var melee_id: String = str(loadout.get("melee", ""))
	if Equipment.has_gear(melee_id):
		eq["melee_id"] = melee_id
	var ranged_id: String = str(loadout.get("ranged", ""))
	if Equipment.has_gear(ranged_id):
		var rd: Dictionary = Equipment.gear(ranged_id)
		eq["ranged_id"] = ranged_id
		eq["ammo_max"] = int(rd.get("ammo", 0))
		eq["ammo"] = int(eq["ammo_max"])
	var throw_id: String = str(loadout.get("throwable", ""))
	if Equipment.has_gear(throw_id):
		var td: Dictionary = Equipment.gear(throw_id)
		eq["throwable_id"] = throw_id
		eq["throws_max"] = int(td.get("count", 0))
		eq["throws"] = int(eq["throws_max"])
	var med_id: String = str(loadout.get("medkit", ""))
	if Equipment.has_gear(med_id):
		var md: Dictionary = Equipment.gear(med_id)
		eq["medkit_id"] = med_id
		eq["meds_max"] = int(md.get("count", 0))
		eq["meds"] = int(eq["meds_max"])
	player_equip[session_id] = eq
	var p: Dictionary = world["players"][session_id]
	p["armorBand"] = _armor_band(int(eq["armor"]))
	world["players"][session_id] = p
	timeline_log.append({"tick": tick, "event": "loadout_applied", "sessionId": session_id,
		"melee": str(eq["melee_id"]), "ranged": str(eq["ranged_id"]), "armor": int(eq["armor_max"])})
	return true


func remove_player(session_id: String) -> Dictionary:
	if not world["players"].has(session_id):
		return {"ok": false, "reason": "invalidState"}
	var player: Dictionary = world["players"][session_id]
	var px: float = float(player.get("x", 0.0))
	var py: float = float(player.get("y", 0.0))
	for iid in player.get("carrying", []):
		var item_id: String = str(iid)
		if world["items"].has(item_id):
			var it: Dictionary = world["items"][item_id]
			it["carriedBy"] = ""
			it["x"] = px
			it["y"] = py
			world["items"][item_id] = it
	world["players"].erase(session_id)
	lights.erase("fl_%s" % session_id)
	player_battery.erase(session_id)
	player_equip.erase(session_id)
	step_noise_timer.erase(session_id)
	prev_positions.erase(session_id)
	rescue_progress.erase(session_id)
	invuln_timer.erase(session_id)
	player_identity.erase(session_id)
	timeline_log.append({"tick": tick, "event": "player_removed", "sessionId": session_id})
	return {"ok": true, "reason": ""}


# =========================================================================
# 主步进
# =========================================================================

func step(p_tick: int, inputs_by_player: Dictionary, p_dt: float) -> void:
	tick = p_tick
	dt = p_dt

	# ---- 收尾阶段：extracting(1s) → settled ----
	if phase == PHASE_EXTRACTING or phase == PHASE_SETTLED:
		if phase == PHASE_EXTRACTING:
			extracting_timer -= dt
			if extracting_timer <= 0.0:
				phase = PHASE_SETTLED
				timeline_log.append({"tick": tick, "event": "phase_settled"})
		world["phase"] = phase
		world["tick"] = tick + 1
		_sync_world_lights()
		return

	raid_time += dt

	# ---- prepare → active ----
	if phase == PHASE_PREPARE and raid_time >= BAL.PREPARE_S:
		phase = PHASE_ACTIVE
		world["phase"] = phase
		timeline_log.append({"tick": tick, "event": "phase_active"})

	if phase == PHASE_PREPARE:
		_step_prepare(inputs_by_player)
		return

	var active_elapsed: float = raid_time - BAL.PREPARE_S
	signal_bus.begin_tick(tick)
	_noise_full_this_tick = []

	# ---- 阶段 1：输入/移动（复用 ArbStep.step；倒地玩家速度 0）----
	var pids: Array = _player_ids()
	for sid in pids:
		prev_positions[sid] = Vector2(float(world["players"][sid].get("x", 0.0)), float(world["players"][sid].get("y", 0.0)))
		if int(world["players"][sid].get("healthBand", 2)) <= 0:
			world["players"][sid]["speedMult"] = 0.0
	world = ArbStep.step(world, _sanitize_inputs(inputs_by_player), dt, _rng_step)
	_update_stances(inputs_by_player, pids)
	_tick_equipment(dt, pids)

	# ---- 阶段 2：手电（flags bit0 状态式）+ 电量 + 权威光源 ----
	_apply_flashlight(inputs_by_player, pids)

	# ---- 阶段 3：负重 / 移速修正（浮石 ×1.2、静置浮石 64u 光环 W_eff×0.5、3 槽/10kg）----
	_update_carry_modifiers(pids)

	# ---- 阶段 4：噪声发射（pending + 玩家脚步 0.5s/0.25）----
	var raw_noise: Array = _collect_raw_noise(pids)

	# ---- 阶段 4.5：开窗（t=300s）→ 信标应急灯 on + 首跳闸（在 env.step 前触发保证同 tick 跳闸）----
	_maybe_open_window(active_elapsed)

	# ---- 阶段 5：环境异常（连锁停电 / 回声潮放大与重播排程）----
	var final_noise: Array = env.step(tick, dt, raw_noise)
	for n in final_noise:
		signal_bus.push(_to_bus_signal(n), 0)

	# ---- 阶段 6：异常规则引擎；收集最终信号（N 累积 + 噪声事件）----
	var log_before: int = anomaly_engine.signal_log.size()
	# S4-1：emit_filter=回声潮变换，使异常引擎内部产出（回放/爆音/共振）在潮期间同样被放大并排程重播
	anomaly_engine.step(signal_bus, tick, dt, _rng_anomaly, Callable(env, "apply_tide_to_emission"))
	var new_entries: Array = anomaly_engine.signal_log.slice(log_before)
	_collect_final_signals(new_entries)
	env.observe_final_signals(new_entries, dt)

	# ---- 阶段 7：听伥 AI ----
	_step_enemies(active_elapsed)

	# ---- 阶段 8：倒地/救援、无敌计时、任务/撤离、阶段迁移 ----
	_update_rescue_and_timers(dt)
	mission.update(tick, active_elapsed, world["players"], world["items"], dt)
	world["mission"] = mission.to_world_dict()
	if mission.outcome != "active":
		_enter_extracting()
	world["phase"] = phase
	world["tick"] = tick + 1
	_sync_world_lights()


func _step_prepare(inputs_by_player: Dictionary) -> void:
	var pids: Array = _player_ids()
	world = ArbStep.step(world, _sanitize_inputs(inputs_by_player), dt, _rng_step)
	_update_stances(inputs_by_player, pids)
	_apply_flashlight(inputs_by_player, pids)
	mission.update(tick, 0.0, world["players"], world["items"], dt)
	world["mission"] = mission.to_world_dict()
	world["phase"] = PHASE_PREPARE
	world["tick"] = tick + 1
	_sync_world_lights()


func _apply_flashlight(inputs_by_player: Dictionary, pids: Array) -> void:
	for sid_v in pids:
		var sid: String = str(sid_v)
		var p: Dictionary = world["players"][sid]
		var flags: int = 0
		if inputs_by_player.has(sid) and inputs_by_player[sid] is Dictionary:
			flags = int(inputs_by_player[sid].get("flags", 0))
		var desired_on: bool = (flags & BAL.INPUT_FLAG_TORCH) != 0
		var downed: bool = int(p.get("healthBand", 2)) <= 0
		var battery: float = float(player_battery.get(sid, 0.0))
		var on: bool = desired_on and not downed and battery > 0.0
		if on:
			battery = maxf(0.0, battery - BAL.FLASHLIGHT_DRAIN_PER_S * dt)
			if battery <= 0.0:
				on = false
				timeline_log.append({"tick": tick, "event": "flashlight_dead", "sessionId": sid})
		player_battery[sid] = battery
		p["flashlightOn"] = on
		world["players"][sid] = p
		_set_flashlight_light(sid, p, battery, on)


func _set_flashlight_light(sid: String, p: Dictionary, battery: float, on: bool) -> void:
	var eff_range: float = _flashlight_range_for_battery(battery) if on else 0.0
	lights["fl_%s" % sid] = {
		"id": "fl_%s" % sid,
		"x": float(p.get("x", 0.0)),
		"y": float(p.get("y", 0.0)),
		"angle": float(p.get("angle", 0.0)),
		"coneDeg": BAL.FLASHLIGHT_CONE_DEG,
		"range": eff_range,
		"on": on,
		"intensity": 1.0 if on else 0.0,
		"kind": "flashlight",
	}


static func _battery_band(battery: float) -> int:
	if battery >= BAL.FLASHLIGHT_BAND_HIGH:
		return 3
	if battery >= BAL.FLASHLIGHT_BAND_MID:
		return 2
	if battery > 0.0:
		return 1
	return 0


static func _flashlight_range_for_battery(battery: float) -> float:
	var b: int = _battery_band(battery)
	if b == 3:
		return BAL.FLASHLIGHT_RANGE_BASE * BAL.FLASHLIGHT_RANGE_FACTOR_HIGH
	if b == 2:
		return BAL.FLASHLIGHT_RANGE_BASE * BAL.FLASHLIGHT_RANGE_FACTOR_MID
	if b == 1:
		return BAL.FLASHLIGHT_RANGE_BASE * BAL.FLASHLIGHT_RANGE_FACTOR_LOW
	return 0.0


func _update_carry_modifiers(pids: Array) -> void:
	var item_ids: Array = world["items"].keys()
	item_ids.sort()
	var stone_ids: Array = []
	for iid_v in item_ids:
		var iid: String = str(iid_v)
		if item_meta.has(iid) and str(item_meta[iid]["kind"]) == "negative_mass_stone":
			stone_ids.append(iid)
	for sid_v in pids:
		var sid: String = str(sid_v)
		var p: Dictionary = world["players"][sid]
		var px: float = float(p.get("x", 0.0))
		var py: float = float(p.get("y", 0.0))
		var carrying: Array = p.get("carrying", [])
		for iid in carrying:
			var item_id: String = str(iid)
			if world["items"].has(item_id):
				var it: Dictionary = world["items"][item_id]
				it["x"] = px
				it["y"] = py
				world["items"][item_id] = it
		var w_raw: float = 0.0
		var holds_stone: bool = false
		for iid in carrying:
			var item_id: String = str(iid)
			if not item_meta.has(item_id):
				continue
			w_raw += float(item_meta[item_id]["mass"])
			if str(item_meta[item_id]["kind"]) == "negative_mass_stone":
				holds_stone = true
		var aura: bool = false
		for stone_id_v in stone_ids:
			var stone_id: String = str(stone_id_v)
			if not world["items"].has(stone_id):
				continue
			var sit: Dictionary = world["items"][stone_id]
			if str(sit.get("carriedBy", "")) != "":
				continue
			if Vector2(float(sit["x"]) - px, float(sit["y"]) - py).length() <= BAL.FLOAT_AURA_RADIUS:
				aura = true
				break
		var w_eff: float = w_raw * (BAL.FLOAT_AURA_WEIGHT_MULT if aura else 1.0)
		var mult: float = 1.0 - BAL.WEIGHT_SLOW_K * clampf(w_eff, 0.0, BAL.CARRY_CAP_KG) / BAL.CARRY_CAP_KG
		if holds_stone:
			mult *= BAL.FLOAT_SPEED_MULT
		if int(p.get("healthBand", 2)) <= 0:
			mult = 0.0
		p["speedMult"] = mult
		world["players"][sid] = p
	# 异常实例位置 = 对应物品位置（携带时跟随持有者）
	var inst_ids: Array = anomaly_engine.instances.keys()
	inst_ids.sort()
	for inst_id_v in inst_ids:
		var inst_id: String = str(inst_id_v)
		if world["items"].has(inst_id):
			var it: Dictionary = world["items"][inst_id]
			anomaly_engine.set_instance_position(inst_id, float(it["x"]), float(it["y"]))


func _collect_raw_noise(pids: Array) -> Array:
	var raw: Array = []
	var pending: Array = _pending_noise
	_pending_noise = []
	for n in pending:
		var copy: Dictionary = n.duplicate(true)
		copy["tick"] = tick
		raw.append(copy)
	for sid_v in pids:
		var sid: String = str(sid_v)
		var p: Dictionary = world["players"][sid]
		if int(p.get("healthBand", 2)) <= 0:
			continue
		var pos := Vector2(float(p.get("x", 0.0)), float(p.get("y", 0.0)))
		var prev: Vector2 = prev_positions.get(sid, pos)
		if pos.distance_to(prev) > 0.5:
			# S12（ADR-022）：脚步噪声按姿态（潜行 0.10 < 听觉下限 0.15 → 完全无声；奔跑 0.55 很吵）
			var stance: int = int(p.get("stance", BAL.STANCE_WALK))
			var interval: float = BAL.STEP_INTERVAL_S
			var intensity: float = BAL.STEP_NOISE_INTENSITY
			if stance == BAL.STANCE_CROUCH:
				interval = BAL.STANCE_CROUCH_STEP_INTERVAL_S
				intensity = BAL.STANCE_CROUCH_STEP_INTENSITY
			elif stance == BAL.STANCE_SPRINT:
				interval = BAL.STANCE_SPRINT_STEP_INTERVAL_S
				intensity = BAL.STANCE_SPRINT_STEP_INTENSITY
			step_noise_timer[sid] = float(step_noise_timer.get(sid, 0.0)) + dt
			while float(step_noise_timer[sid]) >= interval:
				step_noise_timer[sid] = float(step_noise_timer[sid]) - interval
				raw.append(_make_raw_noise("noise", "step", intensity, pos.x, pos.y, sid, 0.0, "player"))
	return raw


func _maybe_open_window(active_elapsed: float) -> void:
	if _window_opened or active_elapsed < mission.open_at:
		return
	_window_opened = true
	var beacon: Dictionary = lights.get("beacon_exit", {})
	beacon["on"] = true
	beacon["intensity"] = BAL.EXTRACTION_BEACON_INTENSITY
	lights["beacon_exit"] = beacon
	timeline_log.append({"tick": tick, "event": "window_open"})
	if BAL.BLACKOUT_TRIGGER_ON_WINDOW_OPEN:
		var origin: String = str(map.get("origin_room", ""))
		if origin != "":
			trigger_blackout(origin)


func _collect_final_signals(new_entries: Array) -> void:
	for e in new_entries:
		var etype: String = str(e.get("type", ""))
		if etype != "noise" and etype != "voice":
			if etype == "lightChange":
				timeline_log.append({
					"tick": tick, "event": "anomaly_lightChange",
					"kind": str(e.get("kind", "")), "origin": str(e.get("origin", "")),
				})
			continue
		var ekind: String = str(e.get("kind", ""))
		var dir_offset: int = int(e.get("dir_offset", 0))
		if ekind == "replay":
			# 回声罐回放方向失真：directionBand 随机偏移 ±2 档（仅呈现；位置/强度不变，不减免 AI 响应）
			dir_offset += _rng_misc.next_int_range(-BAL.ECHO_DIRECTION_ERROR_BANDS, BAL.ECHO_DIRECTION_ERROR_BANDS)
		_noise_full_this_tick.append({
			"id": _next_noise_id,
			"tick": tick,
			"type": etype,
			"intensity": clampf(float(e.get("intensity", 0.0)), 0.0, 1.0),
			"kind": ekind,
			"distortion": float(e.get("distortion", 0.0)),
			"dir_offset": dir_offset,
			"tide_replay": bool(e.get("tide_replay", false)),
			"x": float(e.get("x", 0.0)),
			"y": float(e.get("y", 0.0)),
			"origin": str(e.get("origin", "")),
		})
		_next_noise_id += 1


func _step_enemies(active_elapsed: float) -> void:
	if enemies.is_empty():
		return
	var light_list: Array = []
	var lids: Array = lights.keys()
	lids.sort()
	for lid in lids:
		light_list.append(lights[lid])
	var player_stats: Dictionary = {}
	var lit_rooms: Dictionary = {}
	for lid in lids:
		var l: Dictionary = lights[lid]
		if not bool(l.get("on", false)):
			continue
		var lk: String = str(l.get("kind", ""))
		if lk == "fluorescent" or lk == "emergency":
			var rid: String = MapGen.room_at(map, float(l.get("x", 0.0)), float(l.get("y", 0.0)))
			if rid != "":
				lit_rooms[rid] = true
	var pids: Array = _player_ids()
	for sid_v in pids:
		var sid: String = str(sid_v)
		player_stats[sid] = _player_stats(sid)
	var awake: bool = active_elapsed >= BAL.ENEMY_ACTIVATION_DELAY_S
	for agent in enemies:
		if agent.dead:
			world["enemies"][agent.id] = {"id": agent.id, "x": agent.x, "y": agent.y, "alertBand": 0, "dead": true}
			enemy_prev_positions[agent.id] = Vector2(agent.x, agent.y)
			continue
		var ctx: Dictionary = {
			"players": world["players"],
			"colliders": world["colliders"],
			"lights": light_list,
			"noises": _noise_full_this_tick,
			"walls": _wall_lines,
			"map": map,
			"rng": _rng_ai,
			"awake": awake,
			"lit_rooms": lit_rooms,
			"player_stats": player_stats,
		}
		var result: Dictionary = agent.step(tick, dt, ctx)
		var attack_target: String = str(result.get("attack", ""))
		if attack_target != "":
			_apply_enemy_hit(agent, attack_target)
		if bool(result.get("state_changed", false)):
			timeline_log.append({"tick": tick, "event": "enemy_state", "enemyId": agent.id, "state": agent.state})
		world["enemies"][agent.id] = {"id": agent.id, "x": agent.x, "y": agent.y, "alertBand": agent.alert_band(), "dead": false}
		# 听伥脚步：移动时每 0.5s 一条 noise(0.25, kind=step, origin=敌id)，下一 tick 进入噪声通道
		var prev: Vector2 = enemy_prev_positions.get(agent.id, Vector2(agent.x, agent.y))
		if Vector2(agent.x, agent.y).distance_to(prev) > 0.5 and agent.state != "idle":
			enemy_step_timer[agent.id] = float(enemy_step_timer.get(agent.id, 0.0)) + dt
			while float(enemy_step_timer[agent.id]) >= BAL.ENEMY_STEP_INTERVAL_S:
				enemy_step_timer[agent.id] = float(enemy_step_timer[agent.id]) - BAL.ENEMY_STEP_INTERVAL_S
				_pending_noise.append(_make_raw_noise("noise", "step", BAL.ENEMY_STEP_NOISE_INTENSITY, agent.x, agent.y, agent.id, 0.0, "enemy"))
		enemy_prev_positions[agent.id] = Vector2(agent.x, agent.y)


func _player_stats(sid: String) -> Dictionary:
	var p: Dictionary = world["players"][sid]
	var w_raw: float = 0.0
	var f_sum: float = 0.0
	for iid in p.get("carrying", []):
		var item_id: String = str(iid)
		if not item_meta.has(item_id):
			continue
		w_raw += float(item_meta[item_id]["mass"])
		f_sum += float(item_meta[item_id]["f"])
	f_sum += BAL.ENEMY_CARGO_F_PER_KG * w_raw
	return {
		"f": f_sum,
		"w_raw": w_raw,
		"light_on": bool(p.get("flashlightOn", false)),
	}


func _apply_enemy_hit(agent, target_sid: String) -> void:
	if not world["players"].has(target_sid):
		return
	var p: Dictionary = world["players"][target_sid]
	if int(p.get("healthBand", 2)) <= 0:
		return
	var hit_band: int = _direction_band(agent.x - float(p.get("x", 0.0)), agent.y - float(p.get("y", 0.0)))
	var eq_hit: Dictionary = player_equip.get(target_sid, {})
	if not eq_hit.is_empty() and int(eq_hit.get("armor", 0)) > 0:
		# S12（ADR-022）：护甲先吸收这一次受击（不降血档；仍发威胁提示 + 撞击噪声）
		eq_hit["armor"] = int(eq_hit["armor"]) - 1
		player_equip[target_sid] = eq_hit
		p["armorBand"] = _armor_band(int(eq_hit["armor"]))
		world["players"][target_sid] = p
		_pending_noise.append(_make_raw_noise(
			"noise", "impact", BAL.ENEMY_ATTACK_NOISE_INTENSITY,
			float(p.get("x", 0.0)), float(p.get("y", 0.0)), target_sid, 0.0, "impact"
		))
		threat_events.append({"tick": tick, "sessionId": target_sid, "directionBand": hit_band, "enemyId": agent.id})
		timeline_log.append({"tick": tick, "event": "armor_hit", "sessionId": target_sid, "armor": int(eq_hit["armor"])})
		return
	var health: int = int(p.get("healthBand", 2))
	var inv: float = float(invuln_timer.get(target_sid, 0.0))
	var new_health: int = health - 1
	if inv > 0.0:
		new_health = maxi(new_health, 1)  # 救援后 4s 无敌：healthBand 不会降到 1 以下
	new_health = maxi(new_health, 0)
	p["healthBand"] = new_health
	world["players"][target_sid] = p
	_pending_noise.append(_make_raw_noise(
		"noise", "impact", BAL.ENEMY_ATTACK_NOISE_INTENSITY,
		float(p.get("x", 0.0)), float(p.get("y", 0.0)), target_sid, 0.0, "impact"
	))
	var band: int = _direction_band(agent.x - float(p.get("x", 0.0)), agent.y - float(p.get("y", 0.0)))
	threat_events.append({"tick": tick, "sessionId": target_sid, "directionBand": band, "enemyId": agent.id})
	timeline_log.append({"tick": tick, "event": "player_hit", "sessionId": target_sid, "healthBand": new_health})
	if new_health <= 0:
		_down_player(target_sid)


func _down_player(sid: String) -> void:
	var p: Dictionary = world["players"].get(sid, {})
	if p.is_empty():
		return
	p["healthBand"] = 0
	p["flashlightOn"] = false
	var px: float = float(p.get("x", 0.0))
	var py: float = float(p.get("y", 0.0))
	var carrying: Array = p.get("carrying", [])
	for iid in carrying:
		var item_id: String = str(iid)
		if world["items"].has(item_id):
			var it: Dictionary = world["items"][item_id]
			it["carriedBy"] = ""
			it["x"] = px
			it["y"] = py
			world["items"][item_id] = it
	p["carrying"] = []
	p["speedMult"] = 0.0
	world["players"][sid] = p
	rescue_progress[sid] = 0.0
	_set_flashlight_light(sid, p, float(player_battery.get(sid, 0.0)), false)
	timeline_log.append({"tick": tick, "event": "player_downed", "sessionId": sid})


func _update_rescue_and_timers(dt: float) -> void:
	var pids: Array = _player_ids()
	# 无敌计时
	for sid_v in pids:
		var sid: String = str(sid_v)
		if float(invuln_timer.get(sid, 0.0)) > 0.0:
			invuln_timer[sid] = maxf(0.0, float(invuln_timer[sid]) - dt)
	# 倒地救援：距该倒地者最近的一名站立玩家在 64u 内持续 3s（离开即清零，不叠加）
	for sid_v in pids:
		var sid: String = str(sid_v)
		var p: Dictionary = world["players"][sid]
		if int(p.get("healthBand", 2)) > 0:
			continue
		var tx: float = float(p.get("x", 0.0))
		var ty: float = float(p.get("y", 0.0))
		var best_d: float = INF
		var rescuer: String = ""
		for other_v in pids:
			var other: String = str(other_v)
			if other == sid:
				continue
			var op: Dictionary = world["players"][other]
			if int(op.get("healthBand", 2)) <= 0:
				continue
			var d: float = Vector2(float(op.get("x", 0.0)) - tx, float(op.get("y", 0.0)) - ty).length()
			if d < best_d - 0.0001 or (absf(d - best_d) <= 0.0001 and (rescuer == "" or other < rescuer)):
				best_d = d
				rescuer = other
		if rescuer != "" and best_d <= BAL.RESCUE_RADIUS:
			rescue_progress[sid] = float(rescue_progress.get(sid, 0.0)) + dt
		else:
			rescue_progress[sid] = 0.0
		if float(rescue_progress.get(sid, 0.0)) >= BAL.RESCUE_HOLD_S:
			p["healthBand"] = BAL.RESCUE_GRANT_HEALTH_BAND
			world["players"][sid] = p
			invuln_timer[sid] = BAL.RESCUE_INVULN_S
			rescue_progress[sid] = 0.0
			_pending_noise.append(_make_raw_noise(
				"noise", "rescue", BAL.RESCUE_NOISE_INTENSITY, tx, ty, sid, 0.0, "rescue"
			))
			timeline_log.append({"tick": tick, "event": "player_revived", "sessionId": sid, "rescuerId": rescuer})


func _enter_extracting() -> void:
	if phase == PHASE_EXTRACTING or phase == PHASE_SETTLED:
		return
	phase = PHASE_EXTRACTING
	extracting_timer = BAL.SETTLE_PHASE_S
	world["phase"] = phase
	timeline_log.append({"tick": tick, "event": "phase_extracting"})


# =========================================================================
# 交互 / 事件方法（供 server 层调用；返回 {ok, reason, ...}）
# =========================================================================

func recover(session_id: String, item_id: String) -> Dictionary:
	if phase != PHASE_ACTIVE:
		return _fail("invalidState")
	if not world["players"].has(session_id):
		return _fail("invalidState")
	var player: Dictionary = world["players"][session_id]
	if int(player.get("healthBand", 2)) <= 0:
		return _fail("invalidState")
	if not world["items"].has(item_id):
		return _fail("outOfRange")  # 不存在 与 不可见 同码，避免存在性 oracle
	if band_for(session_id, "item", item_id) == Protocol.BAND_HIDDEN:
		return _fail("outOfRange")
	var item: Dictionary = world["items"][item_id]
	var carrier: String = str(item.get("carriedBy", ""))
	if carrier != "":
		if carrier == session_id:
			return _fail("invalidState")
		return _fail("notOwner")
	var dist: float = Vector2(
		float(item.get("x", 0.0)) - float(player.get("x", 0.0)),
		float(item.get("y", 0.0)) - float(player.get("y", 0.0))
	).length()
	if dist > BAL.INTERACT_RADIUS:
		return _fail("outOfRange")
	var carrying: Array = player.get("carrying", [])
	if carrying.size() >= BAL.CARRY_SLOTS:
		return _fail("invalidState")
	var w_raw: float = 0.0
	for iid in carrying:
		var pid: String = str(iid)
		if item_meta.has(pid):
			w_raw += float(item_meta[pid]["mass"])
	var item_mass: float = 0.0
	if item_meta.has(item_id):
		item_mass = float(item_meta[item_id]["mass"])
	if w_raw + item_mass > BAL.CARRY_CAP_KG + 0.001:
		return _fail("invalidState")
	item["carriedBy"] = session_id
	world["items"][item_id] = item
	carrying.append(item_id)
	player["carrying"] = carrying
	world["players"][session_id] = player
	timeline_log.append({"tick": tick, "event": "recovered", "sessionId": session_id, "itemId": item_id})
	return {"ok": true, "reason": "", "itemId": item_id}


func drop_item(session_id: String, item_id: String) -> Dictionary:
	if phase != PHASE_ACTIVE:
		return _fail("invalidState")
	if not world["players"].has(session_id):
		return _fail("invalidState")
	var player: Dictionary = world["players"][session_id]
	if int(player.get("healthBand", 2)) <= 0:
		return _fail("invalidState")
	if not world["items"].has(item_id):
		return _fail("outOfRange")
	var item: Dictionary = world["items"][item_id]
	if str(item.get("carriedBy", "")) != session_id:
		return _fail("notOwner")
	var carrying: Array = player.get("carrying", [])
	carrying.erase(item_id)
	player["carrying"] = carrying
	world["players"][session_id] = player
	item["carriedBy"] = ""
	item["x"] = float(player.get("x", 0.0))
	item["y"] = float(player.get("y", 0.0))
	world["items"][item_id] = item
	timeline_log.append({"tick": tick, "event": "dropped", "sessionId": session_id, "itemId": item_id})
	return {"ok": true, "reason": "", "itemId": item_id}


func speak(session_id: String) -> Dictionary:
	# 灰盒预设喊话：生成 voice(0.5) 信号（原点=玩家位置；被噤声偶范围内整条 drop；计入回声潮 N）
	if phase != PHASE_ACTIVE:
		return _fail("invalidState")
	if not world["players"].has(session_id):
		return _fail("invalidState")
	var p: Dictionary = world["players"][session_id]
	_pending_noise.append(_make_raw_noise(
		"voice", "voice", BAL.VOICE_INTENSITY,
		float(p.get("x", 0.0)), float(p.get("y", 0.0)), session_id, 0.0, "voice"
	))
	timeline_log.append({"tick": tick, "event": "spoke", "sessionId": session_id})
	return {"ok": true, "reason": ""}


func extract(session_id: String) -> Dictionary:
	if phase != PHASE_ACTIVE:
		return _fail("invalidState")
	if not world["players"].has(session_id):
		return _fail("invalidState")
	var reason: String = mission.validate_extract(session_id, world["players"])
	if reason != "":
		return _fail(reason)
	var sids: Array = _player_ids()
	var extraction_ids: Dictionary = {}
	for sid_v in sids:
		var sid: String = str(sid_v)
		var xid: String = "x_%s_%d_1" % [sid, tick]
		extraction_ids[sid] = xid
		var p: Dictionary = world["players"][sid]
		var carried: Array = p.get("carrying", []).duplicate()
		mission.on_extracted(sid, tick, carried, item_meta, xid)
		world["players"].erase(sid)
		lights.erase("fl_%s" % sid)
		player_battery.erase(sid)
		player_equip.erase(sid)
		rescue_progress.erase(sid)
		invuln_timer.erase(sid)
		step_noise_timer.erase(sid)
		prev_positions.erase(sid)
		for iid in carried:
			var item_id: String = str(iid)
			if world["items"].has(item_id):
				world["items"].erase(item_id)
		timeline_log.append({
			"tick": tick, "event": "extracted", "sessionId": sid,
			"extractionId": xid, "carried": carried,
		})
	mission.finalize_extracted(tick, item_meta)
	world["mission"] = mission.to_world_dict()
	_enter_extracting()
	world["phase"] = phase
	return {
		"ok": true, "reason": "", "extractionId": str(extraction_ids[session_id]),
		"extractionIds": extraction_ids, "extracted": sids,
		"missionComplete": mission.mission_complete,
	}


# =========================================================================
# S12（ADR-022）：装备动作——近战 / 远程 / 投掷 / 医疗（server 意图层调用；全部确定性）
# =========================================================================

func melee_attack(session_id: String) -> Dictionary:
	if phase != PHASE_ACTIVE:
		return _fail("invalidState")
	if not world["players"].has(session_id):
		return _fail("invalidState")
	var p: Dictionary = world["players"][session_id]
	if int(p.get("healthBand", 2)) <= 0:
		return _fail("invalidState")
	var eq: Dictionary = player_equip.get(session_id, {})
	var gid: String = str(eq.get("melee_id", ""))
	if gid == "" or not Equipment.has_gear(gid):
		return _fail("invalidState")
	if float(eq.get("melee_cd", 0.0)) > 0.0:
		return _fail("cooldown")
	var def: Dictionary = Equipment.gear(gid)
	var px: float = float(p.get("x", 0.0))
	var py: float = float(p.get("y", 0.0))
	var angle: float = float(p.get("angle", 0.0))
	var max_r: float = float(def.get("range", 56.0)) + BAL.ENEMY_RADIUS
	var best_agent = null
	var best_d: float = INF
	for agent in enemies:
		if agent.dead:
			continue
		var d: float = Vector2(agent.x - px, agent.y - py).length()
		if d > max_r:
			continue
		if not MapGen.line_clear(px, py, agent.x, agent.y, _wall_lines):
			continue
		if d > 1.0:
			var ang: float = atan2(agent.y - py, agent.x - px)
			if absf(wrapf(ang - angle, -PI, PI)) > deg_to_rad(BAL.MELEE_ARC_HALF_DEG):
				continue
		if d < best_d - 0.0001 or (absf(d - best_d) <= 0.0001 and (best_agent == null or agent.id < best_agent.id)):
			best_d = d
			best_agent = agent
	eq["melee_cd"] = float(def.get("cd", 0.55))
	player_equip[session_id] = eq
	var hit: bool = best_agent != null
	var hit_id: String = ""
	var killed: bool = false
	var tx: float = px
	var ty: float = py
	if hit:
		hit_id = str(best_agent.id)
		tx = best_agent.x
		ty = best_agent.y
		killed = _damage_enemy(best_agent, int(def.get("damage", 40)), session_id)
	_pending_noise.append(_make_raw_noise("noise", "impact", float(def.get("noise", 0.30)), px, py, session_id, 0.0, "impact"))
	timeline_log.append({"tick": tick, "event": "player_melee", "sessionId": session_id, "hit": hit,
		"enemyId": hit_id, "killed": killed})
	return {"ok": true, "reason": "", "hit": hit, "enemyId": hit_id, "killed": killed, "x": tx, "y": ty}


func ranged_attack(session_id: String) -> Dictionary:
	if phase != PHASE_ACTIVE:
		return _fail("invalidState")
	if not world["players"].has(session_id):
		return _fail("invalidState")
	var p: Dictionary = world["players"][session_id]
	if int(p.get("healthBand", 2)) <= 0:
		return _fail("invalidState")
	var eq: Dictionary = player_equip.get(session_id, {})
	var gid: String = str(eq.get("ranged_id", ""))
	if gid == "" or not Equipment.has_gear(gid):
		return _fail("invalidState")
	if float(eq.get("ranged_cd", 0.0)) > 0.0:
		return _fail("cooldown")
	if int(eq.get("ammo", 0)) <= 0:
		return _fail("invalidState")
	var def: Dictionary = Equipment.gear(gid)
	var px: float = float(p.get("x", 0.0))
	var py: float = float(p.get("y", 0.0))
	var angle: float = float(p.get("angle", 0.0))
	var dir := Vector2(cos(angle), sin(angle))
	var max_r: float = float(def.get("range", 300.0))
	var best_agent = null
	var best_proj: float = INF
	for agent in enemies:
		if agent.dead:
			continue
		var rel := Vector2(agent.x - px, agent.y - py)
		var proj: float = rel.dot(dir)
		if proj < -BAL.ENEMY_RADIUS or proj > max_r + BAL.ENEMY_RADIUS:
			continue
		var perp: float = absf(rel.x * dir.y - rel.y * dir.x)
		if perp > BAL.ENEMY_RADIUS + 8.0:
			continue
		if not MapGen.line_clear(px, py, agent.x, agent.y, _wall_lines):
			continue
		if proj < best_proj - 0.0001 or (absf(proj - best_proj) <= 0.0001 and (best_agent == null or agent.id < best_agent.id)):
			best_proj = proj
			best_agent = agent
	eq["ammo"] = int(eq["ammo"]) - 1
	eq["ranged_cd"] = float(def.get("cd", 0.35))
	player_equip[session_id] = eq
	var hit: bool = best_agent != null
	var hit_id: String = ""
	var killed: bool = false
	var tx: float = px + dir.x * minf(max_r, 200.0)
	var ty: float = py + dir.y * minf(max_r, 200.0)
	if hit:
		hit_id = str(best_agent.id)
		tx = best_agent.x
		ty = best_agent.y
		killed = _damage_enemy(best_agent, int(def.get("damage", 20)), session_id)
	_pending_noise.append(_make_raw_noise("noise", "impact", float(def.get("noise", 0.85)), px, py, session_id, 0.0, "impact"))
	timeline_log.append({"tick": tick, "event": "player_ranged", "sessionId": session_id, "hit": hit,
		"enemyId": hit_id, "killed": killed, "ammo": int(eq["ammo"])})
	return {"ok": true, "reason": "", "hit": hit, "enemyId": hit_id, "killed": killed, "x": tx, "y": ty}


func throw_attack(session_id: String) -> Dictionary:
	if phase != PHASE_ACTIVE:
		return _fail("invalidState")
	if not world["players"].has(session_id):
		return _fail("invalidState")
	var p: Dictionary = world["players"][session_id]
	if int(p.get("healthBand", 2)) <= 0:
		return _fail("invalidState")
	var eq: Dictionary = player_equip.get(session_id, {})
	var gid: String = str(eq.get("throwable_id", ""))
	if gid == "" or not Equipment.has_gear(gid):
		return _fail("invalidState")
	if float(eq.get("throw_cd", 0.0)) > 0.0:
		return _fail("cooldown")
	if int(eq.get("throws", 0)) <= 0:
		return _fail("invalidState")
	var def: Dictionary = Equipment.gear(gid)
	var px: float = float(p.get("x", 0.0))
	var py: float = float(p.get("y", 0.0))
	var angle: float = float(p.get("angle", 0.0))
	var dir := Vector2(cos(angle), sin(angle))
	var max_r: float = float(def.get("range", 220.0))
	var target := Vector2(px, py) + dir * max_r
	var steps: int = int(max_r / 8.0)
	for i in range(1, steps + 1):
		var d: float = minf(max_r, float(i) * 8.0)
		var cand: Vector2 = Vector2(px, py) + dir * d
		if not MapGen.line_clear(px, py, cand.x, cand.y, _wall_lines):
			break
		target = cand
	eq["throws"] = int(eq["throws"]) - 1
	eq["throw_cd"] = float(def.get("cd", 0.90))
	player_equip[session_id] = eq
	var radius: float = float(def.get("radius", 96.0))
	var dmg: int = int(def.get("damage", 80))
	var hits: Array = []
	var any_killed: bool = false
	for agent in enemies:
		if agent.dead:
			continue
		if Vector2(agent.x - target.x, agent.y - target.y).length() <= radius + BAL.ENEMY_RADIUS:
			hits.append(str(agent.id))
			if _damage_enemy(agent, dmg, session_id):
				any_killed = true
	_pending_noise.append(_make_raw_noise("noise", "burst", float(def.get("noise", 0.95)), target.x, target.y, session_id, 0.0, "burst"))
	timeline_log.append({"tick": tick, "event": "player_throw", "sessionId": session_id, "x": target.x, "y": target.y,
		"hits": hits.size(), "killed": any_killed})
	return {"ok": true, "reason": "", "hit": not hits.is_empty(),
		"enemyId": str(hits[0]) if hits.size() > 0 else "", "killed": any_killed,
		"x": target.x, "y": target.y}


func heal(session_id: String) -> Dictionary:
	if phase != PHASE_ACTIVE:
		return _fail("invalidState")
	if not world["players"].has(session_id):
		return _fail("invalidState")
	var p: Dictionary = world["players"][session_id]
	var hb: int = int(p.get("healthBand", 2))
	if hb <= 0 or hb >= BAL.PLAYER_MAX_HEALTH_BAND:
		return _fail("invalidState")
	var eq: Dictionary = player_equip.get(session_id, {})
	var gid: String = str(eq.get("medkit_id", ""))
	if gid == "" or not Equipment.has_gear(gid):
		return _fail("invalidState")
	if float(eq.get("heal_cd", 0.0)) > 0.0:
		return _fail("cooldown")
	if int(eq.get("meds", 0)) <= 0:
		return _fail("invalidState")
	var def: Dictionary = Equipment.gear(gid)
	eq["meds"] = int(eq["meds"]) - 1
	eq["heal_cd"] = float(def.get("cd", 0.80))
	player_equip[session_id] = eq
	var new_hb: int = mini(BAL.PLAYER_MAX_HEALTH_BAND, hb + int(def.get("heal", 1)))
	p["healthBand"] = new_hb
	world["players"][session_id] = p
	timeline_log.append({"tick": tick, "event": "player_heal", "sessionId": session_id, "healthBand": new_hb, "meds": int(eq["meds"])})
	return {"ok": true, "reason": "", "healthBand": new_hb}


func _damage_enemy(agent, dmg: int, by_sid: String) -> bool:
	if agent == null or agent.dead:
		return false
	var killed: bool = agent.take_damage(dmg)
	if killed:
		agent.die_tick = tick
		timeline_log.append({"tick": tick, "event": "enemy_killed", "enemyId": agent.id, "by": by_sid})
		world["enemies"][agent.id] = {"id": agent.id, "x": agent.x, "y": agent.y, "alertBand": 0, "dead": true}
	else:
		timeline_log.append({"tick": tick, "event": "enemy_hit", "enemyId": agent.id, "by": by_sid, "hp": agent.hp})
	return killed


func trigger_blackout(room_id: String) -> bool:
	return env.trigger_blackout(room_id)


# =========================================================================
# 观测：band / payload / 噪声 / 签名
# =========================================================================

func band_for(observer_id: String, entity_kind: String, entity_id: String) -> int:
	if not world["players"].has(observer_id):
		return Protocol.BAND_HIDDEN
	if entity_kind == "player" and entity_id == observer_id:
		return Protocol.BAND_FULL
	var observer: Dictionary = _observer_dict(observer_id)
	var entity: Dictionary = {}
	match entity_kind:
		"player":
			if not world["players"].has(entity_id):
				return Protocol.BAND_HIDDEN
			var p: Dictionary = world["players"][entity_id]
			entity = {"id": entity_id, "x": float(p["x"]), "y": float(p["y"])}
		"enemy":
			var agent = _enemy_by_id(entity_id)
			if agent == null:
				return Protocol.BAND_HIDDEN
			entity = {"id": entity_id, "x": agent.x, "y": agent.y}
		"item":
			if not world["items"].has(entity_id):
				return Protocol.BAND_HIDDEN
			var it: Dictionary = world["items"][entity_id]
			entity = {"id": entity_id, "x": float(it["x"]), "y": float(it["y"]), "carriedBy": str(it.get("carriedBy", ""))}
		_:
			return Protocol.BAND_HIDDEN
	return Visibility.compute_band(observer, entity, _wall_lines, _active_lights_array())


func payload_for(observer_id: String) -> Dictionary:
	var out: Dictionary = {
		"observer": observer_id, "tick": tick,
		"players": {}, "enemies": {}, "items": {}, "lights": {}, "noises": [],
		"mission": mission.to_world_dict(),
		"self": _self_view(observer_id),
	}
	if not world["players"].has(observer_id):
		return out
	var pids: Array = world["players"].keys()
	pids.sort()
	for sid_v in pids:
		var sid: String = str(sid_v)
		var band: int = band_for(observer_id, "player", sid)
		if band == Protocol.BAND_HIDDEN:
			continue
		out["players"][sid] = _entity_view("player", sid, band)
	for agent in enemies:
		var band_e: int = band_for(observer_id, "enemy", agent.id)
		if band_e == Protocol.BAND_HIDDEN:
			continue
		out["enemies"][agent.id] = _entity_view("enemy", agent.id, band_e)
	var iids: Array = world["items"].keys()
	iids.sort()
	for iid_v in iids:
		var iid: String = str(iid_v)
		var band_i: int = band_for(observer_id, "item", iid)
		if band_i == Protocol.BAND_HIDDEN:
			continue
		out["items"][iid] = _entity_view("item", iid, band_i)
	# lights：对外 kind 仅 flashlight/fluorescent/emergency（P6：假光源映射为 fluorescent，不暴露 fake）
	var lids: Array = lights.keys()
	lids.sort()
	for lid_v in lids:
		var lid: String = str(lid_v)
		var src: Dictionary = lights[lid]
		var public_id: String = lid
		var public_kind: String = str(src.get("kind", "fluorescent"))
		if public_kind == "fake":
			public_kind = "fluorescent"
			if lid.begins_with("fake_"):
				public_id = "light_" + lid.substr(5)
		var filtered: Dictionary = {}
		for field in Protocol.FIELD_LIGHT:
			if src.has(field):
				filtered[field] = src[field]
		filtered["id"] = public_id
		filtered["kind"] = public_kind
		out["lights"][public_id] = filtered
	var obs: Dictionary = world["players"][observer_id]
	var listener := Vector2(float(obs.get("x", 0.0)), float(obs.get("y", 0.0)))
	for ev in _noise_full_this_tick:
		if str(ev.get("type", "noise")) != "noise":
			continue
		out["noises"].append(_public_noise(ev, listener))
	return out


func noise_events_this_tick() -> Array:
	# 仅 FIELD_NOISE 七字段（t,id,tick,directionBand,intensity,kind,distortion）；无声源身份/坐标。
	var out: Array = []
	for ev in _noise_full_this_tick:
		if str(ev.get("type", "noise")) != "noise":
			continue
		var ev_pos := Vector2(float(ev.get("x", 0.0)), float(ev.get("y", 0.0)))
		var listener: Variant = _nearest_listener_pos(ev_pos)
		if listener == null:
			out.append(_public_noise(ev, null))
		else:
			out.append(_public_noise(ev, listener))
	return out


func world_signature() -> String:
	var parts: Array = []
	parts.append("tick=%d/%d" % [tick, int(round(raid_time * 1000.0))])
	parts.append("seed=%d" % room_seed)
	parts.append("phase=%s|outcome=%s|reason=%s|complete=%s" % [
		phase, mission.outcome, mission.fail_reason, str(mission.mission_complete)
	])
	var pids: Array = world["players"].keys()
	pids.sort()
	for sid_v in pids:
		var sid: String = str(sid_v)
		var p: Dictionary = world["players"][sid]
		parts.append("P|%s|%.3f|%.3f|%.3f|%s|%d|%s|%.3f|%.3f|%d|%d|%d|%d" % [
			sid, float(p.get("x", 0.0)), float(p.get("y", 0.0)), float(p.get("angle", 0.0)),
			str(bool(p.get("flashlightOn", false))), int(p.get("healthBand", 2)),
			_join_sorted(p.get("carrying", [])), float(p.get("speedMult", 1.0)),
			float(player_battery.get(sid, 0.0)),
			int(player_identity.get(sid, 0)), int(round(float(invuln_timer.get(sid, 0.0)) * 1000.0)),
			int(p.get("stance", 0)), int(p.get("armorBand", 0)),
		])
		var eq_s: Dictionary = player_equip.get(sid, {})
		parts.append("EQ|%s|%d|%d|%d|%d|%d|%s|%s|%s|%s" % [
			sid, int(eq_s.get("armor", 0)), int(eq_s.get("ammo", 0)), int(eq_s.get("throws", 0)),
			int(eq_s.get("meds", 0)), int(round(float(eq_s.get("melee_cd", 0.0)) * 1000.0)),
			str(eq_s.get("melee_id", "")), str(eq_s.get("ranged_id", "")),
			str(eq_s.get("throwable_id", "")), str(eq_s.get("medkit_id", "")),
		])
	var iids: Array = world["items"].keys()
	iids.sort()
	for iid_v in iids:
		var iid: String = str(iid_v)
		var it: Dictionary = world["items"][iid]
		parts.append("I|%s|%.3f|%.3f|%s" % [iid, float(it["x"]), float(it["y"]), str(it.get("carriedBy", ""))])
	for agent in enemies:
		parts.append("E|%s|%.3f|%.3f|%.3f|%s|%d|%.2f|%.2f|%d|%d|%s" % [
			agent.id, agent.x, agent.y, agent.angle, agent.state, agent.alert_band(),
			agent.goal_x, agent.goal_y, agent.state_history.size(), agent.hp, str(agent.dead),
		])
	var lids: Array = lights.keys()
	lids.sort()
	for lid_v in lids:
		var lid: String = str(lid_v)
		var l: Dictionary = lights[lid]
		parts.append("L|%s|%.2f|%.2f|%s|%.2f|%s|%.0f" % [
			lid, float(l.get("x", 0.0)), float(l.get("y", 0.0)),
			str(bool(l.get("on", false))), float(l.get("intensity", 0.0)),
			str(l.get("kind", "")), float(l.get("range", 0.0)),
		])
	parts.append("M|%s" % _stable(mission.to_world_dict()))
	parts.append("ENV|N=%.4f|tide=%s|rem=%.3f|cd=%.3f|trig=%d|blackout=%s|off=%s|em=%s|elapsed=%.3f" % [
		env.noise_energy, str(env.tide_active), env.tide_remaining, env.tide_cooldown,
		env.tide_triggers, str(env.blackout_active),
		_join_sorted(env.rooms_off_ids()), _join_sorted(env.emergency_ids()), env.elapsed,
	])
	parts.append("ANOM_STATE|%s" % anomaly_engine.state_signature())
	parts.append("ANOM_LOG|%s" % anomaly_engine.log_signature())
	parts.append("TIMELINE|%d|%s" % [timeline_log.size(), _stable(timeline_log).sha256_text()])
	parts.append("THREAT|%d" % threat_events.size())
	parts.append("NOISE_ID|%d" % _next_noise_id)
	return "|".join(parts).sha256_text()


# =========================================================================
# 掉线停放 / 重连恢复（供 raid_room 断线宽限使用；保留实体与携带物，不参与在线判定）
# =========================================================================

func export_player(session_id: String) -> Dictionary:
	# 把玩家从在线世界摘出（不结算、不掉落携带物；携带物保持在原 carriedBy=sessionId）；
	# 保留 player_identity 预订 identityMark，避免宽限期内新玩家复用。
	if not world["players"].has(session_id):
		return {}
	var player: Dictionary = world["players"][session_id].duplicate(true)
	var snap: Dictionary = {
		"sessionId": session_id,
		"player": player,
		"battery": float(player_battery.get(session_id, 0.0)),
		"identityMark": int(player_identity.get(session_id, 0)),
		"invuln": float(invuln_timer.get(session_id, 0.0)),
		"rescue": float(rescue_progress.get(session_id, 0.0)),
		"step_timer": float(step_noise_timer.get(session_id, 0.0)),
		"equip": player_equip.get(session_id, {}).duplicate(true),
	}
	world["players"].erase(session_id)
	lights.erase("fl_%s" % session_id)
	player_battery.erase(session_id)
	player_equip.erase(session_id)
	invuln_timer.erase(session_id)
	rescue_progress.erase(session_id)
	step_noise_timer.erase(session_id)
	prev_positions.erase(session_id)
	timeline_log.append({"tick": tick, "event": "player_exported", "sessionId": session_id})
	return snap


func import_player(session_id: String, snap: Dictionary) -> bool:
	if snap.is_empty() or world["players"].has(session_id):
		return false
	var player: Dictionary = snap.get("player", {}).duplicate(true)
	if player.is_empty():
		return false
	world["players"][session_id] = player
	player_battery[session_id] = float(snap.get("battery", BAL.FLASHLIGHT_BATTERY_INIT))
	var snap_eq: Variant = snap.get("equip", null)
	if snap_eq is Dictionary and not (snap_eq as Dictionary).is_empty():
		player_equip[session_id] = (snap_eq as Dictionary).duplicate(true)
	else:
		player_equip[session_id] = _empty_equip()
	var mark: int = int(snap.get("identityMark", 0))
	if mark > 0:
		player_identity[session_id] = mark
	invuln_timer[session_id] = float(snap.get("invuln", 0.0))
	rescue_progress[session_id] = float(snap.get("rescue", 0.0))
	step_noise_timer[session_id] = float(snap.get("step_timer", 0.0))
	var pos := Vector2(float(player.get("x", 0.0)), float(player.get("y", 0.0)))
	prev_positions[session_id] = pos
	_set_flashlight_light(session_id, player, float(snap.get("battery", 0.0)), bool(player.get("flashlightOn", false)))
	timeline_log.append({"tick": tick, "event": "player_imported", "sessionId": session_id})
	return true


func discard_parked_player(snap: Dictionary) -> void:
	# 宽限过期：掉线玩家的携带物落在其最后位置并解除归属；identityMark 释放。
	if snap.is_empty():
		return
	var sid: String = str(snap.get("sessionId", ""))
	var player: Dictionary = snap.get("player", {})
	var px: float = float(player.get("x", 0.0))
	var py: float = float(player.get("y", 0.0))
	for iid in player.get("carrying", []):
		var item_id: String = str(iid)
		if world["items"].has(item_id):
			var it: Dictionary = world["items"][item_id]
			it["carriedBy"] = ""
			it["x"] = px
			it["y"] = py
			world["items"][item_id] = it
	if sid != "":
		player_identity.erase(sid)
		player_equip.erase(sid)
	timeline_log.append({"tick": tick, "event": "player_discarded", "sessionId": sid})


# =========================================================================
# 异常引擎宿主接口（duck-typed；见 anomaly_engine.gd set_host）
# =========================================================================

func item_holder(inst_id: String) -> String:
	if world["items"].has(inst_id):
		return str(world["items"][inst_id].get("carriedBy", ""))
	return ""


func get_lights() -> Array:
	var out: Array = []
	var lids: Array = lights.keys()
	lids.sort()
	for lid in lids:
		out.append(lights[lid].duplicate(true))
	return out


func set_aux_light(light_id: String, light_def: Dictionary) -> void:
	lights[light_id] = light_def.duplicate(true)


func remove_aux_light(light_id: String) -> void:
	lights.erase(light_id)


func fake_anchor(inst_id: String) -> Vector2:
	if item_meta.has(inst_id):
		var meta: Dictionary = item_meta[inst_id]
		if meta.get("fake_anchor", null) != null:
			return meta["fake_anchor"]
	if world["items"].has(inst_id):
		var it: Dictionary = world["items"][inst_id]
		return nearest_wall_point(float(it["x"]), float(it["y"]))
	return Vector2.ZERO


func nearest_wall_point(px: float, py: float) -> Vector2:
	var best := Vector2(px + 24.0, py)
	var best_dist: float = INF
	for w in map.get("walls", []):
		var p: Vector2 = MapGen.closest_point_on_segment(
			px, py, float(w["ax"]), float(w["ay"]), float(w["bx"]), float(w["by"])
		)
		var d: float = p.distance_to(Vector2(px, py))
		if d < best_dist:
			best_dist = d
			best = p
	var to_moss: Vector2 = Vector2(px, py) - best
	if to_moss.length() > 0.001:
		best = best + to_moss.normalized() * minf(24.0, to_moss.length() * 0.5)
	return best


func line_clear(ax: float, ay: float, bx: float, by: float) -> bool:
	return MapGen.line_clear(ax, ay, bx, by, _wall_lines)


# =========================================================================
# 内部辅助
# =========================================================================

func _player_ids() -> Array:
	var ids: Array = world["players"].keys()
	ids.sort()
	return ids


func _identity_in_use(mark: int) -> bool:
	for sid in player_identity.keys():
		if int(player_identity[sid]) == mark:
			return true
	return false


func _update_stances(inputs_by_player: Dictionary, pids: Array) -> void:
	for sid_v in pids:
		var sid: String = str(sid_v)
		var flags: int = 0
		if inputs_by_player.has(sid) and inputs_by_player[sid] is Dictionary:
			flags = int(inputs_by_player[sid].get("flags", 0))
		var st: int = BAL.STANCE_WALK
		if (flags & BAL.INPUT_FLAG_CROUCH) != 0:
			st = BAL.STANCE_CROUCH
		elif (flags & BAL.INPUT_FLAG_SPRINT) != 0:
			st = BAL.STANCE_SPRINT
		var p: Dictionary = world["players"][sid]
		p["stance"] = st
		world["players"][sid] = p


func _tick_equipment(dt: float, pids: Array) -> void:
	for sid_v in pids:
		var sid: String = str(sid_v)
		var eq: Dictionary = player_equip.get(sid, {})
		if eq.is_empty():
			continue
		for key in ["melee_cd", "ranged_cd", "throw_cd", "heal_cd"]:
			if float(eq.get(key, 0.0)) > 0.0:
				eq[key] = maxf(0.0, float(eq[key]) - dt)
		player_equip[sid] = eq


static func _empty_equip() -> Dictionary:
	return {
		"armor_id": "", "armor": 0, "armor_max": 0,
		"melee_id": "", "ranged_id": "", "throwable_id": "", "medkit_id": "",
		"ammo": 0, "ammo_max": 0, "throws": 0, "throws_max": 0, "meds": 0, "meds_max": 0,
		"melee_cd": 0.0, "ranged_cd": 0.0, "throw_cd": 0.0, "heal_cd": 0.0,
	}


static func _armor_band(armor: int) -> int:
	if armor <= 0:
		return 0
	return 1 if armor == 1 else 2


func _self_view(sid: String) -> Dictionary:
	var eq: Dictionary = player_equip.get(sid, {})
	return {
		"ammo": int(eq.get("ammo", 0)), "ammoMax": int(eq.get("ammo_max", 0)),
		"throws": int(eq.get("throws", 0)), "throwsMax": int(eq.get("throws_max", 0)),
		"meds": int(eq.get("meds", 0)), "medsMax": int(eq.get("meds_max", 0)),
		"armor": int(eq.get("armor", 0)), "armorMax": int(eq.get("armor_max", 0)),
		"melee": str(eq.get("melee_id", "")), "ranged": str(eq.get("ranged_id", "")),
		"throwable": str(eq.get("throwable_id", "")), "medkit": str(eq.get("medkit_id", "")),
		"meleeCd": snappedf(maxf(0.0, float(eq.get("melee_cd", 0.0))), 0.01),
		"rangedCd": snappedf(maxf(0.0, float(eq.get("ranged_cd", 0.0))), 0.01),
		"throwCd": snappedf(maxf(0.0, float(eq.get("throw_cd", 0.0))), 0.01),
		"healCd": snappedf(maxf(0.0, float(eq.get("heal_cd", 0.0))), 0.01),
	}


func _sanitize_inputs(inputs_by_player: Dictionary) -> Dictionary:
	var out: Dictionary = {}
	for sid in inputs_by_player.keys():
		var key: String = str(sid)
		if world["players"].has(key) and inputs_by_player[sid] is Dictionary:
			out[key] = inputs_by_player[sid]
	return out


func _make_raw_noise(sig_type: String, kind: String, intensity: float, px: float, py: float, origin: String, distortion: float, source: String) -> Dictionary:
	var out: Dictionary = {
		"type": sig_type, "origin": origin, "x": px, "y": py,
		"intensity": clampf(intensity, 0.0, 1.0), "kind": kind,
		"distortion": distortion, "tick": tick,
	}
	if source != "":
		out["source"] = source
	return out


func _to_bus_signal(n: Dictionary) -> Dictionary:
	var sig: Dictionary = {
		"type": str(n.get("type", "noise")),
		"origin": str(n.get("origin", "unknown")),
		"x": float(n.get("x", 0.0)),
		"y": float(n.get("y", 0.0)),
		"intensity": clampf(float(n.get("intensity", 0.0)), 0.0, 1.0),
		"kind": str(n.get("kind", "")),
		"distortion": float(n.get("distortion", 0.0)),
		"tick": tick,
	}
	if n.has("source"):
		sig["source"] = str(n["source"])
	if n.has("dir_offset"):
		sig["dir_offset"] = int(n["dir_offset"])
	if bool(n.get("tide_replay", false)):
		sig["tide_replay"] = true
	return sig


func _observer_dict(session_id: String) -> Dictionary:
	var p: Dictionary = world["players"][session_id]
	var battery: float = float(player_battery.get(session_id, 0.0))
	var on: bool = bool(p.get("flashlightOn", false)) and battery > 0.0
	return {
		"id": session_id,
		"x": float(p.get("x", 0.0)),
		"y": float(p.get("y", 0.0)),
		"angle": float(p.get("angle", 0.0)),
		"nearRadius": BAL.NEAR_RADIUS,
		"farRadius": BAL.FAR_RADIUS,
		"aimRange": BAL.AIM_RANGE,
		"aimConeDeg": BAL.AIM_CONE_DEG,
		"flashlightOn": on,
		"flashlightRange": _flashlight_range_for_battery(battery),
		"flashlightConeDeg": BAL.FLASHLIGHT_CONE_DEG,
	}


func _active_lights_array() -> Array:
	var out: Array = []
	var lids: Array = lights.keys()
	lids.sort()
	for lid in lids:
		var l: Dictionary = lights[lid]
		if bool(l.get("on", false)):
			out.append(l)
	return out


func _enemy_by_id(enemy_id: String):
	for agent in enemies:
		if agent.id == enemy_id:
			return agent
	return null


static func _direction_band_from_angle(angle: float) -> int:
	var band: int = int(round(angle / (PI / 4.0))) % 8
	if band < 0:
		band += 8
	return band


static func _direction_band(dx: float, dy: float) -> int:
	if absf(dx) <= 0.0001 and absf(dy) <= 0.0001:
		return 0
	return _direction_band_from_angle(atan2(dy, dx))


func _entity_view(kind: String, entity_id: String, band: int) -> Dictionary:
	match kind:
		"player":
			var p: Dictionary = world["players"][entity_id]
			var silhouette: String = "pose_stand" if int(p.get("healthBand", 2)) > 0 else "pose_down"
			# TODO(engineering-lead, T5-S2-SIL)：pose_trapped 与六类手势仍由 silhouette 层（Sprint1）权威状态产出。
			var stub: Dictionary = Protocol.make_silhouette_stub(
				entity_id, float(p.get("x", 0.0)), float(p.get("y", 0.0)), silhouette,
				_direction_band_from_angle(float(p.get("angle", 0.0))), int(player_identity.get(entity_id, 0)), band
			)
			if band == Protocol.BAND_FULL:
				stub["surface"] = "floor"
				stub["cue"] = ""
				stub["healthBand"] = int(p.get("healthBand", 2))
				stub["flashlightOn"] = bool(p.get("flashlightOn", false))
				stub["alertBand"] = 0
				stub["stance"] = int(p.get("stance", 0))
				stub["armorBand"] = int(p.get("armorBand", 0))
				var carrying: Array = p.get("carrying", [])
				stub["carrying"] = carrying.duplicate()
			return stub
		"enemy":
			var agent = _enemy_by_id(entity_id)
			var ex: float = 0.0
			var ey: float = 0.0
			var e_angle: float = 0.0
			var e_alert: int = 0
			if agent != null:
				ex = agent.x
				ey = agent.y
				e_angle = agent.angle
				e_alert = agent.alert_band()
			var stub_e: Dictionary = Protocol.make_silhouette_stub(
				entity_id, ex, ey, "pose_stand", _direction_band_from_angle(e_angle), 0, band
			)
			if band == Protocol.BAND_FULL:
				stub_e["surface"] = "floor"
				stub_e["cue"] = ""
				stub_e["healthBand"] = 0
				stub_e["flashlightOn"] = false
				stub_e["alertBand"] = e_alert
				stub_e["dead"] = agent.dead if agent != null else false
				stub_e["carrying"] = []
			return stub_e
		"item":
			var it: Dictionary = world["items"][entity_id]
			var meta: Dictionary = item_meta.get(entity_id, {})
			var stub_i: Dictionary = Protocol.make_silhouette_stub(
				entity_id, float(it.get("x", 0.0)), float(it.get("y", 0.0)), "pose_stand", 0, 0, band
			)
			if band == Protocol.BAND_FULL:
				stub_i["surface"] = str(meta.get("surface", it.get("surface", "floor")))
				stub_i["cue"] = str(meta.get("cue", ""))
				stub_i["healthBand"] = 0
				stub_i["flashlightOn"] = false
				stub_i["alertBand"] = 0
				stub_i["carrying"] = []
			return stub_i
	return {}


func _public_noise(ev: Dictionary, listener: Variant) -> Dictionary:
	var band: int = 0
	if listener != null:
		var lpos: Vector2 = listener
		band = _direction_band(float(ev.get("x", 0.0)) - lpos.x, float(ev.get("y", 0.0)) - lpos.y)
	band = ((band + int(ev.get("dir_offset", 0))) % 8 + 8) % 8
	return {
		"t": Protocol.MSG_NOISE,
		"id": int(ev.get("id", 0)),
		"tick": int(ev.get("tick", tick)),
		"directionBand": band,
		"intensity": float(ev.get("intensity", 0.0)),
		"kind": str(ev.get("kind", "")),
		"distortion": float(ev.get("distortion", 0.0)),
	}


func _nearest_listener_pos(pos: Vector2) -> Variant:
	var pids: Array = _player_ids()
	if pids.is_empty():
		return null
	var best := Vector2.ZERO
	var best_dist: float = INF
	for sid_v in pids:
		var p: Dictionary = world["players"][str(sid_v)]
		var pp := Vector2(float(p.get("x", 0.0)), float(p.get("y", 0.0)))
		var d: float = pp.distance_to(pos)
		if d < best_dist:
			best_dist = d
			best = pp
	return best


func _sync_world_lights() -> void:
	world["lights"] = lights.duplicate(true)


func _fail(reason: String) -> Dictionary:
	return {"ok": false, "reason": reason}


static func _join_sorted(arr) -> String:
	var list: Array = []
	for v in arr:
		list.append(str(v))
	list.sort()
	return ",".join(list)


static func _stable(value) -> String:
	if value is Dictionary:
		var keys: Array = value.keys()
		keys.sort()
		var parts: Array = []
		for k in keys:
			parts.append("%s:%s" % [str(k), _stable(value[k])])
		return "{" + ",".join(parts) + "}"
	if value is Array:
		var parts_a: Array = []
		for item in value:
			parts_a.append(_stable(item))
		return "[" + ",".join(parts_a) + "]"
	if value is float:
		return "%.4f" % float(value)
	if value is bool:
		return "true" if value else "false"
	return str(value)
