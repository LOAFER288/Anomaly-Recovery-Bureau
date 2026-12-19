# negative_mass_stone.gd
# 职责：浮石（Negative-Mass Stone）异常定义与纯函数规则（graybox-mvp-spec.md §4.4）。
#   规则：携带状态下每 5s 发出 1 条 noise（kind="resonance"，位置=持有者/浮石位置，origin=浮石实例 id）：
#   intensity = clamp(BASE + RAMP × n, 0, MAX)，n = 本次连续携带期间已发出的次数（0 起）：
#   0.30 / 0.40 / 0.50 / 0.60 / 0.70 / 0.80（封顶，30s+ 保持 0.80）。
#   放下 / 掉落 / 换手 → 计时与 n 立即清零，5s 后从 0.30 重新开始。
#   另两条规则属于移动/负重结算，由 RaidSim 移速修正阶段实施（同一 balance 常量）：
#     - 携带者移速 ×1.20（FLOAT_SPEED_MULT，乘在移速公式最外层）；mass=0（不占重量仍占 1 槽）
#     - 静置地面时 64u（2m）内玩家 W_eff ×0.5（FLOAT_AURA_WEIGHT_MULT，只影响移速）
# 依赖：res://game/shared/balance.gd；宿主经 ctx["host"] 注入（item_holder 查询持有者）。
# 纯函数：是（全部 static；状态由 engine 持有并通过 ctx 传入）。
# 单测：tests/integration/raid_sim_poc.gd（+20% / 共振序列与清零 / 2m 减负）。

extends RefCounted

const BAL = preload("res://game/shared/balance.gd")

const KIND: String = "negative_mass_stone"


static func display_name() -> String:
	return "浮石"


static func attributes() -> Dictionary:
	# 规范 §3.4 / §9.2 最终值（mass=0.0）
	return {
		"researchValue": 30,
		"economicValue": 6,
		"mass": 0.0,
		"transportRequirement": 1,
		"signalFootprint": 2,
		"fragility": 0.2,
		"containmentRule": "",
	}


static func triggers() -> Array:
	return [
		{"condition": "carriedInterval", "threshold_m": 0.0, "cooldown_s": BAL.FLOAT_RESONANCE_INTERVAL_S},
		{"condition": "groundWeightAura", "threshold_m": BAL.FLOAT_AURA_RADIUS / BAL.UNITS_PER_METER, "cooldown_s": 0.0},
	]


static func behavior_rules() -> Array:
	return [
		{"if": "carried", "then": "carrier move speed x1.20 (resolved in RaidSim movement modifier); mass=0"},
		{"if": "carried, every 5s", "then": "emit noise(kind=resonance, intensity=clamp(0.30+0.10*n, 0, 0.80))"},
		{"if": "dropped / handed over", "then": "reset carry timer and n"},
		{"if": "on ground", "then": "players within 64u have W_eff x0.5 for move speed (resolved in RaidSim)"},
	]


static func make_state() -> Dictionary:
	return {
		"active": true,
		"in_area": true,
		"out_of_area_time": 0.0,
		"carried": false,
		"carrier": "",
		"carry_timer": 0.0,
		"resonance_n": 0,
		"last_intensity": 0.0,
	}


static func modify_signal(_ctx, sig):
	return sig


static func on_signal(_ctx, _sig) -> Array:
	return []


static func resonance_intensity(n: int) -> float:
	return clampf(BAL.FLOAT_RESONANCE_BASE + BAL.FLOAT_RESONANCE_RAMP * float(n), 0.0, BAL.FLOAT_RESONANCE_MAX)


static func on_tick(ctx) -> Array:
	var state: Dictionary = ctx["state"]
	if not bool(state.get("active", true)):
		return []
	var dt: float = float(ctx["dt"])
	var inst: Dictionary = ctx["instance"]
	var inst_id: String = str(inst["id"])
	var host: Variant = ctx.get("host")
	var holder: String = "" if host == null else str(host.item_holder(inst_id))
	if holder == "":
		state["carried"] = false
		state["carrier"] = ""
		state["carry_timer"] = 0.0
		state["resonance_n"] = 0
		state["last_intensity"] = 0.0
		return []
	if str(state.get("carrier", "")) != holder:
		# 换手：立即清零重新累计
		state["carrier"] = holder
		state["carry_timer"] = 0.0
		state["resonance_n"] = 0
		state["last_intensity"] = 0.0
	state["carried"] = true
	state["carry_timer"] = float(state.get("carry_timer", 0.0)) + dt
	var emitted: Array = []
	while float(state["carry_timer"]) >= BAL.FLOAT_RESONANCE_INTERVAL_S:
		state["carry_timer"] = float(state["carry_timer"]) - BAL.FLOAT_RESONANCE_INTERVAL_S
		var n: int = int(state.get("resonance_n", 0))
		var intensity: float = resonance_intensity(n)
		state["resonance_n"] = n + 1
		state["last_intensity"] = intensity
		emitted.append({
			"type": "noise",
			"origin": inst_id,
			"x": float(inst["x"]),
			"y": float(inst["y"]),
			"intensity": intensity,
			"kind": "resonance",
			"source": "anomaly:negative_mass_stone",
			"tick": int(ctx["tick"]),
		})
	return emitted
