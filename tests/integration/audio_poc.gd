# audio_poc.gd
# 职责（Sprint11 S11-3）：程序化音效层 headless 单测（run_audio_poc.sh A1，无服务端）。
#   断言：18 cue 名称/格式（16-bit mono ≥16kHz）/时长/数据长度；PCM 解码 RMS>0.003 且峰值<0.98（非静音不削波）；
#   环境底噪循环 LOOP_FORWARD / loop_end>0 / 首尾接缝平滑；两次实例化逐字节确定性；
#   播放池 stream 赋值、静音不播放且环境 stream_paused=true、解除恢复、toggle_mute 返回值、未知 cue 不崩。
#   打印 [AUDIO_POC] SYNTH_MS <n> 与 [AUDIO_POC] SUMMARY pass=N fail=M；有 FAIL 退出码 1。
# 用法：godot --headless --path . -s res://tests/integration/audio_poc.gd
extends SceneTree

const GameAudio = preload("res://game/client/game_audio.gd")
const EXPECT: Array[String] = [
	"ui_start", "torch", "recover", "drop", "speak", "extract_open", "extract_warn",
	"extract_close", "threat", "downed", "revive", "settle_ok", "settle_fail",
	"swing", "shot", "boom", "heal", "buy",
]

var pass_n: int = 0
var fail_n: int = 0
var audio = null
var audio2 = null
var synth_ms: int = -1
var _done: bool = false


func _check(desc: String, ok: bool, detail: String = "") -> void:
	if ok:
		pass_n += 1
	else:
		fail_n += 1
	print("[AUDIO_POC] ", ("PASS " if ok else "FAIL "), desc, (" detail=" + detail) if detail != "" else "")


func _initialize() -> void:
	# 合成耗时：对同一脚本实例直接测一次 _synth_all（与 _ready 内合成同一路径；add_child 的 _ready 可能延后到首帧）
	var timer_inst = GameAudio.new()
	var t0: int = Time.get_ticks_msec()
	timer_inst._synth_all()
	synth_ms = Time.get_ticks_msec() - t0
	timer_inst.free()
	print("[AUDIO_POC] SYNTH_MS ", synth_ms)
	audio = GameAudio.new()
	root.add_child(audio)
	audio2 = GameAudio.new()
	root.add_child(audio2)


func _process(_delta: float) -> bool:
	if _done:
		return true
	_done = true
	_run_checks()
	print("[AUDIO_POC] SUMMARY pass=", pass_n, " fail=", fail_n)
	quit(1 if fail_n > 0 else 0)
	return true


func _run_checks() -> void:
	# ---- CUES 数量与名称 ----
	var cues: Array = GameAudio.CUES
	_check("cues_count_18", cues.size() == 18, "count=%d" % cues.size())
	var names_ok: bool = cues.size() == EXPECT.size()
	for i in EXPECT.size():
		if i >= cues.size() or str(cues[i]) != EXPECT[i]:
			names_ok = false
	_check("cues_names_match", names_ok)

	# ---- 每个 cue：格式 / 时长 / 数据长度 / 幅度 ----
	for cue in EXPECT:
		var st: AudioStreamWAV = audio.get_stream(cue)
		_check("stream_%s" % cue, st != null)
		if st == null:
			continue
		var fmt_ok: bool = st.format == AudioStreamWAV.FORMAT_16_BITS and st.stereo == false and st.mix_rate >= 16000
		_check("format_%s" % cue, fmt_ok, "format=%d stereo=%s rate=%d" % [st.format, str(st.stereo), st.mix_rate])
		var length: float = st.get_length()
		_check("length_%s" % cue, length >= 0.05 and length <= 2.0, "len=%.3f" % length)
		var data_ok: bool = absf(float(st.data.size()) - length * float(st.mix_rate) * 2.0) <= 8.0
		_check("datasize_%s" % cue, data_ok, "bytes=%d len=%.4f" % [st.data.size(), length])
		var stt: Dictionary = _pcm_stats(st)
		_check("amp_%s" % cue, float(stt["rms"]) > 0.003 and float(stt["peak"]) < 0.98,
			"rms=%.4f peak=%.4f" % [float(stt["rms"]), float(stt["peak"])])

	# ---- 环境底噪：循环标记 / 时长 / 幅度 / 接缝 ----
	var amb: AudioStreamWAV = audio.get_ambient_stream()
	_check("ambient_nonnull", amb != null)
	if amb != null:
		_check("ambient_format", amb.format == AudioStreamWAV.FORMAT_16_BITS and amb.stereo == false and amb.mix_rate >= 16000)
		_check("ambient_loop_mode", amb.loop_mode == AudioStreamWAV.LOOP_FORWARD, "loop_mode=%d" % amb.loop_mode)
		_check("ambient_loop_bounds", amb.loop_begin == 0 and amb.loop_end > 0 and amb.loop_end == amb.data.size() / 2,
			"begin=%d end=%d" % [amb.loop_begin, amb.loop_end])
		var alen: float = amb.get_length()
		_check("ambient_length", alen >= 3.0 and alen <= 5.0, "len=%.3f" % alen)
		var ast: Dictionary = _pcm_stats(amb)
		_check("ambient_amp", float(ast["rms"]) > 0.003 and float(ast["peak"]) < 0.98,
			"rms=%.4f peak=%.4f" % [float(ast["rms"]), float(ast["peak"])])
		var seam: Dictionary = _seam_stats(amb)
		_check("ambient_seam_smooth", float(seam["jump"]) < 0.05 and float(seam["avg_diff"]) < 0.05,
			"jump=%.4f avg_diff=%.4f" % [float(seam["jump"]), float(seam["avg_diff"])])

	# ---- 确定性：第二次实例化逐字节一致 ----
	var det_ok: bool = true
	var det_first: String = ""
	for cue in EXPECT:
		var s1: AudioStreamWAV = audio.get_stream(cue)
		var s2: AudioStreamWAV = audio2.get_stream(cue)
		if s1 == null or s2 == null or s1.data != s2.data:
			det_ok = false
			det_first = cue
			break
	_check("deterministic_cues", det_ok, det_first)
	var a1: AudioStreamWAV = audio.get_ambient_stream()
	var a2: AudioStreamWAV = audio2.get_ambient_stream()
	_check("deterministic_ambient", a1 != null and a2 != null and a1.data == a2.data)

	# ---- 播放池 / 静音 / 未知 cue ----
	var pool: Array = audio.get("_pool")
	_check("pool_size_6", pool != null and pool.size() == 6, "size=%d" % (pool.size() if pool != null else -1))
	var torch_stream: AudioStreamWAV = audio.get_stream("torch")
	audio.play("torch")
	var has_torch: bool = false
	var playing_torch: bool = false
	if pool != null:
		for p in pool:
			if (p as AudioStreamPlayer).stream == torch_stream:
				has_torch = true
				playing_torch = (p as AudioStreamPlayer).playing
	_check("play_torch_assigned", has_torch, "playing=%s" % str(playing_torch))

	audio.set_muted(true)
	_check("muted_flag_on", bool(audio.muted) == true)
	var amb_player: AudioStreamPlayer = audio.get("_ambient")
	_check("ambient_paused_when_muted", amb_player != null and amb_player.stream_paused == true)
	var before: Array = []
	if pool != null:
		for p in pool:
			before.append((p as AudioStreamPlayer).stream)
	audio.play("drop")
	var unchanged: bool = pool != null
	var has_drop_in_pool: bool = false
	var drop_stream: AudioStreamWAV = audio.get_stream("drop")
	if pool != null:
		for i in pool.size():
			var sp: AudioStreamPlayer = pool[i]
			if i >= before.size() or sp.stream != before[i]:
				unchanged = false
			if sp.stream == drop_stream:
				has_drop_in_pool = true
	_check("muted_suppresses_play", unchanged and not has_drop_in_pool)

	var toggled: bool = audio.toggle_mute()
	_check("toggle_mute_returns_false", toggled == false and bool(audio.muted) == false)
	_check("ambient_resumed_after_unmute", amb_player != null and amb_player.stream_paused == false)
	audio.play("drop")
	var has_drop_after: bool = false
	if pool != null:
		for p in pool:
			if (p as AudioStreamPlayer).stream == drop_stream:
				has_drop_after = true
	_check("play_drop_after_unmute", has_drop_after)

	# 未知 cue：不崩、get_stream 返回 null（[AUDIO] UNKNOWN 日志由 shell 断言）
	audio.play("nope")
	_check("unknown_cue_returns_null", audio.get_stream("nope") == null)
	var names: Array = audio.cue_names()
	_check("cue_names_size_18", names.size() == 18)


func _pcm_stats(st: AudioStreamWAV) -> Dictionary:
	var bytes: PackedByteArray = st.data
	var n: int = bytes.size() / 2
	var sum_sq: float = 0.0
	var peak: float = 0.0
	for i in n:
		var v: float = float(bytes.decode_s16(i * 2)) / 32768.0
		sum_sq += v * v
		peak = maxf(peak, absf(v))
	var rms: float = sqrt(sum_sq / maxf(1.0, float(n)))
	return {"n": n, "rms": rms, "peak": peak}


# 接缝平滑度：首尾样本跳变 + 首尾各 255 个相邻样本平均绝对差（交叉淡化后应与内部噪声同量级）
func _seam_stats(st: AudioStreamWAV) -> Dictionary:
	var bytes: PackedByteArray = st.data
	var n: int = bytes.size() / 2
	if n < 520:
		return {"jump": 1.0, "avg_diff": 1.0}
	var s0: float = float(bytes.decode_s16(0)) / 32768.0
	var sl: float = float(bytes.decode_s16((n - 1) * 2)) / 32768.0
	var jump: float = absf(s0 - sl)
	var sum: float = 0.0
	for i in range(1, 256):
		var a: float = float(bytes.decode_s16((i - 1) * 2)) / 32768.0
		var b: float = float(bytes.decode_s16(i * 2)) / 32768.0
		sum += absf(b - a)
	for i in range(n - 255, n):
		var a2: float = float(bytes.decode_s16((i - 1) * 2)) / 32768.0
		var b2: float = float(bytes.decode_s16(i * 2)) / 32768.0
		sum += absf(b2 - a2)
	var avg_diff: float = sum / 510.0
	return {"jump": jump, "avg_diff": avg_diff}
