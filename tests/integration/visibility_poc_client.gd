# visibility_poc_client.gd
# 职责：headless 客户端 PoC。真实连接 ENet 服务端，逐窗口抓客户端节点树与复制字段，
#   对 band=0/1/2/0 输出 PASS/FAIL。
# 依赖：res://tests/integration/vp_entity.tscn；Godot 4.8 MultiplayerSpawner/Synchronizer。
# 纯函数：否（SceneTree 网络会话）。
# 单测：本文件即集成测试证据；运行方式见 tests/integration/run_visibility_poc.sh。
# 说明：字段值取自客户端实际节点属性或真实收到的字节包，不在客户端伪造服务端结果。
# 用法：godot --headless --path . -s res://tests/integration/visibility_poc_client.gd [-- --fallback]

extends SceneTree

const PORT: int = 8910
const ENTITY_SCENE = preload("res://tests/integration/vp_entity.tscn")

var connected: bool = false
var elapsed: float = 0.0
var retry_clock: float = 0.0
var retries: int = 0
var samples: Array = []
var last_sample: float = -1.0
var fallback: bool = false
var payload: Dictionary = {}
var packet_count: int = 0
var last_packet_time: float = -100.0
var first_packet_logged: bool = false


func _initialize() -> void:
	fallback = OS.get_cmdline_user_args().has("--fallback")
	_connect_peer()
	if fallback:
		get_multiplayer().peer_packet.connect(_on_packet)
	else:
		var spawner := MultiplayerSpawner.new()
		spawner.name = "Spawner"
		spawner.spawn_path = NodePath(".")
		spawner.spawn_function = Callable(self, "_spawn_entity")
		root.add_child(spawner)
	get_multiplayer().connected_to_server.connect(_on_connected)
	print("[CLIENT] START pid=", OS.get_process_id(), " fallback=", fallback)


func _on_packet(_peer_id: int, bytes: PackedByteArray) -> void:
	var text: String = bytes.get_string_from_utf8()
	var parsed: Variant = JSON.parse_string(text)
	if parsed is Dictionary:
		payload = parsed
		packet_count += 1
		last_packet_time = elapsed
		if not first_packet_logged:
			first_packet_logged = true
			print("[CLIENT] PACKET#1 bytes=", bytes.size(), " keys=", payload.keys())


func _connect_peer() -> void:
	var peer := ENetMultiplayerPeer.new()
	var err: int = peer.create_client("127.0.0.1", PORT)
	if err != OK:
		print("[CLIENT] FATAL create_client err=", err)
		quit(1)
		return
	get_multiplayer().multiplayer_peer = peer
	retry_clock = 0.0


func _on_connected() -> void:
	connected = true
	elapsed = 0.0
	print("[CLIENT] CONNECTED id=", get_multiplayer().get_unique_id())


func _spawn_entity(_data: Variant) -> Node:
	# 客户端用场景默认值创建节点；任何非默认值只能来自服务端真实复制。
	var e: Node2D = ENTITY_SCENE.instantiate()
	e.name = "VPEntity"
	return e


func _process(delta: float) -> bool:
	if not connected:
		retry_clock += delta
		if retry_clock >= 0.5:
			retries += 1
			if retries > 12:
				print("[CLIENT] FATAL 连接服务端超时")
				quit(1)
			else:
				print("[CLIENT] RETRY ", retries)
				_connect_peer()
		return false

	elapsed += delta
	if elapsed - last_sample >= 0.2:
		last_sample = elapsed
		_take_sample()
	if elapsed >= 14.0:
		var passed: bool = _evaluate()
		quit(0 if passed else 1)
	return false


func _take_sample() -> void:
	var source: Dictionary = {}
	var e: Node = null
	if fallback:
		if elapsed - last_packet_time > 0.6:
			payload = {}  # L0 无包 → 客户端超时清空，杜绝旧状态残留。
		if not payload.is_empty():
			# 协议字段 camelCase → 与节点断言共用的 snake_case。
			source = {
				"id": str(payload.get("id", "")),
				"stub_x": float(payload.get("stub_x", 0.0)),
				"stub_y": float(payload.get("stub_y", 0.0)),
				"silhouette_id": str(payload.get("silhouetteId", "")),
				"facing_band": int(payload.get("facingBand", 0)),
				"identity_mark": int(payload.get("identityMark", 0)),
				"band": int(payload.get("band", 0)),
				"x": float(payload.get("x", 0.0)),
				"y": float(payload.get("y", 0.0)),
				"surface": str(payload.get("surface", "")),
				"cue": str(payload.get("cue", "")),
				"health_band": int(payload.get("healthBand", 0)),
				"flashlight_on": bool(payload.get("flashlightOn", false)),
				"alert_band": int(payload.get("alertBand", 0)),
				"carrying": str(payload.get("carrying", "[]")),
			}
	else:
		e = root.get_node_or_null("Spawner/VPEntity")
		if e != null:
			source = {
				"id": str(e.get("id")), "stub_x": float(e.get("stub_x")),
				"stub_y": float(e.get("stub_y")), "silhouette_id": str(e.get("silhouette_id")),
				"facing_band": int(e.get("facing_band")), "identity_mark": int(e.get("identity_mark")),
				"band": int(e.get("band")), "x": float(e.get("x")), "y": float(e.get("y")),
				"surface": str(e.get("surface")), "cue": str(e.get("cue")),
				"health_band": int(e.get("health_band")), "flashlight_on": bool(e.get("flashlight_on")),
				"alert_band": int(e.get("alert_band")), "carrying": str(e.get("carrying")),
			}
	var present: bool = not source.is_empty()
	var sample: Dictionary = {
		"t": elapsed, "present": present, "node_count": get_node_count(), "packets": packet_count,
	}
	if present:
		sample["id"] = str(source.get("id", ""))
		sample["stub_x"] = float(source.get("stub_x", 0.0))
		sample["stub_y"] = float(source.get("stub_y", 0.0))
		sample["silhouette_id"] = str(source.get("silhouette_id", ""))
		sample["facing_band"] = int(source.get("facing_band", 0))
		sample["identity_mark"] = int(source.get("identity_mark", 0))
		sample["band"] = int(source.get("band", 0))
		sample["x"] = float(source.get("x", 0.0))
		sample["y"] = float(source.get("y", 0.0))
		sample["surface"] = str(source.get("surface", ""))
		sample["cue"] = str(source.get("cue", ""))
		sample["health_band"] = int(source.get("health_band", 0))
		sample["flashlight_on"] = bool(source.get("flashlight_on", false))
		sample["alert_band"] = int(source.get("alert_band", 0))
		sample["carrying"] = str(source.get("carrying", "[]"))
	samples.append(sample)
	var brief: String = "t=%.2f present=%s nodes=%d packets=%d" % [
		elapsed, str(present), int(sample["node_count"]), packet_count
	]
	if present:
		brief += " band=%d stub_x=%.0f surface=%s x=%.0f" % [
			int(sample["band"]), float(sample["stub_x"]), str(sample["surface"]), float(sample["x"])
		]
	print("[CLIENT] SAMPLE ", brief)


func _report(ok: bool, label: String) -> void:
	print("[CLIENT] ", "PASS" if ok else "FAIL", " ", label)


func _evaluate() -> bool:
	# 按观测到的 band 值断言，不依赖客户端与服务端启动时间的绝对对齐。
	var first_present: int = -1
	var last_present: int = -1
	for i in range(samples.size()):
		if bool(samples[i]["present"]):
			if first_present < 0:
				first_present = i
			last_present = i
	var saw_b1: int = 0
	var saw_b2: int = 0
	var bad_b1: int = 0
	var bad_b2: int = 0
	for s in samples:
		if not bool(s["present"]):
			continue
		var b: int = int(s["band"])
		if b == 1:
			saw_b1 += 1
			if str(s["id"]) != "e_0042" or abs(float(s["stub_x"]) - 300.0) > 0.01 \
				or str(s["silhouette_id"]) != "pose_stand" or int(s["facing_band"]) != 3 \
				or int(s["identity_mark"]) != 2:
				bad_b1 += 1
			if str(s["surface"]) != "" or abs(float(s["x"])) > 0.01 \
				or abs(float(s["y"])) > 0.01 or bool(s["flashlight_on"]) \
				or int(s["alert_band"]) != 0 or str(s["carrying"]) != "[]" \
				or str(s["cue"]) != "" or int(s["health_band"]) != 0:
				bad_b1 += 1
		elif b == 2:
			saw_b2 += 1
			if str(s["surface"]) != "L2_SURFACE_MARKER" or abs(float(s["x"]) - 123.0) > 0.01 \
				or abs(float(s["y"]) - 456.0) > 0.01 or int(s["health_band"]) != 2 \
				or int(s["alert_band"]) != 2 or not bool(s["flashlight_on"]) \
				or str(s["cue"]) != "drift":
				bad_b2 += 1
	print("[CLIENT] EVAL samples=", samples.size(), " first_present=", first_present,
		" last_present=", last_present, " saw_b1=", saw_b1, " saw_b2=", saw_b2,
		" bad_b1=", bad_b1, " bad_b2=", bad_b2)
	var packets_before_first: int = 0
	if first_present > 0:
		packets_before_first = int(samples[first_present - 1]["packets"])
	_report(first_present > 0 and packets_before_first == 0, "L0(band=0)：客户端节点树无实体节点、无字段包")
	_report(saw_b1 > 0 and bad_b1 == 0, "L1(band=1)：仅 stub 七字段，L2 完整字段未泄露")
	_report(saw_b2 > 0 and bad_b2 == 0, "L2(band=2)：拿到完整可观察字段")
	var packets_at_last: int = 0
	var packets_at_end: int = 0
	if last_present >= 0:
		packets_at_last = int(samples[last_present]["packets"])
	if samples.size() > 0:
		packets_at_end = int(samples[samples.size() - 1]["packets"])
	_report(last_present >= 0 and last_present < samples.size() - 1 and packets_at_end == packets_at_last,
		"band 2→0：实体节点被 despawn，无旧状态残留")
	var overall: bool = first_present > 0 and packets_before_first == 0 \
		and saw_b1 > 0 and bad_b1 == 0 \
		and saw_b2 > 0 and bad_b2 == 0 \
		and last_present >= 0 and last_present < samples.size() - 1 \
		and packets_at_end == packets_at_last
	print("[CLIENT] RESULT ", "PASS" if overall else "FAIL")
	return overall
