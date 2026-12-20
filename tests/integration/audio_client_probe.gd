# audio_client_probe.gd
# 职责（Sprint11 S11-3）：真实 game_client.tscn（headless）+ 真服务端音效层端到端探针。
#   流程：入局（static_ready + state）→ F 手电（torch cue）→ M 静音（池不变/环境暂停）→ M 解除 →
#     等 phase=active 后 T 喊话（speak 意图 ACK ok → speak cue）→ 服务端窗口（--window-open=2 --window-close=8）
#     开窗（extract_open + extract_warn：开窗时 countdown=6 ≤30 立即警示）→ 关窗失败结算（settle_fail）→
#     客户端 --quit-after 自行 _quit(0) 结束进程（探针不主动 quit）。
#   检查项打印 [AUDIO_PROBE] CHECK <name> ok=<bool>；汇总 [AUDIO_PROBE] SEND checks=<n> fails=<m>。
# 用法：godot --headless --path . -s res://tests/integration/audio_client_probe.gd -- \
#         --host=127.0.0.1 --port=8974 --nickname=音频员 --quit-after=27
extends SceneTree

var elapsed: float = 0.0
var step: int = 0
var step_t: float = 0.0
var fails: int = 0
var checks: int = 0
var client: Node = null
var audio = null
var _mute_snapshot: Array = []
var _settled_done: bool = false


func _initialize() -> void:
	var scene: PackedScene = load("res://game/client/game_client.tscn")
	client = scene.instantiate()
	root.add_child(client)
	print("[AUDIO_PROBE] START client=", client != null)


func _check(name: String, ok: bool, detail: String = "") -> void:
	checks += 1
	if not ok:
		fails += 1
	print("[AUDIO_PROBE] CHECK ", name, " ok=", ("true" if ok else "false"), (" detail=" + detail) if detail != "" else "")


func _send_key(keycode: int) -> void:
	var ev := InputEventKey.new()
	ev.keycode = keycode
	ev.physical_keycode = keycode
	ev.pressed = true
	Input.parse_input_event(ev)


func _pool_has(stream: AudioStreamWAV) -> bool:
	if audio == null or stream == null:
		return false
	var pool: Array = audio.get("_pool")
	if pool == null:
		return false
	for p in pool:
		if (p as AudioStreamPlayer).stream == stream:
			return true
	return false


func _pool_streams() -> Array:
	var out: Array = []
	var pool: Array = audio.get("_pool")
	if pool != null:
		for p in pool:
			out.append((p as AudioStreamPlayer).stream)
	return out


func _process(delta: float) -> bool:
	elapsed += delta
	step_t += delta
	if elapsed > 42.0:
		print("[AUDIO_PROBE] FAIL WALL_TIMEOUT step=", step, " elapsed=%.1f" % elapsed)
		quit(1)
		return true
	if client == null or not is_instance_valid(client):
		print("[AUDIO_PROBE] FAIL client_freed step=", step)
		quit(1)
		return true
	match step:
		0:
			if str(client.get("session_id")) != "" and bool(client.get("static_ready")) and int(client.get("state_count")) > 0:
				audio = client.get("game_audio")
				_check("audio_node_exists", audio != null)
				if audio == null:
					quit(1)
					return true
				var cues: Array = audio.get("CUES")
				_check("cues_18", cues != null and cues.size() == 18)
				_check("stream_ready", audio.get_stream("torch") != null)
				_send_key(KEY_F)
				step = 1
				step_t = 0.0
		1:
			if step_t >= 0.35:
				_check("torch_toggled", bool(client.get("torch_on")) == true)
				_check("torch_cue_played", _pool_has(audio.get_stream("torch")))
				_send_key(KEY_M)
				step = 2
				step_t = 0.0
		2:
			if step_t >= 0.35:
				_check("mute_on", bool(audio.muted) == true)
				var amb: AudioStreamPlayer = audio.get("_ambient")
				_check("ambient_paused", amb != null and amb.stream_paused == true)
				_mute_snapshot = _pool_streams()
				audio.play("torch")  # 静音期间调用 play：应被抑制（池不变）
				_check("muted_play_suppressed", _pool_streams() == _mute_snapshot)
				_send_key(KEY_M)
				step = 3
				step_t = 0.0
		3:
			if step_t >= 0.35:
				_check("mute_off", bool(audio.muted) == false)
				var amb2: AudioStreamPlayer = audio.get("_ambient")
				_check("ambient_resumed", amb2 != null and amb2.stream_paused == false)
				step = 4
				step_t = 0.0
		4:
			# 喊话只在 active 阶段被服务端接受（prepare 会 invalidState）→ 等 active 再按 T
			if str(client.get("phase")) == "active" and step_t >= 0.15:
				_send_key(KEY_T)
				step = 5
				step_t = 0.0
		5:
			if step_t >= 0.4:
				_check("speak_cue_played", _pool_has(audio.get_stream("speak")))
				step = 6
				step_t = 0.0
		6:
			var settled: Variant = client.get("settled_payload")
			if not _settled_done and settled is Dictionary and not (settled as Dictionary).is_empty():
				_settled_done = true
				step = 7
				step_t = 0.0
		7:
			if step_t >= 0.3:
				_check("extract_open_cue", _pool_has(audio.get_stream("extract_open")))
				_check("extract_warn_cue", _pool_has(audio.get_stream("extract_warn")))
				_check("settle_fail_cue", _pool_has(audio.get_stream("settle_fail")))
				print("[AUDIO_PROBE] SEND checks=", checks, " fails=", fails)
				step = 8
				step_t = 0.0
		8:
			# 等客户端按 --quit-after 自行 _quit(0) 退出（探针不主动 quit）
			pass
	return false
