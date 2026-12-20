# enemy_ai.gd
# 职责：敌意实体「听伥」（Listen-Wight）确定性 AI（graybox-mvp-spec.md §5）。
#   - 状态：idle →（active 后 20s 激活）→ patrol(45) ↔ investigate(80) ↔ chase(105) → search(60)；
#     alertBand：idle/patrol=0，investigate/search=1，chase=2。
#   - 听觉：可听 ⇔ 信号 intensity ≥ 0.15 且 dist(敌, 信号位置) ≤ R_hear；
#     R_hear = (96 + 192×I) × M；M 对玩家源（origin 是玩家会话）= (1 + 0.3×F/10) × (手电开?1.3:1)，
#     对异常源（replay/burst/resonance/trip/tide）= 1；F = Σ signalFootprint(携带异常) + 0.5×W_raw。
#     忽略自己产生的信号（origin == 自身 id）。
#   - 视觉/光感（均需敌→目标 墙线无遮挡）：玩家被看见（dist ≤ 288 且该玩家手电开 或 其所在房有 on 的真实灯）
#     基础分 0.70；近身（dist ≤ 48，不看光）1.00；假光源（on、dist ≤ 288）0.90；真实灯（fluorescent/emergency on、dist ≤288）0.30。
#   - 评分为 基础分 / (1 + dist/128)；同分先玩家目标、再比距离近、再比 key 字典序（确定性）。
#   - 状态机：patrol 每 15s 沿 room_graph 随机去相邻房间；investigate 走向刺激点，到达 48u 或 10s 超时 → search；
#     chase 追玩家目标，被更高分异常刺激反超立即转 investigate（诱饵生效）；目标倒地或失联 3s → search；
#     攻击间隔 2.5s，进入攻击半径 40u 且冷却好 → 返回 attack 供 RaidSim 结算；search 围绕最后已知点 96u 内游走 8s → patrol。
#   移动受地图碰撞约束（ArbStep.resolve_collisions），跨房间经走廊中心（MapGen.connection_center）导航，移速均低于玩家 120。
# 依赖：res://game/shared/balance.gd、mapgen.gd、step.gd；禁 Node/SceneTree/Time/randi()/网络；随机只消费注入 ArbRng。
# 单测：tests/integration/raid_sim_poc.gd。

class_name ArbEnemyAI
extends RefCounted

const BAL = preload("res://game/shared/balance.gd")
const MapGen = preload("res://game/shared/mapgen.gd")
const ArbStep = preload("res://game/shared/step.gd")

const STATE_IDLE: String = "idle"
const STATE_PATROL: String = "patrol"
const STATE_INVESTIGATE: String = "investigate"
const STATE_CHASE: String = "chase"
const STATE_SEARCH: String = "search"

const REAL_LIGHT_KINDS: Array = ["fluorescent", "emergency"]

var id: String = "e_01"
var x: float = 0.0
var y: float = 0.0
var angle: float = 0.0
var state: String = STATE_IDLE

var home_x: float = 0.0
var home_y: float = 0.0

var anchor_x: float = 0.0
var anchor_y: float = 0.0
var goal_x: float = 0.0
var goal_y: float = 0.0
var goal_timer: float = 0.0
var state_timer: float = 0.0
var lost_timer: float = 0.0
var patrol_timer: float = 0.0
var attack_timer: float = 0.0
var chase_target: String = ""
var last_stimulus_key: String = ""
var last_stimulus_kind: String = ""
# S8-1（ADR-016）：最近一次「已调查/已追猎并放弃」的刺激键。search/patrol 不再因同一刺激键重复进入 investigate
#   （修复：听伥出生点常与房间荧光灯重合 → investigate 到达即转 search，search 又立刻被同一灯以同键触发回 investigate，
#   逐 tick 振荡永不出生点；以及 patrol 被同一常亮灯永久钉死）。
var pursued_key: String = ""

var state_history: Array = []
var heard_count: int = 0
var attack_count: int = 0
# S12（ADR-022）：听伥可被击杀——HP 归零后 dead=true（不再感知/攻击/移动，状态机冻结）
var hp: int = BAL.ENEMY_HP
var max_hp: int = BAL.ENEMY_HP
var dead: bool = false
var die_tick: int = -1


func _init(p_id: String, px: float, py: float) -> void:
	id = p_id
	x = px
	y = py
	home_x = px
	home_y = py
	anchor_x = px
	anchor_y = py
	goal_x = px
	goal_y = py


func take_damage(dmg: int) -> bool:
	# 返回是否本次击杀；已死/非正伤害忽略。
	if dead or dmg <= 0:
		return false
	hp = maxi(0, hp - dmg)
	if hp <= 0:
		dead = true
		state = "dead"
		chase_target = ""
		last_stimulus_key = ""
		return true
	return false


func alert_band() -> int:
	if dead:
		return 0
	match state:
		STATE_CHASE:
			return 2
		STATE_INVESTIGATE, STATE_SEARCH:
			return 1
		_:
			return 0


func step(p_tick: int, dt: float, ctx: Dictionary) -> Dictionary:
	var result: Dictionary = {"attack": "", "state_changed": false}
	if dead:
		return result
	if not bool(ctx.get("awake", true)):
		if state != STATE_IDLE:
			state = STATE_IDLE
			state_history.append({"tick": p_tick, "state": state})
			result["state_changed"] = true
		return result
	if state == STATE_IDLE:
		_enter_patrol()
	if attack_timer > 0.0:
		attack_timer = maxf(0.0, attack_timer - dt)
	if patrol_timer > 0.0:
		patrol_timer = maxf(0.0, patrol_timer - dt)

	var map: Dictionary = ctx["map"]
	var walls: Array = ctx["walls"]
	var players: Dictionary = ctx["players"]
	var lights: Array = ctx.get("lights", [])
	var noises: Array = ctx.get("noises", [])
	var lit_rooms: Dictionary = ctx.get("lit_rooms", {})
	var player_stats: Dictionary = ctx.get("player_stats", {})
	var rng = ctx["rng"]

	# ============ 感知：收集全部刺激并取最高分（带确定性 tie-break） ============
	var best_score: float = -1.0
	var best_player: bool = false
	var best_dist: float = INF
	var best_key: String = ""
	var best_pos := Vector2.ZERO
	var best_sid: String = ""
	var best_kind: String = ""

	var pids: Array = players.keys()
	pids.sort()
	for sid_v in pids:
		var sid: String = str(sid_v)
		var p: Dictionary = players[sid]
		if int(p.get("healthBand", 2)) <= 0:
			continue  # 倒地者不再被感知/攻击
		var px: float = float(p.get("x", 0.0))
		var py: float = float(p.get("y", 0.0))
		var dist: float = Vector2(px - x, py - y).length()
		var clear: bool = MapGen.line_clear(x, y, px, py, walls)
		if not clear:
			continue
		if dist <= BAL.ENEMY_CONTACT_RADIUS:
			var score_c: float = BAL.ENEMY_W_CONTACT / (1.0 + dist / BAL.ENEMY_ATTRACTION_FALLOFF_M)
			var key_c: String = "contact:%s" % sid
			if _is_better(score_c, true, dist, key_c, best_score, best_player, best_dist, best_key):
				best_score = score_c; best_player = true; best_dist = dist; best_key = key_c
				best_pos = Vector2(px, py); best_sid = sid; best_kind = "contact"
		# S12：潜行（蹲伏）把视觉探测距离压到 0.6×（仍受光照/LOS 约束）
		var sight_range: float = BAL.ENEMY_SIGHT_RANGE
		if int(p.get("stance", BAL.STANCE_WALK)) == BAL.STANCE_CROUCH:
			sight_range *= BAL.STANCE_CROUCH_SIGHT_MULT
		if dist <= sight_range:
			var stats: Dictionary = player_stats.get(sid, {})
			var light_on: bool = bool(stats.get("light_on", bool(p.get("flashlightOn", false))))
			var proom: String = MapGen.room_at(map, px, py)
			var room_lit: bool = bool(lit_rooms.get(proom, false))
			if light_on or room_lit:
				var score_s: float = BAL.ENEMY_W_PLAYER_SEEN / (1.0 + dist / BAL.ENEMY_ATTRACTION_FALLOFF_M)
				var key_s: String = "seen:%s" % sid
				if _is_better(score_s, true, dist, key_s, best_score, best_player, best_dist, best_key):
					best_score = score_s; best_player = true; best_dist = dist; best_key = key_s
					best_pos = Vector2(px, py); best_sid = sid; best_kind = "player_seen"

	for light in lights:
		if not bool(light.get("on", false)):
			continue
		var lkind: String = str(light.get("kind", ""))
		var lx: float = float(light.get("x", 0.0))
		var ly: float = float(light.get("y", 0.0))
		var ld: float = Vector2(lx - x, ly - y).length()
		if ld > BAL.ENEMY_SIGHT_RANGE:
			continue
		if not MapGen.line_clear(x, y, lx, ly, walls):
			continue
		if lkind == "fake":
			var score_f: float = BAL.ENEMY_W_FAKE_LIGHT / (1.0 + ld / BAL.ENEMY_ATTRACTION_FALLOFF_M)
			var key_f: String = "fake:%s" % str(light.get("id", ""))
			if _is_better(score_f, false, ld, key_f, best_score, best_player, best_dist, best_key):
				best_score = score_f; best_player = false; best_dist = ld; best_key = key_f
				best_pos = Vector2(lx, ly); best_sid = ""; best_kind = "fake_light"
		elif lkind in REAL_LIGHT_KINDS:
			var score_l: float = BAL.ENEMY_W_REAL_LIGHT / (1.0 + ld / BAL.ENEMY_ATTRACTION_FALLOFF_M)
			var key_l: String = "light:%s" % str(light.get("id", ""))
			if _is_better(score_l, false, ld, key_l, best_score, best_player, best_dist, best_key):
				best_score = score_l; best_player = false; best_dist = ld; best_key = key_l
				best_pos = Vector2(lx, ly); best_sid = ""; best_kind = "real_light"

	for n in noises:
		var origin: String = str(n.get("origin", ""))
		if origin == id:
			continue  # 忽略自己的脚步声/信号
		var inten: float = float(n.get("intensity", 0.0))
		if inten < BAL.ENEMY_HEAR_MIN_INTENSITY:
			continue
		var nx: float = float(n.get("x", 0.0))
		var ny: float = float(n.get("y", 0.0))
		var nd: float = Vector2(nx - x, ny - y).length()
		var m_mult: float = 1.0
		if players.has(origin):
			var st: Dictionary = player_stats.get(origin, {})
			var f_val: float = float(st.get("f", 0.0))
			var l_on: bool = bool(st.get("light_on", false))
			m_mult = (1.0 + BAL.ENEMY_F_ALPHA * f_val / 10.0) * (BAL.ENEMY_LIGHT_MULT if l_on else 1.0)
		var hear_radius: float = (BAL.ENEMY_HEAR_BASE_RADIUS + BAL.ENEMY_HEAR_GAIN * inten) * m_mult
		if nd > hear_radius:
			continue
		heard_count += 1
		var nkind: String = str(n.get("kind", ""))
		var base: float = _noise_base(nkind, inten)
		var nscore: float = base / (1.0 + nd / BAL.ENEMY_ATTRACTION_FALLOFF_M)
		var nkey: String = "noise:%d" % int(n.get("id", 0))
		if _is_better(nscore, false, nd, nkey, best_score, best_player, best_dist, best_key):
			best_score = nscore; best_player = false; best_dist = nd; best_key = nkey
			best_pos = Vector2(nx, ny); best_sid = ""; best_kind = "noise:" + nkind

	var has_best: bool = best_key != ""

	# ============ 状态机 ============
	match state:
		STATE_PATROL:
			if has_best and best_key != pursued_key:
				if best_player:
					_enter_chase(best_sid, best_pos)
				else:
					_enter_investigate(best_pos, best_kind, best_key)
			else:
				if patrol_timer <= 0.0 or Vector2(goal_x - x, goal_y - y).length() <= BAL.ENEMY_ARRIVE_RADIUS:
					_choose_patrol_target(map, rng)
					patrol_timer = BAL.ENEMY_PATROL_ROOM_INTERVAL_S
		STATE_INVESTIGATE:
			if has_best and best_player:
				_enter_chase(best_sid, best_pos)
			else:
				if has_best and best_key != last_stimulus_key:
					_enter_investigate(best_pos, best_kind, best_key)
				state_timer -= dt
				if state_timer <= 0.0 or Vector2(goal_x - x, goal_y - y).length() <= BAL.ENEMY_ARRIVE_RADIUS:
					_enter_search(Vector2(goal_x, goal_y))
		STATE_CHASE:
			var target_alive: bool = chase_target != "" and players.has(chase_target) \
				and int(players[chase_target].get("healthBand", 2)) > 0
			if not target_alive:
				chase_target = ""
				_enter_search(Vector2(goal_x, goal_y))
			elif has_best and not best_player:
				# 被更高分异常/噪声刺激反超 → 转 investigate（诱饵成功）
				chase_target = ""
				_enter_investigate(best_pos, best_kind, best_key)
			elif has_best and best_player:
				if best_sid != chase_target:
					chase_target = best_sid
				lost_timer = 0.0
				goal_x = best_pos.x
				goal_y = best_pos.y
				last_stimulus_key = best_key
			else:
				# 当前无玩家刺激：追最后已知位置，失联 3s 转 search
				lost_timer += dt
				if lost_timer >= BAL.ENEMY_LOSE_TARGET_S:
					chase_target = ""
					_enter_search(Vector2(goal_x, goal_y))
			if state == STATE_CHASE and chase_target != "" and players.has(chase_target):
				var tp: Dictionary = players[chase_target]
				if int(tp.get("healthBand", 2)) > 0:
					var td: float = Vector2(float(tp.get("x", 0.0)) - x, float(tp.get("y", 0.0)) - y).length()
					if td <= BAL.ENEMY_ATTACK_RADIUS and attack_timer <= 0.0:
						result["attack"] = chase_target
						attack_count += 1
						attack_timer = BAL.ENEMY_ATTACK_INTERVAL_S
		STATE_SEARCH:
			# 只对「不同于刚调查过的」刺激重新反应（同键=常亮房间灯/刚追丢的同一噪声，不重复触发）
			if has_best and best_key != pursued_key:
				if best_player:
					_enter_chase(best_sid, best_pos)
				else:
					_enter_investigate(best_pos, best_kind, best_key)
			else:
				state_timer -= dt
				goal_timer -= dt
				if state_timer <= 0.0:
					_enter_patrol()
				elif Vector2(goal_x - x, goal_y - y).length() <= BAL.ENEMY_ARRIVE_RADIUS or goal_timer <= 0.0:
					_pick_search_goal(map, rng)
					goal_timer = 3.0

	# 状态历史
	if state_history.is_empty() or str(state_history[state_history.size() - 1]["state"]) != state:
		state_history.append({"tick": p_tick, "state": state})
		result["state_changed"] = true

	# ============ 移动 ============
	_move(dt, map, ctx["colliders"])
	return result


# =========================================================================
# 状态入口
# =========================================================================

func _enter_idle() -> void:
	state = STATE_IDLE
	chase_target = ""
	last_stimulus_key = ""


func _enter_patrol() -> void:
	state = STATE_PATROL
	chase_target = ""
	last_stimulus_key = ""
	last_stimulus_kind = ""
	goal_x = x
	goal_y = y
	patrol_timer = 0.0


func _enter_investigate(pos: Vector2, kind: String, key: String) -> void:
	state = STATE_INVESTIGATE
	chase_target = ""
	pursued_key = key
	goal_x = pos.x
	goal_y = pos.y
	anchor_x = pos.x
	anchor_y = pos.y
	state_timer = BAL.ENEMY_INVESTIGATE_TIMEOUT_S
	last_stimulus_kind = kind
	last_stimulus_key = key


func _enter_chase(sid: String, pos: Vector2) -> void:
	state = STATE_CHASE
	chase_target = sid
	pursued_key = "player:%s" % sid
	goal_x = pos.x
	goal_y = pos.y
	lost_timer = 0.0
	last_stimulus_kind = "player"
	last_stimulus_key = "player:%s" % sid


func _enter_search(anchor_pos: Vector2) -> void:
	state = STATE_SEARCH
	chase_target = ""
	anchor_x = anchor_pos.x
	anchor_y = anchor_pos.y
	goal_x = anchor_pos.x
	goal_y = anchor_pos.y
	goal_timer = 0.0
	state_timer = BAL.ENEMY_SEARCH_DURATION_S
	last_stimulus_key = ""
	last_stimulus_kind = ""


func _choose_patrol_target(map: Dictionary, rng) -> void:
	var cur: String = _current_room(map, x, y)
	var graph: Dictionary = map.get("room_graph", {})
	var nbs: Array = graph.get(cur, [])
	if nbs.is_empty():
		goal_x = home_x
		goal_y = home_y
		return
	var pick: String = str(nbs[rng.next_int_range(0, nbs.size() - 1)])
	var center: Vector2 = MapGen.room_center(map, pick)
	goal_x = center.x
	goal_y = center.y


func _pick_search_goal(map: Dictionary, rng) -> void:
	var ang: float = rng.next_float() * TAU
	var radius: float = rng.next_float() * BAL.ENEMY_SEARCH_RADIUS
	var gx: float = anchor_x + cos(ang) * radius
	var gy: float = anchor_y + sin(ang) * radius
	var rid: String = MapGen.room_at(map, anchor_x, anchor_y)
	var rect: Dictionary = MapGen.room_rect(map, rid) if rid.find("~") == -1 else {}
	if not rect.is_empty():
		var margin: float = 48.0
		gx = clampf(gx, float(rect["x"]) + margin, float(rect["x"]) + float(rect["w"]) - margin)
		gy = clampf(gy, float(rect["y"]) + margin, float(rect["y"]) + float(rect["h"]) - margin)
	goal_x = gx
	goal_y = gy


# =========================================================================
# 移动 / 导航
# =========================================================================

func _speed_for_state() -> float:
	match state:
		STATE_CHASE:
			return BAL.ENEMY_SPEED_CHASE
		STATE_INVESTIGATE:
			return BAL.ENEMY_SPEED_INVESTIGATE
		STATE_SEARCH:
			return BAL.ENEMY_SPEED_SEARCH
		STATE_PATROL:
			return BAL.ENEMY_SPEED_PATROL
		_:
			return 0.0


func _move(dt: float, map: Dictionary, colliders: Array) -> void:
	var speed: float = _speed_for_state()
	if speed <= 0.0:
		return
	var nav: Vector2 = _navigation_point(Vector2(goal_x, goal_y), map)
	var to_nav: Vector2 = nav - Vector2(x, y)
	if to_nav.length() <= 0.5:
		return
	var dir: Vector2 = to_nav.normalized()
	var desired: Vector2 = Vector2(x, y) + dir * speed * dt
	var resolved: Vector2 = ArbStep.resolve_collisions(desired, BAL.ENEMY_RADIUS, colliders)
	var moved: Vector2 = resolved - Vector2(x, y)
	if moved.length() > 0.0001:
		angle = atan2(moved.y, moved.x)
		x = resolved.x
		y = resolved.y


func _current_room(map: Dictionary, px: float, py: float) -> String:
	var rid: String = MapGen.room_at(map, px, py)
	if rid.find("~") == -1:
		return rid
	# 位于走廊：取较近的端点房间
	var parts: PackedStringArray = rid.split("~")
	var a: String = str(parts[0])
	var b: String = str(parts[1])
	var ca: Vector2 = MapGen.room_center(map, a)
	var cb: Vector2 = MapGen.room_center(map, b)
	return a if Vector2(px, py).distance_to(ca) <= Vector2(px, py).distance_to(cb) else b


func _navigation_point(goal: Vector2, map: Dictionary) -> Vector2:
	var cur_room: String = _current_room(map, x, y)
	var goal_room: String = _current_room(map, goal.x, goal.y)
	if cur_room == "" or goal_room == "" or cur_room == goal_room:
		return goal
	var path: Array = MapGen.room_path(map, cur_room, goal_room)
	if path.size() < 2:
		return goal
	var conn: Dictionary = MapGen.connection_center(map, cur_room, str(path[1]))
	if conn.is_empty():
		return goal
	return Vector2(float(conn["x"]), float(conn["y"]))


# =========================================================================
# 评分工具
# =========================================================================

static func _noise_base(kind: String, intensity: float) -> float:
	match kind:
		"step":
			return BAL.ENEMY_W_STEP * intensity
		"voice":
			return BAL.ENEMY_W_VOICE * intensity
		"rescue":
			return BAL.ENEMY_W_RESCUE * intensity
		"impact":
			return BAL.ENEMY_W_IMPACT * intensity
		"replay":
			return BAL.ENEMY_W_REPLAY * intensity
		"tide":
			return BAL.ENEMY_W_TIDE * intensity
		"burst":
			return BAL.ENEMY_W_BURST * intensity
		"resonance":
			return BAL.ENEMY_W_RESONANCE * intensity
		"trip":
			return BAL.ENEMY_W_TRIP * intensity
		_:
			return BAL.ENEMY_W_STEP * intensity


static func _is_better(score: float, is_player: bool, dist: float, key: String, best_score: float, best_player: bool, best_dist: float, best_key: String) -> bool:
	if score > best_score + 0.0001:
		return true
	if score < best_score - 0.0001:
		return false
	if is_player and not best_player:
		return true
	if best_player and not is_player:
		return false
	if dist < best_dist - 0.0001:
		return true
	if dist > best_dist + 0.0001:
		return false
	if best_key == "":
		return true
	return key < best_key
