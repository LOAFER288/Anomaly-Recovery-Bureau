class_name ArbGrayboxDraw
extends Node2D
## graybox_draw.gd — S2 灰盒世界绘制器（Node2D，全部程序化 _draw()，不引入外部图片/字体）
##
## 用法：客户端把它作为子节点加入世界（Layer 0，位于 ArbLightingLayer 之下），每收到快照调 set_view_model(vm)。
## vm 形状（由工程侧把服务端 payload 与本地状态拼好；band=0 的实体服务端不会下发）：
## {
##   self_id: String,
##   map: {
##     rooms: [{id, x, y, w, h, kind}],
##     colliders: [{x, y, w, h}],          # 墙体/障碍 AABB（与 lighting_layer 的 occluder 同源几何，避免穿帮）
##     extraction: {x, y, w, h, open: bool},
##   },
##   players: [{id, x, y, angle?, silhouetteId, facingBand, identityMark, band, carrying?}],
##   enemies: [{id, x, y, alertBand?, band, silhouetteId?, facingBand?}],
##   items:   [{id, x, y, surface?, band}],
##   mission?: {progress, required, extractionOpen, countdown},
## }
##
## 数据语义边界（与 docs/art/visual-direction.md §1.3 / §3.1 / §3.4、docs/protocol.md §3.3 一致）：
##   - band<=1：只画中性灰剪影/轮廓 —— 不用颜色、不用 surface、不用 alertBand、不用 carrying（这些是 L2 字段）。
##   - band==2：才用异常色（洋红/青）/surface 类型细节 / carrying / alertBand 轮廓细节。
##   - identityMark ∈ {1,2,3,4}（圆/三角/方/横杠）= 非颜色形状徽记，固定画在肩部上方偏左（MARK_OFFSET），
##     任何姿态/手势下持续叠加、不被动作遮挡。
##   - facingBand 0..7：dir = (cos(b*PI/4), sin(b*PI/4))（0=+X 右，递增朝 +Y 下；与服务端
##     silhouette_server._facing_band 的 round(angle/(PI/4))%8 同约定）。只表达剪影朝向，无玩法含义。
##   - silhouetteId：pose_stand / pose_down / pose_trapped + 六手势 gesture_stop / gesture_follow /
##     gesture_danger / gesture_ok / gesture_rescue / gesture_look（别名 gesture_point）。未知键回退 pose_stand。
##   - 未传 band 的实体按 band=1（最保守）处理；band<=0 不画。
##   - 微位移（L2 异常物品 <1px）、撤离区脉动：纯视觉，读本地 _time，不进任何玩法/网络。
## 性能：每帧只 _draw 轻量几何（约 150–300 个 draw 调用）；仅当存在「需要动画的 L2 物品 / 撤离区 open」时才逐帧重绘。

const COL_DARK: Color = Color("1b2422")            # 主暗部
const COL_BASE: Color = Color("2e3d3b")            # 主色（冷青灰）
const COL_MID: Color = Color("4a5550")             # 潮湿水泥（受光面/可通行基底）
const COL_LIGHT: Color = Color("c8e0d8")           # 荧光青白
const COL_SODIUM: Color = Color("c9a227")          # 钠灯琥珀（暖辅助）
const COL_ALERT: Color = Color("d32f2f")           # 应急红（全局最高饱和警示色）
const COL_ANOMALY_MAGENTA: Color = Color("8e3b6b") # 异常禁区色（仅 L2）
const COL_ANOMALY_CYAN: Color = Color("3ba88e")    # 异常禁区色（仅 L2）

const COL_SELF: Color = Color("8fded0")            # 自己（L2 冷青）
const COL_TEAM_FULL: Color = Color("c8e0d8")       # 队友 L2（淡青灰）
const COL_SILHOUETTE: Color = Color("b9c0be")      # 中性灰剪影（L1 / 无身份色）
const COL_ENEMY_DARK: Color = Color("101615")      # 敌人暗剪影（不发光、不描边）

const FACE_STEP: float = PI / 4.0
## 身份徽记锚点（相对实体坐标，屏幕系固定偏移：左肩外侧上方；不被任何手势/姿态遮挡，见 README 布局表）
const MARK_OFFSET: Vector2 = Vector2(-26.0, -40.0)

const SILHOUETTE_KEYS: Array = [
	"pose_stand", "pose_down", "pose_trapped",
	"gesture_stop", "gesture_follow", "gesture_danger",
	"gesture_ok", "gesture_rescue", "gesture_look", "gesture_point",
]

const CELL: float = 48.0

var _vm: Dictionary = {}
var _self_id: String = ""
var _time: float = 0.0


func _process(delta: float) -> void:
	_time += delta
	if _is_animating():
		queue_redraw()


## set_view_model(vm) —— 每快照调用一次（vm 见文件头）。内部只保存引用并请求重绘。
func set_view_model(vm: Dictionary) -> void:
	_vm = vm
	_self_id = str(vm.get("self_id", ""))
	queue_redraw()


func get_self_id() -> String:
	return _self_id


func _is_animating() -> bool:
	if _vm.is_empty():
		return false
	var map: Dictionary = _vm.get("map", {})
	if map is Dictionary:
		var ex = map.get("extraction", {})
		if ex is Dictionary and bool(ex.get("open", false)):
			return true
	for it in _list(_vm.get("items", [])):
		if it is Dictionary and int(it.get("band", 1)) >= 2:
			return true
	return false


func _list(v) -> Array:
	if v is Array:
		return v
	if v is Dictionary:
		var out: Array = []
		for k in v.keys():
			var e = v[k]
			if e is Dictionary:
				var dd: Dictionary = e.duplicate()
				if not dd.has("id"):
					dd["id"] = str(k)
				out.append(dd)
		return out
	return []


# ====================================================================== 绘制入口

func _draw() -> void:
	if _vm.is_empty():
		return
	var map = _vm.get("map", {})
	if map is Dictionary:
		_draw_map(map)
		var ex = map.get("extraction", {})
		if ex is Dictionary and not ex.is_empty():
			_draw_extraction(ex)
	for it in _list(_vm.get("items", [])):
		if it is Dictionary:
			_draw_item(it)
	for e in _list(_vm.get("enemies", [])):
		if e is Dictionary:
			_draw_enemy(e)
	for p in _list(_vm.get("players", [])):
		if p is Dictionary:
			_draw_player(p)


# ====================================================================== 地图

func _draw_map(map: Dictionary) -> void:
	for r in _list(map.get("rooms", [])):
		if not (r is Dictionary):
			continue
		var rect := Rect2(float(r.get("x", 0.0)), float(r.get("y", 0.0)), float(r.get("w", 0.0)), float(r.get("h", 0.0)))
		if rect.size.x <= 0.0 or rect.size.y <= 0.0:
			continue
		var kind: String = str(r.get("kind", ""))
		var base_col: Color = COL_MID
		match kind:
			"corridor":
				base_col = COL_MID.darkened(0.10)
			"archive":
				base_col = COL_MID
			"lab":
				base_col = COL_MID.lightened(0.04)
			"extraction":
				base_col = COL_MID.darkened(0.06)
			_:
				base_col = COL_BASE
		draw_rect(rect, base_col, true)
		# 机构秩序感：低对比地砖棋盘（48px 网格，tile 只做极轻的明度差）
		var tile_col: Color = base_col.lightened(0.03)
		var cols: int = int(floor(rect.size.x / CELL))
		var rows: int = int(floor(rect.size.y / CELL))
		for gy in rows:
			for gx in cols:
				if (gx + gy) % 2 == 0:
					var tr := Rect2(rect.position + Vector2(gx * CELL + 2.0, gy * CELL + 2.0), Vector2(CELL - 4.0, CELL - 4.0))
					draw_rect(tr, tile_col, true)
		draw_rect(rect, COL_DARK.lightened(0.06), false, 2.0)
	# 墙体 / 障碍：与 colliders 一致（灰盒几何，无穿帮）
	for c in _list(map.get("colliders", [])):
		if not (c is Dictionary):
			continue
		var cr := Rect2(float(c.get("x", 0.0)), float(c.get("y", 0.0)), float(c.get("w", 0.0)), float(c.get("h", 0.0)))
		if cr.size.x <= 0.0 or cr.size.y <= 0.0:
			continue
		draw_rect(cr, COL_DARK.lightened(0.12), true)
		draw_line(cr.position + Vector2(0.0, 1.0), cr.position + Vector2(cr.size.x, 1.0), COL_MID.darkened(0.28), 1.0)


# ====================================================================== 撤离区

func _draw_extraction(ex: Dictionary) -> void:
	var rect := Rect2(float(ex.get("x", 0.0)), float(ex.get("y", 0.0)), float(ex.get("w", 0.0)), float(ex.get("h", 0.0)))
	if rect.size.x <= 0.0 or rect.size.y <= 0.0:
		return
	var open: bool = bool(ex.get("open", false))
	if not open:
		# 未开启：暗灰底 + 暗斜纹 + 中性边框
		draw_rect(rect, COL_MID.darkened(0.24), true)
		_hatch(rect, 16.0, COL_BASE.darkened(0.04), 3.0)
		draw_rect(rect, COL_MID.lightened(0.10), false, 2.0)
	else:
		# 已开启：红色警示氛围 + 脉动（纯视觉；亮度受遮挡层约束，不破坏 L0）
		var pulse: float = 0.5 + 0.5 * sin(_time * TAU * 1.1)
		draw_rect(rect, COL_ALERT.darkened(0.70), true)
		_hatch(rect, 16.0, COL_ALERT.darkened(0.30 - 0.20 * pulse), 4.0)
		draw_rect(rect, COL_ALERT.darkened(0.12 - 0.06 * pulse), false, 3.0)
		# 四角括号（形状线索，不依赖颜色）
		var bl: float = 14.0
		var bc: Color = COL_ALERT.darkened(0.05)
		var corners := [
			[rect.position, Vector2(1, 0), Vector2(0, 1)],
			[rect.position + Vector2(rect.size.x, 0.0), Vector2(-1, 0), Vector2(0, 1)],
			[rect.position + Vector2(0.0, rect.size.y), Vector2(1, 0), Vector2(0, -1)],
			[rect.position + rect.size, Vector2(-1, 0), Vector2(0, -1)],
		]
		for c in corners:
			var p0: Vector2 = c[0]
			draw_line(p0, p0 + (c[1] as Vector2) * bl, bc, 4.0)
			draw_line(p0, p0 + (c[2] as Vector2) * bl, bc, 4.0)


func _hatch(rect: Rect2, spacing: float, color: Color, width: float) -> void:
	# 45° 斜纹（在 rect 内裁剪）
	var h: float = rect.size.y
	var d: float = -h
	while d < rect.size.x:
		var t0: float = maxf(0.0, -d)
		var t1: float = minf(h, rect.size.x - d)
		if t1 - t0 > 1.0:
			var p0: Vector2 = rect.position + Vector2(d + t0, h - t0)
			var p1: Vector2 = rect.position + Vector2(d + t1, h - t1)
			draw_line(p0, p1, color, width, false)
		d += spacing


# ====================================================================== 异常物品

func _draw_item(item: Dictionary) -> void:
	var band: int = int(item.get("band", 1))
	if band <= 0:
		return
	var pos := Vector2(float(item.get("x", 0.0)), float(item.get("y", 0.0)))
	var surface: String = str(item.get("surface", ""))
	if band >= 2:
		# 仅 L2：极缓慢微位移（<1px，§3.4 允许线索）；纯视觉
		var phase: float = fmod(absf(pos.x * 0.013 + pos.y * 0.007), TAU)
		pos += Vector2(sin(_time * 1.7 + phase), cos(_time * 1.3 + phase)) * 0.8
	else:
		surface = ""  # L1 stub 无 surface：强制中性轮廓，不泄露类型
	_draw_item_shape(pos, surface, band)


func _draw_item_shape(pos: Vector2, surface: String, band: int) -> void:
	if band < 2 or surface == "":
		# 中性占位轮廓（L1 / 无 surface）：空心菱形 + 中心点，纯中性灰
		var c: Color = COL_SILHOUETTE
		var pts := PackedVector2Array([pos + Vector2(0, -12), pos + Vector2(12, 0), pos + Vector2(0, 12), pos + Vector2(-12, 0), pos + Vector2(0, -12)])
		draw_polyline(pts, c, 2.5, false)
		draw_circle(pos, 2.5, c)
		return
	match surface:
		"metal":
			# 金属件：洋红壳体 + 不自然青内芯 + 冷光高光角
			draw_rect(Rect2(pos + Vector2(-12, -11), Vector2(24, 22)), COL_ANOMALY_MAGENTA, true)
			draw_rect(Rect2(pos + Vector2(-4, -6), Vector2(8, 12)), COL_ANOMALY_CYAN, true)
			draw_rect(Rect2(pos + Vector2(5, -9), Vector2(5, 4)), COL_LIGHT, true)
		"paper":
			# 纸质件：不自然青纸面 + 暗行（字迹暗示）+ 洋红折角
			draw_rect(Rect2(pos + Vector2(-9, -13), Vector2(18, 26)), COL_ANOMALY_CYAN, true)
			for i in 3:
				draw_line(pos + Vector2(-6, -6 + i * 4.5), pos + Vector2(5, -6 + i * 4.5), COL_ANOMALY_CYAN.darkened(0.55), 1.6)
			draw_colored_polygon(PackedVector2Array([pos + Vector2(3, -13), pos + Vector2(9, -13), pos + Vector2(9, -7)]), COL_ANOMALY_MAGENTA)
		"glass":
			# 玻璃容器：青色透明体 + 冷高光斜线 + 洋红瓶口
			draw_rect(Rect2(pos + Vector2(-8, -11), Vector2(16, 24)), COL_ANOMALY_CYAN.darkened(0.10), true)
			draw_line(pos + Vector2(-5, 8), pos + Vector2(4, -8), COL_LIGHT, 2.0)
			draw_rect(Rect2(pos + Vector2(-5, -15), Vector2(10, 5)), COL_ANOMALY_MAGENTA, true)
		"ceramic":
			draw_circle(pos, 11.5, COL_ANOMALY_MAGENTA)
			draw_arc(pos, 6.0, 0.0, TAU, 20, COL_ANOMALY_CYAN, 2.5, false)
		"fabric":
			draw_rect(Rect2(pos + Vector2(-11, -9), Vector2(22, 18)), COL_ANOMALY_CYAN, true)
			draw_line(pos + Vector2(-8, -3), pos + Vector2(8, -3), COL_ANOMALY_MAGENTA, 3.0)
			draw_line(pos + Vector2(-8, 3), pos + Vector2(8, 3), COL_ANOMALY_MAGENTA, 3.0)
		_:
			# 未知 surface（非空）：占位异常菱形（洋红 + 青芯）
			draw_colored_polygon(PackedVector2Array([pos + Vector2(0, -13), pos + Vector2(13, 0), pos + Vector2(0, 13), pos + Vector2(-13, 0)]), COL_ANOMALY_MAGENTA)
			draw_colored_polygon(PackedVector2Array([pos + Vector2(0, -6), pos + Vector2(6, 0), pos + Vector2(0, 6), pos + Vector2(-6, 0)]), COL_ANOMALY_CYAN)


# ====================================================================== 玩家

func _draw_player(p: Dictionary) -> void:
	var band: int = int(p.get("band", 1))
	if band <= 0:
		return
	var id: String = str(p.get("id", ""))
	var is_self: bool = id != "" and id == _self_id
	var pos := Vector2(float(p.get("x", 0.0)), float(p.get("y", 0.0)))
	var facing: int = int(p.get("facingBand", 0)) % 8
	if facing < 0:
		facing += 8
	var sil: String = str(p.get("silhouetteId", "pose_stand"))
	if not (sil in SILHOUETTE_KEYS):
		sil = "pose_stand"  # 未知键回退（不崩、不泄露）
	var mark: int = clampi(int(p.get("identityMark", 0)), 0, 4)
	var col: Color = COL_SILHOUETTE
	if is_self:
		col = COL_SELF
	elif band >= 2:
		col = COL_TEAM_FULL
	var dirv := Vector2(cos(facing * FACE_STEP), sin(facing * FACE_STEP))
	_draw_figure(pos, sil, dirv, col)
	# 携带物（仅 L2 字段存在时；L1 stub 无 carrying）
	if band >= 2 and not is_self:
		var carry = p.get("carrying", null)
		var has_carry: bool = (carry is Array and carry.size() > 0) or (carry is Dictionary and carry.size() > 0)
		if has_carry:
			var pack_pos: Vector2 = pos - dirv * 9.0 + Vector2(-5, -9)
			draw_rect(Rect2(pack_pos, Vector2(10, 12)), col.darkened(0.35), true)
			draw_line(pack_pos + Vector2(0, 3), pack_pos + Vector2(10, 3), col.darkened(0.55), 1.5)
	# 身份徽记（非颜色、正交字段）：任何姿态/手势下叠加，固定屏幕系偏移
	if mark > 0:
		_draw_mark(pos + MARK_OFFSET, mark, col)


func _draw_figure(pos: Vector2, sil: String, dirv: Vector2, col: Color) -> void:
	match sil:
		"pose_down":
			_figure_down(pos, dirv, col)
		"pose_trapped":
			_figure_trapped(pos, dirv, col)
		_:
			_figure_upright(pos, sil, dirv, col)


func _bar(a: Vector2, b: Vector2, w: float, col: Color) -> void:
	draw_line(a, b, col, w, false)
	draw_circle(a, w * 0.5, col)
	draw_circle(b, w * 0.5, col)


func _draw_visor(head_c: Vector2, dirv: Vector2, col: Color) -> void:
	# 朝向楔：头部朝向侧的小三角（形状而非颜色）
	var vperp := Vector2(-dirv.y, dirv.x)
	var p0: Vector2 = head_c + dirv * 11.5
	var p1: Vector2 = head_c + dirv * 6.5 + vperp * 3.6
	var p2: Vector2 = head_c + dirv * 6.5 - vperp * 3.6
	draw_colored_polygon(PackedVector2Array([p0, p1, p2]), col)


func _draw_core_body(pos: Vector2, col: Color) -> void:
	# 直立基础体：头 + 躯干 + 双腿
	draw_circle(pos + Vector2(0, -24), 8.0, col)
	draw_rect(Rect2(pos + Vector2(-8, -15), Vector2(16, 17)), col, true)
	draw_rect(Rect2(pos + Vector2(-6, 2), Vector2(5, 7)), col, true)
	draw_rect(Rect2(pos + Vector2(1, 2), Vector2(5, 7)), col, true)


func _figure_upright(pos: Vector2, sil: String, dirv: Vector2, col: Color) -> void:
	_draw_core_body(pos, col)
	_draw_visor(pos + Vector2(0, -24), dirv, col)
	var sh_l: Vector2 = pos + Vector2(-9, -13)
	var sh_r: Vector2 = pos + Vector2(9, -13)
	match sil:
		"gesture_stop":
			# 停：双臂水平外展成大 T
			_bar(sh_l, pos + Vector2(-22, -13), 5.0, col)
			_bar(sh_r, pos + Vector2(22, -13), 5.0, col)
			draw_circle(pos + Vector2(-24, -13), 4.0, col)
			draw_circle(pos + Vector2(24, -13), 4.0, col)
		"gesture_follow":
			# 跟我走：单臂垂直高举过头 + 方掌
			_bar(sh_l, pos + Vector2(-11, -2), 4.0, col)
			_bar(sh_r, pos + Vector2(12, -36), 5.0, col)
			draw_rect(Rect2(pos + Vector2(7, -45), Vector2(10, 10)), col, true)
		"gesture_danger":
			# 危险：双臂在头顶上方交叉成大 X（独立于头部，不与头/徽记粘连）
			_bar(pos + Vector2(-13, -30), pos + Vector2(13, -48), 5.0, col)
			_bar(pos + Vector2(13, -30), pos + Vector2(-13, -48), 5.0, col)
		"gesture_ok":
			# 我没事：举起的手画成大圆环（OK 环）
			_bar(sh_l, pos + Vector2(-11, -2), 4.0, col)
			_bar(sh_r, pos + Vector2(6, -30), 5.0, col)
			draw_arc(pos + Vector2(0, -40), 8.0, 0.0, TAU, 24, col, 4.5, false)
		"gesture_rescue":
			# 需救援：双臂垂直上举（双竖条 + 双手）
			_bar(sh_l, pos + Vector2(-9, -40), 5.0, col)
			_bar(sh_r, pos + Vector2(9, -40), 5.0, col)
			draw_circle(pos + Vector2(-9, -43), 4.2, col)
			draw_circle(pos + Vector2(9, -43), 4.2, col)
		"gesture_look", "gesture_point":
			# 照这边：单臂沿朝向前伸 + 大箭头
			_bar(sh_l, pos + Vector2(-11, -2), 4.0, col)
			var base_c: Vector2 = pos + Vector2(0, -14)
			var a0: Vector2 = base_c + dirv * 5.0
			var a1: Vector2 = base_c + dirv * 30.0
			_bar(a0, a1, 5.0, col)
			var perp := Vector2(-dirv.y, dirv.x)
			draw_colored_polygon(PackedVector2Array([base_c + dirv * 42.0, a1 + perp * 9.0, a1 - perp * 9.0]), col)
		_:
			# pose_stand：自然下垂双臂
			_bar(sh_l, pos + Vector2(-11, -2), 4.0, col)
			_bar(sh_r, pos + Vector2(11, -2), 4.0, col)


func _figure_down(pos: Vector2, dirv: Vector2, col: Color) -> void:
	# 倒地：身体沿朝向躺倒（水平/蜷曲轮廓，肢体摊开）
	var perp := Vector2(-dirv.y, dirv.x)
	draw_colored_polygon(PackedVector2Array([
		pos + dirv * 13.0 + perp * 8.0,
		pos + dirv * 13.0 - perp * 8.0,
		pos - dirv * 12.0 - perp * 8.0,
		pos - dirv * 12.0 + perp * 8.0,
	]), col)
	draw_circle(pos + dirv * 19.0, 7.5, col)
	_draw_visor(pos + dirv * 19.0, dirv, col)
	# 双臂摊开（不对称 → 倒地姿态可辨）
	_bar(pos + dirv * 9.0 + perp * 8.0, pos + dirv * 3.0 + perp * 20.0, 4.5, col)
	_bar(pos + dirv * 9.0 - perp * 8.0, pos + dirv * 4.0 - perp * 19.0, 4.5, col)
	# 双腿
	_bar(pos - dirv * 11.0 + perp * 4.0, pos - dirv * 24.0 + perp * 8.0, 5.0, col)
	_bar(pos - dirv * 11.0 - perp * 4.0, pos - dirv * 23.0 - perp * 7.0, 5.0, col)


func _figure_trapped(pos: Vector2, dirv: Vector2, col: Color) -> void:
	# 被困：蜷缩的小身体 + 四面围困栏杆（框架形状，与站立/倒地一眼可分）
	draw_circle(pos + Vector2(0, -16), 7.0, col)
	draw_rect(Rect2(pos + Vector2(-8, -10), Vector2(16, 15)), col, true)
	_draw_visor(pos + Vector2(0, -16), dirv, col)
	_bar(pos + Vector2(-15, -22), pos + Vector2(-15, 8), 4.0, col)
	_bar(pos + Vector2(15, -22), pos + Vector2(15, 8), 4.0, col)
	_bar(pos + Vector2(-15, -22), pos + Vector2(15, -22), 4.0, col)
	_bar(pos + Vector2(-15, 8), pos + Vector2(15, 8), 4.0, col)


func _draw_mark(center: Vector2, mark: int, col: Color) -> void:
	# 四徽记形状差异尽量拉大（面积/轮廓角点），保证 L1 中性灰下可辨；右缘不越过锚点 x+8（不碰头部与任何手势）
	match mark:
		1:
			draw_circle(center, 5.4, col)                      # 圆（紧凑圆盘）
		2:
			draw_colored_polygon(PackedVector2Array([center + Vector2(0, -6.8), center + Vector2(7.6, 6.2), center + Vector2(-7.6, 6.2)]), col)  # 三角（上尖下平）
		3:
			draw_rect(Rect2(center + Vector2(-6.6, -6.6), Vector2(13.2, 13.2)), col, true)  # 方（大实心方块）
		4:
			draw_rect(Rect2(center + Vector2(-8.0, -2.6), Vector2(16.0, 5.2)), col, true)  # 横杠（扁长条）
		_:
			pass


# ====================================================================== 敌人（似人非人）

func _draw_enemy(e: Dictionary) -> void:
	var band: int = int(e.get("band", 1))
	if band <= 0:
		return
	var pos := Vector2(float(e.get("x", 0.0)), float(e.get("y", 0.0)))
	var facing: int = int(e.get("facingBand", 0)) % 8
	if facing < 0:
		facing += 8
	var dirv := Vector2(cos(facing * FACE_STEP), sin(facing * FACE_STEP))
	var col: Color = COL_ENEMY_DARK
	if band < 2:
		# L1：只画通用剪影；alertBand 属 L2 可观察字段，此处忽略（不泄露警觉度）
		_enemy_generic(pos, dirv, col)
		return
	var alert: int = int(e.get("alertBand", 0))
	match alert:
		1:
			_enemy_alert(pos, dirv, col)
		2:
			_enemy_hunt(pos, dirv, col)
		_:
			_enemy_idle(pos, dirv, col)


func _enemy_generic(pos: Vector2, _dirv: Vector2, col: Color) -> void:
	# 基础「似人非人」：歪头、瘦长躯干、一长一短两臂
	draw_circle(pos + Vector2(2, -25), 6.2, col)
	draw_colored_polygon(PackedVector2Array([pos + Vector2(-6, -18), pos + Vector2(6, -18), pos + Vector2(4, 4), pos + Vector2(-4, 4)]), col)
	_bar(pos + Vector2(-6, -15), pos + Vector2(-8, 10), 4.0, col)
	_bar(pos + Vector2(6, -15), pos + Vector2(9, 8), 4.0, col)
	_bar(pos + Vector2(-3, 3), pos + Vector2(-4, 12), 4.0, col)
	_bar(pos + Vector2(3, 3), pos + Vector2(6, 11), 4.0, col)


func _enemy_idle(pos: Vector2, _dirv: Vector2, col: Color) -> void:
	# alertBand 0（静止）：低头、双臂垂直到异常长度、身体僵直
	draw_circle(pos + Vector2(3, -21), 6.0, col)
	draw_colored_polygon(PackedVector2Array([pos + Vector2(-5, -17), pos + Vector2(6, -17), pos + Vector2(4, 5), pos + Vector2(-4, 5)]), col)
	_bar(pos + Vector2(-5, -14), pos + Vector2(-6, 14), 4.0, col)
	_bar(pos + Vector2(5, -14), pos + Vector2(6, 14), 4.0, col)
	_bar(pos + Vector2(-3, 4), pos + Vector2(-4, 12), 4.0, col)
	_bar(pos + Vector2(3, 4), pos + Vector2(5, 12), 4.0, col)


func _enemy_alert(pos: Vector2, _dirv: Vector2, col: Color) -> void:
	# alertBand 1（警觉）：抬头侧转、单臂抬起弯折、另一臂下垂
	draw_circle(pos + Vector2(6, -30), 6.2, col)
	_bar(pos + Vector2(2, -19), pos + Vector2(5, -26), 4.0, col)                       # 拉长的颈
	draw_colored_polygon(PackedVector2Array([pos + Vector2(-6, -18), pos + Vector2(6, -18), pos + Vector2(4, 4), pos + Vector2(-4, 4)]), col)
	_bar(pos + Vector2(6, -15), pos + Vector2(19, -23), 4.5, col)                      # 上臂外抬
	_bar(pos + Vector2(19, -23), pos + Vector2(16, -36), 4.0, col)                     # 前臂竖起
	_bar(pos + Vector2(16, -36), pos + Vector2(12, -41), 2.6, col)                     # 指
	_bar(pos + Vector2(16, -36), pos + Vector2(18, -42), 2.6, col)
	_bar(pos + Vector2(-6, -15), pos + Vector2(-8, 12), 4.0, col)
	_bar(pos + Vector2(-3, 3), pos + Vector2(-4, 12), 4.0, col)
	_bar(pos + Vector2(3, 3), pos + Vector2(5, 11), 4.0, col)


func _enemy_hunt(pos: Vector2, dirv: Vector2, col: Color) -> void:
	# alertBand 2（追猎）：前倾扑击——身体与头沿朝向前探、双长臂前伸张爪、后腿蹬地
	var perp := Vector2(-dirv.y, dirv.x)
	draw_colored_polygon(PackedVector2Array([
		pos + dirv * 11.0 + perp * 6.0,
		pos + dirv * 11.0 - perp * 6.0,
		pos - dirv * 10.0 - perp * 7.0,
		pos - dirv * 10.0 + perp * 7.0,
	]), col)
	draw_circle(pos + dirv * 19.0, 6.4, col)
	# 双长臂前伸
	_bar(pos + dirv * 6.0 + perp * 6.0, pos + dirv * 26.0 + perp * 12.0, 4.5, col)
	_bar(pos + dirv * 6.0 - perp * 6.0, pos + dirv * 26.0 - perp * 12.0, 4.5, col)
	# 爪（三指三角）
	for s in [1.0, -1.0]:
		var tip_c: Vector2 = pos + dirv * 26.0 + perp * (12.0 * float(s))
		for k in 3:
			var sp: float = (float(k) - 1.0) * 5.0
			var base: Vector2 = tip_c + perp * sp
			draw_colored_polygon(PackedVector2Array([
				base + dirv * 10.0,
				base + perp * 2.2 - dirv * 1.0,
				base - perp * 2.2 - dirv * 1.0,
			]), col)
	# 后腿蹬地（外撇）
	_bar(pos - dirv * 8.0 + perp * 4.0, pos - dirv * 21.0 + perp * 10.0, 5.0, col)
	_bar(pos - dirv * 8.0 - perp * 4.0, pos - dirv * 21.0 - perp * 10.0, 5.0, col)
