# seed_dump.gd
# 职责：为 10 人灰盒试玩排期批量导出 roomSeed → 地图摘要（JSONL），供 tools/playtest/make_seed_book.py 选种。
#   摘要字段即 §8.4 #6「重复价值」的六项派生：房间数 / 拓扑（布局类型+余边+边集） / 异常房 / 目标类别 /
#   停电起点（origin_room） / 敌出生房（enemy_spawn.roomId）。只读 MapGen.generate（纯函数），不依赖服务端。
# 用法：godot --headless --path . -s res://tools/playtest/seed_dump.gd -- --from=9001 --count=600 --out=/abs/maps.jsonl

extends SceneTree

const MapGen = preload("res://game/shared/mapgen.gd")


func _initialize() -> void:
	var from_seed: int = 9001
	var count: int = 600
	var out_path: String = ""
	for arg in OS.get_cmdline_user_args():
		var text: String = str(arg)
		if text.begins_with("--from="):
			from_seed = int(text.substr(7))
		elif text.begins_with("--count="):
			count = int(text.substr(8))
		elif text.begins_with("--out="):
			out_path = text.substr(6)
	if out_path == "":
		print("[SEED_DUMP] FATAL --out=<jsonl> required")
		quit(2)
		return
	var f := FileAccess.open(out_path, FileAccess.WRITE)
	if f == null:
		print("[SEED_DUMP] FATAL cannot write ", out_path)
		quit(2)
		return
	for i in range(count):
		var s: int = from_seed + i
		f.store_line(JSON.stringify(summarize(s)))
	f.close()
	print("[SEED_DUMP] DONE from=", from_seed, " count=", count, " out=", out_path)
	quit(0)


static func summarize(seed_v: int) -> Dictionary:
	var m: Dictionary = MapGen.generate(seed_v)
	var rooms: Array = m.get("rooms", [])
	var kinds: Dictionary = {}
	var entry_room: String = ""
	var exit_room: String = ""
	for r_v in rooms:
		var r: Dictionary = r_v
		var rid: String = str(r.get("id", ""))
		var kind: String = str(r.get("kind", ""))
		kinds[rid] = kind
		if kind == "entry":
			entry_room = rid
		elif kind == "exit":
			exit_room = rid
	var graph: Dictionary = m.get("room_graph", {})
	var edges: Array = []
	for a_v in graph.keys():
		var a: String = str(a_v)
		for b_v in graph[a_v]:
			var b: String = str(b_v)
			if a < b:
				edges.append(a + "-" + b)
	edges.sort()
	var items: Array = []
	var anomaly_rooms: Dictionary = {}
	var target_rooms: Dictionary = {}
	var target_cat: String = str(m.get("targetCategory", ""))
	for it_v in m.get("item_spawns", []):
		var it: Dictionary = it_v
		var rk: String = str(it.get("roomId", ""))
		var kk: String = str(it.get("kind", ""))
		items.append({"kind": kk, "roomId": rk})
		anomaly_rooms[rk] = true
		if kk == target_cat:
			target_rooms[rk] = true
	items.sort_custom(func(x, y):
		if str(x["roomId"]) != str(y["roomId"]):
			return str(x["roomId"]) < str(y["roomId"])
		return str(x["kind"]) < str(y["kind"]))
	var ar: Array = anomaly_rooms.keys()
	ar.sort()
	var tr: Array = target_rooms.keys()
	tr.sort()
	var es: Dictionary = m.get("enemy_spawn", {})
	return {
		"seed": seed_v,
		"rooms": rooms.size(),
		"layout": str(m.get("layout_type", "")) + ("+extra" if bool(m.get("ring_extra_edge", false)) else ""),
		"edges": edges,
		"kinds": kinds,
		"entryRoom": entry_room,
		"exitRoom": exit_room,
		"targetCategory": target_cat,
		"items": items,
		"anomalyRooms": ar,
		"targetRooms": tr,
		"originRoom": str(m.get("origin_room", "")),
		"enemyRoom": str(es.get("roomId", "")),
	}
