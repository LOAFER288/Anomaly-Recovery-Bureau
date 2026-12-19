# silhouette.gd
# 职责：S1-11 剪影合作机制的服务端权威状态：姿态（stand/down/trapped）、六类手势、冷却/速率/seq 去重、
#   伪造字段拒绝。silhouetteId 只由本模块按权威状态给出，客户端不能直接设置。
# 依赖：res://game/shared/protocol.gd（GESTURE_IDS/POSE_IDS/ACK reason 口径）。
# 纯函数：否（持有每会话状态）；不读 Time/全局随机/网络。
# 单测：tests/integration/run_silhouette_poc.sh（1 服务端 + 2 headless 客户端）。
# 契约：docs/gdd/core-systems.md §3.8；docs/protocol.md §3.3/§3.5；docs/architecture/overview.md §3.3 契约 3。

extends RefCounted

const ArbProtocol = preload("res://game/shared/protocol.gd")

const POSE_STAND: String = "stand"
const POSE_DOWN: String = "down"
const POSE_TRAPPED: String = "trapped"
# graybox-mvp-spec.md §9.2 / §10.2 Δ2: 持握 24 ticks（0.8s，L1 剪影可辨识）; 冷却 15 ticks（0.5s）
const GESTURE_HOLD_TICKS: int = 24
const GESTURE_COOLDOWN_TICKS: int = 15
# 每会话 seen_seqs 滑窗保留最近 300 条（约 10s；Δ3 防无限增长）
const SEEN_SEQ_WINDOW: int = 300
const MAX_INTENTS_PER_TICK: int = 1

var poses: Dictionary = {}            # session -> "stand"|"down"|"trapped"
var gestures: Dictionary = {}         # session -> gesture key or ""
var gesture_until: Dictionary = {}    # session -> tick
var cooldown_until: Dictionary = {}   # session -> tick
var seen_seqs: Dictionary = {}        # session -> {seq: true}
var seen_order: Dictionary = {}       # session -> [seq，按到达顺序，滑窗 SEEN_SEQ_WINDOW]
var intents_this_tick: Dictionary = {}
var accepted_total: int = 0
var rejected_forged: int = 0


func add_session(session: String) -> void:
	poses[session] = POSE_STAND
	gestures[session] = ""
	gesture_until[session] = -1
	cooldown_until[session] = -1
	seen_seqs[session] = {}
	seen_order[session] = []


func begin_tick(tick: int) -> void:
	intents_this_tick.clear()
	for session in poses.keys():
		var g: String = str(gestures.get(session, ""))
		if g != "" and tick >= int(gesture_until.get(session, -1)):
			gestures[session] = ""


func set_pose(session: String, pose: String) -> bool:
	# 仅服务端权威调用；倒地/被困时清空手势（姿态优先，防止倒地后仍显示手势）。
	if not (pose in [POSE_STAND, POSE_DOWN, POSE_TRAPPED]):
		return false
	if not poses.has(session):
		return false
	poses[session] = pose
	if pose != POSE_STAND:
		gestures[session] = ""
		gesture_until[session] = -1
	return true


func get_pose(session: String) -> String:
	return str(poses.get(session, POSE_STAND))


func get_gesture(session: String) -> String:
	return str(gestures.get(session, ""))


func silhouette_for(session: String) -> String:
	# 可变资源键：手势优先（仅 stand 时合法），否则姿态；不含类型/血量/警觉度。
	var g: String = str(gestures.get(session, ""))
	if g != "":
		return g
	return "pose_" + str(poses.get(session, POSE_STAND))


func process_gesture(intent: Dictionary, session: String, tick: int) -> Dictionary:
	# 返回 {ok, reason, gesture}
	# 1) 伪造字段：客户端不得自带 silhouetteId / pose / sessionId。
	if intent.has("silhouetteId") or intent.has("pose") or intent.has("sessionId"):
		rejected_forged += 1
		return {"ok": false, "reason": "invalidState", "gesture": ""}
	if str(intent.get("kind", "")) != "gesture":
		return {"ok": false, "reason": "invalidState", "gesture": ""}
	var intent_id: int = int(intent.get("id", -1))
	var seq: int = int(intent.get("seq", -1))
	if intent_id < 0 or seq < 0:
		return {"ok": false, "reason": "invalidState", "gesture": ""}
	# 2) seq 去重（幂等/重放保护）
	# T6-S2-HARDEN 修复：原实现在此无条件 `seen_order[session] = []`，导致下面的 300 条滑窗裁剪
	#   永不触发（seen_order 每次只剩 1 条、seen_seqs 随会话增长）。改为仅在缺失时初始化。
	if not seen_seqs.has(session):
		seen_seqs[session] = {}
	if not seen_order.has(session):
		seen_order[session] = []
	if seen_seqs[session].has(seq):
		return {"ok": false, "reason": "rateLimited", "gesture": ""}
	seen_seqs[session][seq] = true
	var order: Array = seen_order.get(session, [])
	order.append(seq)
	while order.size() > SEEN_SEQ_WINDOW:
		var oldest: int = int(order.pop_front())
		seen_seqs[session].erase(oldest)
	seen_order[session] = order
	# 3) 每会话每 tick 至多 1 条意图（防刷屏）
	var count: int = int(intents_this_tick.get(session, 0))
	if count >= MAX_INTENTS_PER_TICK:
		return {"ok": false, "reason": "rateLimited", "gesture": ""}
	intents_this_tick[session] = count + 1
	# 4) 状态合法：只有站立姿态可做手势
	if str(poses.get(session, POSE_STAND)) != POSE_STAND:
		return {"ok": false, "reason": "invalidState", "gesture": ""}
	# 5) 手势键必须在六类注册表内
	var gesture: String = str(intent.get("gesture", ""))
	if not (gesture in ArbProtocol.GESTURE_IDS):
		return {"ok": false, "reason": "invalidState", "gesture": ""}
	# 6) 冷却
	if tick < int(cooldown_until.get(session, -1)):
		return {"ok": false, "reason": "cooldown", "gesture": ""}
	# 通过：权威写入手势并设置持续/冷却窗口
	gestures[session] = gesture
	gesture_until[session] = tick + GESTURE_HOLD_TICKS
	cooldown_until[session] = tick + GESTURE_COOLDOWN_TICKS
	accepted_total += 1
	return {"ok": true, "reason": "", "gesture": gesture}
