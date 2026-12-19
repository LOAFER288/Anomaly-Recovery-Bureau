# mapgen.gd
# 职责：纯函数确定性灰盒地图生成（graybox-mvp-spec.md §6）：
#   6–10 个房间（6 类房型：entry/hall/lab/archive/storage/exit，三档尺寸）+ 2 格宽走廊（2–4 格长，
#   无门开口）+ 分支树/链式/环拓扑；出口距入口 BFS ≥3 跳；房间不重叠且间隔 ≥1 格；
#   archive 房 2–4 个 64×64 掩体（同时进墙体线段与碰撞体）；墙体线段与碰撞体来自同一份几何
#   （走廊开口在墙线段与碰撞体上都是缺口）。
#   产出：targetCategory（4 类异常随机 1 类）、5 件异常落点（4 类各 1 + 目标类别 +1；不在 entry/exit；
#   每房 ≤2、同房相距 ≥96u、距房边 ≥48u；镜苔带 fakeAnchor ≤64u 同房）、房间灯（entry/exit 常亮、
#   中间房 p=0.7、storage 无灯）、撤离区 128×128、4 出生点、enemy_spawn、origin_room（停电首跳）、room_graph。
# 依赖：res://game/shared/rng.gd、res://game/shared/balance.gd；禁 Node/SceneTree/Time/randi()/网络。
# 纯函数：是（同 room_seed 逐字段一致）。
# 单测：tests/integration/raid_sim_poc.gd（确定性/房型/连通/物理可达/物品分布/约束）。
# 已知简化：ring 拓扑在布局后尝试补 1 条几何可行的余边（同轴对齐、间距 2–4 格）；几何不可行时回落为
#   连通树（仍满足连通与出口 ≥3 跳）。TODO(engineering-lead, S2-MAP)：ring 强制闭环布局。

class_name ArbMapGen
extends RefCounted

const Rng = preload("res://game/shared/rng.gd")
const BAL = preload("res://game/shared/balance.gd")

const ANOMALY_KINDS: Array = ["echo_canister", "mirror_moss", "negative_mass_stone", "hush_doll"]
const MIDDLE_KINDS: Array = ["hall", "lab", "archive", "storage"]
const EPS: float = 0.0001
const CELL: float = BAL.CELL_SIZE


static func generate(room_seed: int) -> Dictionary:
	var rng = Rng.new(room_seed)  # type: ignore
	var room_count: int = rng.next_int_range(BAL.ROOM_COUNT_MIN, BAL.ROOM_COUNT_MAX)

	# ---- 1) 拓扑（分支/链/环）+ 出口 ≥ 3 跳 ----
	var topo: Dictionary = _build_topology(rng, room_count)
	var n: int = room_count
	var adj: Array = topo["adj"]
	var edge_set: Dictionary = topo["edges"]
	var exit_idx: int = int(topo["exit"])

	# ---- 2) 房型（entry/exit + 中间房按权重抽；≥1 storage 且 ≥1 lab/archive）----
	var kinds: Array = _assign_kinds(rng, n, exit_idx)

	# ---- 3) 网格布局（房间 + 走廊，失败重试；最终回退链式）----
	var layout: Dictionary = {"ok": false}
	for attempt in range(25):
		layout = _try_layout(rng, adj, kinds, n, exit_idx == -1)
		if bool(layout.get("ok", false)):
			break
	if not bool(layout.get("ok", false)):
		layout = _fallback_chain_layout(kinds, n)
	var node_rects: Array = layout["rects"]       # 索引 -> {cx,cy,w,h}（格）
	var corridors_c: Array = layout["corridors"]  # {a,b,x,y,w,h,dir}（格，a/b 为节点索引）
	var extra_edge_added: bool = false
	# ring：尝试补 1 条几何可行余边（同轴、间距 2–4 格、重叠 ≥2 格）
	for a in range(n):
		for b in range(a + 1, n):
			if edge_set.has(_edge_key(a, b)):
				continue
			var cand: Dictionary = _extra_corridor_between(node_rects[a], node_rects[b])
			if not cand.is_empty():
				# 余边走廊不得穿过其他房间
				if _corridor_clear(cand, node_rects, a, b):
					cand["a"] = a
					cand["b"] = b
					corridors_c.append(cand)
					edge_set[_edge_key(a, b)] = true
					adj[a].append(b)
					adj[b].append(a)
					adj[a].sort()
					adj[b].sort()
					extra_edge_added = true
					break
		if extra_edge_added:
			break

	# ---- 4) 世界坐标房间 / 走廊 ----
	var rooms: Array = []
	var room_rects: Array = []  # 索引 -> {x,y,w,h} 世界
	for i in range(n):
		var r: Dictionary = node_rects[i]
		var rid: String = "r%d" % i
		var wx: float = float(int(r["cx"])) * CELL
		var wy: float = float(int(r["cy"])) * CELL
		var ww: float = float(int(r["w"])) * CELL
		var wh: float = float(int(r["h"])) * CELL
		rooms.append({"id": rid, "x": wx, "y": wy, "w": ww, "h": wh, "kind": str(kinds[i])})
		room_rects.append({"x": wx, "y": wy, "w": ww, "h": wh})

	var corridors: Array = []
	for c in corridors_c:
		var a: int = int(c["a"])
		var b: int = int(c["b"])
		corridors.append({
			"a": "r%d" % a, "b": "r%d" % b,
			"x": float(int(c["x"])) * CELL, "y": float(int(c["y"])) * CELL,
			"w": float(int(c["w"])) * CELL, "h": float(int(c["h"])) * CELL,
			"dir": str(c["dir"]),
		})

	# ---- 5) 墙体线段 + 碰撞体（同一份几何；开口=走廊接入段）----
	var walls: Array = []
	var colliders: Array = []
	# 5.1 收集每个房间各边的开口区间
	var openings: Array = []
	for i in range(n):
		openings.append({"n": [], "s": [], "w": [], "e": []})
	for c in corridors_c:
		var cw: Dictionary = _corridor_sides(c, node_rects)
		var ra: Dictionary = cw["room_a"]
		var rb: Dictionary = cw["room_b"]
		openings[ra["index"]][ra["side"]].append(ra["range"])
		openings[rb["index"]][rb["side"]].append(rb["range"])
	# 5.2 房间四面墙（扣除开口）
	for i in range(n):
		var rr: Dictionary = room_rects[i]
		var op: Dictionary = openings[i]
		_emit_side(walls, colliders, float(rr["x"]), float(rr["y"]), float(rr["x"]) + float(rr["w"]), float(rr["y"]), op["n"])
		_emit_side(walls, colliders, float(rr["x"]), float(rr["y"]) + float(rr["h"]), float(rr["x"]) + float(rr["w"]), float(rr["y"]) + float(rr["h"]), op["s"])
		_emit_side(walls, colliders, float(rr["x"]), float(rr["y"]), float(rr["x"]), float(rr["y"]) + float(rr["h"]), op["w"])
		_emit_side(walls, colliders, float(rr["x"]) + float(rr["w"]), float(rr["y"]), float(rr["x"]) + float(rr["w"]), float(rr["y"]) + float(rr["h"]), op["e"])
	# 5.3 走廊两侧长墙
	for c in corridors:
		var cx: float = float(c["x"])
		var cy: float = float(c["y"])
		var cw2: float = float(c["w"])
		var ch2: float = float(c["h"])
		if str(c["dir"]) == "h":
			_emit_wall(walls, colliders, cx, cy, cx + cw2, cy)
			_emit_wall(walls, colliders, cx, cy + ch2, cx + cw2, cy + ch2)
		else:
			_emit_wall(walls, colliders, cx, cy, cx, cy + ch2)
			_emit_wall(walls, colliders, cx + cw2, cy, cx + cw2, cy + ch2)

	# ---- 6) 出生点 / 撤离区 ----
	var entry_rect: Dictionary = room_rects[0]
	var entry_cx: float = float(entry_rect["x"]) + float(entry_rect["w"]) * 0.5
	var entry_cy: float = float(entry_rect["y"]) + float(entry_rect["h"]) * 0.5
	var spawn_points: Array = []
	var offsets: Array = [Vector2(-48.0, -48.0), Vector2(48.0, -48.0), Vector2(-48.0, 48.0), Vector2(48.0, 48.0)]
	for k in range(BAL.SPAWN_POINT_COUNT):
		var off: Vector2 = offsets[k % offsets.size()]
		spawn_points.append({"x": entry_cx + off.x, "y": entry_cy + off.y})
	var spawn := {"x": entry_cx, "y": entry_cy}

	var exit_rect: Dictionary = room_rects[exit_idx]
	var exit_cx: float = float(exit_rect["x"]) + float(exit_rect["w"]) * 0.5
	var exit_cy: float = float(exit_rect["y"]) + float(exit_rect["h"]) * 0.5
	var half_zone: float = BAL.EXTRACTION_ZONE_SIZE * 0.5
	var extraction := {"x": exit_cx - half_zone, "y": exit_cy - half_zone, "w": BAL.EXTRACTION_ZONE_SIZE, "h": BAL.EXTRACTION_ZONE_SIZE}

	# ---- 7) archive 掩体（2–4 个 64×64；进墙体线段 + 碰撞体；保证房间/地图格级连通）----
	var covers: Array = []
	var covers_by_room: Dictionary = {}
	for i in range(n):
		if str(kinds[i]) != "archive":
			continue
		var placed_covers: Array = _place_covers(rng, i, node_rects[i], openings[i], covers)
		covers_by_room[i] = placed_covers
		for cv in placed_covers:
			covers.append(cv)
			_add_cover_geometry(walls, colliders, cv)
	# 格级连通性自检（掩体若切断则逐个撤销）
	if not covers.is_empty():
		var attempts_guard: int = 0
		while attempts_guard < 16 and not _cell_connected(node_rects, corridors_c, covers):
			attempts_guard += 1
			if covers.is_empty():
				break
			var removed: Dictionary = covers.pop_back()
			for i in range(n):
				if covers_by_room.has(i):
					var arr: Array = covers_by_room[i]
					arr.erase(removed)
			# 重建几何（简单：重新生成墙/碰撞体会丢掉已加掩体，改为重建整份）
			walls = []
			colliders = []
			_rebuild_static_geometry(walls, colliders, n, room_rects, openings, corridors, covers)

	# ---- 8) 房间灯 ----
	var room_lights: Array = []
	for i in range(n):
		var kind: String = str(kinds[i])
		if kind == "storage":
			continue  # 暗储间无灯
		var rr: Dictionary = room_rects[i]
		var on: bool = true
		if kind == "hall" or kind == "lab" or kind == "archive":
			on = rng.next_float() < BAL.LIGHT_INITIAL_ON_PROB
		room_lights.append({
			"id": "light_r%d" % i,
			"x": float(rr["x"]) + float(rr["w"]) * 0.5,
			"y": float(rr["y"]) + float(rr["h"]) * 0.5,
			"roomId": "r%d" % i,
			"kind": "fluorescent",
			"on": on,
		})

	# ---- 9) 邻接表（含余边）----
	var room_graph: Dictionary = {}
	for i in range(n):
		var nbs: Array = []
		for j in adj[i]:
			nbs.append("r%d" % int(j))
		nbs.sort()
		room_graph["r%d" % i] = nbs

	# ---- 10) 目标类别 + 5 件异常落点 ----
	var target_category: String = str(ANOMALY_KINDS[rng.next_int_range(0, ANOMALY_KINDS.size() - 1)])
	var item_spawns: Array = _place_items(rng, rooms, room_rects, openings, covers, target_category)

	# ---- 11) 听伥出生房间 / 停电起始房间 ----
	var hops_from_entry: Dictionary = _hops_from(room_graph, "r0")
	var hops_from_exit: Dictionary = _hops_from(room_graph, "r%d" % exit_idx)
	var enemy_spawn: Dictionary = _choose_enemy_spawn(rooms, room_rects, room_graph, hops_from_entry, spawn, extraction)
	var origin_room: String = _choose_origin_room(kinds, room_graph, hops_from_exit)

	# ---- 12) 包围盒 ----
	var min_x: float = INF
	var min_y: float = INF
	var max_x: float = -INF
	var max_y: float = -INF
	for rr in room_rects:
		min_x = minf(min_x, float(rr["x"]))
		min_y = minf(min_y, float(rr["y"]))
		max_x = maxf(max_x, float(rr["x"]) + float(rr["w"]))
		max_y = maxf(max_y, float(rr["y"]) + float(rr["h"]))
	for c in corridors:
		min_x = minf(min_x, float(c["x"]))
		min_y = minf(min_y, float(c["y"]))
		max_x = maxf(max_x, float(c["x"]) + float(c["w"]))
		max_y = maxf(max_y, float(c["y"]) + float(c["h"]))

	return {
		"roomSeed": room_seed,
		"rooms": rooms,
		"corridors": corridors,
		"covers": covers,
		"walls": walls,
		"colliders": colliders,
		"room_lights": room_lights,
		"room_graph": room_graph,
		"spawn": spawn,
		"spawn_points": spawn_points,
		"extraction": extraction,
		"item_spawns": item_spawns,
		"targetCategory": target_category,
		"origin_room": origin_room,
		"enemy_spawn": enemy_spawn,
		"layout_type": str(topo["layout"]),
		"ring_extra_edge": extra_edge_added,
		"size": {"min_x": min_x, "min_y": min_y, "max_x": max_x, "max_y": max_y},
	}


# =========================================================================
# 拓扑 / 房型
# =========================================================================

static func _build_topology(rng, n: int) -> Dictionary:
	var layout: String = "branch"
	for attempt in range(20):
		var roll: float = rng.next_float()
		if roll < BAL.LAYOUT_BRANCH_P:
			layout = "branch"
		elif roll < BAL.LAYOUT_BRANCH_P + BAL.LAYOUT_CHAIN_P:
			layout = "chain"
		else:
			layout = "ring"
		var adj: Array = []
		for i in range(n):
			adj.append([])
		var edges: Dictionary = {}
		if layout == "chain":
			for i in range(n - 1):
				_add_edge(adj, edges, i, i + 1)
		else:
			for i in range(1, n):
				var parent: int = rng.next_int_range(0, i - 1)
				_add_edge(adj, edges, parent, i)
			if layout == "ring":
				for tries in range(12):
					var a: int = rng.next_int_range(0, n - 1)
					var b: int = rng.next_int_range(0, n - 1)
					if a == b or edges.has(_edge_key(a, b)):
						continue
					_add_edge(adj, edges, a, b)
					break
		for i in range(n):
			adj[i].sort()
		var depths: Array = _bfs_depths(adj, 0)
		var exit_idx: int = 0
		for i in range(n):
			if int(depths[i]) > int(depths[exit_idx]):
				exit_idx = i
		if int(depths[exit_idx]) >= BAL.MIN_EXIT_DISTANCE_HOPS:
			return {"adj": adj, "edges": edges, "exit": exit_idx, "layout": layout}
	# 回退：链式（出口必为末节点，跳数 N-1 ≥ 5）
	var adj2: Array = []
	for i in range(n):
		adj2.append([])
	var edges2: Dictionary = {}
	for i in range(n - 1):
		_add_edge(adj2, edges2, i, i + 1)
	return {"adj": adj2, "edges": edges2, "exit": n - 1, "layout": "chain"}


static func _add_edge(adj: Array, edges: Dictionary, a: int, b: int) -> void:
	if a == b or edges.has(_edge_key(a, b)):
		return
	edges[_edge_key(a, b)] = true
	adj[a].append(b)
	adj[b].append(a)


static func _assign_kinds(rng, n: int, exit_idx: int) -> Array:
	var kinds: Array = []
	for attempt in range(40):
		kinds = []
		for i in range(n):
			kinds.append("")
		kinds[0] = "entry"
		kinds[exit_idx] = "exit"
		var has_storage: bool = false
		var has_lab_or_archive: bool = false
		for i in range(n):
			if i == 0 or i == exit_idx:
				continue
			var pick: String = _weighted_middle_kind(rng)
			kinds[i] = pick
			if pick == "storage":
				has_storage = true
			if pick == "lab" or pick == "archive":
				has_lab_or_archive = true
		if has_storage and has_lab_or_archive:
			return kinds
	# 回退：强制满足 ≥1 storage 且 ≥1 lab/archive
	var middle: Array = []
	for i in range(n):
		if i != 0 and i != exit_idx:
			middle.append(i)
	if middle.size() >= 2:
		kinds[int(middle[0])] = "storage"
		kinds[int(middle[1])] = "lab"
	for i in middle:
		if str(kinds[int(i)]) == "" or str(kinds[int(i)]) == "entry" or str(kinds[int(i)]) == "exit":
			kinds[int(i)] = "hall"
	return kinds


static func _weighted_middle_kind(rng) -> String:
	var w_hall: float = BAL.ROOM_TYPE_WEIGHT_HALL
	var w_lab: float = BAL.ROOM_TYPE_WEIGHT_LAB
	var w_archive: float = BAL.ROOM_TYPE_WEIGHT_ARCHIVE
	var w_storage: float = BAL.ROOM_TYPE_WEIGHT_STORAGE
	var total: float = w_hall + w_lab + w_archive + w_storage
	var roll: float = rng.next_float() * total
	if roll < w_hall:
		return "hall"
	roll -= w_hall
	if roll < w_lab:
		return "lab"
	roll -= w_lab
	if roll < w_archive:
		return "archive"
	return "storage"


static func _size_cells(kind: String) -> Vector2i:
	match kind:
		"entry", "lab", "exit":
			return BAL.ROOM_SIZE_MEDIUM
		"hall", "archive":
			return BAL.ROOM_SIZE_LARGE
		"storage":
			return BAL.ROOM_SIZE_SMALL
	return BAL.ROOM_SIZE_MEDIUM


# =========================================================================
# 网格布局
# =========================================================================

static func _try_layout(rng, adj: Array, kinds: Array, n: int, _force_chain: bool) -> Dictionary:
	var rects: Array = []
	for i in range(n):
		rects.append({})
	var s0: Vector2i = _size_cells(str(kinds[0]))
	rects[0] = {"cx": 0, "cy": 0, "w": s0.x, "h": s0.y}
	var corridors: Array = []
	var placed: Array = [0]
	var parent_of: Array = []
	for i in range(n):
		parent_of.append(-1)
	# BFS 顺序与父节点
	var order: Array = [0]
	var head: int = 0
	while head < order.size():
		var cur: int = int(order[head])
		head += 1
		for nb in adj[cur]:
			var j: int = int(nb)
			if not (j in order):
				order.append(j)
				parent_of[j] = cur
	if order.size() < n:
		return {"ok": false}

	for oi in range(1, order.size()):
		var node: int = int(order[oi])
		var parent: int = int(parent_of[node])
		var pa: Dictionary = rects[parent]
		var size: Vector2i = _size_cells(str(kinds[node]))
		var placed_ok: bool = false
		for attempt in range(80):
			var dir: int = rng.next_int_range(0, 3)  # 0=E,1=W,2=S,3=N
			var gap: int = rng.next_int_range(BAL.CORRIDOR_MIN_CELLS, BAL.CORRIDOR_MAX_CELLS)
			var cand: Dictionary = {"cx": 0, "cy": 0, "w": size.x, "h": size.y}
			var corr: Dictionary = {}
			if dir == 0 or dir == 1:
				# 水平走廊：新房间 cy 在保证 y 重叠 ≥2 的范围内随机
				var cy_lo: int = int(pa["cy"]) - (size.y - 2)
				var cy_hi: int = int(pa["cy"]) + int(pa["h"]) - 2
				cand["cy"] = rng.next_int_range(cy_lo, cy_hi)
				if dir == 0:
					cand["cx"] = int(pa["cx"]) + int(pa["w"]) + gap
					corr = {"a": parent, "b": node, "x": int(pa["cx"]) + int(pa["w"]), "y": 0, "w": gap, "h": BAL.CORRIDOR_WIDTH_CELLS, "dir": "h"}
				else:
					cand["cx"] = int(pa["cx"]) - gap - size.x
					corr = {"a": parent, "b": node, "x": int(pa["cx"]) - gap, "y": 0, "w": gap, "h": BAL.CORRIDOR_WIDTH_CELLS, "dir": "h"}
				var ov_lo: int = maxi(int(pa["cy"]), int(cand["cy"]))
				var ov_hi: int = mini(int(pa["cy"]) + int(pa["h"]), int(cand["cy"]) + size.y)
				if ov_hi - ov_lo < BAL.CORRIDOR_WIDTH_CELLS:
					continue
				corr["y"] = rng.next_int_range(ov_lo, ov_hi - BAL.CORRIDOR_WIDTH_CELLS)
			else:
				var cx_lo: int = int(pa["cx"]) - (size.x - 2)
				var cx_hi: int = int(pa["cx"]) + int(pa["w"]) - 2
				cand["cx"] = rng.next_int_range(cx_lo, cx_hi)
				if dir == 2:
					cand["cy"] = int(pa["cy"]) + int(pa["h"]) + gap
					corr = {"a": parent, "b": node, "x": 0, "y": int(pa["cy"]) + int(pa["h"]), "w": BAL.CORRIDOR_WIDTH_CELLS, "h": gap, "dir": "v"}
				else:
					cand["cy"] = int(pa["cy"]) - gap - size.y
					corr = {"a": parent, "b": node, "x": 0, "y": int(pa["cy"]) - gap, "w": BAL.CORRIDOR_WIDTH_CELLS, "h": gap, "dir": "v"}
				var ovx_lo: int = maxi(int(pa["cx"]), int(cand["cx"]))
				var ovx_hi: int = mini(int(pa["cx"]) + int(pa["w"]), int(cand["cx"]) + size.x)
				if ovx_hi - ovx_lo < BAL.CORRIDOR_WIDTH_CELLS:
					continue
				corr["x"] = rng.next_int_range(ovx_lo, ovx_hi - BAL.CORRIDOR_WIDTH_CELLS)
			# 边界保护（避免无限外扩）
			if absi(int(cand["cx"])) > 60 or absi(int(cand["cy"])) > 60:
				continue
			if not _rect_clear_of_placed(cand, rects, placed):
				continue
			if not _corridor_clear_of_placed(corr, rects, placed):
				continue
			rects[node] = cand
			corridors.append(corr)
			placed.append(node)
			placed_ok = true
			break
		if not placed_ok:
			return {"ok": false}
	return {"ok": true, "rects": rects, "corridors": corridors}


static func _fallback_chain_layout(kinds: Array, n: int) -> Dictionary:
	var rects: Array = []
	var corridors: Array = []
	var x_cursor: int = 0
	for i in range(n):
		var size: Vector2i = _size_cells(str(kinds[i]))
		if i == 0:
			rects.append({"cx": 0, "cy": 0, "w": size.x, "h": size.y})
			continue
		var prev: Dictionary = rects[i - 1]
		var gap: int = BAL.CORRIDOR_MIN_CELLS
		var cy: int = int(prev["cy"]) + 0
		var corr_y: int = int(prev["cy"]) + 1
		var new_cx: int = int(prev["cx"]) + int(prev["w"]) + gap
		rects.append({"cx": new_cx, "cy": cy, "w": size.x, "h": size.y})
		corridors.append({"a": i - 1, "b": i, "x": int(prev["cx"]) + int(prev["w"]), "y": corr_y, "w": gap, "h": BAL.CORRIDOR_WIDTH_CELLS, "dir": "h"})
		x_cursor = new_cx
	return {"ok": true, "rects": rects, "corridors": corridors}


static func _rect_clear_of_placed(cand: Dictionary, rects: Array, placed: Array) -> bool:
	for pi in placed:
		var r: Dictionary = rects[int(pi)]
		# 间隔 ≥1 格：候选矩形外扩 1 格后不得与已放置房间相交
		if _cells_intersect(
			{"x": int(cand["cx"]) - 1, "y": int(cand["cy"]) - 1, "w": int(cand["w"]) + 2, "h": int(cand["h"]) + 2},
			{"x": int(r["cx"]), "y": int(r["cy"]), "w": int(r["w"]), "h": int(r["h"])}
		):
			return false
	return true


static func _corridor_clear_of_placed(corr: Dictionary, rects: Array, placed: Array) -> bool:
	# 走廊不得与任何已放置房间重叠；与"非父房间"还需保持至少 1 格间隙（候选新房间尚未入 placed）
	for pi in placed:
		var rc: Dictionary = rects[int(pi)]
		var r: Dictionary = {"x": int(rc["cx"]), "y": int(rc["cy"]), "w": int(rc["w"]), "h": int(rc["h"])}
		if _cells_intersect(corr, r):
			return false
		if int(pi) != int(corr["a"]):
			if _cells_intersect(
				{"x": int(corr["x"]) - 1, "y": int(corr["y"]) - 1, "w": int(corr["w"]) + 2, "h": int(corr["h"]) + 2},
				r
			):
				return false
	return true


static func _cells_intersect(a: Dictionary, b: Dictionary) -> bool:
	return int(a["x"]) < int(b["x"]) + int(b["w"]) and int(b["x"]) < int(a["x"]) + int(a["w"]) \
		and int(a["y"]) < int(b["y"]) + int(b["h"]) and int(b["y"]) < int(a["y"]) + int(a["h"])


static func _corridor_clear(corr: Dictionary, rects: Array, a: int, b: int) -> bool:
	for i in range(rects.size()):
		if i == a or i == b:
			continue
		var rcell: Dictionary = rects[i]
		var r: Dictionary = {"x": int(rcell["cx"]), "y": int(rcell["cy"]), "w": int(rcell["w"]), "h": int(rcell["h"])}
		if _cells_intersect(
			{"x": int(corr["x"]) - 1, "y": int(corr["y"]) - 1, "w": int(corr["w"]) + 2, "h": int(corr["h"]) + 2},
			r
		):
			return false
	return true


static func _extra_corridor_between(ra: Dictionary, rb: Dictionary) -> Dictionary:
	# 同轴对齐且间距 2–4 格、横向重叠 ≥2 格时生成走廊
	var ax: int = int(ra["cx"])
	var ay: int = int(ra["cy"])
	var aw: int = int(ra["w"])
	var ah: int = int(ra["h"])
	var bx: int = int(rb["cx"])
	var by: int = int(rb["cy"])
	var bw: int = int(rb["w"])
	var bh: int = int(rb["h"])
	# 水平相邻：A 左 B 右或反之
	for order in range(2):
		var l: Dictionary = ra if order == 0 else rb
		var r2: Dictionary = rb if order == 0 else ra
		var gap: int = int(r2["cx"]) - (int(l["cx"]) + int(l["w"]))
		if gap >= BAL.CORRIDOR_MIN_CELLS and gap <= BAL.CORRIDOR_MAX_CELLS:
			var ov_lo: int = maxi(int(l["cy"]), int(r2["cy"]))
			var ov_hi: int = mini(int(l["cy"]) + int(l["h"]), int(r2["cy"]) + int(r2["h"]))
			if ov_hi - ov_lo >= BAL.CORRIDOR_WIDTH_CELLS:
				return {"x": int(l["cx"]) + int(l["w"]), "y": ov_lo, "w": gap, "h": BAL.CORRIDOR_WIDTH_CELLS, "dir": "h"}
		var gapv: int = int(r2["cy"]) - (int(l["cy"]) + int(l["h"]))
		if gapv >= BAL.CORRIDOR_MIN_CELLS and gapv <= BAL.CORRIDOR_MAX_CELLS:
			var ovx_lo: int = maxi(int(l["cx"]), int(r2["cx"]))
			var ovx_hi: int = mini(int(l["cx"]) + int(l["w"]), int(r2["cx"]) + int(r2["w"]))
			if ovx_hi - ovx_lo >= BAL.CORRIDOR_WIDTH_CELLS:
				return {"x": ovx_lo, "y": int(l["cy"]) + int(l["h"]), "w": BAL.CORRIDOR_WIDTH_CELLS, "h": gapv, "dir": "v"}
	return {}


static func _corridor_sides(corr: Dictionary, rects: Array) -> Dictionary:
	# 返回走廊在两端房间上开的边与区间（世界坐标）
	var a: int = int(corr["a"])
	var b: int = int(corr["b"])
	var ra: Dictionary = rects[a]
	var rb: Dictionary = rects[b]
	var x: float = float(int(corr["x"])) * CELL
	var y: float = float(int(corr["y"])) * CELL
	var w: float = float(int(corr["w"])) * CELL
	var h: float = float(int(corr["h"])) * CELL
	if str(corr["dir"]) == "h":
		var a_is_west: bool = float(ra["cx"]) < float(rb["cx"])
		var west_idx: int = a if a_is_west else b
		var east_idx: int = b if a_is_west else a
		return {
			"room_a": {"index": west_idx, "side": "e", "range": [y, y + h]},
			"room_b": {"index": east_idx, "side": "w", "range": [y, y + h]},
		}
	var a_is_north: bool = float(ra["cy"]) < float(rb["cy"])
	var north_idx: int = a if a_is_north else b
	var south_idx: int = b if a_is_north else a
	return {
		"room_a": {"index": north_idx, "side": "s", "range": [x, x + w]},
		"room_b": {"index": south_idx, "side": "n", "range": [x, x + w]},
	}


# =========================================================================
# 墙体 / 碰撞体 / 掩体
# =========================================================================

static func _emit_side(walls: Array, colliders: Array, ax: float, ay: float, bx: float, by: float, openings: Array) -> void:
	var horizontal: bool = absf(ay - by) <= EPS
	var lo: float = minf(ax, bx) if horizontal else minf(ay, by)
	var hi: float = maxf(ax, bx) if horizontal else maxf(ay, by)
	if hi - lo <= EPS:
		return
	var sorted_ops: Array = openings.duplicate(true)
	sorted_ops.sort_custom(func(p, q): return float(p[0]) < float(q[0]))
	var cursor: float = lo
	for op_v in sorted_ops:
		var o_lo: float = clampf(float(op_v[0]), lo, hi)
		var o_hi: float = clampf(float(op_v[1]), lo, hi)
		if o_lo > cursor + EPS:
			_emit_segment_along(walls, colliders, horizontal, ax, ay, bx, by, cursor, o_lo)
		cursor = maxf(cursor, o_hi)
	if hi > cursor + EPS:
		_emit_segment_along(walls, colliders, horizontal, ax, ay, bx, by, cursor, hi)


static func _emit_segment_along(walls: Array, colliders: Array, horizontal: bool, ax: float, ay: float, bx: float, by: float, lo: float, hi: float) -> void:
	if horizontal:
		var fixed_y: float = ay
		_emit_wall(walls, colliders, lo, fixed_y, hi, fixed_y)
	else:
		var fixed_x: float = ax
		_emit_wall(walls, colliders, fixed_x, lo, fixed_x, hi)


static func _emit_wall(walls: Array, colliders: Array, ax: float, ay: float, bx: float, by: float) -> void:
	if absf(ax - bx) <= EPS and absf(ay - by) <= EPS:
		return
	walls.append({"ax": ax, "ay": ay, "bx": bx, "by": by})
	colliders.append(_collider_for(ax, ay, bx, by))


static func _collider_for(ax: float, ay: float, bx: float, by: float) -> Dictionary:
	var t: float = 16.0
	var half: float = t * 0.5
	if absf(ay - by) <= EPS:
		return {"x": minf(ax, bx) - half, "y": ay - half, "w": absf(bx - ax) + t, "h": t}
	return {"x": ax - half, "y": minf(ay, by) - half, "w": t, "h": absf(by - ay) + t}


static func _place_covers(rng, room_index: int, rect: Dictionary, openings: Dictionary, existing_covers: Array) -> Array:
	var out: Array = []
	var cx: int = int(rect["cx"])
	var cy: int = int(rect["cy"])
	var cw: int = int(rect["w"])
	var ch: int = int(rect["h"])
	var candidates: Array = []
	for gx in range(cx + 1, cx + cw - 1):
		for gy in range(cy + 1, cy + ch - 1):
			if _cell_near_opening(cx, cy, cw, ch, gx, gy, openings):
				continue
			candidates.append(Vector2i(gx, gy))
	candidates = _shuffled(candidates, rng)
	var want: int = rng.next_int_range(BAL.ARCHIVE_COVER_MIN, BAL.ARCHIVE_COVER_MAX)
	for cell_v in candidates:
		if out.size() >= want:
			break
		var cell: Vector2i = cell_v
		var ok: bool = true
		for oc in out:
			var och: Dictionary = oc
			var ogx: int = int(och["gx"])
			var ogy: int = int(och["gy"])
			if maxi(absi(ogx - cell.x), absi(ogy - cell.y)) < 2:
				ok = false  # 掩体之间至少隔 1 格（切比雪夫距离 ≥2），保证通行
				break
		if not ok:
			continue
		out.append({"gx": cell.x, "gy": cell.y, "x": float(cell.x) * CELL, "y": float(cell.y) * CELL, "w": CELL, "h": CELL})
	return out


static func _cell_near_opening(cx: int, cy: int, cw: int, ch: int, gx: int, gy: int, openings: Dictionary) -> bool:
	# 掩体离房间边界至少 1 格；且不落在任何开口的入室通道上（开口两侧各扩 1 格、法向 2 格）
	var wx: float = float(gx) * CELL
	var wy: float = float(gy) * CELL
	for side in ["n", "s", "w", "e"]:
		for op_v in openings.get(side, []):
			var lo: float = float(op_v[0])
			var hi: float = float(op_v[1])
			if side == "e":
				if wx >= float(cx + cw - 3) * CELL and wy + CELL > lo - CELL and wy < hi + CELL:
					return true
			elif side == "w":
				if wx <= float(cx + 2) * CELL and wy + CELL > lo - CELL and wy < hi + CELL:
					return true
			elif side == "s":
				if wy >= float(cy + ch - 3) * CELL and wx + CELL > lo - CELL and wx < hi + CELL:
					return true
			elif side == "n":
				if wy <= float(cy + 2) * CELL and wx + CELL > lo - CELL and wx < hi + CELL:
					return true
	return false


static func _add_cover_geometry(walls: Array, colliders: Array, cv: Dictionary) -> void:
	var x: float = float(cv["x"])
	var y: float = float(cv["y"])
	var w: float = float(cv["w"])
	var h: float = float(cv["h"])
	walls.append({"ax": x, "ay": y, "bx": x + w, "by": y})
	walls.append({"ax": x + w, "ay": y, "bx": x + w, "by": y + h})
	walls.append({"ax": x + w, "ay": y + h, "bx": x, "by": y + h})
	walls.append({"ax": x, "ay": y + h, "bx": x, "by": y})
	colliders.append({"x": x, "y": y, "w": w, "h": h})


static func _rebuild_static_geometry(walls: Array, colliders: Array, n: int, room_rects: Array, openings: Array, corridors: Array, covers: Array) -> void:
	for i in range(n):
		var rr: Dictionary = room_rects[i]
		var op: Dictionary = openings[i]
		_emit_side(walls, colliders, float(rr["x"]), float(rr["y"]), float(rr["x"]) + float(rr["w"]), float(rr["y"]), op["n"])
		_emit_side(walls, colliders, float(rr["x"]), float(rr["y"]) + float(rr["h"]), float(rr["x"]) + float(rr["w"]), float(rr["y"]) + float(rr["h"]), op["s"])
		_emit_side(walls, colliders, float(rr["x"]), float(rr["y"]), float(rr["x"]), float(rr["y"]) + float(rr["h"]), op["w"])
		_emit_side(walls, colliders, float(rr["x"]) + float(rr["w"]), float(rr["y"]), float(rr["x"]) + float(rr["w"]), float(rr["y"]) + float(rr["h"]), op["e"])
	for c in corridors:
		var cx: float = float(c["x"])
		var cy: float = float(c["y"])
		var cw2: float = float(c["w"])
		var ch2: float = float(c["h"])
		if str(c["dir"]) == "h":
			_emit_wall(walls, colliders, cx, cy, cx + cw2, cy)
			_emit_wall(walls, colliders, cx, cy + ch2, cx + cw2, cy + ch2)
		else:
			_emit_wall(walls, colliders, cx, cy, cx, cy + ch2)
			_emit_wall(walls, colliders, cx + cw2, cy, cx + cw2, cy + ch2)
	for cv in covers:
		_add_cover_geometry(walls, colliders, cv)


static func _cell_connected(rects: Array, corridors_c: Array, covers: Array) -> bool:
	var blocked: Dictionary = {}
	for cv in covers:
		blocked[Vector2i(int(cv["gx"]), int(cv["gy"]))] = true
	var room_cells: Array = []
	for r in rects:
		room_cells.append({"x": int(r["cx"]), "y": int(r["cy"]), "w": int(r["w"]), "h": int(r["h"])})
	var corr_cells: Array = []
	for c in corridors_c:
		corr_cells.append({"x": int(c["x"]), "y": int(c["y"]), "w": int(c["w"]), "h": int(c["h"])})
	# 所有房间中心格都需从 node 0 可达
	var start := Vector2i(int(rects[0]["cx"]) + int(rects[0]["w"]) / 2, int(rects[0]["cy"]) + int(rects[0]["h"]) / 2)
	if blocked.has(start):
		return false
	var visited: Dictionary = {start: true}
	var queue: Array = [start]
	var head: int = 0
	while head < queue.size():
		var cur: Vector2i = queue[head]
		head += 1
		for d in [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1)]:
			var nxt: Vector2i = cur + d
			if visited.has(nxt) or blocked.has(nxt):
				continue
			if not _cell_walkable(nxt, room_cells, corr_cells):
				continue
			visited[nxt] = true
			queue.append(nxt)
	for r in rects:
		var center := Vector2i(int(r["cx"]) + int(r["w"]) / 2, int(r["cy"]) + int(r["h"]) / 2)
		if not visited.has(center):
			return false
	return true


static func _cell_walkable(cell: Vector2i, room_cells: Array, corr_cells: Array) -> bool:
	for c in corr_cells:
		if cell.x >= int(c["x"]) and cell.x < int(c["x"]) + int(c["w"]) and cell.y >= int(c["y"]) and cell.y < int(c["y"]) + int(c["h"]):
			return true
	for r in room_cells:
		if cell.x >= int(r["x"]) and cell.x < int(r["x"]) + int(r["w"]) and cell.y >= int(r["y"]) and cell.y < int(r["y"]) + int(r["h"]):
			return true
	return false


# =========================================================================
# 物品投放
# =========================================================================

static func _place_items(rng, rooms: Array, room_rects: Array, openings: Array, covers: Array, target_category: String) -> Array:
	var kinds_list: Array = []
	for k in ANOMALY_KINDS:
		kinds_list.append(k)
	for extra in range(BAL.ANOMALY_TARGET_EXTRA):
		kinds_list.append(target_category)
	kinds_list = _shuffled(kinds_list, rng)
	var candidate_rooms: Array = []
	for i in range(rooms.size()):
		var kind: String = str(rooms[i]["kind"])
		if kind != "entry" and kind != "exit":
			candidate_rooms.append(i)
	var out: Array = []
	var room_items: Dictionary = {}  # room index -> Array[Vector2]
	var per_kind_count: Dictionary = {}
	for k in kinds_list:
		var kind: String = str(k)
		var spawn: Dictionary = {}
		var shuffled_rooms: Array = _shuffled(candidate_rooms, rng)
		for ri_v in shuffled_rooms:
			var ri: int = int(ri_v)
			var existing: Array = room_items.get(ri, [])
			if existing.size() >= BAL.MAP_ROOM_MAX_ITEMS:
				continue
			var spot: Dictionary = _find_item_spot(kind, ri, room_rects[ri], openings[ri], covers, existing, rng)
			if spot.is_empty():
				continue
			spawn = spot
			spawn["roomIndex"] = ri
			existing.append(spot["pos"])
			room_items[ri] = existing
			break
		if spawn.is_empty():
			# 兜底：放进任一未满房间的几何中心附近
			for ri_v in candidate_rooms:
				var ri: int = int(ri_v)
				var existing: Array = room_items.get(ri, [])
				if existing.size() >= BAL.MAP_ROOM_MAX_ITEMS + 2:
					continue
				var rr: Dictionary = room_rects[ri]
				var pos := Vector2(float(rr["x"]) + float(rr["w"]) * 0.5, float(rr["y"]) + float(rr["h"]) * 0.5)
				spawn = {"pos": pos, "roomIndex": ri}
				existing.append(pos)
				room_items[ri] = existing
				break
		var count: int = int(per_kind_count.get(kind, 0)) + 1
		per_kind_count[kind] = count
		var item_id: String = "item_%s" % kind if count == 1 else "item_%s_%d" % [kind, count]
		var entry: Dictionary = {
			"id": item_id,
			"x": spawn["pos"].x,
			"y": spawn["pos"].y,
			"kind": kind,
			"roomId": "r%d" % int(spawn["roomIndex"]),
		}
		if spawn.has("fakeAnchor"):
			entry["fakeAnchor"] = spawn["fakeAnchor"]
		out.append(entry)
	return out


static func _find_item_spot(kind: String, room_index: int, rect: Dictionary, openings: Dictionary, covers: Array, existing: Array, rng) -> Dictionary:
	var rx: float = float(rect["x"])
	var ry: float = float(rect["y"])
	var rw: float = float(rect["w"])
	var rh: float = float(rect["h"])
	var margin: float = BAL.MAP_ITEM_MARGIN
	if kind == "mirror_moss":
		# 贴墙（距墙 48u），fakeAnchor 距墙 16u（同房、距苔 ≤64u）
		var sides: Array = _shuffled(["n", "s", "w", "e"], rng)
		for side_v in sides:
			var side: String = str(side_v)
			for attempt in range(10):
				var pos := Vector2.ZERO
				var anchor := Vector2.ZERO
				if side == "n" or side == "s":
					var x: float = rx + margin + rng.next_float() * (rw - margin * 2.0)
					var y: float = (ry + margin) if side == "n" else (ry + rh - margin)
					var ay: float = (ry + 16.0) if side == "n" else (ry + rh - 16.0)
					pos = Vector2(x, y)
					anchor = Vector2(x, ay)
				else:
					var y: float = ry + margin + rng.next_float() * (rh - margin * 2.0)
					var x: float = (rx + margin) if side == "w" else (rx + rw - margin)
					var ax: float = (rx + 16.0) if side == "w" else (rx + rw - 16.0)
					pos = Vector2(x, y)
					anchor = Vector2(ax, y)
				if _spot_ok(pos, existing, covers):
					return {"pos": pos, "fakeAnchor": {"x": anchor.x, "y": anchor.y}}
		return {}
	for attempt in range(40):
		var pos := Vector2(
			rx + margin + rng.next_float() * (rw - margin * 2.0),
			ry + margin + rng.next_float() * (rh - margin * 2.0)
		)
		if _spot_ok(pos, existing, covers):
			return {"pos": pos}
	return {}


static func _spot_ok(pos: Vector2, existing: Array, covers: Array) -> bool:
	for c in covers:
		var cx: float = float(c["x"])
		var cy: float = float(c["y"])
		if pos.x >= cx - 24.0 and pos.x <= cx + float(c["w"]) + 24.0 and pos.y >= cy - 24.0 and pos.y <= cy + float(c["h"]) + 24.0:
			return false
	for e_v in existing:
		var e: Vector2 = e_v
		if pos.distance_to(e) < BAL.MAP_ITEM_SAME_ROOM_MIN_DIST:
			return false
	return true


# =========================================================================
# 邻接 / 敌人出生 / 停电起点
# =========================================================================

static func _hops_from(room_graph: Dictionary, start: String) -> Dictionary:
	var hops: Dictionary = {start: 0}
	var queue: Array = [start]
	var head: int = 0
	while head < queue.size():
		var cur: String = str(queue[head])
		head += 1
		for nb in room_graph.get(cur, []):
			var nbid: String = str(nb)
			if not hops.has(nbid):
				hops[nbid] = int(hops[cur]) + 1
				queue.append(nbid)
	return hops


static func _choose_enemy_spawn(rooms: Array, room_rects: Array, room_graph: Dictionary, hops_from_entry: Dictionary, spawn: Dictionary, extraction: Dictionary) -> Dictionary:
	var entry_pos := Vector2(float(spawn["x"]), float(spawn["y"]))
	var ext_center := Vector2(float(extraction["x"]) + float(extraction["w"]) * 0.5, float(extraction["y"]) + float(extraction["h"]) * 0.5)
	var middle: Array = []
	for i in range(rooms.size()):
		var kind: String = str(rooms[i]["kind"])
		if kind == "entry" or kind == "exit":
			continue
		middle.append(i)
	if middle.is_empty():
		return {"roomId": "r0", "x": entry_pos.x, "y": entry_pos.y}
	# 按 (距 entry 跳数降序, 房间索引升序) 排序（显式比较器，避免闭包差异）
	var sorted_middle: Array = []
	for ri_v in middle:
		sorted_middle.append(int(ri_v))
	for i in range(sorted_middle.size()):
		for j in range(i + 1, sorted_middle.size()):
			var a: int = int(sorted_middle[i])
			var b: int = int(sorted_middle[j])
			var ha: int = int(hops_from_entry.get("r%d" % a, 0))
			var hb: int = int(hops_from_entry.get("r%d" % b, 0))
			if hb > ha or (hb == ha and b < a):
				sorted_middle[i] = b
				sorted_middle[j] = a
	middle = sorted_middle
	var fallback: Dictionary = {}
	for ri_v in middle:
		var ri: int = int(ri_v)
		var rr: Dictionary = room_rects[ri]
		var center := Vector2(float(rr["x"]) + float(rr["w"]) * 0.5, float(rr["y"]) + float(rr["h"]) * 0.5)
		var info: Dictionary = {"roomId": "r%d" % ri, "x": center.x, "y": center.y}
		if fallback.is_empty():
			fallback = info
		if center.distance_to(entry_pos) >= BAL.ENEMY_SPAWN_MIN_PLAYER_DIST and center.distance_to(ext_center) >= BAL.ENEMY_SPAWN_MIN_EXTRACTION_DIST:
			return info
	return fallback


static func _choose_origin_room(kinds: Array, room_graph: Dictionary, hops_from_exit: Dictionary) -> String:
	var best: String = ""
	var best_hops: int = -1
	for i in range(kinds.size()):
		var kind: String = str(kinds[i])
		if kind == "entry" or kind == "exit":
			continue
		var rid: String = "r%d" % i
		var h: int = int(hops_from_exit.get(rid, 0))
		if h > best_hops:
			best_hops = h
			best = rid
	if best == "":
		best = "r0"
	return best


# =========================================================================
# 公共几何 / 查询（供 sim / AI / 测试复用）
# =========================================================================

static func to_wall_lines(walls: Array) -> Array:
	var out: Array = []
	for w in walls:
		out.append([float(w["ax"]), float(w["ay"]), float(w["bx"]), float(w["by"])])
	return out


static func room_at(map: Dictionary, px: float, py: float) -> String:
	for room in map.get("rooms", []):
		var rx: float = float(room["x"])
		var ry: float = float(room["y"])
		if px >= rx and px <= rx + float(room["w"]) and py >= ry and py <= ry + float(room["h"]):
			return str(room["id"])
	for c in map.get("corridors", []):
		var cx: float = float(c["x"])
		var cy: float = float(c["y"])
		if px >= cx and px <= cx + float(c["w"]) and py >= cy and py <= cy + float(c["h"]):
			return "%s~%s" % [str(c["a"]), str(c["b"])]
	return ""


static func room_info(map: Dictionary, room_id: String) -> Dictionary:
	for room in map.get("rooms", []):
		if str(room["id"]) == room_id:
			return room
	return {}


static func room_rect(map: Dictionary, room_id: String) -> Dictionary:
	var room: Dictionary = room_info(map, room_id)
	if room.is_empty():
		return {}
	return {"x": float(room["x"]), "y": float(room["y"]), "w": float(room["w"]), "h": float(room["h"])}


static func room_center(map: Dictionary, room_id: String) -> Vector2:
	var rect: Dictionary = room_rect(map, room_id)
	if rect.is_empty():
		return Vector2.ZERO
	return Vector2(float(rect["x"]) + float(rect["w"]) * 0.5, float(rect["y"]) + float(rect["h"]) * 0.5)


static func connection_center(map: Dictionary, room_a: String, room_b: String) -> Dictionary:
	for c in map.get("corridors", []):
		var ca: String = str(c["a"])
		var cb: String = str(c["b"])
		if (ca == room_a and cb == room_b) or (ca == room_b and cb == room_a):
			return {
				"x": float(c["x"]) + float(c["w"]) * 0.5,
				"y": float(c["y"]) + float(c["h"]) * 0.5,
			}
	return {}


static func door_center(map: Dictionary, room_a: String, room_b: String) -> Dictionary:
	# 兼容旧命名：返回走廊中心（灰盒无门扇）
	return connection_center(map, room_a, room_b)


static func room_path(map: Dictionary, from_id: String, to_id: String) -> Array:
	if from_id == to_id:
		return [from_id]
	var graph: Dictionary = map.get("room_graph", {})
	if not graph.has(from_id) or not graph.has(to_id):
		return []
	var prev: Dictionary = {from_id: ""}
	var queue: Array = [from_id]
	var head: int = 0
	while head < queue.size():
		var cur: String = str(queue[head])
		head += 1
		if cur == to_id:
			break
		for nb in graph.get(cur, []):
			var nbid: String = str(nb)
			if not prev.has(nbid):
				prev[nbid] = cur
				queue.append(nbid)
	if not prev.has(to_id):
		return []
	var path: Array = []
	var walk: String = to_id
	while walk != "":
		path.push_front(walk)
		walk = str(prev.get(walk, ""))
	return path


static func closest_point_on_segment(px: float, py: float, ax: float, ay: float, bx: float, by: float) -> Vector2:
	var abx: float = bx - ax
	var aby: float = by - ay
	var len_sq: float = abx * abx + aby * aby
	if len_sq <= EPS:
		return Vector2(ax, ay)
	var t: float = clampf(((px - ax) * abx + (py - ay) * aby) / len_sq, 0.0, 1.0)
	return Vector2(ax + abx * t, ay + aby * t)


static func line_clear(ax: float, ay: float, bx: float, by: float, wall_lines: Array) -> bool:
	for wall in wall_lines:
		if wall is Array and wall.size() >= 4:
			if segments_intersect(ax, ay, bx, by, float(wall[0]), float(wall[1]), float(wall[2]), float(wall[3])):
				return false
	return true


static func segments_intersect(ax: float, ay: float, bx: float, by: float, cx: float, cy: float, dx: float, dy: float) -> bool:
	var r1: float = _cross(bx - ax, by - ay, cx - ax, cy - ay)
	var r2: float = _cross(bx - ax, by - ay, dx - ax, dy - ay)
	var r3: float = _cross(dx - cx, dy - cy, ax - cx, ay - cy)
	var r4: float = _cross(dx - cx, dy - cy, bx - cx, by - cy)
	var proper: bool = ((r1 > EPS and r2 < -EPS) or (r1 < -EPS and r2 > EPS)) \
		and ((r3 > EPS and r4 < -EPS) or (r3 < -EPS and r4 > EPS))
	if proper:
		return true
	if absf(r1) <= EPS and _on_segment(ax, ay, bx, by, cx, cy):
		return true
	if absf(r2) <= EPS and _on_segment(ax, ay, bx, by, dx, dy):
		return true
	if absf(r3) <= EPS and _on_segment(cx, cy, dx, dy, ax, ay):
		return true
	if absf(r4) <= EPS and _on_segment(cx, cy, dx, dy, bx, by):
		return true
	return false


static func _cross(x1: float, y1: float, x2: float, y2: float) -> float:
	return x1 * y2 - y1 * x2


static func _on_segment(ax: float, ay: float, bx: float, by: float, px: float, py: float) -> bool:
	if px < minf(ax, bx) - EPS or px > maxf(ax, bx) + EPS:
		return false
	if py < minf(ay, by) - EPS or py > maxf(ay, by) + EPS:
		return false
	return true


static func _edge_key(a: int, b: int) -> String:
	return "%d:%d" % [mini(a, b), maxi(a, b)]


static func _shuffled(arr: Array, rng) -> Array:
	var out: Array = arr.duplicate()
	for i in range(out.size() - 1, 0, -1):
		var j: int = rng.next_int_range(0, i)
		var tmp = out[i]
		out[i] = out[j]
		out[j] = tmp
	return out


static func _bfs_depths(adj: Array, start: int) -> Array:
	var n: int = adj.size()
	var depths: Array = []
	for i in range(n):
		depths.append(-1)
	depths[start] = 0
	var queue: Array = [start]
	var head: int = 0
	while head < queue.size():
		var cur: int = int(queue[head])
		head += 1
		for nb in adj[cur]:
			var j: int = int(nb)
			if int(depths[j]) < 0:
				depths[j] = int(depths[cur]) + 1
				queue.append(j)
	return depths
