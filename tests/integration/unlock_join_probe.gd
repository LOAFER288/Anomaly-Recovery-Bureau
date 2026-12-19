# unlock_join_probe.gd
# 职责：S3-2 探针——以指定昵称登录 raid_room_server，只读到 welcome 后打印 batteryInit 并退出。
#   用于验证 profile_unlocks 跨局解锁（battery_pack）在加入时生效（初始电量 100→150）。
# 用法：godot --headless --path . -s res://tests/integration/unlock_join_probe.gd -- --port=8926 --nickname=vet
# 输出：`[PROBE] WELCOME nickname=.. session=.. batteryInit=..`（成功）或 `[PROBE] TIMEOUT`。

extends SceneTree

var host: String = "127.0.0.1"
var port: int = 8920
var nickname: String = "probe"
var api: SceneMultiplayer
var peer: MultiplayerPeer
var transport_mode: String = "enet"
var elapsed: float = 0.0
var done: bool = false


func _initialize() -> void:
	for arg in OS.get_cmdline_user_args():
		var text: String = str(arg)
		if text.begins_with("--port="):
			port = int(text.substr(7))
		elif text.begins_with("--host="):
			host = text.substr(7)
		elif text.begins_with("--nickname="):
			nickname = text.substr(11)
		elif text.begins_with("--transport="):
			transport_mode = text.substr(12)
	api = SceneMultiplayer.new()
	api.set_root_path(NodePath("/root"))
	api.peer_packet.connect(_on_packet)
	api.connected_to_server.connect(_on_connected)
	if transport_mode == "ws":
		var ws := WebSocketMultiplayerPeer.new()
		var werr: int = ws.create_client("ws://%s:%d" % [host, port])
		if werr != OK:
			print("[PROBE] FATAL create_client(ws) err=", werr)
			quit(1)
			done = true
			return
		peer = ws
	else:
		var enet := ENetMultiplayerPeer.new()
		var err: int = enet.create_client(host, port)
		if err != OK:
			print("[PROBE] FATAL create_client err=", err)
			quit(1)
			done = true
			return
		peer = enet
	api.multiplayer_peer = peer


func _on_connected() -> void:
	var hello: Dictionary = {"t": "hello", "protocolVersion": 2, "nickname": nickname}
	api.send_bytes(JSON.stringify(hello).to_utf8_buffer(), 1, MultiplayerPeer.TRANSFER_MODE_RELIABLE, 0)


func _on_packet(_from: int, bytes: PackedByteArray) -> void:
	if done:
		return
	var parsed: Variant = JSON.parse_string(bytes.get_string_from_utf8())
	if not (parsed is Dictionary):
		return
	var data: Dictionary = parsed
	if str(data.get("t", "")) == "welcome":
		done = true
		print("[PROBE] WELCOME nickname=", nickname, " session=", str(data.get("sessionId", "")),
			" batteryInit=", float(data.get("batteryInit", -1.0)), " mark=", int(data.get("identityMark", 0)))
		quit(0)


func _process(delta: float) -> bool:
	if done:
		return true
	elapsed += delta
	api.poll()
	if elapsed > 10.0:
		done = true
		print("[PROBE] TIMEOUT nickname=", nickname)
		quit(1)
		return true
	return false
