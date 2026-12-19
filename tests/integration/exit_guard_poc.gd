# exit_guard_poc.gd
# 职责：S5-2（ADR-012）退出保护探针——在 SceneTree 脚本里实例化真实 game_client.tscn 连本机服务端：
#   ① 入局并进入 active：auto_accept_quit 已被客户端关闭；
#   ② 投递 NOTIFICATION_WM_CLOSE_REQUEST（等同点窗口关闭按钮）→ 不退出、menu_open=true；
#   ③ 模拟 Esc 键 → 浮层关闭、仍在线，随后 state 计数继续增长（行动未中断）；
#   ④ 再按 Esc 打开浮层 → 按 Enter → 客户端确认退出并 _quit(0)，进程以 0 退出；服务端无 EXTRACT/SETTLE（未结算即退出）。
# 说明：输入经 Input.parse_input_event 走真实 _unhandled_input 链路；客户端与探针同进程（探针只做驱动与断言）。
# 用法：godot --headless --path . -s res://tests/integration/exit_guard_poc.gd -- --port=8955 --nickname=guard
extends SceneTree

var port: int = 8955
var elapsed: float = 0.0
var client: Node = null
var step: int = 0
var step_t: float = 0.0
var state_at_esc: int = 0
var fails: int = 0


func _initialize() -> void:
	for arg in OS.get_cmdline_user_args():
		var text: String = str(arg)
		if text.begins_with("--port="):
			port = int(text.substr(7))
	var scene: PackedScene = load("res://game/client/game_client.tscn")
	client = scene.instantiate()
	root.add_child(client)
	print("[GUARD] START port=", port, " client=", client != null)


func _check(name: String, ok: bool, detail: String = "") -> void:
	if not ok:
		fails += 1
	print("[GUARD] CHECK ", name, " ok=", ("true" if ok else "false"), (" detail=" + detail) if detail != "" else "")


func _send_key(keycode: int) -> void:
	var ev := InputEventKey.new()
	ev.keycode = keycode
	ev.physical_keycode = keycode
	ev.pressed = true
	Input.parse_input_event(ev)


func _process(delta: float) -> bool:
	if client == null or not is_instance_valid(client):
		print("[GUARD] FAIL client_freed")
		quit(1)
		return true
	elapsed += delta
	step_t += delta
	if elapsed > 25.0:
		print("[GUARD] FAIL WALL_TIMEOUT step=", step, " phase=", str(client.get("phase")), " elapsed=%.1f" % elapsed)
		quit(1)
		return true
	match step:
		0:
			if str(client.get("session_id")) != "" and bool(client.get("static_ready")) \
					and str(client.get("phase")) == "active" and int(client.get("state_count")) > 2:
				_check("auto_accept_quit_off", auto_accept_quit == false, "auto_accept_quit=" + str(auto_accept_quit))
				client.notification(1006)  # NOTIFICATION_WM_CLOSE_REQUEST
				_check("close_blocked", bool(client.get("menu_open")) and not bool(client.get("_quitting")),
					"menu_open=" + str(client.get("menu_open")))
				step = 1
				step_t = 0.0
		1:
			if step_t >= 0.2:
				_send_key(KEY_ESCAPE)
				step = 2
				step_t = 0.0
		2:
			if step_t >= 0.3:
				var still_on: bool = not bool(client.get("menu_open")) and not bool(client.get("_quitting")) \
					and bool(client.get("connected"))
				_check("esc_cancels_menu", still_on, "menu_open=" + str(client.get("menu_open")))
				state_at_esc = int(client.get("state_count"))
				step = 3
				step_t = 0.0
		3:
			if step_t >= 0.6:
				var resumed: bool = int(client.get("state_count")) > state_at_esc and not bool(client.get("_quitting"))
				_check("resumed_after_cancel", resumed, "states " + str(state_at_esc) + "->" + str(client.get("state_count")))
				_send_key(KEY_ESCAPE)
				step = 4
				step_t = 0.0
		4:
			if step_t >= 0.25:
				_check("esc_opens_menu", bool(client.get("menu_open")) and not bool(client.get("_quitting")),
					"menu_open=" + str(client.get("menu_open")))
				print("[GUARD] SEND enter_confirm fails=", fails, " phase=", str(client.get("phase")))
				_send_key(KEY_ENTER)
				step = 5
				step_t = 0.0
		5:
			if step_t >= 0.5:
				# 客户端 _quit(0) 应已结束进程；若走到这里说明 Enter 未生效
				print("[GUARD] FAIL enter_confirm_not_quit step=5")
				quit(1)
				return true
	return false
