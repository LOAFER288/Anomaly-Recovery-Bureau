# menu_timeout_poc.gd
# 职责（S9-1，ADR-017）：连接失败回退主菜单探针——把 game_client 以 from_menu=true 指向一个没人监听的端口：
#   ① 客户端在 connect_wait 后打印 CONNECT_TIMEOUT 并 RETURN_MENU(reason=connect_timeout)；
#   ② 主菜单重新出现在场景树里、错误提示写入状态栏（含「无法连接」）；
#   ③ 地址/昵称预填回刚才失败的值；meta "arb_menu_error" 已被菜单消费；旧客户端节点已释放。
# 用法：godot --headless --path . -s res://tests/integration/menu_timeout_poc.gd -- --dead-port=8969 --settings-path=<cfg> --connect-wait=1.2
extends SceneTree

var dead_port: int = 8969
var elapsed: float = 0.0
var step: int = 0
var step_t: float = 0.0
var fails: int = 0
var client: Node = null
var menu: Node = null
var returned_at: float = -1.0


func _initialize() -> void:
	for arg in OS.get_cmdline_user_args():
		var text: String = str(arg)
		if text.begins_with("--dead-port="):
			dead_port = int(text.substr(12))
	set_meta("arb_launch", {"host": "127.0.0.1", "port": dead_port, "nickname": "回退测试", "from_menu": true})
	var scene: PackedScene = load("res://game/client/game_client.tscn")
	client = scene.instantiate()
	root.add_child(client)
	current_scene = client
	print("[MENU_POC] TIMEOUT_START dead_port=", dead_port, " client=", client != null)


func _check(name: String, ok: bool, detail: String = "") -> void:
	if not ok:
		fails += 1
	print("[MENU_POC] CHECK ", name, " ok=", ("true" if ok else "false"), (" detail=" + detail) if detail != "" else "")


func _find_menu() -> Node:
	for c in root.get_children():
		var scr: Variant = c.get_script()
		if scr != null and str((scr as Script).resource_path).ends_with("main_client.gd"):
			return c
	return null


func _process(delta: float) -> bool:
	elapsed += delta
	step_t += delta
	if elapsed > 20.0:
		print("[MENU_POC] FAIL WALL_TIMEOUT step=", step, " elapsed=%.1f" % elapsed)
		quit(1)
		return true
	match step:
		0:
			menu = _find_menu()
			if menu == null:
				return false
			returned_at = elapsed
			_check("returned_to_menu_within_wait", returned_at < 8.0, "t=%.2f" % returned_at)
			step = 1
			step_t = 0.0
		1:
			if step_t < 0.3:
				return false
			var lbl: Label = menu.get("status_label")
			var status_txt: String = lbl.text if lbl != null else ""
			_check("error_shown_in_menu", status_txt.contains("无法连接") and status_txt.contains("127.0.0.1:%d" % dead_port),
				"status=" + status_txt.substr(0, 48))
			var addr_edit: LineEdit = menu.get("addr_edit")
			var nick_edit: LineEdit = menu.get("nickname_edit")
			_check("addr_prefilled", addr_edit != null and addr_edit.text == "127.0.0.1:%d" % dead_port,
				"addr=" + (addr_edit.text if addr_edit != null else "<null>"))
			_check("nick_prefilled", nick_edit != null and nick_edit.text == "回退测试",
				"nick=" + (nick_edit.text if nick_edit != null else "<null>"))
			_check("client_freed", not is_instance_valid(client))
			_check("menu_error_meta_consumed", not has_meta("arb_menu_error"))
			var er: Variant = menu.get("start_btn")
			_check("menu_interactive", er != null and not bool(menu.get("_starting")))
			print("[MENU_POC] RESULT fails=", fails)
			quit(0 if fails == 0 else 1)
			return true
	return false
