# env_anomalies.gd
# 职责：环境异常模块（独立于异常物品规则引擎，由 RaidSim 编排；graybox-mvp-spec.md §4.5 / §4.6）：
#   A. 连锁停电：trip 沿 room_graph 的 BFS 跳数逐房间发生——trip(elapsed) = trigger + hops × 12s；
#      每房只跳一次：该房所有 fluorescent 灯 on=false；产出两条 depth-0 信号
#      powerOff{origin=roomId, x,y=房中心, intensity=1.0, kind=trip}
#      与 noise{origin=roomId, x,y=房中心, intensity=0.7, kind=trip}；
#      该房跳闸 10s 后应急灯 on（id="emergency_<roomId>"，kind=emergency，128u，0.6，房中心）；
#      **灰盒不恢复**；入口/出口房拒绝触发；灰盒首跳=撤离窗口开启（由 RaidSim 调 trigger_blackout）。
#   B. 回声潮：N 由 RaidSim 在异常引擎修改链之后调用 observe_final_signals() 累积——
#      每条最终 noise/voice（intensity ≥ 0.3）N += intensity×20；每 tick N -= 1.0×dt，clamp [0,120]；
#      N ≥ 100 触发 30s 潮：潮期间 N 冻结；进入潮的每条 ≥0.3 且非 tide_replay 信号被放大 ×2（上限 1.0）、
#      distortion += 0.5（上限 1.0）、direction 偏移 ±2 档，并在 +0.25s / +0.75s 各排程 1 条
#      重播（kind="tide", intensity=min(1,原×2), distortion=0.5, tide_replay=true，
#      位置=原位置+随机方向 64u，两次独立）；tide_replay 信号豁免递归（不进 N/不再放大/不再重播）；
#      30s 后 active=false, N=0，进入 60s 冷却（冷却期 N 恒 0）。
# 依赖：res://game/shared/balance.gd、res://game/shared/mapgen.gd、注入的 ArbRng（env 流，仅供潮重播偏移）。
# 纯函数：否（持有环境状态机），但同种子同输入序列完全确定。
# 单测：tests/integration/raid_sim_poc.gd。

class_name ArbEnvAnomalies
extends RefCounted

const BAL = preload("res://game/shared/balance.gd")
const MapGen = preload("res://game/shared/mapgen.gd")

var map: Dictionary = {}
var lights: Dictionary = {}     # 与 RaidSim 共享引用（权威光源表）
var bus = null                  # SignalBus 引用（可空）
var rng = null                  # ArbRng（env 流）
var tick: int = 0
var elapsed: float = 0.0

# ---- 连锁停电 ----
var blackout_active: bool = false
var origin_room: String = ""
var trip_schedule: Array = []        # [{roomId, due, seq}] 按 (due, seq) 稳定
var rooms_tripped: Dictionary = {}   # roomId -> trip elapsed
var emergency_on: Dictionary = {}    # roomId -> elapsed turned-on
var events: Array = []

# ---- 回声潮 ----
var noise_energy: float = 0.0
var tide_active: bool = false
var tide_remaining: float = 0.0
var tide_cooldown: float = 0.0
var tide_triggers: int = 0
var max_noise_energy_seen: float = 0.0
var pending_replays: Array = []      # {due, seq, origin, x, y, intensity}

var _room_centers: Dictionary = {}
var _room_light_ids: Dictionary = {}  # roomId -> Array[lightId]
var _pending_signals: Array = []
var _schedule_seq: int = 0


func _init(p_map: Dictionary, p_lights: Dictionary, p_bus, p_rng = null) -> void:
	map = p_map
	lights = p_lights
	bus = p_bus
	rng = p_rng
	for room in map.get("rooms", []):
		var rid: String = str(room["id"])
		_room_centers[rid] = Vector2(float(room["x"]) + float(room["w"]) * 0.5, float(room["y"]) + float(room["h"]) * 0.5)
		_room_light_ids[rid] = []
	for rl in map.get("room_lights", []):
		var rid2: String = str(rl["roomId"])
		if not _room_light_ids.has(rid2):
			_room_light_ids[rid2] = []
		_room_light_ids[rid2].append(str(rl["id"]))


# =========================================================================
# 连锁停电
# =========================================================================

func trigger_blackout(room_id: String) -> bool:
	if not _room_centers.has(room_id):
		return false
	var room: Dictionary = MapGen.room_info(map, room_id)
	var kind: String = str(room.get("kind", ""))
	if kind == "entry" or kind == "exit":
		events.append({"tick": tick, "event": "blackout_rejected", "roomId": room_id})
		return false
	if _is_room_scheduled(room_id):
		return false
	if not blackout_active:
		blackout_active = true
		origin_room = room_id
		events.append({"tick": tick, "event": "blackout_trigger", "roomId": room_id})
	else:
		events.append({"tick": tick, "event": "blackout_extend", "roomId": room_id})
	# 沿 room_graph BFS 计算跳数，按 trip = elapsed + hops × 12s 排程
	var graph: Dictionary = map.get("room_graph", {})
	var hops: Dictionary = {room_id: 0}
	var queue: Array = [room_id]
	var head: int = 0
	while head < queue.size():
		var cur: String = str(queue[head])
		head += 1
		for nb in graph.get(cur, []):
			var nbid: String = str(nb)
			if not hops.has(nbid):
				hops[nbid] = int(hops[cur]) + 1
				queue.append(nbid)
	var rids: Array = hops.keys()
	rids.sort()
	for rid_v in rids:
		var rid: String = str(rid_v)
		if rooms_tripped.has(rid) or _is_room_scheduled(rid):
			continue
		var due: float = elapsed + float(int(hops[rid])) * BAL.BLACKOUT_SPREAD_STEP_S
		trip_schedule.append({"roomId": rid, "due": due, "seq": _schedule_seq})
		_schedule_seq += 1
	_sort_schedule()
	return true


func is_room_off(room_id: String) -> bool:
	return rooms_tripped.has(room_id)


func rooms_off_ids() -> Array:
	var ids: Array = rooms_tripped.keys()
	ids.sort()
	return ids


func emergency_ids() -> Array:
	var ids: Array = emergency_on.keys()
	ids.sort()
	return ids


func trip_time_for(room_id: String) -> float:
	return float(rooms_tripped.get(room_id, -1.0))


func _is_room_scheduled(room_id: String) -> bool:
	if rooms_tripped.has(room_id):
		return true
	for e in trip_schedule:
		if str(e.get("roomId", "")) == room_id:
			return true
	return false


func _sort_schedule() -> void:
	for i in range(trip_schedule.size()):
		for j in range(i + 1, trip_schedule.size()):
			var a: Dictionary = trip_schedule[i]
			var b: Dictionary = trip_schedule[j]
			var da: float = float(a["due"])
			var db: float = float(b["due"])
			if db < da - 0.00001 or (absf(db - da) <= 0.00001 and int(b["seq"]) < int(a["seq"])):
				trip_schedule[i] = b
				trip_schedule[j] = a


func _process_blackout_due() -> void:
	# 到点的房间跳闸（同一 tick 多个按 (due, seq) 顺序）
	var remaining: Array = []
	for e in trip_schedule:
		if elapsed >= float(e["due"]) - 0.00001:
			_trip_room(str(e["roomId"]))
		else:
			remaining.append(e)
	trip_schedule = remaining


func _trip_room(room_id: String) -> void:
	if rooms_tripped.has(room_id):
		return
	rooms_tripped[room_id] = elapsed
	for lid_v in _room_light_ids.get(room_id, []):
		var lid: String = str(lid_v)
		if lights.has(lid):
			var light: Dictionary = lights[lid]
			light["on"] = false
			light["intensity"] = 0.0
			lights[lid] = light
	var center: Vector2 = _room_centers.get(room_id, Vector2.ZERO)
	_queue_signal({
		"type": "powerOff", "origin": room_id, "x": center.x, "y": center.y,
		"intensity": 1.0, "kind": "trip",
	})
	_queue_signal({
		"type": "noise", "origin": room_id, "x": center.x, "y": center.y,
		"intensity": BAL.BLACKOUT_TRIP_NOISE_INTENSITY, "kind": "trip",
	})
	events.append({"tick": tick, "event": "room_trip", "roomId": room_id})


func _process_emergency() -> void:
	var ids: Array = rooms_off_ids()
	for rid_v in ids:
		var rid: String = str(rid_v)
		if emergency_on.has(rid):
			continue
		if elapsed - float(rooms_tripped[rid]) >= BAL.EMERGENCY_LIGHT_DELAY_S:
			_emergency_on(rid)


func _emergency_on(room_id: String) -> void:
	emergency_on[room_id] = elapsed
	var center: Vector2 = _room_centers.get(room_id, Vector2.ZERO)
	var lid: String = "emergency_%s" % room_id
	lights[lid] = {
		"id": lid, "x": center.x, "y": center.y, "angle": 0.0, "coneDeg": 0.0,
		"range": BAL.EMERGENCY_LIGHT_RANGE, "on": true,
		"intensity": BAL.EMERGENCY_LIGHT_INTENSITY, "kind": "emergency",
	}
	events.append({"tick": tick, "event": "emergency_on", "roomId": room_id})
	_queue_signal({
		"type": "lightChange", "origin": "env:emergency", "x": center.x, "y": center.y,
		"intensity": BAL.EMERGENCY_LIGHT_INTENSITY, "kind": "emergency",
	})


# =========================================================================
# 回声潮
# =========================================================================

func observe_final_signals(entries: Array, dt: float) -> void:
	# 由 RaidSim 在异常引擎本 tick 处理完成后调用（入参为 engine.signal_log 本 tick 新条目：
	# 已过修改链的最终信号）。潮期间/冷却期间 N 不累积。
	if tide_active or tide_cooldown > 0.0:
		return
	for e in entries:
		var etype: String = str(e.get("type", ""))
		if etype != "noise" and etype != "voice":
			continue
		if bool(e.get("tide_replay", false)):
			continue  # 潮重播豁免：不进 N
		var inten: float = float(e.get("intensity", 0.0))
		if inten < BAL.NOISE_TIDE_MIN_INTENSITY:
			continue
		noise_energy += inten * BAL.NOISE_TIDE_GAIN
		if noise_energy > max_noise_energy_seen:
			max_noise_energy_seen = noise_energy
	noise_energy = clampf(noise_energy - BAL.NOISE_TIDE_DECAY_PER_S * dt, 0.0, BAL.NOISE_TIDE_MAX)
	if noise_energy > max_noise_energy_seen:
		max_noise_energy_seen = noise_energy
	if noise_energy >= BAL.NOISE_TIDE_THRESHOLD:
		_trigger_tide()


func _trigger_tide() -> void:
	tide_active = true
	tide_remaining = BAL.NOISE_TIDE_DURATION_S
	tide_triggers += 1
	events.append({"tick": tick, "event": "echo_tide_trigger"})


func _update_tide_timing(dt: float) -> void:
	if tide_active:
		tide_remaining -= dt
		if tide_remaining <= 0.0:
			tide_active = false
			tide_remaining = 0.0
			tide_cooldown = BAL.NOISE_TIDE_COOLDOWN_S
			noise_energy = 0.0
			events.append({"tick": tick, "event": "echo_tide_end"})
	elif tide_cooldown > 0.0:
		tide_cooldown = maxf(0.0, tide_cooldown - dt)


# =========================================================================
# 主步进
# =========================================================================

func step(p_tick: int, dt: float, raw_noise: Array) -> Array:
	tick = p_tick
	elapsed += dt

	_process_blackout_due()
	_process_emergency()
	_update_tide_timing(dt)
	_flush_pending_signals()

	# 到点的潮重播（排在当前 raw 之前或之后由 due 决定；这里先处理到期重播）
	var out: Array = []
	var still_pending: Array = []
	for rp in pending_replays:
		if elapsed >= float(rp["due"]) - 0.00001:
			out.append({
				"type": "noise",
				"origin": str(rp["origin"]),
				"x": float(rp["x"]),
				"y": float(rp["y"]),
				"intensity": float(rp["intensity"]),
				"kind": "tide",
				"distortion": BAL.NOISE_TIDE_DISTORTION,
				"tide_replay": true,
				"dir_offset": 0,
				"source": "env:echo_tide",
				"tick": tick,
			})
		else:
			still_pending.append(rp)
	pending_replays = still_pending

	# 潮期间：放大 + 方向失真 + 排程两次重播（原始噪声与异常引擎内部产出共用同一变换）
	for n in raw_noise:
		out.append(_tide_transform(n))
	return out


func _tide_transform(sig: Dictionary) -> Dictionary:
	# S4-1：单条 noise/voice 的潮变换（不修改入参）。潮未激活、非 noise/voice、强度 <0.3、
	#   或本身是 tide_replay 的信号原样返回（豁免递归）；符合条件的：强度 ×2（上限 1.0）、失真 +0.5（上限 1.0）、
	#   方向偏 ±2 档，并排程 +0.25s/+0.75s 各 1 条 kind="tide" 的重播（位置 = 原位置 + 随机方向偏移 64u）。
	var copy: Dictionary = sig.duplicate(true)
	if not tide_active:
		return copy
	var sig_type: String = str(copy.get("type", "noise"))
	var base_int: float = float(copy.get("intensity", 0.0))
	var is_replay: bool = bool(copy.get("tide_replay", false))
	if is_replay or (sig_type != "noise" and sig_type != "voice") or base_int < BAL.NOISE_TIDE_MIN_INTENSITY:
		return copy
	copy["intensity"] = clampf(base_int * BAL.NOISE_TIDE_AMPLIFY, 0.0, 1.0)
	copy["distortion"] = clampf(float(copy.get("distortion", 0.0)) + BAL.NOISE_TIDE_DISTORTION, 0.0, 1.0)
	copy["dir_offset"] = _rand_dir_offset()
	copy["tide_amplified"] = true
	# 排程 2 条重播（+0.25s / +0.75s，各自独立随机方向偏移 64u）
	var delays: Array = [BAL.NOISE_TIDE_REPLAY_DELAY_1_S, BAL.NOISE_TIDE_REPLAY_DELAY_2_S]
	for r in range(BAL.NOISE_TIDE_REPLAY_COUNT):
		var delay: float = float(delays[r % delays.size()])
		var offset: Vector2 = _rand_displace(BAL.NOISE_TIDE_REPLAY_DISPLACE)
		pending_replays.append({
			"due": elapsed + delay,
			"seq": _schedule_seq,
			"origin": str(copy.get("origin", "unknown")),
			"x": float(copy.get("x", 0.0)) + offset.x,
			"y": float(copy.get("y", 0.0)) + offset.y,
			"intensity": clampf(base_int * BAL.NOISE_TIDE_AMPLIFY, 0.0, 1.0),
		})
		_schedule_seq += 1
	_sort_pending_replays()
	return copy


func apply_tide_to_emission(sig: Dictionary) -> Dictionary:
	# S4-1：供 ArbRaidSim 注入异常引擎 emit_filter 的入口：异常引擎 on_tick 内部噪声（回放/爆音/共振）
	#   在进入 SignalBus 前与原始噪声同样过潮变换（见 §4.6「每一条 type∈{noise,voice} 的信号」）。
	return _tide_transform(sig)


func _rand_dir_offset() -> int:
	if rng == null:
		return 0
	return rng.next_int_range(-BAL.NOISE_TIDE_DIR_ERROR_BANDS, BAL.NOISE_TIDE_DIR_ERROR_BANDS)


func _rand_displace(radius: float) -> Vector2:
	if rng == null:
		return Vector2(radius, 0.0)
	var ang: float = rng.next_float() * TAU
	return Vector2(cos(ang), sin(ang)) * radius


func _sort_pending_replays() -> void:
	for i in range(pending_replays.size()):
		for j in range(i + 1, pending_replays.size()):
			var a: Dictionary = pending_replays[i]
			var b: Dictionary = pending_replays[j]
			var da: float = float(a["due"])
			var db: float = float(b["due"])
			if db < da - 0.00001 or (absf(db - da) <= 0.00001 and int(b["seq"]) < int(a["seq"])):
				pending_replays[i] = b
				pending_replays[j] = a


func _queue_signal(sig: Dictionary) -> void:
	_pending_signals.append(sig)


func _flush_pending_signals() -> void:
	if bus == null:
		_pending_signals.clear()
		return
	for sig in _pending_signals:
		var stored: Dictionary = sig.duplicate(true)
		stored["tick"] = tick
		bus.push(stored, 0)
	_pending_signals.clear()
