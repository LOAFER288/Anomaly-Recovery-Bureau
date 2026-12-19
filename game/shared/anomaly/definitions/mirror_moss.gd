# mirror_moss.gd
# 职责：镜苔（Mirror Moss）异常定义与纯函数规则（graybox-mvp-spec.md §4.3）。
#   规则：放置在地面时，被**真实光源**（kind ∈ {flashlight, fluorescent, emergency}，非 fake）
#   照到（距离≤range、锥内、光→苔视线无墙挡）连续蓄能 MOSS_CHARGE_S=0.5s 后，
#   在生成时写入的 fakeAnchor（距苔 ≤64u、同房）点亮假光源：
#   lightId="fake_<instId>"，kind="fake"（对外 payload 由 RaidSim 映射为 fluorescent），
#   全向、range=160u、intensity=0.6，注册进权威 lights（参与 compute_band 与听伥 AI）。
#   断光后余辉 MOSS_LINGER_S=2s 熄灭；熄灭后冷却 MOSS_COOLDOWN_S=6s 内不再点亮；
#   被携带时强制不触发/熄灭且冷却照走。
#   状态切换产出可观察 cue 信号（SignalBus type="lightChange"，kind="moss_fake"/"moss_fake_off"）。
# 依赖：res://game/shared/balance.gd；宿主接口经 ctx["host"] 注入（见 anomaly_engine.set_host；
#   本定义额外使用 host.fake_anchor(inst_id) -> Vector2）。
# 纯函数：是（全部 static；状态由 engine 持有并通过 ctx 传入）。
# 单测：tests/integration/raid_sim_poc.gd（蓄能/点亮/余辉/冷却/携带关闭/band/听伥诱导）。

extends RefCounted

const BAL = preload("res://game/shared/balance.gd")

const KIND: String = "mirror_moss"
const FAKE_LIGHT_KIND: String = "fake"
const FAKE_LIGHT_PREFIX: String = "fake_"
const COOLDOWN_GROUP: String = "mirror_moss:fake"


static func display_name() -> String:
	return "镜苔"


static func attributes() -> Dictionary:
	# 规范 §3.4 / §9.2 最终值
	return {
		"researchValue": 25,
		"economicValue": 4,
		"mass": 1.5,
		"transportRequirement": 1,
		"signalFootprint": 1,
		"fragility": 0.1,
		"containmentRule": "",
	}


static func triggers() -> Array:
	return [
		{"condition": "litByRealLight", "threshold_m": 0.0, "cooldown_s": BAL.MOSS_COOLDOWN_S},
	]


static func behavior_rules() -> Array:
	return [
		{"if": "on ground and illuminated by a real light (not fake) for 0.5s", "then": "register fake light (kind=fake, range=160, intensity=0.6) at fakeAnchor"},
		{"if": "real light leaves", "then": "linger 2s then remove fake light, start 6s cooldown"},
		{"if": "carried by a player", "then": "force off, cooldown keeps ticking"},
	]


static func make_state() -> Dictionary:
	return {
		"active": true,
		"in_area": true,
		"out_of_area_time": 0.0,
		"lit_time": 0.0,
		"on": false,
		"linger_timer": 0.0,
		"cooldown_timer": 0.0,
		"fake_light_id": "",
		"fake_anchor_x": 0.0,
		"fake_anchor_y": 0.0,
		"activation_count": 0,
	}


static func modify_signal(_ctx, sig):
	return sig


static func on_signal(_ctx, _sig) -> Array:
	return []


static func on_tick(ctx) -> Array:
	var state: Dictionary = ctx["state"]
	if not bool(state.get("active", true)):
		return []
	var host: Variant = ctx.get("host")
	if host == null:
		return []  # 未注入宿主：安全降级为空操作
	var dt: float = float(ctx["dt"])
	var inst: Dictionary = ctx["instance"]
	var inst_id: String = str(inst["id"])
	var emitted: Array = []
	var held: bool = str(host.item_holder(inst_id)) != ""
	var lit: bool = (not held) and _illuminated(host, inst)

	# 冷却计时（仅在熄灭时递减）
	if not bool(state.get("on", false)) and float(state.get("cooldown_timer", 0.0)) > 0.0:
		state["cooldown_timer"] = maxf(0.0, float(state["cooldown_timer"]) - dt)

	if lit:
		state["lit_time"] = float(state.get("lit_time", 0.0)) + dt
	else:
		state["lit_time"] = 0.0

	if bool(state.get("on", false)):
		if lit:
			state["linger_timer"] = BAL.MOSS_LINGER_S
		else:
			state["linger_timer"] = float(state.get("linger_timer", 0.0)) - dt
			if held or float(state["linger_timer"]) <= 0.0:
				_turn_off(host, state, inst, inst_id, ctx, emitted, BAL.MOSS_COOLDOWN_S)
	else:
		if lit and float(state.get("cooldown_timer", 0.0)) <= 0.0 and float(state.get("lit_time", 0.0)) >= BAL.MOSS_CHARGE_S:
			_turn_on(host, state, inst, inst_id, ctx, emitted)
	return emitted


static func _illuminated(host, inst: Dictionary) -> bool:
	var ix: float = float(inst["x"])
	var iy: float = float(inst["y"])
	var lights: Array = host.get_lights()
	for light in lights:
		if not bool(light.get("on", false)):
			continue
		var kind: String = str(light.get("kind", ""))
		if kind == FAKE_LIGHT_KIND:
			continue  # 假光源不触发镜苔（防级联）
		if float(light.get("intensity", 0.0)) <= 0.0:
			continue
		var lx: float = float(light.get("x", 0.0))
		var ly: float = float(light.get("y", 0.0))
		var dx: float = ix - lx
		var dy: float = iy - ly
		var dist: float = sqrt(dx * dx + dy * dy)
		if dist > float(light.get("range", 0.0)):
			continue
		var cone: float = float(light.get("coneDeg", 0.0))
		if cone > 0.0 and cone < 360.0:
			var rel: float = atan2(dy, dx) - float(light.get("angle", 0.0))
			rel = atan2(sin(rel), cos(rel))
			if absf(rel) > deg_to_rad(cone) * 0.5:
				continue
		if not bool(host.line_clear(lx, ly, ix, iy)):
			continue
		return true
	return false


static func _anchor_for(host, inst_id: String, inst: Dictionary) -> Vector2:
	var a: Variant = host.fake_anchor(inst_id)
	if a is Vector2:
		return a
	return Vector2(float(inst["x"]) + 24.0, float(inst["y"]))


static func _turn_on(host, state: Dictionary, inst: Dictionary, inst_id: String, ctx: Dictionary, emitted: Array) -> void:
	var anchor: Vector2 = _anchor_for(host, inst_id, inst)
	var fake_id: String = FAKE_LIGHT_PREFIX + inst_id
	host.set_aux_light(fake_id, {
		"id": fake_id,
		"x": anchor.x,
		"y": anchor.y,
		"angle": 0.0,
		"coneDeg": 0.0,
		"range": BAL.MOSS_FAKE_LIGHT_RANGE,
		"on": true,
		"intensity": BAL.MOSS_FAKE_LIGHT_INTENSITY,
		"kind": FAKE_LIGHT_KIND,
	})
	state["on"] = true
	state["fake_light_id"] = fake_id
	state["fake_anchor_x"] = anchor.x
	state["fake_anchor_y"] = anchor.y
	state["linger_timer"] = BAL.MOSS_LINGER_S
	state["activation_count"] = int(state.get("activation_count", 0)) + 1
	emitted.append({
		"type": "lightChange", "kind": "moss_fake", "origin": inst_id,
		"x": anchor.x, "y": anchor.y, "intensity": BAL.MOSS_FAKE_LIGHT_INTENSITY,
		"tick": int(ctx["tick"]), "source": "anomaly:mirror_moss",
	})


static func _turn_off(host, state: Dictionary, inst: Dictionary, inst_id: String, ctx: Dictionary, emitted: Array, cooldown_s: float) -> void:
	var fake_id: String = FAKE_LIGHT_PREFIX + inst_id
	if str(state.get("fake_light_id", "")) != "":
		fake_id = str(state["fake_light_id"])
	host.remove_aux_light(fake_id)
	state["on"] = false
	state["fake_light_id"] = ""
	state["linger_timer"] = 0.0
	state["cooldown_timer"] = cooldown_s
	state["lit_time"] = 0.0
	emitted.append({
		"type": "lightChange", "kind": "moss_fake_off", "origin": inst_id,
		"x": float(inst["x"]), "y": float(inst["y"]), "intensity": 0.0,
		"tick": int(ctx["tick"]), "source": "anomaly:mirror_moss",
	})
