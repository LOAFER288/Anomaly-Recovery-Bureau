# visibility.gd
# 职责：三档数据授权 band 的纯函数骨架（L0 不下发 / L1 仅 stub / L2 完整可观察字段）。
# 依赖：res://game/shared/protocol.gd（band 枚举与禁止字段）。无 Node/SceneTree/Resource。
# 纯函数：是（只读入参，返回 int；不读 Time/OS/全局随机/网络）。
# 单测：tests/unit/test_visibility.gd（距离 / 墙遮挡 / 灯状态 / 手电锥）。
# 重要：本函数只计算"服务端授予第几档"，客户端不得调用它推导 band（docs/protocol.md §3.3）。
# 当前实现为简化几何：观察者近距圆盘 + 朝向窄锥 + 手电锥 + 权威光源 + 线段遮挡。
# TODO(engineering-lead, T5-S1-VIS)：与 server/visibility 的 ViewCutter 对接，逐 peer 写入 band_table，
#   并用 set_visibility_for/update_visibility 与同 tick 状态一起生效（K1/K2 知识缺口）。

class_name ArbVisibility

const Protocol = preload("res://game/shared/protocol.gd")

const DEFAULT_NEAR_RADIUS: float = 60.0
const DEFAULT_FAR_RADIUS: float = 240.0
const DEFAULT_AIM_RANGE: float = 160.0
const DEFAULT_AIM_CONE_DEG: float = 60.0
const DEFAULT_FLASHLIGHT_RANGE: float = 240.0
const DEFAULT_FLASHLIGHT_CONE_DEG: float = 90.0
const EPS: float = 0.0001


# observer: {id, x, y, angle(弧度), nearRadius, farRadius, aimRange, aimConeDeg,
#            flashlightOn, flashlightRange, flashlightConeDeg}
# entity:   {id, x, y, carriedBy?}；carriedBy == observer.id 时恒为 L2（GDD §2.6.3）。
# walls:    [[ax, ay, bx, by], ...] 世界坐标线段（服务端与客户端共用同一份数据）。
#           TODO(engineering-lead, T5-S2-WORLD)：roomStatic 的 PackedVector2Array 需在此转换。
# light_state: [{id, x, y, angle, coneDeg, range, on, intensity, kind}, ...] 服务端权威光源。
#             镜苔假光源必须已经在里面（kind="fake"），否则误导机制落空。
static func compute_band(observer: Dictionary, entity: Dictionary, walls: Array, light_state: Array) -> int:
	var carrier: String = str(entity.get("carriedBy", ""))
	if carrier != "" and carrier == str(observer.get("id", "")):
		return Protocol.BAND_FULL

	var ox: float = float(observer.get("x", 0.0))
	var oy: float = float(observer.get("y", 0.0))
	var ex: float = float(entity.get("x", 0.0))
	var ey: float = float(entity.get("y", 0.0))
	var distance: float = Vector2(ex - ox, ey - oy).length()
	var far_radius: float = float(observer.get("farRadius", DEFAULT_FAR_RADIUS))
	if distance > far_radius:
		return Protocol.BAND_HIDDEN

	# 简化视线：观察者→实体线段被任一墙体相交即 L0。门/拓扑变化/半遮挡留待后续 Story。
	# TODO(engineering-lead, T5-S2-WORLD)：空间分桶粗筛 + 单 tick 射线预算（起点 512）。
	if _line_blocked(ox, oy, ex, ey, walls):
		return Protocol.BAND_HIDDEN

	var near_radius: float = float(observer.get("nearRadius", DEFAULT_NEAR_RADIUS))
	if distance <= near_radius:
		return Protocol.BAND_FULL

	var observer_angle: float = float(observer.get("angle", 0.0))
	if bool(observer.get("flashlightOn", false)):
		var flashlight_range: float = float(observer.get("flashlightRange", DEFAULT_FLASHLIGHT_RANGE))
		var flashlight_cone: float = float(observer.get("flashlightConeDeg", DEFAULT_FLASHLIGHT_CONE_DEG))
		if distance <= flashlight_range and _in_cone(ox, oy, observer_angle, flashlight_cone, ex, ey):
			return Protocol.BAND_FULL

	var aim_range: float = float(observer.get("aimRange", DEFAULT_AIM_RANGE))
	var aim_cone: float = float(observer.get("aimConeDeg", DEFAULT_AIM_CONE_DEG))
	if distance <= aim_range and _in_cone(ox, oy, observer_angle, aim_cone, ex, ey):
		return Protocol.BAND_STUB

	# 权威光源覆盖（含队友手电共享锥与镜苔假光源）→ 弱光 L1。
	# TODO(engineering-lead, T5-S2-ENV)： teammate 共享锥/假光源强度阈值需按实测调参；
	#   闪烁相位永远不得成为输入（GDD §2.6.5）。
	for light in light_state:
		if not bool(light.get("on", false)):
			continue
		var lx: float = float(light.get("x", 0.0))
		var ly: float = float(light.get("y", 0.0))
		var light_range: float = float(light.get("range", 0.0))
		if Vector2(ex - lx, ey - ly).length() > light_range:
			continue
		var light_cone: float = float(light.get("coneDeg", 0.0))
		if light_cone > 0.0 and not _in_cone(lx, ly, float(light.get("angle", 0.0)), light_cone, ex, ey):
			continue
		if not _line_blocked(lx, ly, ex, ey, walls):
			return Protocol.BAND_STUB

	return Protocol.BAND_HIDDEN


static func _in_cone(x: float, y: float, angle_rad: float, cone_deg: float, tx: float, ty: float) -> bool:
	if cone_deg <= 0.0:
		return false
	if cone_deg >= 360.0:
		return true
	var target_angle: float = atan2(ty - y, tx - x)
	var delta: float = atan2(sin(target_angle - angle_rad), cos(target_angle - angle_rad))
	return abs(delta) <= deg_to_rad(cone_deg) * 0.5


static func _line_blocked(ax: float, ay: float, bx: float, by: float, walls: Array) -> bool:
	for wall in walls:
		if wall is Array and wall.size() >= 4:
			var cx: float = float(wall[0])
			var cy: float = float(wall[1])
			var dx: float = float(wall[2])
			var dy: float = float(wall[3])
			if _segments_intersect(ax, ay, bx, by, cx, cy, dx, dy):
				return true
	return false


static func _segments_intersect(ax: float, ay: float, bx: float, by: float, cx: float, cy: float, dx: float, dy: float) -> bool:
	var r1: float = _cross(bx - ax, by - ay, cx - ax, cy - ay)
	var r2: float = _cross(bx - ax, by - ay, dx - ax, dy - ay)
	var r3: float = _cross(dx - cx, dy - cy, ax - cx, ay - cy)
	var r4: float = _cross(dx - cx, dy - cy, bx - cx, by - cy)
	var proper_cross: bool = ((r1 > EPS and r2 < -EPS) or (r1 < -EPS and r2 > EPS)) \
		and ((r3 > EPS and r4 < -EPS) or (r3 < -EPS and r4 > EPS))
	if proper_cross:
		return true
	# 端点接触或共线重叠按保守遮挡处理；L1/L2 的边界精度留待 T5-S1-VIS PoC 校准。
	if abs(r1) <= EPS and _on_segment(ax, ay, bx, by, cx, cy):
		return true
	if abs(r2) <= EPS and _on_segment(ax, ay, bx, by, dx, dy):
		return true
	if abs(r3) <= EPS and _on_segment(cx, cy, dx, dy, ax, ay):
		return true
	if abs(r4) <= EPS and _on_segment(cx, cy, dx, dy, bx, by):
		return true
	return false


static func _cross(x1: float, y1: float, x2: float, y2: float) -> float:
	return x1 * y2 - y1 * x2


static func _on_segment(ax: float, ay: float, bx: float, by: float, px: float, py: float) -> bool:
	if px < min(ax, bx) - EPS or px > max(ax, bx) + EPS:
		return false
	if py < min(ay, by) - EPS or py > max(ay, by) + EPS:
		return false
	return true
