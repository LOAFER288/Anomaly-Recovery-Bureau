# game_audio.gd
# 职责：Sprint11 程序化占位音效层（零外部音频资产，ADR-020）——
#   运行时用 GDScript 合成 16-bit mono PCM（固定 16000Hz，自实现确定性噪声 LCG，不用全局 randf）
#   写入 AudioStreamWAV；在真实客户端事件上播放短促柔和的提示音。
#   D7 严格零 jump scare：全部柔化波形（正弦/三角）+ 指数衰减 + 一阶低通，单条 cue ≤ -8dB，环境底噪 -24dB。
#   组成：18 个 cue（CUES 表：S11 13 个 + S12 战斗 5 个 swing/shot/boom/heal/buy）+ 1 条 4s 无缝循环环境底噪（棕/粉噪两级低通 + 55Hz 极轻嗡声，首尾 0.25s 交叉淡化）。
#   接口：play(cue) / set_muted(v) / toggle_mute() / get_stream(cue) / get_ambient_stream() / cue_names() / CUES
#   日志约定（测试 grep 依赖，保持稳定）：
#     [AUDIO] READY cues=<N> muted=<bool> ambient=true rate=<rate>
#     [AUDIO] CUE name=<cue> muted=<bool>[ suppressed=1]
#     [AUDIO] MUTE muted=<bool>
#     [AUDIO] UNKNOWN name=<cue>
# 依赖：无（仅 Godot 内置 AudioStreamWAV / AudioStreamPlayer）；不引用 server/、不改协议、不联网。
# 确定性：同一 cue 两次实例化的 PCM 字节完全一致（纯函数式合成 + 固定种子，不读时钟/全局随机）。
# 单测：tests/integration/audio_poc.gd（run_audio_poc.sh A1）。
extends Node

const RATE: int = 16000
const POOL_SIZE: int = 6
const AMBIENT_DB: float = -24.0
const AMBIENT_LOOP_S: float = 4.0
const AMBIENT_SEAM_FADE_S: float = 0.25
const PEAK_CLAMP: float = 0.90   # 软限幅：保证编码前不削波（严格 < 0.98）

const CUES: Array[String] = [
	"ui_start", "torch", "recover", "drop", "speak", "extract_open", "extract_warn",
	"extract_close", "threat", "downed", "revive", "settle_ok", "settle_fail",
	"swing", "shot", "boom", "heal", "buy",
]

# 每个 cue 的播放音量（全部 ≤ -8dB；占位层克制、不刺耳）
const VOLUME_DB: Dictionary = {
	"ui_start": -12.0, "torch": -14.0, "recover": -11.0, "drop": -13.0, "speak": -12.0,
	"extract_open": -10.0, "extract_warn": -9.0, "extract_close": -11.0, "threat": -9.0,
	"downed": -10.0, "revive": -11.0, "settle_ok": -10.0, "settle_fail": -10.0,
	# S12（ADR-022）战斗/交互占位音（仍全部 ≤ -8dB、柔化低通、零 jump scare）
	"swing": -14.0, "shot": -11.0, "boom": -9.0, "heal": -13.0, "buy": -13.0,
}

var muted: bool = false
var _streams: Dictionary = {}
var _ambient_stream: AudioStreamWAV = null
var _pool: Array[AudioStreamPlayer] = []
var _pool_next: int = 0
var _ambient: AudioStreamPlayer = null
var _ambient_started: bool = false
var _noise_state: int = 1


func _ready() -> void:
	_synth_all()
	for i in POOL_SIZE:
		var p := AudioStreamPlayer.new()
		p.name = "CuePlayer%d" % i
		add_child(p)
		_pool.append(p)
	_ambient = AudioStreamPlayer.new()
	_ambient.name = "AmbientPlayer"
	_ambient.stream = _ambient_stream
	_ambient.volume_db = AMBIENT_DB
	add_child(_ambient)
	_ambient_started = false
	_start_ambient()
	print("[AUDIO] READY cues=", CUES.size(), " muted=", muted, " ambient=true rate=", RATE)


# =========================================================================
# 对外接口
# =========================================================================

func play(cue: String) -> void:
	if not _streams.has(cue):
		push_warning("[AUDIO] UNKNOWN name=%s" % cue)
		print("[AUDIO] UNKNOWN name=", cue)
		return
	if muted:
		print("[AUDIO] CUE name=", cue, " muted=true suppressed=1")
		return
	print("[AUDIO] CUE name=", cue, " muted=false")
	if _pool.is_empty():
		return
	var p: AudioStreamPlayer = _pool[_pool_next]
	_pool_next = (_pool_next + 1) % _pool.size()
	p.stream = _streams[cue]
	p.volume_db = float(VOLUME_DB.get(cue, -12.0))
	p.play()


func set_muted(v: bool) -> void:
	muted = v
	if _ambient != null:
		if not muted:
			_start_ambient()
		_ambient.stream_paused = muted
	print("[AUDIO] MUTE muted=", muted)


func toggle_mute() -> bool:
	set_muted(not muted)
	return muted


func get_stream(cue: String) -> AudioStreamWAV:
	return _streams.get(cue, null) as AudioStreamWAV


func get_ambient_stream() -> AudioStreamWAV:
	return _ambient_stream


func cue_names() -> Array:
	return CUES.duplicate()


func _start_ambient() -> void:
	if _ambient == null or _ambient_started:
		return
	_ambient.play()
	# 静音初值（--mute=1 时 _ready 之前已设 muted）也要反映到 stream_paused
	_ambient.stream_paused = muted
	_ambient_started = true


# =========================================================================
# 合成（纯函数式：固定种子、逐采样可复现）
# =========================================================================

func _synth_all() -> void:
	for cue in CUES:
		_streams[cue] = _build_cue(cue)
	_ambient_stream = _build_ambient()


func _build_cue(cue: String) -> AudioStreamWAV:
	# 每个 cue 固定噪声起点（确定性：同一 cue 两次实例化逐采样一致）
	_noise_state = 12345
	var buf: PackedFloat32Array = PackedFloat32Array()
	match cue:
		"ui_start":
			# 菜单→对局：柔和上行双音（E4→A4），低通 2200Hz，约 0.32s
			buf = _new_buf(0.32)
			_tone(buf, 0.00, 0.18, 329.63, -1.0, 0.30, 0.10, 0)
			_tone(buf, 0.01, 0.18, 329.63, -1.0, 0.10, 0.10, 1)
			_tone(buf, 0.13, 0.19, 440.00, -1.0, 0.30, 0.11, 0)
			_tone(buf, 0.14, 0.18, 440.00, -1.0, 0.10, 0.11, 1)
			_lowpass(buf, 2200.0)
		"torch":
			# 手电开关“咔哒”：极短低通噪声 + 220Hz 闷点，约 0.08s
			buf = _new_buf(0.08)
			_noise_burst(buf, 0.0, 0.025, 0.20, 0.010, 0.002)
			_tone(buf, 0.0, 0.06, 220.0, 180.0, 0.26, 0.018, 0, 0.002)
			_lowpass(buf, 2600.0)
		"recover":
			# 回收成功：温暖上行小铃音（G4→C5），约 0.34s
			buf = _new_buf(0.34)
			_tone(buf, 0.00, 0.20, 392.00, -1.0, 0.26, 0.11, 1)
			_tone(buf, 0.00, 0.20, 392.00, -1.0, 0.16, 0.11, 0)
			_tone(buf, 0.12, 0.22, 523.25, -1.0, 0.28, 0.13, 1)
			_tone(buf, 0.12, 0.22, 523.25, -1.0, 0.16, 0.13, 0)
			_lowpass(buf, 2400.0)
		"drop":
			# 放下物品：低频闷响（140→80Hz 下滑 + 低通噪声），约 0.16s
			buf = _new_buf(0.16)
			_tone(buf, 0.0, 0.15, 140.0, 80.0, 0.34, 0.05, 0, 0.004)
			_noise_burst(buf, 0.0, 0.06, 0.12, 0.02, 0.003)
			_lowpass(buf, 600.0)
		"speak":
			# 喊话：短对讲机双音（A4→D5 两短脉冲），约 0.20s
			buf = _new_buf(0.20)
			_tone(buf, 0.00, 0.075, 440.00, -1.0, 0.24, 0.050, 1, 0.004)
			_tone(buf, 0.00, 0.075, 440.00, -1.0, 0.10, 0.050, 0, 0.004)
			_tone(buf, 0.10, 0.085, 587.33, -1.0, 0.24, 0.055, 1, 0.004)
			_tone(buf, 0.10, 0.085, 587.33, -1.0, 0.10, 0.055, 0, 0.004)
			_lowpass(buf, 2200.0)
		"extract_open":
			# 撤离窗开启：三音上行（G4→C5→E5），约 0.75s
			buf = _new_buf(0.75)
			_tone(buf, 0.00, 0.30, 392.00, -1.0, 0.24, 0.18, 0, 0.012)
			_tone(buf, 0.00, 0.30, 392.00, -1.0, 0.10, 0.18, 1, 0.012)
			_tone(buf, 0.16, 0.30, 523.25, -1.0, 0.24, 0.18, 0, 0.012)
			_tone(buf, 0.16, 0.30, 523.25, -1.0, 0.10, 0.18, 1, 0.012)
			_tone(buf, 0.32, 0.42, 659.25, -1.0, 0.26, 0.22, 0, 0.014)
			_tone(buf, 0.32, 0.42, 659.25, -1.0, 0.10, 0.22, 1, 0.014)
			_lowpass(buf, 2600.0)
		"extract_warn":
			# 撤离倒计时 ≤30s：中频双脉冲（440Hz ×2），约 0.30s
			buf = _new_buf(0.30)
			_tone(buf, 0.00, 0.10, 440.0, -1.0, 0.26, 0.050, 1, 0.004)
			_tone(buf, 0.00, 0.10, 440.0, -1.0, 0.12, 0.050, 0, 0.004)
			_tone(buf, 0.14, 0.12, 440.0, -1.0, 0.26, 0.055, 1, 0.004)
			_tone(buf, 0.14, 0.12, 440.0, -1.0, 0.12, 0.055, 0, 0.004)
			_lowpass(buf, 1800.0)
		"extract_close":
			# 撤离窗关闭：短低音下行（220→110Hz），约 0.42s
			buf = _new_buf(0.42)
			_tone(buf, 0.00, 0.38, 220.0, 110.0, 0.30, 0.16, 0, 0.010)
			_tone(buf, 0.00, 0.30, 220.0, 110.0, 0.12, 0.13, 1, 0.010)
			_lowpass(buf, 900.0)
		"threat":
			# 受击/听伥确认：低频闷击（70+105Hz 拍频 + 低通隆隆噪声），约 0.38s，无高频尖叫
			buf = _new_buf(0.38)
			_tone(buf, 0.0, 0.36, 70.0, -1.0, 0.30, 0.13, 0, 0.005)
			_tone(buf, 0.0, 0.30, 105.0, -1.0, 0.18, 0.10, 0, 0.005)
			_noise_burst(buf, 0.0, 0.18, 0.12, 0.06, 0.004)
			_lowpass(buf, 500.0)
		"downed":
			# 自身倒地：低沉下坠（200→80Hz + 低频隆隆），约 0.55s
			buf = _new_buf(0.55)
			_tone(buf, 0.00, 0.52, 200.0, 80.0, 0.30, 0.24, 0, 0.008)
			_tone(buf, 0.00, 0.40, 100.0, 60.0, 0.14, 0.18, 1, 0.008)
			_noise_burst(buf, 0.02, 0.30, 0.08, 0.12, 0.010)
			_lowpass(buf, 600.0)
		"revive":
			# 自身从倒地恢复：上行动机（G3→D4→G4），约 0.42s
			buf = _new_buf(0.42)
			_tone(buf, 0.00, 0.20, 196.00, -1.0, 0.26, 0.10, 0, 0.008)
			_tone(buf, 0.10, 0.20, 293.66, -1.0, 0.24, 0.10, 1, 0.008)
			_tone(buf, 0.20, 0.22, 392.00, -1.0, 0.26, 0.12, 0, 0.008)
			_lowpass(buf, 1800.0)
		"settle_ok":
			# 结算成功：C 大调三和弦（C4/E4/G4 略错开），约 0.82s
			buf = _new_buf(0.82)
			_tone(buf, 0.00, 0.78, 261.63, -1.0, 0.20, 0.34, 0, 0.020)
			_tone(buf, 0.00, 0.78, 261.63, -1.0, 0.07, 0.34, 1, 0.020)
			_tone(buf, 0.06, 0.74, 329.63, -1.0, 0.20, 0.33, 0, 0.020)
			_tone(buf, 0.06, 0.74, 329.63, -1.0, 0.07, 0.33, 1, 0.020)
			_tone(buf, 0.12, 0.68, 392.00, -1.0, 0.22, 0.31, 0, 0.020)
			_tone(buf, 0.12, 0.68, 392.00, -1.0, 0.07, 0.31, 1, 0.020)
			_lowpass(buf, 2000.0)
		"settle_fail":
			# 结算失败/未完成：下行小调（E4→C4→A3），约 0.82s
			buf = _new_buf(0.82)
			_tone(buf, 0.00, 0.34, 329.63, -1.0, 0.24, 0.20, 0, 0.012)
			_tone(buf, 0.00, 0.34, 329.63, -1.0, 0.08, 0.20, 1, 0.012)
			_tone(buf, 0.18, 0.34, 261.63, -1.0, 0.24, 0.20, 0, 0.012)
			_tone(buf, 0.18, 0.34, 261.63, -1.0, 0.08, 0.20, 1, 0.012)
			_tone(buf, 0.36, 0.44, 220.00, -1.0, 0.26, 0.24, 0, 0.014)
			_tone(buf, 0.36, 0.44, 220.00, -1.0, 0.09, 0.24, 1, 0.014)
			_lowpass(buf, 1600.0)
		"swing":
			# S12：近战挥击——短促低通风声（带通噪声 + 180→120Hz 下沉），约 0.14s
			buf = _new_buf(0.14)
			_noise_burst(buf, 0.0, 0.12, 0.22, 0.035, 0.012)
			_tone(buf, 0.0, 0.10, 180.0, 120.0, 0.18, 0.03, 0, 0.010)
			_lowpass(buf, 1100.0)
		"shot":
			# S12：钉枪/霰弹——低通噪声爆点 + 150→70Hz 闷响（无尖锐高频），约 0.18s
			buf = _new_buf(0.18)
			_noise_burst(buf, 0.0, 0.14, 0.34, 0.030, 0.002)
			_tone(buf, 0.0, 0.16, 150.0, 70.0, 0.30, 0.045, 0, 0.004)
			_lowpass(buf, 1600.0)
		"boom":
			# S12：投掷物爆炸——低频隆隆（90→45Hz + 两级低通噪声），约 0.45s，柔和但够低沉
			buf = _new_buf(0.45)
			_tone(buf, 0.0, 0.42, 90.0, 45.0, 0.36, 0.12, 0, 0.008)
			_tone(buf, 0.0, 0.30, 135.0, 60.0, 0.16, 0.09, 1, 0.008)
			_noise_burst(buf, 0.0, 0.32, 0.20, 0.07, 0.006)
			_lowpass(buf, 700.0)
		"heal":
			# S12：使用医疗用品——柔和上行双音（G4→C5），约 0.34s
			buf = _new_buf(0.34)
			_tone(buf, 0.00, 0.20, 392.00, -1.0, 0.20, 0.11, 1, 0.012)
			_tone(buf, 0.00, 0.20, 392.00, -1.0, 0.10, 0.11, 0, 0.012)
			_tone(buf, 0.12, 0.22, 523.25, -1.0, 0.22, 0.13, 1, 0.012)
			_tone(buf, 0.12, 0.22, 523.25, -1.0, 0.10, 0.13, 0, 0.012)
			_lowpass(buf, 2200.0)
		"buy":
			# S12：补给商店购买成功——轻快双音（E5→A5 短脉冲），约 0.20s
			buf = _new_buf(0.20)
			_tone(buf, 0.00, 0.09, 659.25, -1.0, 0.18, 0.045, 1, 0.004)
			_tone(buf, 0.09, 0.10, 880.00, -1.0, 0.18, 0.050, 1, 0.004)
			_lowpass(buf, 2600.0)
		_:
			buf = _new_buf(0.08)
			_tone(buf, 0.0, 0.07, 220.0, -1.0, 0.2, 0.03, 0)
	return _to_wav(buf, false)


func _build_ambient() -> AudioStreamWAV:
	# 4s 环境底噪：棕/粉噪两级低通（420Hz）+ 55Hz/110Hz 极轻嗡声（4s 整数周期，循环天然衔接）
	# 首尾 0.25s 交叉淡化：out[i] = raw[i]*i/fade + raw[n+i]*(1-i/fade)，接缝处连续、无爆音
	_noise_state = 54321
	var n: int = int(round(AMBIENT_LOOP_S * float(RATE)))
	var fade: int = int(round(AMBIENT_SEAM_FADE_S * float(RATE)))
	var raw: PackedFloat32Array = PackedFloat32Array()
	raw.resize(n + fade)
	var a: float = 1.0 - exp(-TAU * 420.0 / float(RATE))
	var lp1: float = 0.0
	var lp2: float = 0.0
	for i in n + fade:
		var x: float = _noise()
		lp1 += a * (x - lp1)
		lp2 += a * (lp1 - lp2)
		var t: float = float(i) / float(RATE)
		var hum: float = sin(TAU * 55.0 * t) * 0.020 + sin(TAU * 110.0 * t) * 0.008
		raw[i] = lp2 * 0.8 + hum
	var buf: PackedFloat32Array = PackedFloat32Array()
	buf.resize(n)
	for i in n:
		buf[i] = raw[i]
	for i in fade:
		var k: float = float(i) / float(fade)
		buf[i] = raw[i] * k + raw[n + i] * (1.0 - k)
	return _to_wav(buf, true)


# 一阶低通（软化高频，确保 D7 无尖锐爆音）
func _lowpass(buf: PackedFloat32Array, cutoff_hz: float) -> void:
	var a: float = 1.0 - exp(-TAU * maxf(cutoff_hz, 20.0) / float(RATE))
	var y: float = 0.0
	for i in buf.size():
		y += a * (buf[i] - y)
		buf[i] = y


# 叠加一个带指数衰减包络的音：f0→f1 可滑音；wave 0=正弦 1=三角 2=柔化方波；
# attack_s 线性起音 + 尾部 10ms 线性收口（避免截断/起音爆音）
func _tone(buf: PackedFloat32Array, start_s: float, dur_s: float, f0: float, f1: float, amp: float, tau_s: float, wave: int = 0, attack_s: float = 0.008) -> void:
	var i0: int = int(round(start_s * float(RATE)))
	var n: int = int(round(dur_s * float(RATE)))
	var phase: float = 0.0
	for i in n:
		var idx: int = i0 + i
		if idx < 0 or idx >= buf.size():
			continue
		var t: float = float(i) / float(RATE)
		var k: float = clampf(t / maxf(dur_s, 0.0001), 0.0, 1.0)
		var f: float = lerpf(f0, f1, k) if f1 > 0.0 else f0
		phase += TAU * f / float(RATE)
		var s: float = 0.0
		if wave == 1:
			s = 2.0 / PI * asin(clampf(sin(phase), -1.0, 1.0))
		elif wave == 2:
			s = tanh(2.2 * sin(phase)) / tanh(2.2)
		else:
			s = sin(phase)
		var env: float = minf(1.0, t / maxf(attack_s, 0.0005)) * exp(-t / maxf(tau_s, 0.001))
		var tail: float = clampf((dur_s - t) / 0.01, 0.0, 1.0)
		buf[idx] += s * amp * env * tail


# 叠加一段确定性噪声（低通由调用方统一做；同样指数衰减包络）
func _noise_burst(buf: PackedFloat32Array, start_s: float, dur_s: float, amp: float, tau_s: float, attack_s: float = 0.005) -> void:
	var i0: int = int(round(start_s * float(RATE)))
	var n: int = int(round(dur_s * float(RATE)))
	for i in n:
		var idx: int = i0 + i
		if idx < 0 or idx >= buf.size():
			continue
		var t: float = float(i) / float(RATE)
		var env: float = minf(1.0, t / maxf(attack_s, 0.0005)) * exp(-t / maxf(tau_s, 0.001))
		var tail: float = clampf((dur_s - t) / 0.01, 0.0, 1.0)
		buf[idx] += _noise() * amp * env * tail


# 确定性白噪（自实现 LCG；不使用全局 randf/randi——保证两次实例化逐采样一致）
func _noise() -> float:
	_noise_state = (_noise_state * 1103515245 + 12345) & 0x7fffffff
	return float(_noise_state) / float(0x7fffffff) * 2.0 - 1.0


func _new_buf(seconds: float) -> PackedFloat32Array:
	var b: PackedFloat32Array = PackedFloat32Array()
	b.resize(int(round(seconds * float(RATE))))
	return b


func _to_wav(buf: PackedFloat32Array, loop: bool) -> AudioStreamWAV:
	var st := AudioStreamWAV.new()
	st.format = AudioStreamWAV.FORMAT_16_BITS
	st.mix_rate = RATE
	st.stereo = false
	var n: int = buf.size()
	var bytes: PackedByteArray = PackedByteArray()
	bytes.resize(n * 2)
	for i in n:
		var s: float = clampf(buf[i], -PEAK_CLAMP, PEAK_CLAMP)
		bytes.encode_s16(i * 2, int(round(s * 32767.0)))
	st.data = bytes
	if loop:
		st.loop_mode = AudioStreamWAV.LOOP_FORWARD
		st.loop_begin = 0
		st.loop_end = n
	else:
		st.loop_mode = AudioStreamWAV.LOOP_DISABLED
	return st
