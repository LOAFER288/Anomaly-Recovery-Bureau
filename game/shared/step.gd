# step.gd
# 职责：确定性固定步长模拟纯函数骨架。当前已实现：输入规范化、移动积分、AABB 圆形碰撞占位。
# 依赖：res://game/shared/protocol.gd、res://game/shared/world_state.gd；rng 由调用方显式注入。
# 纯函数：是（先 clone 世界状态，不修改入参；不读 Time/OS/全局随机/网络）。
# 单测：tests/unit/test_step_determinism.gd（同序列逐字段一致 + 移动/碰撞边界）。
# 固定阶段顺序：输入 → 环境 → 异常 → AI → 任务；可见性与广播由服务端在本函数之后执行。
# 未实现阶段一律保留 TODO + owner + 后续 Story ID，不写假逻辑冒充功能。

class_name ArbStep

const Protocol = preload("res://game/shared/protocol.gd")
const WorldState = preload("res://game/shared/world_state.gd")
const BAL = preload("res://game/shared/balance.gd")

const PHASE_ORDER = ["input", "environment", "anomaly", "ai", "mission"]
const PLAYER_SPEED: float = BAL.PLAYER_SPEED
const PLAYER_RADIUS: float = BAL.PLAYER_RADIUS
const EPS: float = 0.0001


static func step(world_state: Dictionary, inputs_by_player: Dictionary, dt: float, rng) -> Dictionary:
	# rng 显式注入；当前五个阶段没有随机消费，后续异常/AI 阶段只能通过它取随机数。
	assert(rng != null, "step(): rng 必须显式注入")
	var next: Dictionary = WorldState.clone(world_state)

	# ---- 阶段 1：输入（已实现）----
	# 约定：inputs_by_player 的键是 sessionId，值是 protocol.make_input() 产生的 Dictionary。
	# 身份校验/seq 去重/速率限制属于服务端网络层，不在这里做（见 docs/architecture/overview.md §3.2）。
	var players: Dictionary = next.get("players", {})
	var player_ids: Array = players.keys()
	player_ids.sort()  # 固定迭代顺序是可复现前提，禁止依赖 Dictionary 插入顺序。
	for pid in player_ids:
		var player: Dictionary = players[pid]
		var input: Dictionary = inputs_by_player.get(pid, {})
		var move := Vector2(float(input.get("moveX", 0.0)), float(input.get("moveY", 0.0)))
		if move.length() > 1.0:
			move = move.normalized()
		var origin := Vector2(float(player.get("x", 0.0)), float(player.get("y", 0.0)))
		# Sprint2 向后兼容扩展：每玩家速度乘数（负重/浮石等），缺省 1.0 与 Sprint1 行为完全一致。
		var speed_mult: float = float(player.get("speedMult", 1.0))
		# S12（ADR-022）：姿态移速（flags bit1 潜行 ×0.55 / bit2 奔跑 ×1.5；潜行优先）；预测/服务端共用同一 step。
		var flags: int = int(input.get("flags", 0))
		var stance_mult: float = 1.0
		if (flags & BAL.INPUT_FLAG_CROUCH) != 0:
			stance_mult = BAL.STANCE_CROUCH_SPEED_MULT
		elif (flags & BAL.INPUT_FLAG_SPRINT) != 0:
			stance_mult = BAL.STANCE_SPRINT_SPEED_MULT
		var desired: Vector2 = origin + move * PLAYER_SPEED * speed_mult * stance_mult * dt
		desired = resolve_collisions(desired, PLAYER_RADIUS, next.get("colliders", []))
		player["x"] = desired.x
		player["y"] = desired.y
		var aim := Vector2(float(input.get("aimX", 0.0)), float(input.get("aimY", 0.0)))
		if aim.length() > EPS:
			player["angle"] = atan2(aim.y, aim.x)
		players[pid] = player

	# ---- 阶段 2：环境（TODO，无实现）----
	# TODO(engineering-lead, T5-S2-ENV)：权威 LightState 更新、电力/噪声/门拓扑、
	#   SignalQueue.push({type, origin, position, intensity, tick})；输出写入 next["lights"] 与信号队列。
	#   当前阶段不产生任何状态变更，避免用占位逻辑伪装功能。

	# ---- 阶段 3：异常（TODO，无实现）----
	# TODO(文策渊 + engineering-lead, T5-S2-ANOMALY)：加载 anomaly/definitions/*.json，
	#   按条件→阈值→冷却→状态机 reduce_anomaly(ctx)，只产出可观察线索，不泄露真实规则。

	# ---- 阶段 4：AI（TODO，无实现）----
	# TODO(engineering-lead, T5-S2-AI)：消费 SignalQueue 快照做感知/状态机/寻路，
	#   写 next["enemies"] 的粗档 alertBand；须提供 dump_snapshot() 供 headless 断言。

	# ---- 阶段 5：任务 / 撤离 / 结算意图（TODO，无实现）----
	# TODO(engineering-lead, T5-S3-MISSION)：目标进度、撤离窗口、幂等结算键 sessionId+extractionId；
	#   服务端权威事务，客户端永不提交结果值。

	next["tick"] = int(next.get("tick", 0)) + 1
	return next


static func resolve_collisions(point: Vector2, radius: float, colliders: Array) -> Vector2:
	# 公共碰撞解析：圆形实体 vs 轴对齐矩形（AABB）的最小推出。
	# Sprint2 起供敌意 AI / 模拟层复用（原 _resolve_collisions 更名，行为不变）。
	# TODO(engineering-lead, T5-S2-WORLD)：替换为 roomStatic 的墙体线段 + 连续碰撞/扫描，
	#   与可见性射线共用同一份线段数据；当前 AABB 已由 mapgen 从同一墙线段几何派生（门洞一致）。
	var p: Vector2 = point
	for collider in colliders:
		var rx: float = float(collider.get("x", 0.0))
		var ry: float = float(collider.get("y", 0.0))
		var rw: float = float(collider.get("w", 0.0))
		var rh: float = float(collider.get("h", 0.0))
		var nearest := Vector2(
			clampf(p.x, rx, rx + rw),
			clampf(p.y, ry, ry + rh)
		)
		var delta: Vector2 = p - nearest
		var dist: float = delta.length()
		if dist >= radius:
			continue
		if dist > EPS:
			p = nearest + delta.normalized() * radius
		else:
			# 圆心落入矩形内部：沿最小穿透轴推出。
			var left: float = p.x - rx
			var right: float = rx + rw - p.x
			var top: float = p.y - ry
			var bottom: float = ry + rh - p.y
			var minimum: float = min(left, min(right, min(top, bottom)))
			if minimum == left:
				p.x = rx - radius
			elif minimum == right:
				p.x = rx + rw + radius
			elif minimum == top:
				p.y = ry - radius
			else:
				p.y = ry + rh + radius
	return p
