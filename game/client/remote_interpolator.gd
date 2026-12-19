# remote_interpolator.gd
# 职责：远端实体插值缓冲（默认 100ms）。在相邻两权威快照间按时间 lerp，不预测远端。
# 依赖：无（纯 GDScript 值类型/RefCounted）。不引用 server/。
# 纯函数：否（缓冲状态机；sample 只读缓冲）。
# 单测：tests/integration/run_prediction_poc.sh（严格中间值存在、越界计数为 0）。

extends RefCounted

const DEFAULT_DELAY: float = 0.1
const BUFFER_MAX: int = 64
const FIXED_DT: float = 1.0 / 30.0

var delay: float = DEFAULT_DELAY
var entries: Array = []  # [{t: 服务端时间戳(s), tick: int, x: float, y: float, client_time: float}]


func _init(p_delay: float = DEFAULT_DELAY) -> void:
	delay = p_delay


func clear() -> void:
	entries.clear()


func push_snapshot(tick: int, x: float, y: float, client_time: float) -> void:
	entries.append({
		"t": float(tick) * FIXED_DT, "tick": tick, "x": x, "y": y, "client_time": client_time,
	})
	while entries.size() > BUFFER_MAX:
		entries.pop_front()


func latest_tick() -> int:
	if entries.is_empty():
		return -1
	return int(entries[entries.size() - 1]["tick"])


func latest_position() -> Dictionary:
	if entries.is_empty():
		return {"x": 0.0, "y": 0.0}
	var last: Dictionary = entries[entries.size() - 1]
	return {"x": float(last["x"]), "y": float(last["y"])}


func sample(client_now: float) -> Dictionary:
	# 以最新快照为锚估计服务端当前时间，再回退 delay 秒作为渲染时间。
	if entries.is_empty():
		return {"valid": false, "interpolated": false, "alpha": 0.0, "x": 0.0, "y": 0.0}
	if entries.size() == 1:
		var only: Dictionary = entries[0]
		return {"valid": true, "interpolated": false, "alpha": 0.0, "x": float(only["x"]), "y": float(only["y"])}
	var latest: Dictionary = entries[entries.size() - 1]
	var server_now: float = float(latest["t"]) + (client_now - float(latest["client_time"]))
	var render_t: float = server_now - delay
	var first: Dictionary = entries[0]
	if render_t <= float(first["t"]):
		return {"valid": true, "interpolated": false, "alpha": 0.0, "x": float(first["x"]), "y": float(first["y"])}
	for i in range(entries.size() - 1):
		var a: Dictionary = entries[i]
		var b: Dictionary = entries[i + 1]
		var ta: float = float(a["t"])
		var tb: float = float(b["t"])
		if render_t >= ta and render_t <= tb:
			var alpha: float = 0.0 if tb <= ta else (render_t - ta) / (tb - ta)
			var ax: float = float(a["x"])
			var ay: float = float(a["y"])
			var bx: float = float(b["x"])
			var by: float = float(b["y"])
			return {
				"valid": true, "interpolated": true, "alpha": alpha,
				"x": lerpf(ax, bx, alpha), "y": lerpf(ay, by, alpha),
				"a_x": ax, "a_y": ay, "b_x": bx, "b_y": by,
			}
	var last: Dictionary = entries[entries.size() - 1]
	return {"valid": true, "interpolated": false, "alpha": 1.0, "x": float(last["x"]), "y": float(last["y"])}
