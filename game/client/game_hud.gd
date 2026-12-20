# game_hud.gd
# 职责：可玩窗口客户端 HUD（CanvasLayer layer>=20 的 Control；纯呈现，不持有/不推导游戏状态）。
#   显示：相位、任务（target/progress/开窗/倒计时）、自身电量（本地推 4 档）/携带/槽/重量、
#   队友模糊状态（band2 才细节，band1 只「?」+ identityMark 徽记）、倒地提示、
#   噪声字幕（directionBand→方位 + kind + 失真模糊，无身份）、结算面板（total/recovered/奖励/unlocks，Enter/Esc 退出）。
#   S5-2（ADR-012）：撤离引导条（左下自身上方：未开窗警示 / 已开窗引导 / 登载中）、退出确认浮层（menu=true 时盖在最上层）、
#   结算面板对 settleError（落账失败/超时降级）追加提示行。HUD 仍只读 model，不推导状态。
#   S8（ADR-016）：受击红晕——model.threat={age,dir} 来自服务端 threatConfirmed（唯一触发源；声音事件不触发），
#     四边红色渐隐叠条 + 屏幕中心朝向箭头 + 顶部方位字样，1.2s 线性衰减；只读 model，不推导。
#   S9-1（ADR-017）：开局简报（phase=="prepare" 时居中卡片：任务目标/撤离规则/键位速览）与
#     帮助浮层（model.help=true 时盖在最上层：完整键位、倒地/失败规则；H/F1 开关由客户端维护）。
#   S11（ADR-020）：模型 model.muted → 底部操作提示追加「M 静音 / 已静音 M」；帮助浮层键位表补「静音 M 开/关提示音」。
# 依赖：Godot Control + 内嵌字体 NotoSansSC-Regular.otf（OFL 许可，game/client/assets/fonts/）。
#   内嵌原因：Web 导出/浏览器环境拿不到系统中文字体，SystemFont 会整片显示为方框（S3 实测）。不引用 server/。
# 用法：var h = HudScript.new(); layer.add_child(h); h.set_model({...})
extends Control

const DIR_NAMES: Array = ["右", "右下", "下", "左下", "左", "左上", "上", "右上"]
const NOISE_NAMES: Dictionary = {
	"step": "脚步", "replay": "回放", "burst": "爆音", "resonance": "共振",
	"trip": "跳闸", "tide": "声潮", "impact": "撞击", "rescue": "救援", "voice": "喊话",
}
const UNLOCK_NAMES: Dictionary = {
	"battery_pack": "电池组（手电初始电量 150）",
}
const TARGET_NAMES: Dictionary = {
	"echo_canister": "回声罐", "hush_doll": "噤声偶", "mirror_moss": "镜苔", "negative_mass_stone": "浮石",
}
const COL_PANEL: Color = Color(0.03, 0.06, 0.06, 0.80)
const COL_BORDER: Color = Color(0.55, 0.72, 0.70, 0.50)
const COL_TEXT: Color = Color(0.86, 0.94, 0.92, 0.96)
const COL_DIM: Color = Color(0.62, 0.72, 0.70, 0.90)
const COL_WARN: Color = Color(0.95, 0.45, 0.35, 0.98)
const COL_GOOD: Color = Color(0.56, 0.87, 0.80, 0.98)

const HUD_FONT: Font = preload("res://game/client/assets/fonts/NotoSansSC-Regular.otf")

var _font: Font
var _model: Dictionary = {}


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_font = HUD_FONT


func set_model(m: Dictionary) -> void:
	_model = m
	position = Vector2.ZERO
	size = get_viewport_rect().size
	queue_redraw()


func _panel(rect: Rect2) -> void:
	draw_rect(rect, COL_PANEL, true)
	draw_rect(rect, COL_BORDER, false, 1.0)


func _text(pos: Vector2, s: String, col: Color = COL_TEXT, size_px: int = 14) -> void:
	draw_string(_font, pos, s, HORIZONTAL_ALIGNMENT_LEFT, -1, size_px, col)


func _draw() -> void:
	var vs: Vector2 = get_viewport_rect().size
	if _model.is_empty():
		return
	var settled: Variant = _model.get("settled", null)
	if settled is Dictionary and not (settled as Dictionary).is_empty():
		_draw_settled(vs, settled)
		return
	_draw_threat(vs)
	_draw_mission(vs)
	_draw_self(vs)
	_draw_teammates(vs)
	_draw_captions(vs)
	_draw_guidance(vs)
	_draw_hint(vs)
	if str(_model.get("phase", "")) == "prepare" and not bool(_model.get("menu", false)):
		_draw_briefing(vs)
	if bool(_model.get("help", false)):
		_draw_help(vs)
	if bool(_model.get("menu", false)):
		_draw_menu(vs)


const THREAT_FLASH_S: float = 1.2


func _draw_threat(vs: Vector2) -> void:
	# S8（ADR-016）：受击红晕（唯一由 threatConfirmed 驱动；age>1.2s 不画）
	var th: Variant = _model.get("threat", null)
	if not (th is Dictionary):
		return
	var age: float = float((th as Dictionary).get("age", 99.0))
	if age < 0.0 or age > THREAT_FLASH_S:
		return
	var dir: int = clampi(int((th as Dictionary).get("dir", 0)), 0, 7)
	var k: float = clampf(1.0 - age / THREAT_FLASH_S, 0.0, 1.0)
	# 四边渐隐红晕：每边 3 层叠条（越靠外越浓）
	for i in range(3):
		var band_w: float = 14.0
		var off: float = band_w * float(i)
		var a: float = (0.30 - 0.08 * float(i)) * k
		var col: Color = Color(0.86, 0.13, 0.11, a)
		draw_rect(Rect2(off, off, vs.x - 2.0 * off, band_w), col, true)
		draw_rect(Rect2(off, vs.y - off - band_w, vs.x - 2.0 * off, band_w), col, true)
		draw_rect(Rect2(off, off + band_w, band_w, vs.y - 2.0 * (off + band_w)), col, true)
		draw_rect(Rect2(vs.x - off - band_w, off + band_w, band_w, vs.y - 2.0 * (off + band_w)), col, true)
	# 方位箭头（受击者 → 威胁来源方向；band 与噪声方位同一约定：0 右、2 下、4 左、6 上）
	var dv := Vector2(cos(float(dir) * PI / 4.0), sin(float(dir) * PI / 4.0))
	var c := vs * 0.5
	var col_a: Color = Color(0.98, 0.30, 0.24, 0.90 * k)
	var tip: Vector2 = c + dv * 146.0
	var base: Vector2 = c + dv * 108.0
	var perp := Vector2(-dv.y, dv.x)
	draw_colored_polygon(PackedVector2Array([tip, base + perp * 17.0, base - perp * 17.0]), col_a)
	var msg: String = "受击！威胁来自：" + str(DIR_NAMES[dir])
	_text(Vector2(c.x - 92.0, 30.0), msg, Color(1.0, 0.42, 0.36, 0.95 * k), 16)


func _target_name(mid: String) -> String:
	var target: String = mid.split(":")[1] if ":" in mid else mid
	return str(TARGET_NAMES.get(target, target))


func _draw_briefing(vs: Vector2) -> void:
	# S9-1（ADR-017）：开局简报（prepare 阶段 10s 居中卡片）——目标/撤离规则/键位速览，不剧透异常规则。
	draw_rect(Rect2(Vector2.ZERO, vs), Color(0.01, 0.02, 0.02, 0.50), true)
	var w: float = 656.0
	var h: float = 306.0
	var x: float = (vs.x - w) * 0.5
	var y: float = (vs.y - h) * 0.5
	_panel(Rect2(x, y, w, h))
	var mission: Dictionary = _model.get("mission", {})
	var mid: String = str(mission.get("id", ""))
	_text(Vector2(x + 24, y + 34), "行动简报 · 准备阶段（行动即将开始）", COL_GOOD, 20)
	_text(Vector2(x + 24, y + 66), "任务目标：带出 ≥2 件异常，其中至少 1 件为【%s】" % _target_name(mid), COL_TEXT, 15)
	_text(Vector2(x + 24, y + 92), "撤离窗口：行动开始后 5:00 开启，9:00 关闭；开窗后全员进入撤离区自动登载。", COL_DIM, 13)
	_text(Vector2(x + 24, y + 114), "失败条件：关窗时未撤离，或全员倒地。倒地会掉落携带物，队友在 2m 内持续 3 秒可救起。", COL_DIM, 13)
	draw_line(Vector2(x + 24, y + 130), Vector2(x + w - 24, y + 130), Color(0.55, 0.72, 0.70, 0.35), 1.0)
	_text(Vector2(x + 24, y + 154), "移动  WASD / 方向键        瞄准  鼠标（决定手电朝向）", COL_TEXT, 13)
	_text(Vector2(x + 24, y + 176), "手电  F 开/关             回收  E（最近可见异常）", COL_TEXT, 13)
	_text(Vector2(x + 24, y + 198), "放下  Q（最后一件）        喊话  T        手势  1–6", COL_TEXT, 13)
	_text(Vector2(x + 24, y + 220), "帮助  H / F1              退出确认  Esc（Enter 确认退出·不结算）", COL_TEXT, 13)
	draw_line(Vector2(x + 24, y + 236), Vector2(x + w - 24, y + 236), Color(0.55, 0.72, 0.70, 0.35), 1.0)
	_text(Vector2(x + 24, y + 262), "听伥没有眼睛：它追的是你弄出的声音和光。异常各有规则，线索藏在画面与声响里。", COL_DIM, 12)
	_text(Vector2(x + 24, y + 286), "按 H 查看完整帮助 · 10 秒后开始行动", COL_GOOD, 13)


func _draw_help(vs: Vector2) -> void:
	# S9-1（ADR-017）：帮助浮层（H / F1 开关；Esc 先关帮助）——只讲操作与公开规则，不透露异常解法。
	draw_rect(Rect2(Vector2.ZERO, vs), Color(0.01, 0.02, 0.02, 0.82), true)
	var w: float = 680.0
	var h: float = 452.0
	var x: float = (vs.x - w) * 0.5
	var y: float = (vs.y - h) * 0.5
	_panel(Rect2(x, y, w, h))
	var mission: Dictionary = _model.get("mission", {})
	var mid: String = str(mission.get("id", ""))
	_text(Vector2(x + 24, y + 34), "操作帮助（按 H / F1 或 Esc 关闭 · 查看时不暂停）", COL_GOOD, 19)
	draw_line(Vector2(x + 24, y + 48), Vector2(x + w - 24, y + 48), Color(0.55, 0.72, 0.70, 0.35), 1.0)
	_text(Vector2(x + 24, y + 74), "任务：带出 ≥2 件异常，其中至少 1 件为【%s】；任务完成每人 +20。" % _target_name(mid), COL_TEXT, 14)
	_text(Vector2(x + 24, y + 98), "撤离：撤离窗 5:00 开启、9:00 关闭；开窗后全员进入撤离区（出口房中央）自动登载。", COL_DIM, 13)
	draw_line(Vector2(x + 24, y + 114), Vector2(x + w - 24, y + 114), Color(0.55, 0.72, 0.70, 0.35), 1.0)
	var rows: Array = [
		["移动", "WASD / 方向键", "瞄准", "鼠标（决定手电朝向）"],
		["手电", "F 开/关（耗电；4 档射程）", "回收", "E（最近可见的异常）"],
		["放下", "Q 放下最后一件携带物", "喊话", "T 喊话（会暴露位置）"],
		["手势", "1 停 · 2 跟我走 · 3 危险", "手势", "4 我没事 · 5 需救援 · 6 照这边"],
		["帮助", "H / F1", "退出", "Esc（确认浮层 Enter 退出）"],
		["静音", "M 开/关提示音", "", ""],
	]
	var ry: float = y + 142.0
	for r_v in rows:
		var r: Array = r_v
		_text(Vector2(x + 24, ry), str(r[0]), COL_GOOD, 14)
		_text(Vector2(x + 84, ry), str(r[1]), COL_TEXT, 13)
		_text(Vector2(x + 344, ry), str(r[2]), COL_GOOD, 14)
		_text(Vector2(x + 410, ry), str(r[3]), COL_TEXT, 13)
		ry += 26.0
	draw_line(Vector2(x + 24, ry + 2), Vector2(x + w - 24, ry + 2), Color(0.55, 0.72, 0.70, 0.35), 1.0)
	_text(Vector2(x + 24, ry + 28), "倒地与救援：受击会降血档，归零则倒地并掉落全部携带物；队友在 2m 内持续 3 秒可救起。", COL_WARN, 13)
	_text(Vector2(x + 24, ry + 52), "失败：关窗时未撤离，或全员倒地（仅损失本局收益，不扣已解锁内容）。", COL_WARN, 13)
	_text(Vector2(x + 24, ry + 80), "提示：听到的声响只显示方位（可能失真），不显示来源身份；它也一样在听。", COL_DIM, 12)
	_text(Vector2(x + 24, ry + 104), "左上：相位 / 任务 / 进度 / 撤离窗倒计时　左下：自身电量与携带　右上：队友　右下：声响字幕", COL_DIM, 12)


func _draw_mission(vs: Vector2) -> void:
	var x: float = 12.0
	var y: float = 10.0
	var w: float = 344.0
	var h: float = 96.0
	_panel(Rect2(x, y, w, h))
	var phase: String = str(_model.get("phase", "-"))
	var phase_name: String = {"prepare": "准备", "active": "行动中", "extracting": "撤离中", "settled": "已结算"}.get(phase, phase)
	var mission: Dictionary = _model.get("mission", {})
	var prog: int = int(round(float(mission.get("progress", 0.0))))
	var countdown: float = float(mission.get("countdown", 0.0))
	var open: bool = bool(mission.get("extractionOpen", false))
	_text(Vector2(x + 10, y + 20), "相位：" + phase_name, COL_GOOD if phase == "active" else COL_TEXT)
	_text(Vector2(x + 10, y + 40), "任务：回收 %s（带出 ≥2 件，含目标 ≥1）" % _target_name(str(_model.get("mission", {}).get("id", ""))), COL_TEXT, 13)
	_text(Vector2(x + 10, y + 58), "进度：%d / 2 件（在线携带）" % prog, COL_TEXT, 13)
	if open:
		_text(Vector2(x + 10, y + 78), "撤离窗：已开启 · 距关窗 %.0f s" % countdown, COL_GOOD, 14)
	else:
		_text(Vector2(x + 10, y + 78), "撤离窗：未开启 · 距开窗 %.0f s" % countdown, COL_DIM, 14)


func _draw_self(vs: Vector2):
	var w: float = 328.0
	var h: float = 112.0
	var x: float = 12.0
	var y: float = vs.y - h - 12.0
	_panel(Rect2(x, y, w, h))
	var me: Dictionary = _model.get("self", {})
	var battery: float = float(me.get("battery", 0.0))
	var bmax: float = maxf(1.0, float(me.get("batteryInit", 100.0)))
	var band: int = int(me.get("batteryBand", 0))
	var torch: bool = bool(me.get("torchOn", false))
	var band_name: String = ["空", "低", "中", "高"][clampi(band, 0, 3)]
	var bar_w: float = 120.0
	var ratio: float = clampf(battery / bmax, 0.0, 1.0)
	_text(Vector2(x + 10, y + 20), "自身  %s" % str(me.get("sessionId", "")), COL_GOOD if me.get("inZone", false) else COL_TEXT)
	_text(Vector2(x + 10, y + 40), "手电：%s  电量 %.0f/%.0f（%s档）" % ["开" if torch else "关", battery, bmax, band_name],
		COL_TEXT if battery > 20.0 else COL_WARN, 13)
	draw_rect(Rect2(x + 10, y + 46, bar_w, 6), Color(0.2, 0.26, 0.26, 0.9), true)
	draw_rect(Rect2(x + 10, y + 46, bar_w * ratio, 6), COL_GOOD if band >= 2 else COL_WARN, true)
	var carry: Array = me.get("carrying", [])
	var slots: int = carry.size()
	var weight: float = float(me.get("weight", 0.0))
	_text(Vector2(x + 10, y + 72), "携带：%d / 3 槽  %.1f / 10.0 kg" % [slots, weight], COL_TEXT, 13)
	var names: Array = []
	for iid in carry:
		names.append(str(iid).replace("item_", ""))
	var carry_line: String = ("、".join(PackedStringArray(names)) if names.size() > 0 else "（空手）")
	_text(Vector2(x + 10, y + 90), "· " + carry_line, COL_DIM, 12)
	if bool(me.get("inZone", false)):
		_text(Vector2(x + 10, y + 106), "【在撤离区内】", COL_GOOD, 13)


func _draw_teammates(vs: Vector2) -> void:
	var tm: Array = _model.get("teammates", [])
	var w: float = 268.0
	var h: float = 36.0 + 22.0 * maxf(1.0, float(tm.size()))
	var x: float = vs.x - w - 12.0
	var y: float = 10.0
	_panel(Rect2(x, y, w, h))
	_text(Vector2(x + 10, y + 20), "队友", COL_DIM, 13)
	if tm.is_empty():
		_text(Vector2(x + 10, y + 42), "（视野内无队友信号）", COL_DIM, 12)
		return
	var row: int = 0
	for t_v in tm:
		var t: Dictionary = t_v
		var band: int = int(t.get("band", 1))
		var down: bool = bool(t.get("down", false))
		var line: String = ""
		if band >= 2:
			line = "%s 徽记%d · %s%s" % [str(t.get("id", "")), int(t.get("identityMark", 0)), str(t.get("detail", "")), "  ⚠倒地" if down else ""]
			_text(Vector2(x + 10, y + 42 + 22 * row), line, COL_WARN if down else COL_TEXT, 13)
		else:
			line = "？ 徽记%s · 仅剪影%s" % [_mark_str(int(t.get("identityMark", 0))), "  ⚠疑似倒地" if down else ""]
			_text(Vector2(x + 10, y + 42 + 22 * row), line, COL_WARN if down else COL_DIM, 13)
		row += 1


func _mark_str(mark: int) -> String:
	match mark:
		1: return "●圆"
		2: return "▲三角"
		3: return "■方"
		4: return "▬横杠"
		_: return "—无"


func _draw_captions(vs: Vector2) -> void:
	var caps: Array = _model.get("captions", [])
	var w: float = 300.0
	var h: float = 34.0 + 20.0 * maxf(1.0, float(caps.size()))
	var x: float = vs.x - w - 12.0
	var y: float = vs.y - h - 12.0
	_panel(Rect2(x, y, w, h))
	_text(Vector2(x + 10, y + 20), "声响（仅方位·无身份）", COL_DIM, 13)
	if caps.is_empty():
		_text(Vector2(x + 10, y + 40), "……", COL_DIM, 12)
		return
	var row: int = 0
	for c_v in caps:
		var c: Dictionary = c_v
		var line: String = str(c.get("text", ""))
		var distort: bool = bool(c.get("distort", false))
		var age: float = float(c.get("age", 0.0))
		var col: Color = COL_WARN if distort else COL_TEXT
		col.a = clampf(1.0 - age / 4.0, 0.25, 1.0)
		_text(Vector2(x + 10, y + 42 + 20 * row), line, col, 13)
		row += 1


func _draw_hint(vs: Vector2) -> void:
	var hint: String = "WASD 移动 · 鼠标瞄准 · E 拾取 · Q 丢弃 · F 手电 · 1–6 手势 · T 喊话 · H 帮助 · 撤离区+开窗自动登载 · Esc 退出确认"
	# S11（ADR-020）：操作提示末尾追加静音状态（model.muted 由客户端 game_audio 提供）
	if bool(_model.get("muted", false)):
		hint += " · 已静音 M"
	else:
		hint += " · M 静音"
	_text(Vector2(14.0, vs.y - 184.0), hint, Color(0.62, 0.72, 0.70, 0.75), 12)


func _phase_name(phase: String) -> String:
	return str({"prepare": "准备", "active": "行动中", "extracting": "撤离中", "settled": "已结算"}.get(phase, phase))


func _draw_guidance(vs: Vector2) -> void:
	# S5-2：撤离引导条——左下自身上方（w=420，右侧字幕面板自 vs.x-312 起，960 宽不重叠）。
	var phase: String = str(_model.get("phase", "prepare"))
	var mission: Dictionary = _model.get("mission", {})
	var me: Dictionary = _model.get("self", {})
	var open: bool = bool(mission.get("extractionOpen", false))
	var cd: float = float(mission.get("countdown", 0.0))
	var in_zone: bool = bool(me.get("inZone", false))
	var slots: int = (me.get("carrying", []) as Array).size()
	var w: float = 420.0
	var h: float = 46.0
	var x: float = 12.0
	var y: float = vs.y - 124.0 - 8.0 - h
	var line1: String = ""
	var line2: String = ""
	var col1: Color = COL_TEXT
	var col2: Color = COL_DIM
	if phase == "prepare":
		col1 = COL_DIM
		line1 = "准备阶段 · 行动即将开始（撤离窗将在行动开始后 5:00 开启）"
		line2 = "任务：带出 ≥2 件异常，含目标类别 1 件 · 按 H 查看操作帮助"
	elif phase == "extracting":
		col1 = COL_GOOD
		line1 = "登载中… 全员已在撤离区，正在核对带出物"
		line2 = "即将显示结算面板（Enter / Esc 退出）"
	elif open:
		col1 = COL_GOOD
		if in_zone:
			line1 = "撤离窗已开启（剩余 %d s）· 你在撤离区内，等待全员到齐" % int(round(cd))
		else:
			line1 = "撤离窗已开启（剩余 %d s）· 进入撤离区自动登载" % int(round(cd))
		line2 = "当前携带 %d 件 · 任务需带出 ≥2 件（含目标 1 件）" % slots
	else:
		col1 = COL_WARN
		col2 = COL_WARN
		line1 = "撤离窗未开启（距开窗 %d s）· 现在退出/关窗＝放弃本局，不结算" % int(round(cd))
		line2 = "当前携带 %d 件 · 任务需带出 ≥2 件（含目标 1 件）· 开窗后全员进撤离区" % slots
	_panel(Rect2(x, y, w, h))
	_text(Vector2(x + 10, y + 19), line1, col1, 12)
	_text(Vector2(x + 10, y + 37), line2, col2, 11)


func _draw_menu(vs: Vector2) -> void:
	# S5-2：退出确认浮层（Esc / 关窗触发）；遮罩 + 居中面板，不暂停联机。
	draw_rect(Rect2(Vector2.ZERO, vs), Color(0.01, 0.02, 0.02, 0.72), true)
	var phase: String = str(_model.get("phase", "prepare"))
	var mission: Dictionary = _model.get("mission", {})
	var me: Dictionary = _model.get("self", {})
	var open: bool = bool(mission.get("extractionOpen", false))
	var cd: float = float(mission.get("countdown", 0.0))
	var slots: int = (me.get("carrying", []) as Array).size()
	var w: float = 540.0
	var h: float = 244.0
	var x: float = (vs.x - w) * 0.5
	var y: float = (vs.y - h) * 0.5
	_panel(Rect2(x, y, w, h))
	_text(Vector2(x + 24, y + 36), "退出确认 · 本局尚未结算", COL_WARN, 20)
	_text(Vector2(x + 24, y + 68), "现在退出＝放弃本局：携带物不入账，任务与解锁不结算。", COL_TEXT, 14)
	_text(Vector2(x + 24, y + 92), "联机不会暂停；撤离需等撤离窗开启后全员进入撤离区。", COL_DIM, 12)
	var win_txt: String = ("已开启（剩余 %d s）" % int(round(cd))) if open else ("未开启（距开窗 %d s）" % int(round(cd)))
	_text(Vector2(x + 24, y + 124), "当前：%s · 撤离窗%s · 携带 %d 件" % [_phase_name(phase), win_txt, slots], COL_TEXT, 13)
	draw_line(Vector2(x + 24, y + 144), Vector2(x + w - 24, y + 144), Color(0.55, 0.72, 0.70, 0.35), 1.0)
	_text(Vector2(x + 24, y + 176), "Enter   确认退出（放弃本局，不结算）", COL_WARN, 14)
	_text(Vector2(x + 24, y + 200), "Esc     返回继续行动", COL_GOOD, 14)
	_text(Vector2(x + 24, y + 226), "提示：进入撤离区并等撤离窗开启，全员在区内即自动登载结算。", COL_DIM, 11)


func _draw_settled(vs: Vector2, settled: Dictionary) -> void:
	draw_rect(Rect2(Vector2.ZERO, vs), Color(0.01, 0.02, 0.02, 0.86), true)
	var w: float = 560.0
	var h: float = 330.0
	var x: float = (vs.x - w) * 0.5
	var y: float = (vs.y - h) * 0.5
	_panel(Rect2(x, y, w, h))
	var total: int = int(settled.get("total", 0))
	var recovered: Array = settled.get("recovered", [])
	var rec_sum: int = 0
	_text(Vector2(x + 24, y + 34), "撤离结算", COL_GOOD, 20)
	var mission_id: String = str(settled.get("missionId", ""))
	var target: String = mission_id.split(":")[1] if ":" in mission_id else mission_id
	_text(Vector2(x + 24, y + 58), "任务：%s    结算会话：%s" % [mission_id, str(settled.get("sessionId", ""))], COL_DIM, 13)
	var row: int = 0
	_text(Vector2(x + 24, y + 86), "带出异常：", COL_TEXT, 14)
	if recovered.is_empty():
		_text(Vector2(x + 110, y + 86), "（无）", COL_DIM, 13)
	for r_v in recovered:
		var r: Dictionary = r_v
		var val: int = int(r.get("value", 0))
		rec_sum += val
		_text(Vector2(x + 110, y + 86 + 22 * row), "%s   +%d" % [str(r.get("itemId", "")), val], COL_TEXT, 13)
		row += 1
	var bonus: int = maxi(0, total - rec_sum)
	var by: float = y + 86 + 22 * maxf(1.0, float(recovered.size())) + 8.0
	_text(Vector2(x + 24, by), "任务奖励：%s（+%d）" % ["完成" if bonus > 0 else "未完成", bonus], COL_GOOD if bonus > 0 else COL_DIM, 14)
	_text(Vector2(x + 24, by + 26), "总计：%d" % total, COL_TEXT, 18)
	var penalties: Array = settled.get("penalties", [])
	var unlocks: Array = settled.get("unlocks", [])
	var uy: float = by + 54.0
	if penalties.size() > 0:
		var ptxt: Array = []
		for p_v in penalties:
			var p: Dictionary = p_v
			ptxt.append("%s -%d" % [str(p.get("reason", "")), int(p.get("value", 0))])
		_text(Vector2(x + 24, uy), "损失：" + "、".join(PackedStringArray(ptxt)), COL_WARN, 13)
		uy += 22.0
	if unlocks.size() > 0:
		var utxt: Array = []
		for u in unlocks:
			utxt.append("%s" % UNLOCK_NAMES.get(str(u), str(u)))
		_text(Vector2(x + 24, uy), "解锁：" + "、".join(PackedStringArray(utxt)), Color(0.98, 0.84, 0.45, 0.98), 14)
	else:
		_text(Vector2(x + 24, uy), "解锁：无（单局带出 ≥2 件异常才解锁电池组）", COL_DIM, 12)
	# S5-1（ADR-011）：落账失败/超时降级时服务端会在摘要附 settleError；正常结算无此键不显示。
	var settle_err: String = str(settled.get("settleError", ""))
	if settle_err != "":
		_text(Vector2(x + 24, y + h - 42), "注意：本局未写入账本（%s）· 请截图告知主持者" % settle_err.substr(0, 46), COL_WARN, 12)
	_text(Vector2(x + w - 168, y + h - 20), "按 Enter / Esc 退出", COL_TEXT, 13)
