# bot_nav.gd
# 职责：headless 机器人（game_bot.gd）的栅格寻路。只吃协议 roomStatic 的几何（size / colliders），
#   不读取服务器地图生成器内部数据 —— 与真实客户端拿到信息的路径一致。
# 依赖：无（仅 GDScript 基础类型与 Nav 常量）。
# 用法：
#   var nav: Dictionary = BotNav.build(room_static)
#   var path: Array = BotNav.find_path(nav, Vector2(from), Vector2(to))  # [Vector2...] 不含起点，含终点；不可达=[]
# 说明：格 16u；碰撞体按 PLAYER_RADIUS+1=11 外扩后，格心落入红区 → 阻挡；8 邻域 BFS（斜向禁穿角）；
#   路径做视线拉直（每 6u 抽样查阻挡格）。纯函数：是（无状态，除返回结构外不改入参）。

extends RefCounted

const CELL: float = 16.0
const INFLATE: float = 11.0

const DIRS: Array = [
	Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1),
	Vector2i(1, 1), Vector2i(1, -1), Vector2i(-1, 1), Vector2i(-1, -1),
]


static func build(rs: Dictionary) -> Dictionary:
	var sz: Dictionary = rs.get("size", {})
	var min_x: float = float(sz.get("min_x", 0.0))
	var min_y: float = float(sz.get("min_y", 0.0))
	var max_x: float = float(sz.get("max_x", 0.0))
	var max_y: float = float(sz.get("max_y", 0.0))
	var cols: int = maxi(1, int(ceil((max_x - min_x) / CELL)))
	var rows: int = maxi(1, int(ceil((max_y - min_y) / CELL)))
	var blocked: PackedByteArray = PackedByteArray()
	blocked.resize(cols * rows)
	blocked.fill(0)
	var rects: Array = []
	for c in rs.get("colliders", []):
		if c is Dictionary:
			rects.append(Rect2(
				float(c.get("x", 0.0)) - INFLATE, float(c.get("y", 0.0)) - INFLATE,
				float(c.get("w", 0.0)) + 2.0 * INFLATE, float(c.get("h", 0.0)) + 2.0 * INFLATE))
	for r in range(rows):
		for c2 in range(cols):
			var cx: float = min_x + (float(c2) + 0.5) * CELL
			var cy: float = min_y + (float(r) + 0.5) * CELL
			for rc in rects:
				if cx > rc.position.x and cx < rc.end.x and cy > rc.position.y and cy < rc.end.y:
					blocked[r * cols + c2] = 1
					break
	return {
		"cell": CELL, "min_x": min_x, "min_y": min_y, "cols": cols, "rows": rows,
		"blocked": blocked,
	}


static func _cell_of(nav: Dictionary, p: Vector2) -> Vector2i:
	var cols: int = int(nav["cols"])
	var rows: int = int(nav["rows"])
	var c: int = int(floor((p.x - float(nav["min_x"])) / CELL))
	var r: int = int(floor((p.y - float(nav["min_y"])) / CELL))
	return Vector2i(clampi(c, 0, cols - 1), clampi(r, 0, rows - 1))


static func _is_blocked(nav: Dictionary, c: int, r: int) -> bool:
	var cols: int = int(nav["cols"])
	var rows: int = int(nav["rows"])
	if c < 0 or r < 0 or c >= cols or r >= rows:
		return true
	return int(nav["blocked"][r * cols + c]) == 1


static func is_free_point(nav: Dictionary, p: Vector2) -> bool:
	var cc: Vector2i = _cell_of(nav, p)
	return not _is_blocked(nav, cc.x, cc.y)


static func nearest_free(nav: Dictionary, p: Vector2) -> Vector2:
	var cc: Vector2i = _cell_of(nav, p)
	if not _is_blocked(nav, cc.x, cc.y):
		return p
	for rad in range(1, 9):
		for dr in range(-rad, rad + 1):
			for dc in range(-rad, rad + 1):
				if absi(dr) != rad and absi(dc) != rad:
					continue
				if _is_blocked(nav, cc.x + dc, cc.y + dr):
					continue
				return Vector2(
					float(nav["min_x"]) + (float(cc.x + dc) + 0.5) * CELL,
					float(nav["min_y"]) + (float(cc.y + dr) + 0.5) * CELL
				)
	return p


static func find_path(nav: Dictionary, from: Vector2, to: Vector2) -> Array:
	var cols: int = int(nav["cols"])
	var rows: int = int(nav["rows"])
	var start: Vector2i = _cell_of(nav, from)
	var goal: Vector2i = _cell_of(nav, to)
	if _is_blocked(nav, start.x, start.y):
		start = _cell_of(nav, nearest_free(nav, from))
	if _is_blocked(nav, goal.x, goal.y):
		goal = _cell_of(nav, nearest_free(nav, to))
	if _is_blocked(nav, start.x, start.y) or _is_blocked(nav, goal.x, goal.y):
		return []
	var start_i: int = start.y * cols + start.x
	var goal_i: int = goal.y * cols + goal.x
	var parent: PackedInt32Array = PackedInt32Array()
	parent.resize(cols * rows)
	parent.fill(-2)
	var queue: PackedInt32Array = PackedInt32Array()
	parent[start_i] = -1
	queue.append(start_i)
	var head: int = 0
	var found: bool = start_i == goal_i
	while head < queue.size() and not found:
		var cur: int = queue[head]
		head += 1
		var cx: int = cur % cols
		var cy: int = int(cur / cols)
		for d in DIRS:
			var nx: int = cx + d.x
			var ny: int = cy + d.y
			if _is_blocked(nav, nx, ny):
				continue
			if d.x != 0 and d.y != 0:
				if _is_blocked(nav, cx + d.x, cy) or _is_blocked(nav, cx, cy + d.y):
					continue
			var ni: int = ny * cols + nx
			if parent[ni] != -2:
				continue
			parent[ni] = cur
			if ni == goal_i:
				found = true
				break
			queue.append(ni)
	if not found and start_i != goal_i:
		return []
	var cells: Array = []
	var walk: int = goal_i
	while walk != -1:
		cells.append(walk)
		walk = parent[walk]
	cells.reverse()
	var pts: Array = []
	for ci_v in cells:
		var ci: int = int(ci_v)
		pts.append(Vector2(
			float(nav["min_x"]) + (float(ci % cols) + 0.5) * CELL,
			float(nav["min_y"]) + (float(int(ci / cols)) + 0.5) * CELL
		))
	if pts.size() > 0:
		pts[pts.size() - 1] = nearest_free(nav, to)
	return _simplify(nav, from, pts)


static func _clear(nav: Dictionary, a: Vector2, b: Vector2) -> bool:
	var d: float = a.distance_to(b)
	if d < 0.01:
		return true
	var steps: int = int(ceil(d / 6.0))
	for k in range(1, steps + 1):
		var t: float = float(k) / float(steps)
		if not is_free_point(nav, a.lerp(b, t)):
			return false
	return true


static func _simplify(nav: Dictionary, from: Vector2, pts: Array) -> Array:
	if pts.size() <= 1:
		return pts
	var out: Array = []
	var anchor: Vector2 = from
	var i: int = 0
	while i < pts.size():
		var picked: int = i
		var j: int = pts.size() - 1
		while j > i:
			if _clear(nav, anchor, pts[j]):
				picked = j
				break
			j -= 1
		out.append(pts[picked])
		anchor = pts[picked]
		i = picked + 1
	return out
