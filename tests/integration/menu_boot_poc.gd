# menu_boot_poc.gd
# 职责（S9-1，ADR-017）：主菜单启动探针——真实 main_client.tscn（headless）+ 真服务端：
#   ① 菜单就绪（昵称/地址输入框、开始/退出按钮）；
#   ② 非法地址被拒（不切场景、状态栏报错）；
#   ③ 填昵称+地址 → 触发「开始游戏」按钮 → 切到 game_client、from_menu=true、收到 welcome/state；
#   ④ 设置落盘（ConfigFile：昵称/地址）；
#   ⑤ H 开/关帮助浮层（client.help_open 与 HUD model.help 同步；Esc 在帮助开着时只关帮助、不弹退出确认）。
# 用法：godot --headless --path . -s res://tests/integration/menu_boot_poc.gd -- --srv-port=8962 --settings-path=<cfg>
extends SceneTree

var srv_port: int = 8962
var settings_path: String = ""
var elapsed: float = 0.0
var step: int = 0
var step_t: float = 0.0
var fails: int = 0
var menu: Node = null
var client: Node = null
var menu_ref: Node = null
var checks_done: Array = []


func _initialize() -> void:
	for arg in OS.get_cmdline_user_args():
		var text: String = str(arg)
		if text.begins_with("--srv-port="):
			srv_port = int(text.substr(11))
		elif text.begins_with("--settings-path="):
			settings_path = text.substr(16)
	var scene: PackedScene = load("res://game/client/main_client.tscn")
	menu = scene.instantiate()
	root.add_child(menu)
	current_scene = menu
	menu_ref = menu
	print("[MENU_POC] START srv_port=", srv_port, " settings=", settings_path, " menu=", menu != null)


func _check(name: String, ok: bool, detail: String = "") -> void:
	checks_done.append(name)
	if not ok:
		fails += 1
	print("[MENU_POC] CHECK ", name, " ok=", ("true" if ok else "false"), (" detail=" + detail) if detail != "" else "")


func _send_key(keycode: int) -> void:
	var ev := InputEventKey.new()
	ev.keycode = keycode
	ev.physical_keycode = keycode
	ev.pressed = true
	Input.parse_input_event(ev)


func _find_by_script(suffix: String) -> Node:
	for c in root.get_children():
		var scr: Variant = c.get_script()
		if scr != null and str((scr as Script).resource_path).ends_with(suffix):
			return c
	return null


func _process(delta: float) -> bool:
	elapsed += delta
	step_t += delta
	if elapsed > 30.0:
		print("[MENU_POC] FAIL WALL_TIMEOUT step=", step, " elapsed=%.1f" % elapsed)
		quit(1)
		return true
	match step:
		0:
			if step_t < 0.3:
				return false
			if menu == null or not is_instance_valid(menu):
				_check("menu_valid", false)
				quit(1)
				return true
			var ne: Variant = menu.get("nickname_edit")
			var ae: Variant = menu.get("addr_edit")
			var sb: Variant = menu.get("start_btn")
			_check("menu_built", ne != null and ae != null and sb != null)
			if ne == null or ae == null or sb == null:
				quit(1)
				return true
			_check("menu_default_nick_nonempty", str((ne as LineEdit).text) != "", "text=" + str((ne as LineEdit).text))
			# 非法地址：应被拒、留在菜单并给出错误提示
			(ae as LineEdit).text = "这不是地址"
			(ne as LineEdit).text = "菜单员"
			(menu as Control).call("_on_start")
			_check("invalid_addr_rejected", is_instance_valid(menu) and _find_by_script("game_client.gd") == null
				and str((menu.get("status_label") as Label).text).contains("主机:端口"))
			# 正确地址 → 点「开始游戏」按钮
			(ae as LineEdit).text = "127.0.0.1:%d" % srv_port
			sb.emit_signal("pressed")
			step = 1
			step_t = 0.0
		1:
			if step_t < 0.05:
				return false
			client = _find_by_script("game_client.gd")
			if client == null:
				return false
			if bool(client.get("from_menu")) and str(client.get("session_id")) != "" and bool(client.get("static_ready")) \
					and int(client.get("state_count")) >= 2:
				_check("scene_switched_to_game", true, "client=" + str(client.get("session_id")))
				_check("from_menu_flag", bool(client.get("from_menu")) == true)
				_check("menu_freed", not is_instance_valid(menu_ref) or not is_instance_valid(menu))
				_check("joined_and_states", str(client.get("session_id")) != "" and int(client.get("state_count")) >= 2,
					"session=" + str(client.get("session_id")) + " states=" + str(client.get("state_count")))
				step = 2
				step_t = 0.0
		2:
			if step_t < 0.2:
				return false
			# 设置落盘
			var cfg := ConfigFile.new()
			var lerr: int = cfg.load(settings_path)
			var saved_nick: String = str(cfg.get_value("player", "nickname", ""))
			var saved_addr: String = str(cfg.get_value("server", "address", ""))
			_check("settings_saved", lerr == OK and saved_nick == "菜单员" and saved_addr == "127.0.0.1:%d" % srv_port,
				"err=%d nick=%s addr=%s" % [lerr, saved_nick, saved_addr])
			_send_key(KEY_H)
			step = 3
			step_t = 0.0
		3:
			if step_t < 0.35:
				return false
			_check("help_open_by_h", bool(client.get("help_open")) == true)
			var hud: Variant = client.get("hud")
			var hm: Dictionary = (hud as Control).get("_model") if hud != null else {}
			_check("hud_model_help_true", bool(hm.get("help", false)) == true and bool(hm.get("menu", true)) == false,
				"model_keys=%d" % hm.size())
			_send_key(KEY_H)
			step = 4
			step_t = 0.0
		4:
			if step_t < 0.35:
				return false
			_check("help_closed_by_h", bool(client.get("help_open")) == false)
			_send_key(KEY_H)
			step = 5
			step_t = 0.0
		5:
			if step_t < 0.25:
				return false
			_send_key(KEY_ESCAPE)
			step = 6
			step_t = 0.0
		6:
			if step_t < 0.3:
				return false
			_check("esc_closes_help_only", bool(client.get("help_open")) == false and bool(client.get("menu_open")) == false
				and not bool(client.get("_quitting")))
			print("[MENU_POC] RESULT fails=", fails, " checks=", checks_done.size())
			quit(0 if fails == 0 else 1)
			return true
	return false
