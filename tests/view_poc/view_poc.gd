extends Node2D
## view_poc.gd —— S2 视觉模块独立验证场景（T6-S2-VIEW）
##
## 目的：不依赖服务端/模拟层，用「伪造的 view_model + lights」在 960x540 多房间灰盒小地图上，
##   对 game/client/view/lighting_layer.{tscn,gd} 与 graybox_draw.gd 做真实窗口渲染断言（采样 mask 与合成帧像素）。
## 结构：本节点(Node2D) ├─ MainCamera(Camera2D，模拟客户端主相机) ├─ Graybox(ArbGrayboxDraw, layer 0)
##                        └─ LightingLayer(CanvasLayer layer=10, MaskViewport + BackBufferCopy + Composite)
## 约定：世界坐标 +X 右 / +Y 下；facingBand b → dir=(cos(b*PI/4), sin(b*PI/4))；light.angle 为弧度。
## 用法：bash tests/view_poc/run_view_poc.sh [diag|check|shots]（见 README.md）
## 退出码：0 = 全部断言 PASS；1 = 有 FAIL / 回读失败；headless 下打印 UNVERIFIED_HEADLESS 并退出 0（不冒充通过）。

const LightingLayerScene: PackedScene = preload("res://game/client/view/lighting_layer.tscn")
const GrayboxDrawScript: Script = preload("res://game/client/view/graybox_draw.gd")

const WIN := Vector2i(960, 540)
const WORLD_CENTER := Vector2(480.0, 270.0)
const WORLD_VIEW := Vector2(960.0, 540.0)
const SHEET_CENTER := Vector2(224.0, 396.0)
const SHEET_VIEW := Vector2(500.0, 280.0)
const ALIGN_CENTER := Vector2(150.0, 120.0)
const ALIGN_VIEW := Vector2(480.0, 270.0)

# wave_at(t)：TIME_FULL → 0（荧光灯视觉能量=base，无闪烁压降）；TIME_DIM → 1（最大压降 0.35*base）
const TIME_FULL := 1.0714286
const TIME_DIM := 0.3571429

const CUT_L1 := 0.05
const CUT_L2 := 0.24
const SIG_THRESH := 0.255   # L1 下：地板灰 ≈0.19–0.21，剪影/徽记灰 = 0.30（l1_ceiling）

const WALL_T := 12.0

# ---- 探针（世界坐标；数值见 tests/view_poc/README.md 的探针表）----
const P_CORE := Vector2(205.0, 140.0)        # 荧光灯 L2 芯 + 手电锥内 → L2（异常物品 metal 中心）
const P_L1_ITEM := Vector2(60.0, 215.0)      # 荧光灯 L1 环（手电锥外）→ L1（band=1 无 surface 物品）
const P_P3 := Vector2(330.0, 195.0)          # 队友 L1（gesture_danger）
const P_P3_HEAD := Vector2(330.0, 171.0)     # 队友 L1 头部（采样中性灰）
const P_P3_FLOOR := Vector2(310.0, 171.0)    # P3 旁 L1 地板（对比度基线）
const P_P2_HEAD := Vector2(205.0, 61.0)      # 队友 L2 头部（保留颜色）
const P_P4 := Vector2(315.0, 55.0)           # 队友 L1（pose_down）
const P_L0_FAR := Vector2(420.0, 50.0)       # 灯照不到的远处 → L0
const P_L0_SEALED := Vector2(850.0, 350.0)   # 封死暗室（x=760 隔墙右侧）→ L0
const P_SHADOW := Vector2(782.0, 372.0)      # 隔墙后、应急灯几何覆盖内 → 被遮挡
const P_MIRROR := Vector2(620.0, 130.0)      # 镜苔假光源中心
const P_MIRROR_RING := Vector2(730.0, 130.0) # 镜苔假光源 L1 环
const P_LAMP_A := Vector2(150.0, 120.0)      # archive 荧光灯芯（闪烁采样）
const P_EMERGENCY := Vector2(720.0, 360.0)   # 应急灯芯
const P_EXTRACT := Vector2(690.0, 350.0)     # 撤离区内、L2 区（红/斜纹采样）
const P_EXTRA := Vector2(850.0, 350.0)       # 动态新增光源的落点（封死暗室）

var _layer: ArbLightingLayer
var _gray: Variant
var _cam: Camera2D

var _no_diag: bool = false
var _tag: String = "default"

var _pass: int = 0
var _fail: int = 0


func _ready() -> void:
	_parse_args()
	get_window().size = WIN
	_cam = Camera2D.new()
	_cam.name = "MainCamera"
	add_child(_cam)
	_cam.make_current()
	_cam.position = WORLD_CENTER
	_gray = GrayboxDrawScript.new()
	_gray.name = "Graybox"
	add_child(_gray)
	_layer = LightingLayerScene.instantiate() as ArbLightingLayer
	_layer.name = "LightingLayer"
	add_child(_layer)
	if DisplayServer.get_name() == "headless":
		print("[VIEW-POC] UNVERIFIED_HEADLESS （headless 无 GPU 渲染回读；仅可跑 --check-only 语法门。光照/三档/手势/对齐断言需窗口渲染实测）")
		get_tree().quit(0)
		return
	_run()


func _parse_args() -> void:
	for a in OS.get_cmdline_user_args():
		if a == "--no-diag":
			_no_diag = true
		elif a.begins_with("--tag="):
			_tag = a.substr(6)


# ====================================================================== 主流程

func _run() -> void:
	print("[VIEW-POC] ENV display=%s renderer=%s method=%s adapter=%s window=%s" % [
		DisplayServer.get_name(), RenderingServer.get_current_rendering_driver_name(),
		RenderingServer.get_current_rendering_method(), RenderingServer.get_video_adapter_name(),
		str(get_viewport().get_visible_rect().size)])
	_layer.set_a11y({"brightness": 1.0, "contrast": 1.0, "flicker_amp": 1.0})
	_layer.set_time_sec(TIME_FULL)
	_layer.configure(_map_static())
	_set_camera(WORLD_CENTER, WORLD_VIEW)
	_layer.set_lights(_lights_overview())
	_gray.set_view_model(_vm_overview(false))
	await _warm(12)
	var st: Dictionary = _layer.get_view_state()
	print("[VIEW-POC] VIEW center=%s view_size=%s mask_size=%s zoom=%s occluders=%d lights=%s" % [
		str(st["center"]), str(st["view_size"]), str(st["mask_size"]), str(st["zoom"]),
		_layer.get_occluder_count(), str(_layer.get_light_ids())])

	if _no_diag:
		_save_png("shot_overview", _grab_frame())
		_save_png("mask_overview", _layer.get_mask_image())
		print("[VIEW-POC] SHOT_ONLY tag=%s" % _tag)
		get_tree().quit(0)
		return

	await _phase_overview()
	await _phase_occlusion()
	await _phase_mirror()
	await _phase_flicker_a11y()
	await _phase_lights_dynamic()
	await _phase_extraction()
	await _phase_alignment()
	await _phase_sheet()
	_finish()


# ====================================================================== Phase A：三档 / 颜色 / 剪影

func _phase_overview() -> void:
	print("[VIEW-POC] ==== Phase A: overview · 三档量化 / 颜色边界 / L1 剪影 ----")
	_set_camera(WORLD_CENTER, WORLD_VIEW)
	_layer.set_a11y({"brightness": 1.0, "contrast": 1.0, "flicker_amp": 1.0})
	_layer.set_time_sec(TIME_FULL)
	_layer.set_lights(_lights_overview())
	_gray.set_view_model(_vm_overview(false))
	await _warm(6)
	var frame: Image = _grab_frame()
	var mask: Image = _layer.get_mask_image()
	if frame == null or frame.is_empty() or mask == null or mask.is_empty():
		_check("viewport_readback", false, "mask/frame 回读为空（无法做渲染断言）")
		return
	_save_png("shot_overview", frame)
	_save_png("mask_overview", mask)

	var m_core: float = _mask_lum_at(P_CORE)
	var m_l1item: float = _mask_lum_at(P_L1_ITEM)
	var m_p4: float = _mask_lum_at(P_P4)
	var m_far: float = _mask_lum_at(P_L0_FAR)
	var m_sealed: float = _mask_lum_at(P_L0_SEALED)
	var m_lamp: float = _mask_lum_at(P_LAMP_A)
	var c_core: Color = _frame_at(frame, P_CORE)
	var c_p3h: Color = _frame_at(frame, P_P3_HEAD)
	var c_p3floor: Color = _frame_at(frame, P_P3_FLOOR)
	var c_p2h: Color = _frame_at(frame, P_P2_HEAD)
	var c_far: Color = _frame_at(frame, P_L0_FAR)
	var c_sealed: Color = _frame_at(frame, P_L0_SEALED)
	print("[VIEW-POC] PROBE core(%s) mask=%.4f band=%d frame=(%.3f,%.3f,%.3f) lum=%.4f chroma=%.4f" % [str(P_CORE), m_core, _classify(m_core), c_core.r, c_core.g, c_core.b, _lum(c_core), _chroma(c_core)])
	print("[VIEW-POC] PROBE l1_item(%s) mask=%.4f band=%d" % [str(P_L1_ITEM), m_l1item, _classify(m_l1item)])
	print("[VIEW-POC] PROBE p4(%s) mask=%.4f band=%d" % [str(P_P4), m_p4, _classify(m_p4)])
	print("[VIEW-POC] PROBE p3_head(%s) mask=%.4f frame_rgb=(%.3f,%.3f,%.3f) lum=%.4f chroma=%.4f" % [str(P_P3_HEAD), _mask_lum_at(P_P3_HEAD), c_p3h.r, c_p3h.g, c_p3h.b, _lum(c_p3h), _chroma(c_p3h)])
	print("[VIEW-POC] PROBE p3_floor(%s) mask=%.4f frame_lum=%.4f chroma=%.4f" % [str(P_P3_FLOOR), _mask_lum_at(P_P3_FLOOR), _lum(c_p3floor), _chroma(c_p3floor)])
	print("[VIEW-POC] PROBE p2_head(%s) mask=%.4f frame_rgb=(%.3f,%.3f,%.3f) chroma=%.4f" % [str(P_P2_HEAD), _mask_lum_at(P_P2_HEAD), c_p2h.r, c_p2h.g, c_p2h.b, _chroma(c_p2h)])
	print("[VIEW-POC] PROBE l0_far(%s) mask=%.4f frame_rgb=(%.3f,%.3f,%.3f) lum=%.4f" % [str(P_L0_FAR), m_far, c_far.r, c_far.g, c_far.b, _lum(c_far)])
	print("[VIEW-POC] PROBE l0_sealed(%s) mask=%.4f frame_rgb=(%.3f,%.3f,%.3f) lum=%.4f" % [str(P_L0_SEALED), m_sealed, c_sealed.r, c_sealed.g, c_sealed.b, _lum(c_sealed)])
	print("[VIEW-POC] PROBE lamp_archive(%s) mask=%.4f（TIME_FULL 应≈0.62）" % [str(P_LAMP_A), m_lamp])

	_check("quantize_l2_core", _classify(m_core) == 2, "mask=%.4f → 视觉档位 %d（期望 2:L2）" % [m_core, _classify(m_core)])
	_check("quantize_l1_item", _classify(m_l1item) == 1, "mask=%.4f → 视觉档位 %d（期望 1:L1）" % [m_l1item, _classify(m_l1item)])
	_check("quantize_l1_pose", _classify(m_p4) == 1, "mask=%.4f → 视觉档位 %d（期望 1:L1）" % [m_p4, _classify(m_p4)])
	_check("quantize_l0_far", _classify(m_far) == 0, "mask=%.4f → 视觉档位 %d（期望 0:L0）" % [m_far, _classify(m_far)])
	_check("quantize_l0_sealed", _classify(m_sealed) == 0, "mask=%.4f → 视觉档位 %d（期望 0:L0）" % [m_sealed, _classify(m_sealed)])
	# 遮罩亮度 = 光源色亮度 × energy × 径向衰减（实测：COL_LIGHT #c8e0d8 的亮度 ≈0.860，故 0.62 能量 → ≈0.533）
	var exp_lamp: float = 0.62 * _lum(Color("c8e0d8"))
	_check("lamp_energy_at_TIME_FULL", absf(m_lamp - exp_lamp) < 0.02, "mask@lamp=%.4f（期望≈%.4f=0.62×lum(#c8e0d8)，验证 TIME_FULL 相位 wave=0）" % [m_lamp, exp_lamp])
	_check("l2_keeps_anomaly_hue", _classify(m_core) == 2 and _chroma(c_core) > 0.05, "L2 异常品帧色 chroma=%.4f > 0.05（洋红/不自然青保留）" % _chroma(c_core))
	_check("l2_teammate_colored", _chroma(c_p2h) > 0.03, "L2 队友头部帧色 chroma=%.4f > 0.03（保留冷青灰）" % _chroma(c_p2h))
	_check("l1_neutral_gray", _classify(_mask_lum_at(P_P3_HEAD)) == 1 and _chroma(c_p3h) <= 0.02, "L1 队友头部 chroma=%.4f ≤ 0.02（纯中性灰，无彩色）" % _chroma(c_p3h))
	var contrast_delta: float = _lum(c_p3h) - _lum(c_p3floor)
	_check("l1_silhouette_readable", _lum(c_p3h) > 0.25 and contrast_delta >= 0.05, "L1 剪影 lum=%.4f vs 地板 lum=%.4f（Δ=%.4f ≥ 0.05）" % [_lum(c_p3h), _lum(c_p3floor), contrast_delta])
	var l0_max: float = maxf(_lum(c_far), _lum(c_sealed))
	_check("l0_near_black", l0_max < 0.08, "L0 帧亮度 max=%.4f < 0.08（近黑）" % l0_max)


# ====================================================================== Phase B：occluder 遮挡

func _phase_occlusion() -> void:
	print("[VIEW-POC] ==== Phase B: configure 的 occluder 确实遮挡（墙后 L0） ----")
	_set_camera(WORLD_CENTER, WORLD_VIEW)
	_layer.set_time_sec(TIME_FULL)
	_layer.set_lights(_lights_overview())
	_gray.set_view_model(_vm_overview(false))
	await _warm(5)
	_check("configure_builds_occluders", _layer.get_occluder_count() == _wall_segments().size(),
		"occluders=%d walls=%d" % [_layer.get_occluder_count(), _wall_segments().size()])
	var m_on: float = _mask_lum_at(P_SHADOW)
	_layer.set_shadows_enabled(false)
	await _warm(5)
	var m_off: float = _mask_lum_at(P_SHADOW)
	_layer.set_shadows_enabled(true)
	await _warm(5)
	var m_again: float = _mask_lum_at(P_SHADOW)
	print("[VIEW-POC] SHADOW probe=%s mask(on)=%.4f mask(shadows_off)=%.4f mask(on_again)=%.4f" % [str(P_SHADOW), m_on, m_off, m_again])
	_check("occluder_blocks_wall", m_on < CUT_L1, "墙后探针 mask=%.4f < %.2f（应急灯几何覆盖内但被 x=760 隔墙遮挡）" % [m_on, CUT_L1])
	_check("shadow_off_reveals", m_off > CUT_L1, "关阴影后同点 mask=%.4f > %.2f → 遮挡确实来自 occluder" % [m_off, CUT_L1])
	_check("shadow_restore", m_again < CUT_L1, "恢复阴影后 mask=%.4f（回到 L0）" % m_again)


# ====================================================================== Phase C：mirror_fake 假光源

func _phase_mirror() -> void:
	print("[VIEW-POC] ==== Phase C: mirror_fake（镜苔假光源）当真实光源挖开黑暗 ----")
	_set_camera(WORLD_CENTER, WORLD_VIEW)
	_layer.set_shadows_enabled(true)
	_layer.set_lights(_lights_overview({"mirror": false}))
	_gray.set_view_model(_vm_overview(false))
	await _warm(5)
	var m_base: float = _mask_lum_at(P_MIRROR)
	var m_ring_base: float = _mask_lum_at(P_MIRROR_RING)
	_layer.set_lights(_lights_overview({"mirror": true}))
	await _warm(5)
	var m_mirror: float = _mask_lum_at(P_MIRROR)
	var m_ring: float = _mask_lum_at(P_MIRROR_RING)
	print("[VIEW-POC] MIRROR center: baseline=%.4f with_mirror=%.4f | ring: baseline=%.4f with_mirror=%.4f" % [m_base, m_mirror, m_ring_base, m_ring])
	_check("mirror_baseline_dark", m_base < CUT_L1 and m_ring_base < CUT_L1, "无镜苔假光源时 lab 暗室 mask=%.4f/%.4f（L0）" % [m_base, m_ring_base])
	_check("mirror_carves_darkness", _classify(m_mirror) == 2 and m_mirror > m_base + 0.20, "接入 mirror_fake 后 mask=%.4f（L0→L2），与真实荧光灯同权参与三档" % m_mirror)
	_check("mirror_l1_ring", _classify(m_ring) == 1 and m_ring > m_ring_base + 0.03, "镜苔 L1 环 mask=%.4f → 档位 %d（期望 1）" % [m_ring, _classify(m_ring)])
	# 协议别名：LightState.kind 的镜苔取值为 "fake"（docs/protocol.md §3.3），应与 "mirror_fake" 完全等价
	var alias_lights: Array = _lights_overview({"mirror": false})
	alias_lights.append({"id": "mirror_alias", "x": 620.0, "y": 130.0, "angle": 0.0, "coneDeg": 0.0, "range": 180.0, "on": true, "intensity": 0.55, "kind": "fake"})
	_layer.set_lights(alias_lights)
	await _warm(5)
	var m_alias: float = _mask_lum_at(P_MIRROR)
	_check("alias_kind_fake_equiv_mirror_fake", absf(m_alias - m_mirror) < 0.01, "kind=\"fake\" mask=%.4f vs kind=\"mirror_fake\" mask=%.4f（差 %.4f）" % [m_alias, m_mirror, absf(m_alias - m_mirror)])
	# P6 决定（主理人拍板）：正式 payload 里镜苔假光源的 kind = "fluorescent"（不暴露 fake），
	# 视觉不得靠 kind 做「这是假的」标记 → 用普通 fluorescent 在任意非居中位置/自定义 range·intensity 同样能挖开黑暗，且无重影。
	var fluo_lights: Array = _lights_overview({"mirror": false})
	fluo_lights.append({"id": "fake_as_fluorescent", "x": 620.0, "y": 130.0, "angle": 0.0, "coneDeg": 0.0, "range": 180.0, "on": true, "intensity": 0.55, "kind": "fluorescent"})
	_layer.set_lights(fluo_lights)
	await _warm(5)
	var m_fluo: float = _mask_lum_at(P_MIRROR)
	var m_sym_a: float = _mask_lum_at(Vector2(600.0, 130.0))
	var m_sym_b: float = _mask_lum_at(Vector2(640.0, 130.0))
	_check("formal_fluorescent_offcenter_carves_darkness", _classify(m_fluo) == 2 and m_fluo > m_base + 0.20,
		"kind=\"fluorescent\" 放在非居中 (620,130) range180 intensity0.55：mask=%.4f（基线 %.4f → L2），不要求房间中心" % [m_fluo, m_base])
	# 重影（仅 standalone 的 mirror_fake 有）：fluorescent 左右对称；mirror_fake 沿副光偏移方向不对称
	_layer.set_lights(_lights_overview())
	await _warm(4)
	var g_a: float = _mask_lum_at(Vector2(634.0, 123.0))   # 副光中心方向
	var g_b: float = _mask_lum_at(Vector2(606.0, 137.0))   # 关于主光中心对称的另一侧
	print("[VIEW-POC] GHOST fluorescent: |%.4f-%.4f|=%.4f (对称) | mirror_fake: |%.4f-%.4f|=%.4f (偏移重影)" % [m_sym_a, m_sym_b, absf(m_sym_a - m_sym_b), g_a, g_b, absf(g_a - g_b)])
	_check("formal_fluorescent_is_symmetric_no_ghost", absf(m_sym_a - m_sym_b) < 0.015,
		"formal fluorescent 关于光心对称：%.4f vs %.4f（差 %.4f < 0.015，0.5px 像素栅格级）→ 正式 kind 不带「假」标记" % [m_sym_a, m_sym_b, absf(m_sym_a - m_sym_b)])
	_check("standalone_mirror_fake_ghost_asymmetry", absf(g_a - g_b) > 0.03,
		"mirror_fake 副光一侧 %.4f vs 对称侧 %.4f（差 %.4f > 0.03）→ 仅测试/演示用的观感偏移重影" % [g_a, g_b, absf(g_a - g_b)])
	_layer.set_lights(_lights_overview())
	await _warm(4)


# ====================================================================== Phase D：闪烁 / 可访问性

func _phase_flicker_a11y() -> void:
	print("[VIEW-POC] ==== Phase D: flicker_amp / brightness / contrast（本地、不改档位语义） ----")
	_set_camera(WORLD_CENTER, WORLD_VIEW)
	_layer.set_shadows_enabled(true)
	_gray.set_view_model(_vm_overview(false))
	_layer.set_lights(_lights_overview())
	# ---- flicker_amp=0：不同 time 稳定 ----
	_layer.set_a11y({"brightness": 1.0, "contrast": 1.0, "flicker_amp": 0.0})
	_layer.set_time_sec(TIME_FULL)
	await _warm(5)
	var f_a0_t0: float = _mask_lum_at(P_LAMP_A)
	_layer.set_time_sec(TIME_DIM)
	await _warm(5)
	var f_a0_t1: float = _mask_lum_at(P_LAMP_A)
	_check("flicker_amp0_stable", absf(f_a0_t0 - f_a0_t1) < 0.004 and f_a0_t0 > 0.5,
		"amp=0：TIME_FULL=%.4f TIME_DIM=%.4f Δ=%.4f < 0.004（视觉能量恒定）" % [f_a0_t0, f_a0_t1, absf(f_a0_t0 - f_a0_t1)])
	# ---- flicker_amp=1：相位调制可见 ----
	_layer.set_a11y({"flicker_amp": 1.0})
	_layer.set_time_sec(TIME_FULL)
	await _warm(5)
	var f_a1_t0: float = _mask_lum_at(P_LAMP_A)
	var cls_full: Array = [_classify(_mask_lum_at(P_CORE)), _classify(_mask_lum_at(P_L1_ITEM)), _classify(_mask_lum_at(P_L0_FAR))]
	_layer.set_time_sec(TIME_DIM)
	await _warm(5)
	var f_a1_t1: float = _mask_lum_at(P_LAMP_A)
	var cls_dim: Array = [_classify(_mask_lum_at(P_CORE)), _classify(_mask_lum_at(P_L1_ITEM)), _classify(_mask_lum_at(P_L0_FAR))]
	_save_png("shot_overview_flicker_dim", _grab_frame())
	_check("flicker_amp1_varies", (f_a1_t0 - f_a1_t1) > 0.03,
		"amp=1：TIME_FULL=%.4f TIME_DIM=%.4f Δ=%.4f > 0.03（仅视觉能量随相位变化）" % [f_a1_t0, f_a1_t1, f_a1_t0 - f_a1_t1])
	_check("flicker_not_change_bands", str(cls_full) == str(cls_dim) and str(cls_full) == str([2, 1, 0]),
		"TIME_FULL 档位=%s / TIME_DIM 档位=%s（闪烁相位不改视觉档位；视觉保守于服务端）" % [str(cls_full), str(cls_dim)])
	# ---- brightness / contrast ----
	_layer.set_time_sec(TIME_FULL)
	_layer.set_a11y({"brightness": 1.0, "contrast": 1.0, "flicker_amp": 1.0})
	await _warm(5)
	var frame0: Image = _grab_frame()
	var core_lum_0: float = _lum(_frame_at(frame0, P_CORE))
	var l1_lum_0: float = _lum(_frame_at(frame0, P_P3_HEAD))
	_layer.set_a11y({"brightness": 1.4})
	await _warm(5)
	var frame_b: Image = _grab_frame()
	var core_lum_b: float = _lum(_frame_at(frame_b, P_CORE))
	_check("a11y_brightness_rises", core_lum_b > core_lum_0 * 1.15,
		"brightness 1.0→1.4：L2 帧亮度 %.4f→%.4f（×%.2f）" % [core_lum_0, core_lum_b, core_lum_b / maxf(core_lum_0, 0.0001)])
	_layer.set_a11y({"brightness": 1.0, "contrast": 1.4})
	await _warm(5)
	var frame_c: Image = _grab_frame()
	var l1_lum_c: float = _lum(_frame_at(frame_c, P_P3_HEAD))
	_check("a11y_contrast_shifts_l1", absf(l1_lum_c - l1_lum_0) > 0.012,
		"contrast 1.0→1.4：L1 中性灰 %.4f→%.4f（Δ=%.4f）" % [l1_lum_0, l1_lum_c, absf(l1_lum_c - l1_lum_0)])
	# 同时开 brightness 1.4 + contrast 1.4 + flicker_amp 0：档位语义（服务端 band 无关的视觉档位）不变；L0 仍近黑
	_layer.set_a11y({"brightness": 1.4, "contrast": 1.4, "flicker_amp": 0.0})
	await _warm(5)
	var frame_ab: Image = _grab_frame()
	_save_png("shot_a11y_bright", frame_ab)
	var cls_a11y: Array = [_classify(_mask_lum_at(P_CORE)), _classify(_mask_lum_at(P_L1_ITEM)), _classify(_mask_lum_at(P_L0_FAR))]
	var l0_after: float = _lum(_frame_at(frame_ab, P_L0_FAR))
	_check("a11y_not_change_bands", str(cls_a11y) == str([2, 1, 0]) and l0_after < 0.10,
		"brightness1.4+contrast1.4+amp0：遮罩档位=%s（同默认）; L0 帧亮度=%.4f < 0.10（提亮不破 L0 语义）" % [str(cls_a11y), l0_after])
	_layer.set_a11y({"brightness": 1.0, "contrast": 1.0, "flicker_amp": 1.0})
	await _warm(4)


# ====================================================================== Phase G：set_lights 增/删/开关即时生效

func _phase_lights_dynamic() -> void:
	print("[VIEW-POC] ==== Phase G: set_lights 新增 / 移除 / 开关即时生效 ----")
	_set_camera(WORLD_CENTER, WORLD_VIEW)
	_layer.set_time_sec(TIME_FULL)
	_layer.set_a11y({"brightness": 1.0, "contrast": 1.0, "flicker_amp": 1.0})
	_gray.set_view_model(_vm_overview(false))
	_layer.set_lights(_lights_overview())
	await _warm(5)
	var ids0: Array = _layer.get_light_ids().duplicate()
	ids0.sort()
	var m_e_on: float = _mask_lum_at(P_EMERGENCY)
	# 1) on=false
	_layer.set_lights(_lights_overview({"emergency_on": false}))
	await _warm(5)
	var m_e_off: float = _mask_lum_at(P_EMERGENCY)
	# 2) 移除该光源（不在列表里）
	_layer.set_lights(_lights_overview({"emergency": false}))
	await _warm(5)
	var m_e_removed: float = _mask_lum_at(P_EMERGENCY)
	var ids_removed: Array = _layer.get_light_ids().duplicate()
	ids_removed.sort()
	# 3) 复现
	_layer.set_lights(_lights_overview())
	await _warm(5)
	var m_e_back: float = _mask_lum_at(P_EMERGENCY)
	# 4) 新增光源到封死暗室
	_layer.set_lights(_lights_overview({"extra": true}))
	await _warm(5)
	var m_add: float = _mask_lum_at(P_EXTRA)
	var ids_add: Array = _layer.get_light_ids().duplicate()
	ids_add.sort()
	# 5) 再移除新增
	_layer.set_lights(_lights_overview())
	await _warm(5)
	var m_add_gone: float = _mask_lum_at(P_EXTRA)
	var ids_back: Array = _layer.get_light_ids().duplicate()
	ids_back.sort()
	print("[VIEW-POC] LIGHTS ids0=%s removed=%s added=%s back=%s" % [str(ids0), str(ids_removed), str(ids_add), str(ids_back)])
	print("[VIEW-POC] LIGHTS mask@emergency on=%.4f off=%.4f removed=%.4f back=%.4f | mask@extra before=%.4f added=%.4f removed_again=%.4f" % [
		m_e_on, m_e_off, m_e_removed, m_e_back, _mask_lum_at(P_L0_SEALED), m_add, m_add_gone])
	_check("light_toggle_off", _classify(m_e_on) == 2 and m_e_off < CUT_L1, "应急灯 on=%.4f → off 后 mask=%.4f（即时 L0）" % [m_e_on, m_e_off])
	_check("light_toggle_on_restores", _classify(m_e_back) == 2 and absf(m_e_back - m_e_on) < 0.01, "重新 on 后 mask=%.4f（≈原值 %.4f）" % [m_e_back, m_e_on])
	_check("light_remove", ids_removed.size() == ids0.size() - 1 and m_e_removed < CUT_L1, "id 数 %d→%d；mask=%.4f" % [ids0.size(), ids_removed.size(), m_e_removed])
	_check("light_add", ids_add.size() == ids0.size() + 1 and m_add >= CUT_L2, "id 数 %d→%d；新增光源落点 mask=%.4f（L2）" % [ids0.size(), ids_add.size(), m_add])
	_check("light_add_then_remove", ids_back.size() == ids0.size() and m_add_gone < CUT_L1, "id 数回到 %d；落点 mask=%.4f（回到 L0）" % [ids_back.size(), m_add_gone])
	# 手电锥朝向：angleDeg=90 → 锥指向 +Y（下）；南侧探针亮、东侧探针灭（证明 angle/angleDeg 约定：0=+X，+90°=+Y 下）
	_layer.set_lights([{"id": "fl_deg", "x": 110.0, "y": 160.0, "angle": 0.0, "angleDeg": 90.0, "coneDeg": 60.0, "range": 200.0, "on": true, "intensity": 1.0, "kind": "flashlight"}])
	await _warm(5)
	var m_south: float = _mask_lum_at(Vector2(110.0, 230.0))
	var m_east: float = _mask_lum_at(Vector2(180.0, 160.0))
	_check("flashlight_angleDeg_orients_cone", m_south > CUT_L2 and m_east < CUT_L1,
		"angleDeg=90：南侧(110,230) mask=%.4f（L2）| 东侧(180,160) mask=%.4f（L0）→ 锥随 angle 旋转" % [m_south, m_east])
	_layer.set_lights(_lights_overview())
	await _warm(4)


# ====================================================================== Phase H：撤离区状态

func _phase_extraction() -> void:
	print("[VIEW-POC] ==== Phase H: 撤离区 closed（暗灰斜纹）→ open（红色警示脉动） ----")
	_set_camera(WORLD_CENTER, WORLD_VIEW)
	_layer.set_time_sec(TIME_FULL)
	_layer.set_lights(_lights_overview())
	_gray.set_view_model(_vm_overview(false))
	await _warm(8)
	var c_closed: Color = _frame_at(_grab_frame(), P_EXTRACT)
	_gray.set_view_model(_vm_overview(true))
	await _warm(8)
	var frame_open: Image = _grab_frame()
	var c_open: Color = _frame_at(frame_open, P_EXTRACT)
	_save_png("shot_overview_extraction_open", frame_open)
	var m_ex: float = _mask_lum_at(P_EXTRACT)
	print("[VIEW-POC] EXTRACTION probe=%s mask=%.4f closed_rgb=(%.3f,%.3f,%.3f) redness=%.4f | open_rgb=(%.3f,%.3f,%.3f) redness=%.4f" % [
		str(P_EXTRACT), m_ex, c_closed.r, c_closed.g, c_closed.b, _redness(c_closed), c_open.r, c_open.g, c_open.b, _redness(c_open)])
	_check("extraction_in_l2", _classify(m_ex) == 2, "撤离区探针 mask=%.4f → 档位 %d（L2 才可见红色）" % [m_ex, _classify(m_ex)])
	_check("extraction_closed_not_red", _redness(c_closed) < 0.08, "closed 帧 redness=%.4f < 0.08（暗灰斜纹，无红）" % _redness(c_closed))
	_check("extraction_open_red", _redness(c_open) > 0.12, "open 帧 redness=%.4f > 0.12（警示红氛围）" % _redness(c_open))
	_check("extraction_open_keeps_l0", _lum(_frame_at(frame_open, P_L0_SEALED)) < 0.08, "open 后封死暗室帧亮度=%.4f < 0.08（未破坏 L0）" % _lum(_frame_at(frame_open, P_L0_SEALED)))
	_gray.set_view_model(_vm_overview(false))
	await _warm(3)


# ====================================================================== Phase E：set_view 对齐（屏幕 ↔ 遮罩）

func _phase_alignment() -> void:
	print("[VIEW-POC] ==== Phase E: set_view 对齐（世界点 ↔ 屏幕像素 ↔ 遮罩像素） ----")
	_layer.set_lights(_lights_overview({"flashlight": false}))
	_gray.set_view_model(_vm_overview(false))
	_set_camera(ALIGN_CENTER, ALIGN_VIEW)
	await _warm(10)
	var frame: Image = _grab_frame()
	var mask: Image = _layer.get_mask_image()
	if frame == null or frame.is_empty() or mask == null or mask.is_empty():
		_check("align_readback", false, "对齐相位回读为空")
		return
	_save_png("shot_alignment_zoom2", frame)
	_save_png("mask_alignment_zoom2", mask)
	var st: Dictionary = _layer.get_view_state()
	var view_size: Vector2 = st["view_size"]
	var ms: Vector2i = st["mask_size"]
	var vp: Vector2 = _vp_size()
	var zoom_s: Vector2 = vp / view_size
	var zoom_m: Vector2 = Vector2(float(ms.x), float(ms.y)) / view_size
	print("[VIEW-POC] ALIGN view_state=%s" % str(st))

	# (1) 遮罩中心 = 灯芯（0.62 × lum(COL_LIGHT)）；屏幕中心 = L2 地板色（彩色）
	var m_center: float = _mask_lum_at(ALIGN_CENTER)
	var c_center: Color = _frame_at(frame, ALIGN_CENTER)
	var w2s: Vector2 = _layer.world_to_screen(ALIGN_CENTER)
	var exp_center: float = 0.62 * _lum(Color("c8e0d8"))
	_check("align_mask_center_is_lamp", absf(m_center - exp_center) < 0.02, "mask@中心=%.4f（期望≈%.4f=0.62×lum(#c8e0d8)）" % [m_center, exp_center])
	_check("align_screen_center_is_l2", _chroma(c_center) > 0.02 and _lum(c_center) > 0.28, "屏幕中心帧色=(%.3f,%.3f,%.3f) chroma=%.4f（L2 地板色）" % [c_center.r, c_center.g, c_center.b, _chroma(c_center)])
	_check("align_world_to_screen_center", w2s.distance_to(vp * 0.5) < 0.6, "world_to_screen(center)=%s（期望=%s）" % [str(w2s), str(vp * 0.5)])

	# (2) 行扫描：世界 y=120（灯芯水平线）与 y=150（偏移 30 → 检验 y 映射）
	#     屏幕侧：从屏幕中心向右找第一个「非 L2 地板色（chroma≤0.02）」像素；遮罩侧：向右找第一个 mask<cutoff_l2 像素
	var lum_light: float = _lum(Color("c8e0d8"))
	# 能量模型：0.62×lum(COL_LIGHT)×(1-d/260)^1.5 = cutoff_l2 → 解出 d（L2 芯半径）
	var r_eq: float = 260.0 * (1.0 - pow(CUT_L2 / (0.62 * lum_light), 1.0 / 1.5))
	for dy in [0.0, 30.0]:
		var world_row: float = ALIGN_CENTER.y + dy
		var sy: int = int(round((world_row - ALIGN_CENTER.y) * zoom_s.y + vp.y * 0.5 - 0.5))
		var sx0: int = int(round(vp.x * 0.5))
		var bx_s: int = _scan_screen_right(frame, sy, sx0)
		var my: int = int(round((world_row - ALIGN_CENTER.y) * zoom_m.y + float(ms.y) * 0.5 - 0.5))
		var mx0: int = int(ms.x / 2)
		var bx_m: int = _scan_mask_right(mask, mx0, my)
		var w_s: float = ALIGN_CENTER.x + (float(bx_s) + 0.5 - vp.x * 0.5) / zoom_s.x
		var w_m: float = ALIGN_CENTER.x + (float(bx_m) + 0.5 - float(ms.x) * 0.5) / zoom_m.x
		var expect_dx: float = sqrt(maxf(r_eq * r_eq - dy * dy, 0.0))
		var w_expect: float = ALIGN_CENTER.x + expect_dx
		print("[VIEW-POC] ALIGN row y=%.0f：screen_edge sx=%d → world_x=%.2f | mask_edge mx=%d(my=%d) → world_x=%.2f | 能量模型 world_x=%.2f | |screen-mask|=%.2fpx" % [
			world_row, bx_s, w_s, bx_m, my, w_m, w_expect, absf(w_s - w_m)])
		_check("align_row_dy%d_screen_vs_mask" % int(dy), bx_s > 0 and bx_m > 0 and absf(w_s - w_m) <= 3.0,
			"屏幕侧 world_x=%.2f vs 遮罩侧 world_x=%.2f（差 %.2f px ≤ 3.0）" % [w_s, w_m, absf(w_s - w_m)])
		_check("align_row_dy%d_vs_energy_model" % int(dy), absf(w_m - w_expect) <= 4.0,
			"遮罩边界 world_x=%.2f vs 能量模型 %.2f（差 %.2f px ≤ 4.0）" % [w_m, w_expect, absf(w_m - w_expect)])
	# 恢复
	_set_camera(WORLD_CENTER, WORLD_VIEW)
	_layer.set_lights(_lights_overview())
	await _warm(5)


# ====================================================================== Phase F：手势 / 姿态 / 徽记（L1）

func _phase_sheet() -> void:
	print("[VIEW-POC] ==== Phase F: 六手势 / 三姿态 / 四徽记在 L1 下的可辨性（像素签名） ----")
	_layer.set_a11y({"brightness": 1.0, "contrast": 1.0, "flicker_amp": 1.0})
	_layer.set_time_sec(TIME_FULL)
	_layer.set_shadows_enabled(true)
	# 仅保留 hall 的弱荧光灯（energy 0.20 → 整片 L1）
	_layer.set_lights([{"id": "lamp_hall", "x": 224.0, "y": 380.0, "angle": 0.0, "coneDeg": 0.0, "range": 400.0, "on": true, "intensity": 0.20, "kind": "fluorescent"}])
	_gray.set_view_model(_vm_sheet())
	_set_camera(SHEET_CENTER, SHEET_VIEW)
	await _warm(10)
	var frame: Image = _grab_frame()
	var mask: Image = _layer.get_mask_image()
	if frame == null or frame.is_empty() or mask == null or mask.is_empty():
		_check("sheet_readback", false, "手势层相位回读为空")
		return
	_save_png("shot_gesture_sheet", frame)
	_save_png("mask_gesture_sheet", mask)

	var players: Array = _vm_sheet()["players"]
	# ---- 全部落在 L1；全部为中性灰 ----
	var all_l1: bool = true
	var all_gray: bool = true
	var detail_bad: String = ""
	for p in players:
		var pos := Vector2(float(p["x"]), float(p["y"]))
		var sil: String = str(p["silhouetteId"])
		var mval: float = _mask_lum_at(pos)
		var body_pt: Vector2 = pos + Vector2(0.0, -6.0)
		if sil == "pose_down":
			body_pt = pos
		elif sil == "pose_trapped":
			body_pt = pos + Vector2(0.0, -4.0)
		var c: Color = _frame_at(frame, body_pt)
		if not (_classify(mval) == 1):
			all_l1 = false
			detail_bad += " %s(mask=%.3f)" % [str(p["id"]), mval]
		if not (_chroma(c) <= 0.02 and _lum(c) > 0.25):
			all_gray = false
			detail_bad += " %s(gray lum=%.3f chroma=%.3f)" % [str(p["id"]), _lum(c), _chroma(c)]
	_check("sheet_all_l1", all_l1, "12 个演示体中心 mask 全部落在 L1（0.05..0.24）%s" % detail_bad)
	_check("sheet_figures_neutral_gray", all_gray, "12 个演示体躯干帧色 chroma≤0.02 且 lum>0.25（L1 中性灰可读剪影）%s" % detail_bad)

	# ---- 手势 / 姿态签名 ----
	var sigs: Dictionary = {}
	for p in players:
		var sil: String = str(p["silhouetteId"])
		if sil == "pose_stand":
			continue
		var box: Dictionary = _sig_box(p)
		var pos := Vector2(float(p["x"]), float(p["y"]))
		var cw: Vector2 = pos + Vector2(0.0, float(box["cy"]))
		sigs[str(p["id"])] = _signature(frame, cw, float(box["half_w"]), float(box["half_h"]), 12, SIG_THRESH)
	# pose_stand 参考签名（row A 的 m1）
	var ref: Dictionary = players[0]
	var ref_sig: Array = _signature(frame, Vector2(float(ref["x"]), float(ref["y"]) - 18.0), 28.0, 32.0, 12, SIG_THRESH)
	var ref_bits: int = _bit_count(ref_sig)

	var gesture_ids: Array = ["g_stop", "g_follow", "g_danger", "g_ok", "g_rescue", "g_look"]
	var g_min: int = 999
	var g_min_pair: String = ""
	var g_vs_stand: int = 999
	for i in gesture_ids.size():
		var a: Array = sigs[gesture_ids[i]]
		print("[VIEW-POC] SIG %-9s bits=%d (pose_stand ref bits=%d)" % [gesture_ids[i], _bit_count(a), ref_bits])
		g_vs_stand = mini(g_vs_stand, _hamming(a, ref_sig))
		for j in range(i + 1, gesture_ids.size()):
			var d: int = _hamming(a, sigs[gesture_ids[j]])
			if d < g_min:
				g_min = d
				g_min_pair = "%s~%s" % [gesture_ids[i], gesture_ids[j]]
	_check("gesture_sigs_pairwise_distinct", g_min >= 8, "六手势两两汉明距离最小=%d（%s）≥ 8/144 位" % [g_min, g_min_pair])
	_check("gesture_sigs_vs_stand", g_vs_stand >= 8, "六手势 vs pose_stand 汉明距离最小=%d ≥ 8/144 位" % g_vs_stand)

	var pose_ids: Array = ["p_down", "p_trapped"]
	var p_min: int = 999
	var p_min_pair: String = ""
	for i in pose_ids.size():
		var a: Array = sigs[pose_ids[i]]
		print("[VIEW-POC] SIG %-9s bits=%d" % [pose_ids[i], _bit_count(a)])
		var d0: int = _hamming(a, ref_sig)
		if d0 < p_min:
			p_min = d0
			p_min_pair = "%s~pose_stand" % pose_ids[i]
		for j in range(i + 1, pose_ids.size()):
			var d: int = _hamming(a, sigs[pose_ids[j]])
			if d < p_min:
				p_min = d
				p_min_pair = "%s~%s" % [pose_ids[i], pose_ids[j]]
	_check("pose_sigs_distinct", p_min >= 8, "pose_stand / pose_down / pose_trapped 两两汉明距离最小=%d（%s）≥ 8/144 位" % [p_min, p_min_pair])

	# ---- 身份徽记（四个徽记，同一 pose_stand 身体，L1 中性灰）----
	var mark_ids: Array = ["m1", "m2", "m3", "m4"]
	var mark_sigs: Dictionary = {}
	var mk_min: int = 999
	var mk_min_pair: String = ""
	var mk_counts: Array = []
	var mk_ok_nonempty: bool = true
	for id in mark_ids:
		var p: Dictionary
		for q in players:
			if str(q["id"]) == str(id):
				p = q
		var pos := Vector2(float(p["x"]), float(p["y"]))
		var s: Array = _signature(frame, pos + ArbGrayboxDraw.MARK_OFFSET, 11.5, 11.5, 13, SIG_THRESH)
		mark_sigs[id] = s
		var bc: int = _bit_count(s)
		mk_counts.append(bc)
		if bc < 10 or bc > 90:
			mk_ok_nonempty = false
	print("[VIEW-POC] MARKS bits(m1..m4)=%s（13x13=169 格）" % str(mk_counts))
	for i in mark_ids.size():
		for j in range(i + 1, mark_ids.size()):
			var d: int = _hamming(mark_sigs[mark_ids[i]], mark_sigs[mark_ids[j]])
			if d < mk_min:
				mk_min = d
				mk_min_pair = "%s~%s" % [mark_ids[i], mark_ids[j]]
	_check("marks_nonempty_in_l1", mk_ok_nonempty, "四徽记在 L1 中性灰下的点亮格数=%s（应 10..90）" % str(mk_counts))
	_check("marks_sigs_pairwise_distinct", mk_min >= 8, "圆/三角/方/横杠 两两汉明距离最小=%d（%s）≥ 8/169 格（非颜色形状可辨）" % [mk_min, mk_min_pair])
	# 徽记位于肩部上方：与躯干/头部不重叠（L1 下 mark 区域中心点应为亮像素）
	var m1_pos := Vector2(110.0, 312.0)
	var c_mark: Color = _frame_at(frame, m1_pos + ArbGrayboxDraw.MARK_OFFSET)
	_check("mark_anchor_on_shoulder", _lum(c_mark) > 0.25 and _chroma(c_mark) <= 0.02, "m1 徽记锚点帧 lum=%.4f chroma=%.4f（中性灰亮形状，固定在肩部上方）" % [_lum(c_mark), _chroma(c_mark)])

	# 恢复默认相机/光源
	_set_camera(WORLD_CENTER, WORLD_VIEW)
	_layer.set_lights(_lights_overview())
	await _warm(3)


# ====================================================================== 结束

func _finish() -> void:
	var total: int = _pass + _fail
	print("[VIEW-POC] RESULT %s (%d PASS / %d FAIL, total=%d) tag=%s" % ["PASS" if _fail == 0 else "FAIL", _pass, _fail, total, _tag])
	get_tree().quit(0 if _fail == 0 else 1)


# ====================================================================== 伪造数据：地图 / 光源 / view_model

func _rooms() -> Array:
	return [
		{"id": "archive", "x": 24.0, "y": 24.0, "w": 420.0, "h": 216.0, "kind": "archive"},
		{"id": "lab", "x": 444.0, "y": 24.0, "w": 492.0, "h": 216.0, "kind": "lab"},
		{"id": "hall", "x": 24.0, "y": 240.0, "w": 420.0, "h": 276.0, "kind": "corridor"},
		{"id": "extract_chamber", "x": 444.0, "y": 240.0, "w": 492.0, "h": 276.0, "kind": "extraction"},
	]


## 墙体线段 [ax, ay, bx, by]：外边界 + 内隔墙（四处 48px 门洞）+ D 区封死竖隔墙（x=760）。
func _wall_segments() -> Array:
	return [
		[24.0, 24.0, 936.0, 24.0], [936.0, 24.0, 936.0, 516.0], [936.0, 516.0, 24.0, 516.0], [24.0, 516.0, 24.0, 24.0],
		# x=444 上段（archive|lab，门洞 y 140..188）
		[444.0, 24.0, 444.0, 140.0], [444.0, 188.0, 444.0, 240.0],
		# x=444 下段（hall|extract，门洞 y 320..368）
		[444.0, 240.0, 444.0, 320.0], [444.0, 368.0, 444.0, 516.0],
		# y=240 左段（archive|hall，门洞 x 196..244）
		[24.0, 240.0, 196.0, 240.0], [244.0, 240.0, 444.0, 240.0],
		# y=240 右段（lab|extract，门洞 x 636..684）
		[444.0, 240.0, 636.0, 240.0], [684.0, 240.0, 936.0, 240.0],
		# extract 区封死竖隔墙（遮挡证明 / 暗室）
		[760.0, 240.0, 760.0, 516.0],
	]


func _crates() -> Array:
	return [
		{"x": 360.0, "y": 290.0, "w": 44.0, "h": 40.0},
		{"x": 480.0, "y": 276.0, "w": 50.0, "h": 44.0},
		{"x": 500.0, "y": 186.0, "w": 56.0, "h": 36.0},
	]


## 与 ArbLightingLayer.configure() 内同一公式：线段 → 厚四边形 → AABB（灰盒 colliders 与 occluder 同源，无穿帮）
func _wall_quads() -> Array:
	var out: Array = []
	var half: float = WALL_T * 0.5
	for w in _wall_segments():
		var a := Vector2(float(w[0]), float(w[1]))
		var b := Vector2(float(w[2]), float(w[3]))
		var dir: Vector2 = (b - a).normalized()
		var n: Vector2 = Vector2(-dir.y, dir.x) * half
		var ext: Vector2 = dir * half
		var quad := PackedVector2Array([a - ext + n, b + ext + n, b + ext - n, a - ext - n])
		var minp: Vector2 = quad[0]
		var maxp: Vector2 = quad[0]
		for p in quad:
			minp = Vector2(minf(minp.x, p.x), minf(minp.y, p.y))
			maxp = Vector2(maxf(maxp.x, p.x), maxf(maxp.y, p.y))
		out.append({"x": minp.x, "y": minp.y, "w": maxp.x - minp.x, "h": maxp.y - minp.y})
	return out


func _colliders() -> Array:
	var out: Array = _wall_quads()
	out.append_array(_crates())
	return out


func _map_static() -> Dictionary:
	return {
		"rooms": _rooms(),
		"walls": _wall_segments(),
		"colliders": _colliders(),
		"size": {"min_x": 24.0, "min_y": 24.0, "max_x": 936.0, "max_y": 516.0},
		"wall_thickness": WALL_T,
	}


func _vm_map(extraction_open: bool) -> Dictionary:
	return {
		"rooms": _rooms(),
		"colliders": _colliders(),
		"extraction": {"x": 560.0, "y": 290.0, "w": 170.0, "h": 130.0, "open": extraction_open},
	}


## 伪造服务端 LightState 列表（angle 为弧度；id 稳定便于 set_lights 增量）。
func _lights_overview(opts: Dictionary = {}) -> Array:
	var s: Dictionary = {"flashlight": true, "mirror": true, "emergency": true, "emergency_on": true, "extra": false}
	for k in opts.keys():
		s[k] = opts[k]
	var out: Array = []
	if bool(s["flashlight"]):
		out.append({"id": "fl_self", "x": 110.0, "y": 160.0, "angle": 0.0, "coneDeg": 60.0, "range": 200.0, "on": true, "intensity": 1.0, "kind": "flashlight"})
	out.append({"id": "lamp_archive", "x": 150.0, "y": 120.0, "angle": 0.0, "coneDeg": 0.0, "range": 260.0, "on": true, "intensity": 0.62, "kind": "fluorescent"})
	out.append({"id": "lamp_hall", "x": 224.0, "y": 380.0, "angle": 0.0, "coneDeg": 0.0, "range": 400.0, "on": true, "intensity": 0.20, "kind": "fluorescent"})
	if bool(s["emergency"]):
		out.append({"id": "lamp_emergency", "x": 720.0, "y": 360.0, "angle": 0.0, "coneDeg": 0.0, "range": 170.0, "on": bool(s["emergency_on"]), "intensity": 1.4, "kind": "emergency"})
	if bool(s["mirror"]):
		out.append({"id": "lamp_mirror", "x": 620.0, "y": 130.0, "angle": 0.0, "coneDeg": 0.0, "range": 180.0, "on": true, "intensity": 0.55, "kind": "mirror_fake"})
	if bool(s["extra"]):
		out.append({"id": "dbg_sealed", "x": 850.0, "y": 350.0, "angle": 0.0, "coneDeg": 0.0, "range": 120.0, "on": true, "intensity": 0.6, "kind": "fluorescent"})
	return out


## overview 的 view_model：2–4 玩家（不同 identityMark；stand/down/手势）、1 敌人（alertBand 2）、3 物品（band 2/2/1）、撤离区。
func _vm_overview(extraction_open: bool = false) -> Dictionary:
	return {
		"self_id": "p_self",
		"map": _vm_map(extraction_open),
		"players": [
			{"id": "p_self", "x": 110.0, "y": 160.0, "silhouetteId": "pose_stand", "facingBand": 0, "identityMark": 0, "band": 2, "carrying": []},
			{"id": "p_2", "x": 205.0, "y": 85.0, "silhouetteId": "pose_stand", "facingBand": 6, "identityMark": 2, "band": 2, "carrying": ["item_carried"]},
			{"id": "p_3", "x": 330.0, "y": 195.0, "silhouetteId": "gesture_danger", "facingBand": 2, "identityMark": 3, "band": 1},
			{"id": "p_4", "x": 315.0, "y": 55.0, "silhouetteId": "pose_down", "facingBand": 0, "identityMark": 4, "band": 1},
		],
		"enemies": [
			{"id": "e_1", "x": 95.0, "y": 65.0, "alertBand": 2, "band": 2, "facingBand": 0},
		],
		"items": [
			{"id": "item_core", "x": 205.0, "y": 140.0, "surface": "metal", "band": 2},
			{"id": "item_glass", "x": 632.0, "y": 175.0, "surface": "glass", "band": 2},
			{"id": "item_l1", "x": 60.0, "y": 215.0, "band": 1},
		],
		"mission": {"progress": 1.0, "required": 3.0, "extractionOpen": extraction_open, "countdown": 0.0},
	}


## 手势/姿态/徽记演示表（全部 band=1 → 中性灰；全部位于 hall 的弱荧光 L1 区）。
## row A (y=312)：四个 pose_stand + identityMark 1/2/3/4（徽记形状对比，同身体；徽记锚点在 pos+(-26,-40)）
## row B (y=410)：六手势（停/跟我走/危险/我没事/需救援/照这边）
## row C：pose_down (150,484) / pose_trapped (260,486)（其徽记 / 姿态不被 row B 遮挡：行距 ≥ 18px）
func _vm_sheet() -> Dictionary:
	return {
		"self_id": "",
		"map": _vm_map(false),
		"players": [
			{"id": "m1", "x": 110.0, "y": 312.0, "silhouetteId": "pose_stand", "facingBand": 6, "identityMark": 1, "band": 1},
			{"id": "m2", "x": 162.0, "y": 312.0, "silhouetteId": "pose_stand", "facingBand": 6, "identityMark": 2, "band": 1},
			{"id": "m3", "x": 214.0, "y": 312.0, "silhouetteId": "pose_stand", "facingBand": 6, "identityMark": 3, "band": 1},
			{"id": "m4", "x": 266.0, "y": 312.0, "silhouetteId": "pose_stand", "facingBand": 6, "identityMark": 4, "band": 1},
			{"id": "g_stop", "x": 76.0, "y": 410.0, "silhouetteId": "gesture_stop", "facingBand": 6, "identityMark": 1, "band": 1},
			{"id": "g_follow", "x": 132.0, "y": 410.0, "silhouetteId": "gesture_follow", "facingBand": 0, "identityMark": 2, "band": 1},
			{"id": "g_danger", "x": 188.0, "y": 410.0, "silhouetteId": "gesture_danger", "facingBand": 2, "identityMark": 3, "band": 1},
			{"id": "g_ok", "x": 244.0, "y": 410.0, "silhouetteId": "gesture_ok", "facingBand": 0, "identityMark": 4, "band": 1},
			{"id": "g_rescue", "x": 300.0, "y": 410.0, "silhouetteId": "gesture_rescue", "facingBand": 2, "identityMark": 1, "band": 1},
			{"id": "g_look", "x": 368.0, "y": 410.0, "silhouetteId": "gesture_look", "facingBand": 0, "identityMark": 2, "band": 1},
			{"id": "p_down", "x": 150.0, "y": 484.0, "silhouetteId": "pose_down", "facingBand": 0, "identityMark": 3, "band": 1},
			{"id": "p_trapped", "x": 260.0, "y": 486.0, "silhouetteId": "pose_trapped", "facingBand": 2, "identityMark": 4, "band": 1},
		],
		"enemies": [],
		"items": [],
		"mission": {"progress": 0.0, "required": 3.0, "extractionOpen": false, "countdown": 0.0},
	}


func _sig_box(p: Dictionary) -> Dictionary:
	var sil: String = str(p.get("silhouetteId", "pose_stand"))
	match sil:
		"pose_down":
			return {"cy": 0.0, "half_w": 28.0, "half_h": 26.0}
		"pose_trapped":
			return {"cy": -18.0, "half_w": 24.0, "half_h": 33.0}
		"gesture_look", "gesture_point":
			return {"cy": -18.0, "half_w": 44.0, "half_h": 33.0}
		_:
			return {"cy": -18.0, "half_w": 28.0, "half_h": 33.0}


# ====================================================================== 采样 / 断言工具

func _warm(frames: int) -> void:
	for i in frames:
		await get_tree().process_frame


func _vp_size() -> Vector2:
	return get_viewport().get_visible_rect().size


func _grab_frame() -> Image:
	return get_viewport().get_texture().get_image()


func _set_camera(center: Vector2, view_size: Vector2) -> void:
	var vp: Vector2 = _vp_size()
	_cam.position = center
	_cam.zoom = Vector2(vp.x / view_size.x, vp.y / view_size.y)
	_layer.set_view(center, view_size)


func _lum(c: Color) -> float:
	return c.r * 0.2126 + c.g * 0.7152 + c.b * 0.0722


func _chroma(c: Color) -> float:
	return maxf(c.r, maxf(c.g, c.b)) - minf(c.r, minf(c.g, c.b))


func _redness(c: Color) -> float:
	return c.r - maxf(c.g, c.b)


func _classify(m: float) -> int:
	if m < CUT_L1:
		return 0
	if m < CUT_L2:
		return 1
	return 2


func _check(name: String, ok: bool, detail: String) -> void:
	if ok:
		_pass += 1
	else:
		_fail += 1
	print("[VIEW-POC] ASSERT %-34s %s  %s" % [name, "PASS" if ok else "FAIL", detail])


func _mask_lum_at(world: Vector2) -> float:
	var img: Image = _layer.get_mask_image()
	if img == null or img.is_empty():
		return -1.0
	var st: Dictionary = _layer.get_view_state()
	var center: Vector2 = st["center"]
	var view_size: Vector2 = st["view_size"]
	var ms: Vector2i = st["mask_size"]
	var p: Vector2 = (world - center) / view_size * Vector2(float(ms.x), float(ms.y)) + Vector2(float(ms.x), float(ms.y)) * 0.5
	var px: int = clampi(int(floor(p.x)), 0, img.get_width() - 1)
	var py: int = clampi(int(floor(p.y)), 0, img.get_height() - 1)
	return _lum(img.get_pixel(px, py))


func _frame_at(frame: Image, world: Vector2) -> Color:
	var sp: Vector2 = _layer.world_to_screen(world)
	var vp: Vector2 = _vp_size()
	var fx: float = float(frame.get_width()) / maxf(vp.x, 1.0)
	var fy: float = float(frame.get_height()) / maxf(vp.y, 1.0)
	var px: int = clampi(int(floor(sp.x * fx)), 0, frame.get_width() - 1)
	var py: int = clampi(int(floor(sp.y * fy)), 0, frame.get_height() - 1)
	return frame.get_pixel(px, py)


## 屏幕行扫描：从 (from_sx, sy) 向右找第一个「非 L2 地板色」像素（chroma ≤ 0.02）；-1 表示未找到。
func _scan_screen_right(frame: Image, sy: int, from_sx: int) -> int:
	var y: int = clampi(sy, 0, frame.get_height() - 1)
	for sx in range(clampi(from_sx, 0, frame.get_width() - 1), frame.get_width()):
		if _chroma(frame.get_pixel(sx, y)) <= 0.02:
			return sx
	return -1


## 遮罩行扫描：从 (from_mx, my) 向右找第一个 mask 亮度 < cutoff_l2 的像素。
func _scan_mask_right(mask: Image, from_mx: int, my: int) -> int:
	var y: int = clampi(my, 0, mask.get_height() - 1)
	for x in range(clampi(from_mx, 0, mask.get_width() - 1), mask.get_width()):
		if _lum(mask.get_pixel(x, y)) < CUT_L2:
			return x
	return -1


## 区域像素签名：以 world_center 为中心、半宽/半高（世界单位）的矩形 → grid×grid 二值网格（每格 3x3 子采样均值 > thresh）。
func _signature(frame: Image, world_center: Vector2, half_w_world: float, half_h_world: float, grid: int, thresh: float) -> Array:
	var vp: Vector2 = _vp_size()
	var st: Dictionary = _layer.get_view_state()
	var zoom: Vector2 = vp / (st["view_size"] as Vector2)
	var sp: Vector2 = _layer.world_to_screen(world_center)
	var hw: float = half_w_world * zoom.x
	var hh: float = half_h_world * zoom.y
	var fxs: float = float(frame.get_width()) / maxf(vp.x, 1.0)
	var fys: float = float(frame.get_height()) / maxf(vp.y, 1.0)
	var cell_w: float = (2.0 * hw) / float(grid)
	var cell_h: float = (2.0 * hh) / float(grid)
	var bits: Array = []
	for j in grid:
		for i in grid:
			var cx: float = sp.x - hw + (float(i) + 0.5) * cell_w
			var cy: float = sp.y - hh + (float(j) + 0.5) * cell_h
			var acc: float = 0.0
			var cnt: int = 0
			for oy in [-0.25, 0.0, 0.25]:
				for ox in [-0.25, 0.0, 0.25]:
					var sx: int = clampi(int(floor((cx + float(ox) * cell_w) * fxs)), 0, frame.get_width() - 1)
					var sy: int = clampi(int(floor((cy + float(oy) * cell_h) * fys)), 0, frame.get_height() - 1)
					acc += _lum(frame.get_pixel(sx, sy))
					cnt += 1
			bits.append(acc / float(cnt) > thresh)
	return bits


func _bit_count(bits: Array) -> int:
	var n: int = 0
	for b in bits:
		if bool(b):
			n += 1
	return n


func _hamming(a: Array, b: Array) -> int:
	var n: int = mini(a.size(), b.size())
	var d: int = 0
	for i in n:
		if bool(a[i]) != bool(b[i]):
			d += 1
	return d + absi(a.size() - b.size())


func _save_png(file_name: String, img: Image) -> void:
	if img == null or img.is_empty():
		return
	var dir: String = ProjectSettings.globalize_path("res://tests/view_poc/out")
	DirAccess.make_dir_recursive_absolute(dir)
	img.save_png(dir.path_join(file_name + ".png"))
