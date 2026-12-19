# silhouette_window_poc.gd
# 职责：S1-11 剪影层 `seen_seqs` 300 条滑窗裁剪的定向断言（纯核心，无网络；T6-S2-HARDEN 新增）：
#   注意：process_gesture 依赖每 tick 的 begin_tick(tick) 清空 intents_this_tick（同真实服务端主循环），
#   故本脚本每个模拟 tick 先 begin_tick(tick) 再喂一条意图（"同 tick 第二条被拒"用例只 begin 一次）。
#   同一 session 连续发 305 个不同 seq（tick 间隔 20 > 冷却 15）→ 滑窗只保留最近 300 条（seq 6..305）；
#   第 301 条把第 1 条驱逐（seen_seqs 不含 1..5 且含 6..305），seen_order 与 seen_seqs 同步；
#   窗口内重放（seq=305）仍 rateLimited（去重未失效）；每 tick 1 条既有语义不变；多 session 各自独立。
# 依赖：res://game/server/silhouette.gd、res://game/shared/protocol.gd（GESTURE_IDS）。
# 单测：tests/integration/run_silhouette_poc.sh（首步调用，日志 [WINDOW] 前缀）。
# 用法：godot --headless --path . -s res://tests/integration/silhouette_window_poc.gd
extends SceneTree

const Silhouette = preload("res://game/server/silhouette.gd")
const ArbProtocol = preload("res://game/shared/protocol.gd")

var passed: int = 0
var failed: int = 0


func _expect(ok: bool, name: String) -> void:
	if ok:
		passed += 1
		print("[WINDOW] PASS ", name)
	else:
		failed += 1
		print("[WINDOW] FAIL ", name)


func _begin(sil, tick: int) -> void:
	sil.begin_tick(tick)


func _feed(sil, session: String, seq: int, tick: int) -> Dictionary:
	var intent: Dictionary = {
		"t": "intent", "id": 100000 + seq, "kind": "gesture", "seq": seq,
		"gesture": str(ArbProtocol.GESTURE_IDS[0]),
	}
	return sil.process_gesture(intent, session, tick)


func _initialize() -> void:
	var sil = Silhouette.new()
	sil.add_session("s_01")
	# 1) seq 1..300：窗口刚好填满
	var all_ok: bool = true
	for seq in range(1, 301):
		_begin(sil, seq * 20)
		var res: Dictionary = _feed(sil, "s_01", seq, seq * 20)
		if not bool(res.get("ok", false)):
			all_ok = false
	_expect(all_ok, "seq 1..300 全部受理（tick 间隔 20 > 手势冷却 15）")
	var n_seen: int = int(sil.seen_seqs["s_01"].size())
	var n_order: int = int(sil.seen_order["s_01"].size())
	_expect(n_seen == 300 and n_order == 300, "300 条后 seen_seqs=300 且 seen_order=300（实际 %d / %d）" % [n_seen, n_order])
	_expect(sil.seen_seqs["s_01"].has(1) and int(sil.seen_order["s_01"][0]) == 1, "窗口满时最老 seq=1 仍在窗口内（seen_order 首元素=1）")
	# 2) 第 301 条：驱逐 seq=1
	_begin(sil, 301 * 20)
	var r301: Dictionary = _feed(sil, "s_01", 301, 301 * 20)
	_expect(bool(r301.get("ok", false)), "第 301 条（seq=301）受理")
	n_seen = int(sil.seen_seqs["s_01"].size())
	n_order = int(sil.seen_order["s_01"].size())
	_expect(n_seen == 300 and n_order == 300, "第 301 条后窗口仍为 300（实际 %d / %d）" % [n_seen, n_order])
	_expect(not sil.seen_seqs["s_01"].has(1) and int(sil.seen_order["s_01"][0]) == 2,
		"第 301 条把 seq=1 逐出（seen_seqs 不含 1；seen_order 首元素=2）")
	# 3) 再喂 4 条 → 窗口恰保留 6..305
	for seq in range(302, 306):
		_begin(sil, seq * 20)
		_feed(sil, "s_01", seq, seq * 20)
	n_seen = int(sil.seen_seqs["s_01"].size())
	n_order = int(sil.seen_order["s_01"].size())
	var kept_ok: bool = true
	for seq in range(6, 306):
		if not sil.seen_seqs["s_01"].has(seq):
			kept_ok = false
	var evicted_ok: bool = true
	for seq in range(1, 6):
		if sil.seen_seqs["s_01"].has(seq):
			evicted_ok = false
	_expect(n_seen == 300 and n_order == 300 and kept_ok and evicted_ok,
		"305 条后窗口=300 且恰保留 6..305（1..5 全被驱逐）")
	var ord_sz: int = int(sil.seen_order["s_01"].size())
	var head_ok: bool = ord_sz >= 300 and int(sil.seen_order["s_01"][0]) == 6 and int(sil.seen_order["s_01"][ord_sz - 1]) == 305
	_expect(head_ok, "seen_order 首=6 尾=305（与 seen_seqs 同步；实际 size=%d）" % ord_sz)
	# 4) 窗口内重放仍被拒（去重未失效）
	_begin(sil, 9999)
	var rdup: Dictionary = _feed(sil, "s_01", 305, 9999)
	_expect(not bool(rdup.get("ok", true)) and str(rdup.get("reason", "")) == "rateLimited",
		"窗口内重放 seq=305 → rateLimited（去重仍生效）")
	# 5) 被驱逐的旧 seq 不再在窗口内（滑窗语义：只记最近 300 条）
	_begin(sil, 10000)
	var rold: Dictionary = _feed(sil, "s_01", 1, 10000)
	_expect(bool(rold.get("ok", false)), "被驱逐的 seq=1 再次到达按新 seq 受理（滑窗只保留最近 300 条）")
	n_seen = int(sil.seen_seqs["s_01"].size())
	n_order = int(sil.seen_order["s_01"].size())
	_expect(n_seen == 300 and n_order == 300 and not sil.seen_seqs["s_01"].has(6) and sil.seen_seqs["s_01"].has(1),
		"再入账后窗口仍裁剪为 300（seq=6 被逐出、seq=1 入窗；实际 %d / %d）" % [n_seen, n_order])
	# 6) 另一 session 滑窗独立
	sil.add_session("s_02")
	_expect(int(sil.seen_seqs["s_02"].size()) == 0 and int(sil.seen_order["s_02"].size()) == 0, "新 session 滑窗独立（0 / 0）")
	# 7) 同 tick 第二条被拒（每 tick 1 条既有语义不变）
	var t_tick: int = 200000
	_begin(sil, t_tick)
	var a: Dictionary = _feed(sil, "s_02", 1, t_tick)
	var b: Dictionary = _feed(sil, "s_02", 2, t_tick)
	_expect(bool(a.get("ok", false)) and not bool(b.get("ok", true)) and str(b.get("reason", "")) == "rateLimited",
		"同 tick 第二条 rateLimited（既有防刷屏语义不变）")
	print("[WINDOW] SUMMARY passed=%d failed=%d" % [passed, failed])
	print("[WINDOW] RESULT ", "PASS" if failed == 0 else "FAIL")
	quit(0 if failed == 0 else 1)
