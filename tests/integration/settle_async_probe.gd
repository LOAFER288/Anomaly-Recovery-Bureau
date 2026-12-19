# settle_async_probe.gd
# 职责：S4-2 探针——登录后原地不动，等待关窗失败结局（windowExpired）的 MSG_SETTLED。
#   验证异步结算路径：_handle_raid_end 失败摘要经 WorkerThreadPool 落账后仍能定向下发 SETTLED。
# 用法：godot --headless --path . -s res://tests/integration/settle_async_probe.gd -- --port=8949 --nickname=probe
extends SceneTree

var host: String = "127.0.0.1"
var port: int = 8949
var nickname: String = "probe"
var api: SceneMultiplayer
var peer: MultiplayerPeer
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
	api = SceneMultiplayer.new()
	api.set_root_path(NodePath("/root"))
	api.peer_packet.connect(_on_packet)
	api.connected_to_server.connect(_on_connected)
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
	api.send_bytes(JSON.stringify({"t": "hello", "protocolVersion": 2, "nickname": nickname}).to_utf8_buffer(), 1, MultiplayerPeer.TRANSFER_MODE_RELIABLE, 0)


func _on_packet(_from: int, bytes: PackedByteArray) -> void:
	if done:
		return
	var parsed: Variant = JSON.parse_string(bytes.get_string_from_utf8())
	if not (parsed is Dictionary):
		return
	var data: Dictionary = parsed
	if str(data.get("t", "")) == "settled":
		done = true
		var payload_v = data.get("payload", {})
		var payload: Dictionary = payload_v if payload_v is Dictionary else {}
		var pen: Array = payload.get("penalties", [])
		var reason: String = ""
		if pen.size() > 0 and pen[0] is Dictionary:
			reason = str(pen[0].get("reason", ""))
		print("[PROBE] SETTLED tick=", int(data.get("tick", -1)), " session=", str(payload.get("sessionId", "")),
			" extractionId=", str(payload.get("extractionId", "")), " total=", payload.get("total", -1),
			" penalties=", str(pen.size()), " reason=", reason, " unlocks=", str(payload.get("unlocks", [])),
			" settleError=", str(payload.get("settleError", "")))
		quit(0)


func _process(delta: float) -> bool:
	if done:
		return true
	elapsed += delta
	api.poll()
	if elapsed > 25.0:
		done = true
		print("[PROBE] TIMEOUT nickname=", nickname)
		quit(1)
		return true
	return false
