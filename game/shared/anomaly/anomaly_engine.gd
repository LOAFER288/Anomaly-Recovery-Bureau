# anomaly_engine.gd
# 职责：数据驱动异常规则引擎。按固定顺序推进实例（tick 更新 → 逐层级处理 SignalBus 信号），
#   负责冷却组共享、脱离区域衰减、修改器/反应器分派、信号日志与确定性签名。
# 依赖：res://game/shared/signal_bus.gd、res://game/shared/anomaly/anomaly_constants.gd。
#   不依赖 Node/SceneTree/Time/OS/randi()/网络；RNG 由 step() 显式注入。
# 纯函数：否（持有实例状态），但同种子 + 同输入序列 + 同起始状态结果完全确定。
# 单测：tests/integration/anomaly_poc.gd（确定性、回声罐、噤声偶、级联有界、冷却共享、脱离区域、可扩展）。
# 扩展方式：新增异常只新增定义文件 + registry 一行；本引擎不改。
# TODO(engineering-lead, T5-S2-ANOMALY)：组合规则（synergies/conflicts，冲突优先）尚未实现；
#   异常与 AI/物品/电力系统的联动只通过 SignalBus 类型扩展，具体消费者在 S1-10 之后接入。

extends RefCounted

const SignalBus = preload("res://game/shared/signal_bus.gd")
const Constants = preload("res://game/shared/anomaly/anomaly_constants.gd")

var definitions: Dictionary = {}   # def_id -> definition Dictionary
var instances: Dictionary = {}     # inst_id -> {id, def_id, x, y, state}
var group_cooldowns: Dictionary = {}  # group -> remaining seconds
var active_area: Dictionary = {}   # {x, y, w, h}；空表示全部在区域内
var signal_log: Array = []
var suppressed_total: int = 0
# Sprint2 向后兼容扩展：可选宿主（由 RaidSim 注入，默认 null 不影响既有行为）。
#   宿主鸭子类型接口：get_lights() -> Array、set_aux_light(id, light) -> void、
#   remove_aux_light(id) -> void、nearest_wall_point(x, y) -> Vector2、
#   line_clear(ax, ay, bx, by) -> bool、item_holder(inst_id) -> String。
#   定义通过 ctx["host"] 访问；未注入时依赖宿主的定义（镜苔/浮石）安全降级为空操作。
var host = null

var _tick: int = 0
var _dt: float = 0.0
var _rng = null


func _init(defs: Array = []) -> void:
	for d in defs:
		if d is Dictionary and d.has("id"):
			definitions[str(d["id"])] = d


func set_host(h) -> void:
	host = h


func add_instance(inst_id: String, def_id: String, x: float, y: float) -> bool:
	if not definitions.has(def_id) or instances.has(inst_id):
		return false
	var def: Dictionary = definitions[def_id]
	var state: Dictionary = {}
	if def.has("make_state"):
		state = def["make_state"].call()
	instances[inst_id] = {"id": inst_id, "def_id": def_id, "x": x, "y": y, "state": state}
	return true


func set_instance_position(inst_id: String, x: float, y: float) -> void:
	if instances.has(inst_id):
		instances[inst_id]["x"] = x
		instances[inst_id]["y"] = y


func get_instance_state(inst_id: String) -> Dictionary:
	if not instances.has(inst_id):
		return {}
	return instances[inst_id]["state"]


func set_active_area(x: float, y: float, w: float, h: float) -> void:
	active_area = {"x": x, "y": y, "w": w, "h": h}


func clear_active_area() -> void:
	active_area = {}


func get_group_cooldown(group: String) -> float:
	return float(group_cooldowns.get(group, 0.0))


func set_group_cooldown(group: String, seconds: float) -> void:
	if group == "":
		return
	group_cooldowns[group] = max(float(group_cooldowns.get(group, 0.0)), seconds)


func step(bus, tick: int, dt: float, rng, emit_filter = null) -> void:
	# 每 tick 固定顺序：冷却/区域更新 → on_tick 产出 → 逐级联层处理已入队信号。
	# emit_filter（S4-1，可空）：on_tick 产出的信号在入总线前先过该 Callable（如回声潮放大/重播排程），
	#   使异常引擎内部噪声与玩家原始噪声遵循同一条潮规则；未传时行为与旧版完全一致。
	_tick = tick
	_dt = dt
	_rng = rng
	bus.ensure_tick(tick)
	_update_group_cooldowns(dt)
	_update_area(dt)
	var ids: Array = _sorted_instance_ids()
	for inst_id in ids:
		var inst: Dictionary = instances[inst_id]
		var def: Dictionary = definitions[inst["def_id"]]
		if not bool(inst["state"].get("active", true)):
			continue
		if def.has("on_tick"):
			var emitted: Array = def["on_tick"].call(_ctx(inst, def, bus))
			for sig in emitted:
				var norm: Dictionary = _normalize(sig)
				if emit_filter != null:
					norm = _normalize(emit_filter.call(norm))
				bus.push(norm, 0)
	for depth in range(0, int(bus.max_cascade_depth) + 1):
		var layer: Array = bus.pop_layer(depth)
		for sig in layer:
			_process_signal(sig, depth, bus)


func log_signature() -> String:
	var parts: Array = [str(signal_log.size())]
	for e in signal_log:
		parts.append("%d|%d|%s|%s|%s|%.2f|%.2f|%.4f|%s" % [
			int(e.get("tick", 0)), int(e.get("depth", 0)), str(e.get("type", "")),
			str(e.get("kind", "")), str(e.get("origin", "")),
			float(e.get("x", 0.0)), float(e.get("y", 0.0)), float(e.get("intensity", 0.0)),
			str(e.get("orig_type", "")),
		])
	return "|".join(parts).sha256_text()


func state_signature() -> String:
	var parts: Array = ["tick=%d" % _tick, "suppressed=%d" % suppressed_total]
	var ids: Array = _sorted_instance_ids()
	for inst_id in ids:
		var inst: Dictionary = instances[inst_id]
		parts.append("%s@%s:pos=%.3f,%.3f:state=%s" % [
			str(inst_id), str(inst["def_id"]), float(inst["x"]), float(inst["y"]), _stable(inst["state"]),
		])
	var groups: Array = group_cooldowns.keys()
	groups.sort()
	for g in groups:
		parts.append("cd[%s]=%.4f" % [str(g), float(group_cooldowns[g])])
	return "|".join(parts)


func _process_signal(sig: Dictionary, depth: int, bus) -> void:
	var ids: Array = _sorted_instance_ids()
	var current: Dictionary = sig
	# 1) 修改器链：范围衰减 / 语音抑制。返回 null 表示信号被抑制。
	for inst_id in ids:
		var inst: Dictionary = instances[inst_id]
		if not bool(inst["state"].get("active", true)):
			continue
		var def: Dictionary = definitions[inst["def_id"]]
		if not def.has("modify_signal"):
			continue
		var modified = def["modify_signal"].call(_ctx(inst, def, bus), current)
		if modified == null:
			suppressed_total += 1
			_log({
				"tick": _tick, "type": "suppressed", "kind": "", "origin": str(inst_id),
				"x": float(sig.get("x", 0.0)), "y": float(sig.get("y", 0.0)), "intensity": 0.0,
				"orig_type": str(sig.get("type", "")), "depth": depth,
			})
			return
		if modified is Dictionary:
			current = modified
	# 2) 记录最终信号（供断言/回放/确定性签名）。
	_log({
		"tick": int(current.get("tick", _tick)), "type": str(current.get("type", "")),
		"kind": str(current.get("kind", "")), "origin": str(current.get("origin", "")),
		"x": float(current.get("x", 0.0)), "y": float(current.get("y", 0.0)),
		"intensity": float(current.get("intensity", 0.0)), "depth": depth,
		"distortion": float(current.get("distortion", 0.0)),
		"tide_replay": bool(current.get("tide_replay", false)),
		"dir_offset": int(current.get("dir_offset", 0)),
	})
	# 3) 反应器：产出新信号统一推入 depth+1，由 bus 做深度上限校验。
	for inst_id in ids:
		var inst: Dictionary = instances[inst_id]
		if not bool(inst["state"].get("active", true)):
			continue
		var def: Dictionary = definitions[inst["def_id"]]
		if not def.has("on_signal"):
			continue
		var emitted: Array = def["on_signal"].call(_ctx(inst, def, bus), current)
		for new_sig in emitted:
			bus.push(_normalize(new_sig), depth + 1)


func _ctx(inst: Dictionary, def: Dictionary, bus) -> Dictionary:
	return {
		"engine": self, "instance": inst, "state": inst["state"], "def": def, "bus": bus,
		"tick": _tick, "dt": _dt, "rng": _rng, "host": host,
		"units_per_meter": Constants.UNITS_PER_METER,
		"group_cooldown": get_group_cooldown(str(def.get("cooldown_group", ""))),
	}


func _normalize(sig: Dictionary) -> Dictionary:
	var out: Dictionary = sig.duplicate(true)
	if not out.has("type"):
		out["type"] = SignalBus.TYPE_NOISE
	if not out.has("origin"):
		out["origin"] = "unknown"
	if not out.has("x"):
		out["x"] = 0.0
	if not out.has("y"):
		out["y"] = 0.0
	if not out.has("intensity"):
		out["intensity"] = 0.0
	if not out.has("kind"):
		out["kind"] = ""
	if not out.has("tick"):
		out["tick"] = _tick
	out["intensity"] = clampf(float(out["intensity"]), 0.0, 1.0)
	return out


func _log(entry: Dictionary) -> void:
	signal_log.append(entry)


func _sorted_instance_ids() -> Array:
	var ids: Array = instances.keys()
	ids.sort()
	return ids


func _update_group_cooldowns(dt: float) -> void:
	var keys: Array = group_cooldowns.keys()
	keys.sort()
	for k in keys:
		var remaining: float = float(group_cooldowns[k]) - dt
		if remaining <= 0.0:
			group_cooldowns.erase(k)
		else:
			group_cooldowns[k] = remaining


func _update_area(dt: float) -> void:
	var ids: Array = _sorted_instance_ids()
	for inst_id in ids:
		var inst: Dictionary = instances[inst_id]
		var def: Dictionary = definitions[inst["def_id"]]
		var state: Dictionary = inst["state"]
		var inside: bool = true
		if not active_area.is_empty():
			var ax: float = float(active_area.get("x", 0.0))
			var ay: float = float(active_area.get("y", 0.0))
			var aw: float = float(active_area.get("w", 0.0))
			var ah: float = float(active_area.get("h", 0.0))
			var ix: float = float(inst["x"])
			var iy: float = float(inst["y"])
			inside = ix >= ax and ix <= ax + aw and iy >= ay and iy <= ay + ah
		state["in_area"] = inside
		if inside:
			state["out_of_area_time"] = 0.0
			state["active"] = true
		else:
			var out_time: float = float(state.get("out_of_area_time", 0.0)) + dt
			state["out_of_area_time"] = out_time
			var limit: float = float(def.get("decay_out_of_area_seconds", Constants.OUT_OF_AREA_DECAY_SECONDS))
			state["active"] = out_time < limit


static func _stable(value) -> String:
	if value is Dictionary:
		var keys: Array = value.keys()
		keys.sort()
		var parts: Array = []
		for k in keys:
			parts.append("%s:%s" % [str(k), _stable(value[k])])
		return "{" + ",".join(parts) + "}"
	if value is Array:
		var parts: Array = []
		for item in value:
			parts.append(_stable(item))
		return "[" + ",".join(parts) + "]"
	if value is float:
		return "%.4f" % float(value)
	if value is bool:
		return "true" if value else "false"
	return str(value)
