# prediction.gd
# 职责：客户端本地预测 + 和解（reconciliation）实现。本地玩家用与服务端同一个
#   ArbStep.step 立即推进；保存未确认输入队列（上限 64）；收到权威快照后回滚到权威状态
#   并重放未确认输入；误差 < SMOOTH_THRESHOLD 平滑吸收，否则硬校正。
# 依赖：res://game/shared/{protocol,world_state,step,rng,balance}.gd；不引用 server/。
# 纯函数：否（RefCounted 状态机；移动推进依赖共享纯函数 step）。
# 单测：tests/integration/run_prediction_poc.sh（确定性 / 和解收敛 / 远端插值）、
#   tests/integration/run_prediction_wall_poc.sh（S3：带 colliders 的贴墙滑行收敛）。
# 说明：只预测本地玩家位置/朝向；远端、异常、AI、灯权威状态一律不预测。
# S3-1 接入（ADR-005）：set_colliders(roomStatic.colliders) 注入碰撞；负重移速用
#   ArbBalance 常量按携带物本地重算（与服务端 _update_carry_modifiers 同式，省略浮石静置光环，
#   由和解吸收差异）；客户端仅在 phase=="active" 时预测，其余阶段 reset_to 跟随权威。
# TODO(engineering-lead, S1-7)：输入重发窗口与预测回滚的 rng 状态同步（当前 step 移动阶段不消费 rng）。

extends RefCounted

const ArbProtocol = preload("res://game/shared/protocol.gd")
const ArbWorldState = preload("res://game/shared/world_state.gd")
const ArbStep = preload("res://game/shared/step.gd")
const ArbRng = preload("res://game/shared/rng.gd")
const BAL = preload("res://game/shared/balance.gd")

const PENDING_LIMIT: int = 64
const SMOOTH_THRESHOLD: float = 0.05
const SMOOTH_RATE: float = 0.2

var session_id: String = ""
var dt: float = ArbProtocol.FIXED_DT
var rng_seed: int = 1
var pending_inputs: Array = []
var predicted_world: Dictionary = {}
var colliders: Array = []
var visual_offset: Vector2 = Vector2.ZERO
var smooth_count: int = 0
var hard_count: int = 0
var last_ack_seq: int = -1
var last_authority_tick: int = -1


func _init(p_session_id: String, spawn_x: float, spawn_y: float, p_seed: int = 1) -> void:
	session_id = p_session_id
	dt = ArbProtocol.FIXED_DT
	rng_seed = p_seed
	predicted_world = ArbWorldState.make_world(p_seed)
	predicted_world["colliders"] = []
	predicted_world["players"][session_id] = ArbWorldState.make_player(session_id, spawn_x, spawn_y)


func set_colliders(list: Array) -> void:
	# 注入 roomStatic 的 AABB 碰撞体（与可见性/服务端同一份几何，含 16u 墙厚）。
	colliders = list.duplicate(true)
	predicted_world["colliders"] = colliders


static func kind_of(item_id: String) -> String:
	# 物品 id 形如 item_<kind> 或 item_<kind>_<n>（与服务端 item_meta 对应）。
	for k in BAL.ITEM_MASS.keys():
		var ks: String = str(k)
		if item_id == "item_" + ks or item_id.begins_with("item_" + ks + "_"):
			return ks
	return ""


static func speed_mult_for(carrying: Array, health_band: int) -> float:
	# 与服务端 _update_carry_modifiers 同式（负重减速 + 持浮石 ×1.2；倒地 0）。
	if health_band <= 0:
		return 0.0
	var w_raw: float = 0.0
	var holds_stone: bool = false
	for iid in carrying:
		var kind: String = kind_of(str(iid))
		if kind == "":
			continue
		w_raw += float(BAL.ITEM_MASS.get(kind, 0.0))
		if kind == "negative_mass_stone":
			holds_stone = true
	var mult: float = 1.0 - BAL.WEIGHT_SLOW_K * clampf(w_raw, 0.0, BAL.CARRY_CAP_KG) / BAL.CARRY_CAP_KG
	if holds_stone:
		mult *= BAL.FLOAT_SPEED_MULT
	return mult


func reset_to(x: float, y: float, ack_seq: int = -1) -> void:
	# 非 active 阶段（prepare/extracting/settled）不预测：位置直接跟随权威并丢弃已确认输入。
	last_ack_seq = ack_seq
	var remaining: Array = []
	for inp in pending_inputs:
		if int(inp.get("seq", -1)) > ack_seq:
			remaining.append(inp)
	pending_inputs = remaining
	visual_offset = Vector2.ZERO
	var pl: Dictionary = predicted_world["players"].get(session_id, ArbWorldState.make_player(session_id, x, y))
	pl["x"] = x
	pl["y"] = y
	pl["speedMult"] = 0.0
	predicted_world["players"][session_id] = pl


func local_position() -> Vector2:
	return _pos_of(predicted_world)


func render_position() -> Vector2:
	# 渲染位置 = 预测位置 + 平滑吸收残差（硬校正时残差清零）。
	return local_position() + visual_offset


func pending_count() -> int:
	return pending_inputs.size()


func apply_input(input: Dictionary) -> Vector2:
	# 本地立即推进（不等待服务端）。input 需含 seq 与 moveX/moveY/aimX/aimY/flags。
	var stored: Dictionary = input.duplicate(true)
	pending_inputs.append(stored)
	while pending_inputs.size() > PENDING_LIMIT:
		pending_inputs.pop_front()
	var pl: Dictionary = predicted_world["players"][session_id]
	pl["speedMult"] = speed_mult_for(pl.get("carrying", []), int(pl.get("healthBand", 2)))
	predicted_world["players"][session_id] = pl
	predicted_world = ArbStep.step(predicted_world, {session_id: stored}, dt, ArbRng.new(rng_seed))
	return local_position()


func inject_prediction_error(offset: Vector2) -> void:
	# 仅测试夹具使用：人为扰动本地预测，验证和解能把误差拉回权威。
	var player: Dictionary = predicted_world["players"][session_id]
	player["x"] = float(player.get("x", 0.0)) + offset.x
	player["y"] = float(player.get("y", 0.0)) + offset.y
	predicted_world["players"][session_id] = player


func decay_visual_offset() -> void:
	visual_offset = visual_offset * (1.0 - SMOOTH_RATE)


func on_authority(tick: int, players_snapshot: Dictionary, ack_seq: int) -> Dictionary:
	# 1) 丢弃已被服务端处理的输入（seq <= ackSeq）。
	# 2) 以权威快照重建本地世界，重放剩余未确认输入。
	# 3) 与当前本地预测比较：< 阈值平滑吸收，否则硬校正。
	last_ack_seq = ack_seq
	last_authority_tick = tick
	var remaining: Array = []
	for inp in pending_inputs:
		if int(inp.get("seq", -1)) > ack_seq:
			remaining.append(inp)
	pending_inputs = remaining
	var current_pos: Vector2 = local_position()
	if not players_snapshot.has(session_id):
		return {
			"diff": 0.0, "mode": "no_authority", "predicted": current_pos,
			"authority": current_pos, "pending": pending_inputs.size(),
		}
	var auth: Dictionary = players_snapshot[session_id]
	var base: Dictionary = ArbWorldState.make_world(rng_seed)
	base["colliders"] = colliders.duplicate(true)
	var local: Dictionary = ArbWorldState.make_player(
		session_id, float(auth.get("x", 0.0)), float(auth.get("y", 0.0))
	)
	var current_angle: float = float(predicted_world["players"][session_id].get("angle", 0.0))
	local["angle"] = float(auth.get("angle", current_angle))
	local["flashlightOn"] = bool(auth.get("flashlightOn", false))
	local["healthBand"] = int(auth.get("healthBand", 2))
	local["carrying"] = (auth.get("carrying", []) as Array).duplicate()
	base["players"][session_id] = local
	var corrected: Dictionary = base
	for inp in pending_inputs:
		var rp: Dictionary = corrected["players"][session_id]
		rp["speedMult"] = speed_mult_for(rp.get("carrying", []), int(rp.get("healthBand", 2)))
		corrected["players"][session_id] = rp
		corrected = ArbStep.step(corrected, {session_id: inp}, dt, ArbRng.new(rng_seed))
	var corrected_pos: Vector2 = _pos_of(corrected)
	var authority_pos: Vector2 = _pos_of(base)
	var diff: float = current_pos.distance_to(corrected_pos)
	var mode: String = "smooth" if diff <= SMOOTH_THRESHOLD else "hard"
	if mode == "hard":
		hard_count += 1
		visual_offset = Vector2.ZERO
	else:
		smooth_count += 1
		visual_offset = (current_pos - corrected_pos) * (1.0 - SMOOTH_RATE)
	predicted_world = corrected
	return {
		"diff": diff, "mode": mode, "predicted": corrected_pos,
		"authority": authority_pos, "pending": pending_inputs.size(),
	}


func _pos_of(world: Dictionary) -> Vector2:
	var player: Dictionary = world.get("players", {}).get(session_id, {})
	return Vector2(float(player.get("x", 0.0)), float(player.get("y", 0.0)))
