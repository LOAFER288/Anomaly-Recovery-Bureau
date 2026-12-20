# main_client.gd
# 职责（S9-1，ADR-017）：游戏启动入口与主菜单（project.godot run/main_scene）。
#   - 标题、昵称/服务器地址输入、「开始游戏 / 退出」按钮、规则与键位速览；
#   - 记住上次昵称与地址（ConfigFile `user://arb_settings.cfg`；`--settings-path=` 可改路径，供测试/多开隔离）；
#   - 开始游戏：解析 "主机:端口"（缺端口=8920）→ 存设置 → 写 SceneTree meta "arb_launch" → 实例化
#     game_client.tscn 替换当前场景；
#   - CLI/自动化兼容：检测到 --host= / --port= / --nickname= / --auto-walk= / --shot-path= / --quit-after= /
#     --auto-start=1 时跳过菜单直接进入 game_client（保持导出冒烟/窗口测试口径）；
#     --default-host= / --default-port= / --default-nick= 只预填不跳过（play_launcher 用它把菜单指到刚开的服）。
#     --menu-auto-start=1（S10，QA/自动化）：强制保留菜单（忽略上面的「自动跳过」参数），布局完成后走真实
#     「开始游戏」回调 `_on_start()`；配合 --default-* 即「像玩家一样从菜单进入」。
#   - Web：默认显示菜单（S10 起不再自动跳过；地址预填为页面主机 + 8920，传输走 ws/wss），状态栏有网页版说明。
#   - 首帧布局后打印 `[MENU] LAYOUT view=WxH start=x,y,w,h`（供浏览器/自动化按真实按钮坐标点击）。
#   - game_client 连接失败/断线回菜单时通过 meta "arb_menu_error" / "arb_menu_prefill" 传回错误提示与预填值。
# 依赖：Godot Control + 内嵌 NotoSansSC（同 HUD，Web 中文字体可用）；不引用 server/。
extends Control

const FONT: Font = preload("res://game/client/assets/fonts/NotoSansSC-Regular.otf")
const GAME_SCENE: PackedScene = preload("res://game/client/game_client.tscn")
const DEFAULT_HOST: String = "127.0.0.1"
const DEFAULT_PORT: int = 8920
const DEFAULT_NICK: String = "回收员"
const MAX_NICK_LEN: int = 12

const COL_BG: Color = Color(0.024, 0.043, 0.047, 1.0)
const COL_PANEL: Color = Color(0.035, 0.068, 0.070, 0.94)
const COL_BORDER: Color = Color(0.55, 0.72, 0.70, 0.55)
const COL_TEXT: Color = Color(0.86, 0.94, 0.92, 0.96)
const COL_DIM: Color = Color(0.62, 0.72, 0.70, 0.90)
const COL_GOOD: Color = Color(0.56, 0.87, 0.80, 0.98)
const COL_WARN: Color = Color(0.95, 0.45, 0.35, 0.98)
const COL_BTN: Color = Color(0.10, 0.24, 0.24, 0.96)

var settings_path: String = "user://arb_settings.cfg"
var default_host: String = DEFAULT_HOST
var default_port: int = DEFAULT_PORT
var default_nick: String = DEFAULT_NICK

var nickname_edit: LineEdit
var addr_edit: LineEdit
var start_btn: Button
var quit_btn: Button
var status_label: Label

var _starting: bool = false
var _menu_auto_start: bool = false


func _ready() -> void:
	# 菜单里关窗=正常退出（进入对局后 game_client 会设回 auto_accept_quit=false 并接管退出保护）。
	get_tree().auto_accept_quit = true
	theme = _make_theme()
	resized.connect(queue_redraw)

	var cli_host: String = ""
	var cli_port: int = -1
	var cli_nick: String = ""
	var auto_reason: String = ""
	for arg in OS.get_cmdline_user_args():
		var text: String = str(arg)
		if text.begins_with("--settings-path="):
			settings_path = text.substr(16)
		elif text.begins_with("--default-host="):
			cli_host = text.substr(15)
		elif text.begins_with("--default-port="):
			cli_port = int(text.substr(15))
		elif text.begins_with("--default-nick="):
			cli_nick = text.substr(15)
		elif text.begins_with("--menu-auto-start="):
			_menu_auto_start = text.substr(18) == "1"
		elif text.begins_with("--auto-start="):
			if text.substr(13) == "1":
				auto_reason = "auto_start_arg"
		elif text.begins_with("--host=") or text.begins_with("--port=") or text.begins_with("--nickname=") \
				or text.begins_with("--auto-walk=") or text.begins_with("--shot-path=") or text.begins_with("--quit-after="):
			if auto_reason == "":
				auto_reason = "cli_args"
	if _menu_auto_start:
		# 显式要求「从菜单开始」：其余参数仍透传给对局（--auto-walk/--quit-after 等），但不跳过菜单。
		auto_reason = ""
	if auto_reason != "":
		print("[MENU] AUTO_START reason=", auto_reason)
		# _ready 期间场景树还在装配，add_child 必须延后到本帧末。
		call_deferred("_enter_game", "", 0, "", false)
		return

	_load_settings()
	if OS.has_feature("web"):
		var page_host: Variant = JavaScriptBridge.eval("window.location.hostname", true)
		if page_host != null and str(page_host) != "":
			default_host = str(page_host)
	if cli_host != "":
		default_host = cli_host
	if cli_port > 0:
		default_port = cli_port
	if cli_nick != "":
		default_nick = cli_nick

	_build_ui()
	if OS.has_feature("web"):
		_set_status("网页版：服务器地址填 主机:端口（默认当前页面主机 + 8920 端口，需服务端以 WebSocket 启动），点击「开始游戏」进入。", false)
	var addr_text: String = "%s:%d" % [default_host, default_port]
	var nick_text: String = default_nick
	if get_tree().has_meta("arb_menu_prefill"):
		var prefill: Variant = get_tree().get_meta("arb_menu_prefill")
		if prefill is Dictionary:
			var pf: Dictionary = prefill
			if str(pf.get("nickname", "")) != "":
				nick_text = str(pf["nickname"])
			if str(pf.get("address", "")) != "":
				addr_text = str(pf["address"])
		get_tree().remove_meta("arb_menu_prefill")
	nickname_edit.text = nick_text
	addr_edit.text = addr_text
	if get_tree().has_meta("arb_menu_error"):
		var err_txt: String = str(get_tree().get_meta("arb_menu_error"))
		get_tree().remove_meta("arb_menu_error")
		_set_status(err_txt, true)
		print("[MENU] ERROR_SHOWN text=", err_txt)
	print("[MENU] READY host=", default_host, " port=", default_port, " nick=", default_nick,
		" settings=", settings_path)
	# 等首帧布局完成：打印「开始游戏」按钮的真实位置（Web/自动化点击用），需要时自动点开始。
	await get_tree().process_frame
	if not is_inside_tree():
		return
	var vp: Vector2 = get_viewport_rect().size
	var sr: Rect2 = start_btn.get_global_rect()
	print("[MENU] LAYOUT view=%dx%d start=%.0f,%.0f,%.0f,%.0f" % [int(vp.x), int(vp.y), sr.position.x, sr.position.y, sr.size.x, sr.size.y])
	if _menu_auto_start:
		print("[MENU] AUTO_START_MENU via=arg")
		_on_start()


func _make_theme() -> Theme:
	var th := Theme.new()
	th.default_font = FONT
	th.default_font_size = 15
	return th


func _flat(bg: Color, border: Color, radius: int = 6) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = bg
	sb.border_color = border
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(radius)
	sb.content_margin_left = 12.0
	sb.content_margin_right = 12.0
	sb.content_margin_top = 8.0
	sb.content_margin_bottom = 8.0
	return sb


func _build_ui() -> void:
	var center := CenterContainer.new()
	center.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(center)
	var panel := PanelContainer.new()
	panel.add_theme_stylebox_override("panel", _flat(COL_PANEL, COL_BORDER, 8))
	panel.custom_minimum_size = Vector2(660, 0)
	center.add_child(panel)
	var margin := MarginContainer.new()
	margin.add_theme_constant_override("margin_left", 30)
	margin.add_theme_constant_override("margin_right", 30)
	margin.add_theme_constant_override("margin_top", 24)
	margin.add_theme_constant_override("margin_bottom", 24)
	panel.add_child(margin)
	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", 10)
	margin.add_child(col)

	var title := Label.new()
	title.text = "异常回收局"
	title.add_theme_font_size_override("font_size", 42)
	title.add_theme_color_override("font_color", COL_TEXT)
	col.add_child(title)
	var sub := Label.new()
	sub.text = "ANOMALY RECOVERY BUREAU · 灰盒联机版 1–4 人 · 合作搜打撤"
	sub.add_theme_font_size_override("font_size", 13)
	sub.add_theme_color_override("font_color", COL_DIM)
	col.add_child(sub)

	col.add_child(HSeparator.new())

	var grid := GridContainer.new()
	grid.columns = 2
	grid.add_theme_constant_override("h_separation", 12)
	grid.add_theme_constant_override("v_separation", 10)
	col.add_child(grid)

	var nick_lbl := Label.new()
	nick_lbl.text = "昵称"
	nick_lbl.add_theme_color_override("font_color", COL_DIM)
	grid.add_child(nick_lbl)
	nickname_edit = LineEdit.new()
	nickname_edit.custom_minimum_size = Vector2(400, 36)
	nickname_edit.max_length = MAX_NICK_LEN
	nickname_edit.placeholder_text = "最多 12 字（用于结算与跨局解锁记忆）"
	nickname_edit.add_theme_font_size_override("font_size", 16)
	nickname_edit.add_theme_stylebox_override("normal", _flat(Color(0.05, 0.09, 0.09, 0.96), Color(0.40, 0.55, 0.54, 0.7), 4))
	nickname_edit.add_theme_stylebox_override("focus", _flat(Color(0.06, 0.11, 0.11, 0.98), COL_GOOD, 4))
	nickname_edit.add_theme_color_override("font_color", COL_TEXT)
	nickname_edit.text_submitted.connect(func(_t: String) -> void: _on_start())
	grid.add_child(nickname_edit)

	var addr_lbl := Label.new()
	addr_lbl.text = "服务器"
	addr_lbl.add_theme_color_override("font_color", COL_DIM)
	grid.add_child(addr_lbl)
	addr_edit = LineEdit.new()
	addr_edit.custom_minimum_size = Vector2(400, 36)
	addr_edit.placeholder_text = "主机:端口（例如 127.0.0.1:8920）"
	addr_edit.add_theme_font_size_override("font_size", 16)
	addr_edit.add_theme_stylebox_override("normal", _flat(Color(0.05, 0.09, 0.09, 0.96), Color(0.40, 0.55, 0.54, 0.7), 4))
	addr_edit.add_theme_stylebox_override("focus", _flat(Color(0.06, 0.11, 0.11, 0.98), COL_GOOD, 4))
	addr_edit.add_theme_color_override("font_color", COL_TEXT)
	addr_edit.text_submitted.connect(func(_t: String) -> void: _on_start())
	grid.add_child(addr_edit)

	status_label = Label.new()
	status_label.text = "本地单机/多开：双击 play.bat（自动开服并打开本菜单）；远程联机：在「服务器」填 主机:端口。"
	status_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	status_label.custom_minimum_size = Vector2(0, 40)
	status_label.add_theme_font_size_override("font_size", 13)
	status_label.add_theme_color_override("font_color", COL_DIM)
	col.add_child(status_label)

	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 12)
	col.add_child(row)
	start_btn = Button.new()
	start_btn.text = "开始游戏"
	start_btn.custom_minimum_size = Vector2(200, 42)
	start_btn.add_theme_font_size_override("font_size", 18)
	_style_button(start_btn, true)
	start_btn.pressed.connect(_on_start)
	row.add_child(start_btn)
	quit_btn = Button.new()
	quit_btn.text = "退出"
	quit_btn.custom_minimum_size = Vector2(110, 42)
	quit_btn.add_theme_font_size_override("font_size", 16)
	_style_button(quit_btn, false)
	quit_btn.pressed.connect(_on_quit)
	row.add_child(quit_btn)

	col.add_child(HSeparator.new())
	var rules := Label.new()
	rules.text = "一局流程：搜索 → 回收异常（E）→ 撤离窗 5:00 开 / 9:00 关 → 全员进撤离区自动登载 → 结算（带出异常自动变卖货币，局内按 B 补给商店升级装备）"
	rules.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	rules.add_theme_font_size_override("font_size", 13)
	rules.add_theme_color_override("font_color", COL_TEXT)
	col.add_child(rules)
	var keys := Label.new()
	keys.text = "WASD 移动 · Ctrl 潜行 · Shift 奔跑 · 左键/J 近战 · 右键/K 射击 · G 投掷 · R 医疗 · F 手电 · E 回收 · B 商店 · H 帮助 · Esc 退出确认"
	keys.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	keys.add_theme_font_size_override("font_size", 12)
	keys.add_theme_color_override("font_color", COL_DIM)
	col.add_child(keys)


func _style_button(btn: Button, primary: bool) -> void:
	var bg_n: Color = COL_BTN if primary else Color(0.06, 0.10, 0.10, 0.92)
	var bg_h: Color = Color(0.14, 0.32, 0.31, 0.98) if primary else Color(0.10, 0.16, 0.16, 0.96)
	var border: Color = COL_GOOD if primary else COL_BORDER
	btn.add_theme_stylebox_override("normal", _flat(bg_n, border, 5))
	btn.add_theme_stylebox_override("hover", _flat(bg_h, COL_GOOD, 5))
	btn.add_theme_stylebox_override("pressed", _flat(bg_h.darkened(0.2), COL_GOOD, 5))
	btn.add_theme_stylebox_override("focus", _flat(bg_n, COL_GOOD, 5))
	btn.add_theme_color_override("font_color", COL_TEXT)
	btn.add_theme_color_override("font_hover_color", Color(1, 1, 1, 1))
	btn.add_theme_color_override("font_pressed_color", COL_TEXT)


func _draw() -> void:
	draw_rect(Rect2(Vector2.ZERO, size), COL_BG, true)
	var step: float = 48.0
	var gcol := Color(0.09, 0.13, 0.13, 0.50)
	var x: float = 0.0
	while x < size.x:
		draw_line(Vector2(x, 0.0), Vector2(x, size.y), gcol, 1.0)
		x += step
	var y: float = 0.0
	while y < size.y:
		draw_line(Vector2(0.0, y), Vector2(size.x, y), gcol, 1.0)
		y += step
	draw_rect(Rect2(0.0, 0.0, size.x, 56.0), Color(0.0, 0.0, 0.0, 0.22), true)
	draw_rect(Rect2(0.0, size.y - 40.0, size.x, 40.0), Color(0.0, 0.0, 0.0, 0.28), true)


func _set_status(text: String, is_error: bool) -> void:
	status_label.text = text
	status_label.add_theme_color_override("font_color", COL_WARN if is_error else COL_DIM)


func _load_settings() -> void:
	var cfg := ConfigFile.new()
	if cfg.load(settings_path) != OK:
		return
	var saved_nick: String = str(cfg.get_value("player", "nickname", "")).strip_edges()
	if saved_nick != "":
		default_nick = saved_nick.substr(0, MAX_NICK_LEN)
	var saved_addr: String = str(cfg.get_value("server", "address", "")).strip_edges()
	var hp: Array = _parse_addr(saved_addr)
	if not hp.is_empty():
		default_host = str(hp[0])
		default_port = int(hp[1])


func _save_settings(nick: String, h: String, p: int) -> void:
	var cfg := ConfigFile.new()
	cfg.set_value("player", "nickname", nick)
	cfg.set_value("server", "address", "%s:%d" % [h, p])
	var err: int = cfg.save(settings_path)
	print("[MENU] SETTINGS_SAVED path=", settings_path, " ok=", err == OK, " nick=", nick, " addr=", h, ":", p)


# 解析 "主机:端口"（也接受 ws:// 或 wss:// 前缀，自动忽略协议头）；失败返回 []。
# 主机只允许字母/数字/点/连字符/下划线（IPv4、localhost、域名），端口缺省 8920。
func _parse_addr(text: String) -> Array:
	var t: String = text.strip_edges()
	if t == "":
		return []
	if t.begins_with("ws://"):
		t = t.substr(5)
	elif t.begins_with("wss://"):
		t = t.substr(6)
	t = t.trim_suffix("/")
	if t == "" or t.contains(" "):
		return []
	var h: String = t
	var p: int = DEFAULT_PORT
	if t.contains(":"):
		var parts: PackedStringArray = t.split(":")
		if parts.size() != 2:
			return []
		h = parts[0].strip_edges()
		if not parts[1].is_valid_int():
			return []
		p = int(parts[1])
	if h == "" or p < 1 or p > 65535:
		return []
	var host_re := RegEx.new()
	host_re.compile("^[A-Za-z0-9._-]+$")
	if host_re.search(h) == null or h.length() > 253:
		return []
	return [h, p]


func _on_start() -> void:
	if _starting:
		return
	var nick: String = nickname_edit.text.strip_edges()
	if nick == "":
		nick = default_nick if default_nick != "" else DEFAULT_NICK
	nick = nick.substr(0, MAX_NICK_LEN)
	var hp: Array = _parse_addr(addr_edit.text)
	if hp.is_empty():
		_set_status("服务器地址格式应为 主机:端口（例如 127.0.0.1:8920），请修改后重试。", true)
		print("[MENU] INVALID_ADDR text=", addr_edit.text)
		return
	_save_settings(nick, str(hp[0]), int(hp[1]))
	_starting = true
	print("[MENU] START host=", str(hp[0]), " port=", int(hp[1]), " nick=", nick)
	call_deferred("_enter_game", str(hp[0]), int(hp[1]), nick, true)


func _on_quit() -> void:
	print("[MENU] QUIT")
	get_tree().quit(0)


func _enter_game(h: String, p: int, nick: String, from_menu: bool) -> void:
	if from_menu:
		get_tree().set_meta("arb_launch", {"host": h, "port": p, "nickname": nick, "from_menu": true})
	var inst: Node = GAME_SCENE.instantiate()
	get_tree().root.add_child(inst)
	if get_tree().current_scene == self:
		get_tree().current_scene = inst
	queue_free()
