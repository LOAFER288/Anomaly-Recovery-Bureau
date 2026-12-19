# game_hud.gd
# 职责：可玩窗口客户端 HUD（CanvasLayer layer>=20 的 Control；纯呈现，不持有/不推导游戏状态）。
#   显示：相位、任务（target/progress/开窗/倒计时）、自身电量（本地推 4 档）/携带/槽/重量、
#   队友模糊状态（band2 才细节，band1 只「?」+ identityMark 徽记）、倒地提示、
#   噪声字幕（directionBand→方位 + kind + 失真模糊，无身份）、结算面板（total/recovered/奖励/unlocks，Enter/Esc 退出）。
# 依赖：仅 Godot Control + SystemFont（系统字体回退；不引入图片/字体资源）。不引用 server/。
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
const COL_PANEL: Color = Color(0.03, 0.06, 0.06, 0.80)
const COL_BORDER: Color = Color(0.55, 0.72, 0.70, 0.50)
const COL_TEXT: Color = Color(0.86, 0.94, 0.92, 0.96)
const COL_DIM: Color = Color(0.62, 0.72, 0.70, 0.90)
const COL_WARN: Color = Color(0.95, 0.45, 0.35, 0.98)
const COL_GOOD: Color = Color(0.56, 0.87, 0.80, 0.98)

var _font: SystemFont
var _model: Dictionary = {}


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_font = SystemFont.new()
	_font.font_names = PackedStringArray([
		"Microsoft YaHei", "Microsoft YaHei UI", "SimHei", "Noto Sans CJK SC",
		"PingFang SC", "WenQuanYi Micro Hei", "sans-serif",
	])
	_font.antialiasing = TextServer.FONT_ANTIALIASING_GRAY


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
	_draw_mission(vs)
	_draw_self(vs)
	_draw_teammates(vs)
	_draw_captions(vs)
	_draw_hint(vs)


func _draw_mission(vs: Vector2) -> void:
	var x: float = 12.0
	var y: float = 10.0
	var w: float = 344.0
	var h: float = 96.0
	_panel(Rect2(x, y, w, h))
	var phase: String = str(_model.get("phase", "-"))
	var phase_name: String = {"prepare": "准备", "active": "行动中", "extracting": "撤离中", "settled": "已结算"}.get(phase, phase)
	var mission: Dictionary = _model.get("mission", {})
	var target: String = str(mission.get("target", ""))
	var prog: int = int(round(float(mission.get("progress", 0.0))))
	var countdown: float = float(mission.get("countdown", 0.0))
	var open: bool = bool(mission.get("extractionOpen", false))
	_text(Vector2(x + 10, y + 20), "相位：" + phase_name, COL_GOOD if phase == "active" else COL_TEXT)
	_text(Vector2(x + 10, y + 40), "任务：回收 %s（撤离带出 ≥2 件，含目标 ≥1）" % target, COL_TEXT, 13)
	_text(Vector2(x + 10, y + 58), "进度：%d / 2 件（在线携带）" % prog, COL_TEXT, 13)
	if open:
		_text(Vector2(x + 10, y + 78), "撤离窗：已开启  ▸ 距关窗 %.0f s" % countdown, COL_GOOD, 14)
	else:
		_text(Vector2(x + 10, y + 78), "撤离窗：未开启  ▸ 距开窗 %.0f s" % countdown, COL_DIM, 14)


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
	_text(Vector2(x + 10, y + 90), "▸ " + carry_line, COL_DIM, 12)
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
	var hint: String = "WASD 移动 · 鼠标瞄准 · E 拾取最近可见 · Q 丢弃 · F 手电 · 1–6 手势 · T 喊话 · 撤离区+开窗自动请求撤离"
	_text(Vector2(14.0, vs.y - 16.0 - 118.0), hint, Color(0.62, 0.72, 0.70, 0.75), 12)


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
	_text(Vector2(x + w - 168, y + h - 20), "按 Enter / Esc 退出", COL_TEXT, 13)
