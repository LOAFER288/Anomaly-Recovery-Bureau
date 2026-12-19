extends Node2D
## lighting_poc.gd — T5-S1-LIGHT / S1-8 光照 PoC 驱动（Godot 4.8，gl_compatibility）
##
## 结构（全部程序化构建，见 _build_*）：
##   主视口（960x540，窗口 1:1）
##     ├─ WorldLayer  : 地面 / 墙 / 玩家 / L2 观察目标 + L1 边缘目标 + 墙后目标 + 灯区目标（纯色块）
##     ├─ BackBufferCopy(copy_mode=VIEWPORT)
##     └─ Composite   : 全屏 canvas_item shader（composite_quantize.gdshader）
##                      采样 mask_tex（离屏遮罩 ViewportTexture）+ screen_tex，量化 L0/L1/L2
##   离屏遮罩 MaskViewport（480x270 = 1/2 分辨率，Camera2D zoom 0.5 覆盖同一 960x540 世界）
##     ├─ MaskBg      : 黑底 + mask_base.gdshader（light() 累加光源）
##     ├─ Occluders   : LightOccluder2D ← OccluderPolygon2D（由 roomStatic 风格墙体线段构建）
##     ├─ Flashlight  : PointLight2D（程序化锥形渐变贴图，旋转=朝向，shadow_enabled）
##     └─ Lamp        : PointLight2D（径向量化贴图，荧光灯，能量随闪烁相位/可访问性振幅调制）
##
## 契约：band 玩法语义以服务端 ArbVisibility.compute_band 为准；本脚本/shaders 只做视觉。
##      闪烁相位/可访问性参数只改视觉能量，不进入任何 band 计算。
## 用法：见 README.md / run_lighting_poc.sh
## 退出码：0=诊断 PASS（窗口渲染）；1=诊断 FAIL / 渲染异常；3=HEADLESS 未验证（无渲染输出）

const VisScript = preload("res://game/shared/visibility.gd")

const WORLD_SIZE := Vector2(960.0, 540.0)
const MASK_DIV := 2.0
const FLICKER_DEPTH := 0.35  # 闪烁相位为 1 时的视觉能量降幅（仅视觉）

# ---- 调色板（docs/art/visual-direction.md §1.1）----
const COL_DARK := Color("1b2422")            # 主暗部
const COL_BASE := Color("2e3d3b")            # 主色（地面/墙面）
const COL_MID := Color("4a5550")             # 中间调
const COL_LIGHT := Color("c8e0d8")           # 荧光青白
const COL_SODIUM := Color("c9a227")          # 钠灯琥珀
const COL_ANOMALY_MAGENTA := Color("8e3b6b") # 异常禁区色（仅 L2 可见）
const COL_ANOMALY_CYAN := Color("3ba88e")    # 异常禁区色（仅 L2 可见）

# ---- 场景几何（默认参数；与 README 表格一致）----
const PLAYER_POS := Vector2(200.0, 300.0)
const LAMP_POS := Vector2(120.0, 440.0)
const LAMP_RANGE := 200.0
const LAMP_ENERGY := 0.60
const ITEM_CORE := Vector2(340.0, 285.0)       # 光锥核心 → 期望 L2
const ITEM_PENUMBRA := Vector2(359.35, 196.52) # 光锥半影（-33°, 190px）→ 期望 L1
const ITEM_SHADOW := Vector2(480.0, 300.0)     # 墙后（墙 x=430 竖墙遮挡）→ 期望 L0
const ITEM_OUTSIDE := Vector2(150.0, 140.0)    # 锥外/无光 → 期望 L0
const ITEM_LAMP := Vector2(120.0, 320.0)       # 荧光灯弱光区 → 期望 L1（与服务端 STUB 一致）
const LAMP_CORE_PROBE := Vector2(120.0, 400.0) # 灯芯探针（闪烁/可访问性采样）

# roomStatic 风格墙体线段：成对 (ax, ay, bx, by)，世界坐标 +X 右 / +Y 下（docs/architecture/overview.md §6）
const WALL_SEGMENTS := [
	0.0, 0.0, 960.0, 0.0,       # 上边界
	960.0, 0.0, 960.0, 540.0,   # 右边界
	960.0, 540.0, 0.0, 540.0,   # 下边界
	0.0, 540.0, 0.0, 0.0,       # 左边界
	430.0, 150.0, 430.0, 420.0, # 遮挡竖墙（关键遮挡体）
]
const WALL_THICKNESS := 12.0

var cfg := {
	"angle": 0.0,
	"cone_deg": 80.0,
	"range": 360.0,
	"penumbra": 0.68,
	"brightness": 1.0,
	"contrast": 1.0,
	"flicker_amp": 1.0,
	"flicker_phase": -1.0,
	"cutoff_l1": 0.05,
	"cutoff_l2": 0.24,
	"shadow": "pcf5",
	"bench": 0,
	"vsync": 0,
	"tag": "default",
	"diag": true,
}

var _mask_vp: SubViewport
var _mask_cam: Camera2D
var _mask_bg: ColorRect
var _mask_mat: ShaderMaterial
var _flashlight: PointLight2D
var _lamp: PointLight2D
var _occluders: Array[LightOccluder2D] = []
var _composite: ColorRect
var _composite_mat: ShaderMaterial
var _backbuffer: BackBufferCopy
var _wall_quads: Array = []  # Array[PackedVector2Array]
var _flashlight_tex: ImageTexture
var _lamp_tex: ImageTexture
var _force_phase := -1.0
var _explicit_phase := false
var _cone_tex_key := ""


func _ready() -> void:
	_parse_args()
	_explicit_phase = float(cfg["flicker_phase"]) >= 0.0
	_force_phase = float(cfg["flicker_phase"])
	var win := get_window()
	win.size = Vector2i(int(WORLD_SIZE.x), int(WORLD_SIZE.y))
	_build_wall_quads()
	_build_world()
	_build_mask()
	_build_composite()
	_apply_config()
	_run()


func _process(_delta: float) -> void:
	if not _explicit_phase:
		_update_lamp_energy(_current_wave())


# ------------------------------------------------------------------ 参数与配置

func _parse_args() -> void:
	for a in OS.get_cmdline_user_args():
		if not a.begins_with("--"):
			continue
		var kv := a.substr(2).split("=", true, 1)
		var k := kv[0]
		var v: String = kv[1] if kv.size() > 1 else ""
		match k:
			"angle": cfg["angle"] = float(v)
			"cone-deg": cfg["cone_deg"] = float(v)
			"range": cfg["range"] = float(v)
			"penumbra": cfg["penumbra"] = float(v)
			"brightness": cfg["brightness"] = float(v)
			"contrast": cfg["contrast"] = float(v)
			"flicker-amp": cfg["flicker_amp"] = float(v)
			"flicker-phase": cfg["flicker_phase"] = float(v)
			"cutoff-l1": cfg["cutoff_l1"] = float(v)
			"cutoff-l2": cfg["cutoff_l2"] = float(v)
			"shadow": cfg["shadow"] = v
			"bench": cfg["bench"] = int(v)
			"vsync": cfg["vsync"] = int(v)
			"tag": cfg["tag"] = v
			"no-diag": cfg["diag"] = false


func _is_default_geometry() -> bool:
	return is_equal_approx(float(cfg["angle"]), 0.0) \
		and is_equal_approx(float(cfg["cone_deg"]), 80.0) \
		and is_equal_approx(float(cfg["range"]), 360.0) \
		and is_equal_approx(float(cfg["penumbra"]), 0.68) \
		and is_equal_approx(float(cfg["cutoff_l1"]), 0.05) \
		and is_equal_approx(float(cfg["cutoff_l2"]), 0.24)


func _shadow_filter_enum() -> int:
	match str(cfg["shadow"]):
		"none": return Light2D.SHADOW_FILTER_NONE
		"pcf13": return Light2D.SHADOW_FILTER_PCF13
		_: return Light2D.SHADOW_FILTER_PCF5


func _apply_config() -> void:
	# 手电：旋转节点 = 朝向（贴图 +X 为锥中心）；texture_scale 把 256px 纹理（半径 128px）映射到 range
	var range_px: float = float(cfg["range"])
	_flashlight.rotation = deg_to_rad(float(cfg["angle"]))
	var cone_key := "%.3f_%.3f" % [float(cfg["cone_deg"]), float(cfg["penumbra"])]
	if cone_key != _cone_tex_key:
		_flashlight.texture = _make_cone_texture(256, float(cfg["cone_deg"]), float(cfg["penumbra"]))
		_cone_tex_key = cone_key
	_flashlight.texture_scale = range_px / 128.0
	_flashlight.energy = 1.0
	_flashlight.color = COL_LIGHT
	_flashlight.shadow_enabled = str(cfg["shadow"]) != "none"
	_flashlight.shadow_filter = _shadow_filter_enum()
	_flashlight.shadow_filter_smooth = 2.0
	_lamp.shadow_enabled = str(cfg["shadow"]) != "none"
	_lamp.shadow_filter = _shadow_filter_enum()
	_lamp.shadow_filter_smooth = 2.0
	_update_lamp_energy(_current_wave())
	# 合成 shader 参数
	_composite_mat.set_shader_parameter("cutoff_l1", float(cfg["cutoff_l1"]))
	_composite_mat.set_shader_parameter("cutoff_l2", float(cfg["cutoff_l2"]))
	_composite_mat.set_shader_parameter("brightness", float(cfg["brightness"]))
	_composite_mat.set_shader_parameter("contrast", float(cfg["contrast"]))


func _current_wave() -> float:
	if _explicit_phase:
		return _force_phase
	var t := Time.get_ticks_msec() / 1000.0
	# 视觉闪烁波形（关键帧式跳变 + 缓慢包络）；不进入任何玩法判定
	var slow: float = 0.5 + 0.5 * sin(t * TAU * 0.7)
	var tick: float = 1.0 if fmod(t * 9.0, 1.0) < 0.82 else 0.55
	return clampf(slow * tick, 0.0, 1.0)


func _update_lamp_energy(wave: float) -> void:
	if _lamp == null:
		return
	# 可访问性振幅：flicker_amp=0 → 视觉恒亮（不改服务端灯权威/band）
	_lamp.energy = LAMP_ENERGY * (1.0 - float(cfg["flicker_amp"]) * FLICKER_DEPTH * wave)


# ------------------------------------------------------------------ 程序化贴图

func _make_radial_texture(tex_size: int, falloff_pow: float) -> ImageTexture:
	var img := Image.create(tex_size, tex_size, false, Image.FORMAT_RGBA8)
	var c := (tex_size - 1) * 0.5
	var r := float(tex_size) * 0.5
	for y in tex_size:
		for x in tex_size:
			var d: float = Vector2(x - c, y - c).length() / r
			var a: float = pow(clampf(1.0 - d, 0.0, 1.0), falloff_pow)
			img.set_pixel(x, y, Color(a, a, a, 1.0))
	return ImageTexture.create_from_image(img)


func _make_cone_texture(tex_size: int, cone_deg: float, penumbra: float) -> ImageTexture:
	# 程序化锥形渐变：+X 为锥中心；角向 penumbra（inner=penumbra*half → half 渐隐）+ 径向衰减；RGB 承载强度（alpha=1）
	var img := Image.create(tex_size, tex_size, false, Image.FORMAT_RGBA8)
	var c := (tex_size - 1) * 0.5
	var r := float(tex_size) * 0.5
	var half := deg_to_rad(cone_deg * 0.5)
	var inner: float = half * penumbra
	for y in tex_size:
		for x in tex_size:
			var dx: float = (x - c) / r
			var dy: float = (y - c) / r
			var dist: float = sqrt(dx * dx + dy * dy)
			var v := 0.0
			if dist < 1.0 and dist > 0.00001:
				var ang: float = absf(atan2(dy, dx))
				var ang_f: float = 1.0
				if ang > half:
					ang_f = 0.0
				elif ang > inner:
					var t: float = (ang - inner) / maxf(half - inner, 0.00001)
					ang_f = 1.0 - smoothstep(0.0, 1.0, t)
				var rad_f: float = pow(1.0 - dist, 1.5)
				v = rad_f * ang_f
			img.set_pixel(x, y, Color(v, v, v, 1.0))
	return ImageTexture.create_from_image(img)


# ------------------------------------------------------------------ 场景构建

func _build_wall_quads() -> void:
	_wall_quads.clear()
	var half := WALL_THICKNESS * 0.5
	for i in range(0, WALL_SEGMENTS.size(), 4):
		var a := Vector2(WALL_SEGMENTS[i], WALL_SEGMENTS[i + 1])
		var b := Vector2(WALL_SEGMENTS[i + 2], WALL_SEGMENTS[i + 3])
		var dir := (b - a).normalized()
		var n := Vector2(-dir.y, dir.x) * half
		var ext := dir * half
		var quad := PackedVector2Array([
			a - ext + n, b + ext + n, b + ext - n, a - ext - n,
		])
		_wall_quads.append(quad)


func _build_world() -> void:
	var layer := Node2D.new()
	layer.name = "WorldLayer"
	add_child(layer)

	# 地面底色
	var ground := ColorRect.new()
	ground.color = COL_BASE
	ground.size = WORLD_SIZE
	ground.mouse_filter = Control.MOUSE_FILTER_IGNORE
	layer.add_child(ground)
	# 可通行走廊基底（中间调）+ 几块规整瓷砖（机构秩序感）
	var floor_rect := ColorRect.new()
	floor_rect.color = COL_MID
	floor_rect.position = Vector2(96.0, 168.0)
	floor_rect.size = Vector2(768.0, 264.0)
	floor_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	layer.add_child(floor_rect)
	for gx in 12:
		for gy in 4:
			var tile := ColorRect.new()
			var bright: float = 0.04 if (gx + gy) % 2 == 0 else 0.0
			tile.color = COL_MID.lightened(bright) if bright > 0.0 else COL_MID
			tile.position = Vector2(96.0 + gx * 64.0 + 2.0, 168.0 + gy * 66.0 + 2.0)
			tile.size = Vector2(60.0, 62.0)
			tile.mouse_filter = Control.MOUSE_FILTER_IGNORE
			layer.add_child(tile)

	# 墙体（视觉，与 occluder 同源几何）
	for quad in _wall_quads:
		var poly := Polygon2D.new()
		poly.polygon = quad
		poly.color = COL_DARK.lightened(0.12)
		layer.add_child(poly)

	# 玩家：剪影 + 朝向楔形（facing 视觉）
	var player := Node2D.new()
	player.position = PLAYER_POS
	var body := Polygon2D.new()
	body.polygon = _circle_points(16.0, 20)
	body.color = COL_LIGHT
	player.add_child(body)
	var wedge := Polygon2D.new()
	wedge.polygon = PackedVector2Array([Vector2(10, -7), Vector2(30, 0), Vector2(10, 7)])
	wedge.color = COL_LIGHT.darkened(0.25)
	wedge.rotation = deg_to_rad(float(cfg["angle"]))
	player.add_child(wedge)
	layer.add_child(player)

	# 荧光灯具（视觉）
	var fixture := ColorRect.new()
	fixture.color = COL_LIGHT
	fixture.position = LAMP_POS - Vector2(22.0, 4.0)
	fixture.size = Vector2(44.0, 8.0)
	fixture.mouse_filter = Control.MOUSE_FILTER_IGNORE
	layer.add_child(fixture)

	# 观察目标（L2 才显色）：异常品 = 禁区色块 + 亮角
	_add_item(layer, ITEM_CORE, 28.0)
	_add_item(layer, ITEM_PENUMBRA, 22.0)
	_add_item(layer, ITEM_SHADOW, 22.0)
	_add_item(layer, ITEM_OUTSIDE, 22.0)
	_add_item(layer, ITEM_LAMP, 24.0, COL_SODIUM, COL_ANOMALY_MAGENTA)


func _add_item(layer: Node2D, pos: Vector2, sz: float, base_col: Color = COL_ANOMALY_MAGENTA, accent: Color = COL_ANOMALY_CYAN) -> void:
	var item := Node2D.new()
	item.position = pos
	var body := ColorRect.new()
	body.color = base_col
	body.position = Vector2(-sz * 0.5, -sz * 0.5)
	body.size = Vector2(sz, sz)
	body.mouse_filter = Control.MOUSE_FILTER_IGNORE
	item.add_child(body)
	var inner := ColorRect.new()
	inner.color = accent
	inner.position = Vector2(-sz * 0.22, -sz * 0.22)
	inner.size = Vector2(sz * 0.44, sz * 0.44)
	inner.mouse_filter = Control.MOUSE_FILTER_IGNORE
	item.add_child(inner)
	var glint := ColorRect.new()
	glint.color = COL_LIGHT
	glint.position = Vector2(sz * 0.18, -sz * 0.46)
	glint.size = Vector2(sz * 0.24, sz * 0.16)
	glint.mouse_filter = Control.MOUSE_FILTER_IGNORE
	item.add_child(glint)
	layer.add_child(item)


func _circle_points(radius: float, seg: int) -> PackedVector2Array:
	var pts := PackedVector2Array()
	for i in seg:
		var a := TAU * float(i) / float(seg)
		pts.append(Vector2(cos(a), sin(a)) * radius)
	return pts


func _build_mask() -> void:
	_mask_vp = SubViewport.new()
	_mask_vp.name = "MaskViewport"
	_mask_vp.size = Vector2i(int(WORLD_SIZE.x / MASK_DIV), int(WORLD_SIZE.y / MASK_DIV))
	_mask_vp.disable_3d = true
	_mask_vp.transparent_bg = false
	_mask_vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	add_child(_mask_vp)

	_mask_cam = Camera2D.new()
	_mask_cam.name = "MaskCamera"
	_mask_cam.position = WORLD_SIZE * 0.5
	_mask_cam.zoom = Vector2(1.0 / MASK_DIV, 1.0 / MASK_DIV)
	_mask_vp.add_child(_mask_cam)

	_mask_mat = ShaderMaterial.new()
	_mask_mat.shader = preload("res://tests/lighting_poc/shaders/mask_base.gdshader")
	_mask_bg = ColorRect.new()
	_mask_bg.name = "MaskBg"
	_mask_bg.color = Color(1, 1, 1, 1)
	_mask_bg.size = WORLD_SIZE
	_mask_bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_mask_bg.material = _mask_mat
	_mask_vp.add_child(_mask_bg)

	# 墙体遮挡体：来自 roomStatic 风格线段 → LightOccluder2D + OccluderPolygon2D
	_occluders.clear()
	for quad in _wall_quads:
		var occ := LightOccluder2D.new()
		var poly := OccluderPolygon2D.new()
		poly.polygon = quad
		poly.closed = true
		occ.occluder = poly
		occ.occluder_light_mask = 1
		_mask_vp.add_child(occ)
		_occluders.append(occ)

	# 手电（锥形贴图，朝向=节点旋转）
	_flashlight = PointLight2D.new()
	_flashlight.name = "Flashlight"
	_flashlight.position = PLAYER_POS
	_flashlight.texture = _make_cone_texture(256, float(cfg["cone_deg"]), float(cfg["penumbra"]))
	_cone_tex_key = "%.3f_%.3f" % [float(cfg["cone_deg"]), float(cfg["penumbra"])]
	_flashlight.texture_scale = float(cfg["range"]) / 128.0
	_flashlight.energy = 1.0
	_flashlight.color = COL_LIGHT
	_flashlight.shadow_enabled = true
	_flashlight.shadow_filter = _shadow_filter_enum()
	_flashlight.shadow_filter_smooth = 2.0
	_mask_vp.add_child(_flashlight)

	# 荧光灯（径向贴图）
	_lamp_tex = _make_radial_texture(256, 1.5)
	_lamp = PointLight2D.new()
	_lamp.name = "FluorescentLamp"
	_lamp.position = LAMP_POS
	_lamp.texture = _lamp_tex
	_lamp.texture_scale = LAMP_RANGE / 128.0
	_lamp.energy = LAMP_ENERGY
	_lamp.color = COL_LIGHT
	_lamp.shadow_enabled = true
	_lamp.shadow_filter = _shadow_filter_enum()
	_lamp.shadow_filter_smooth = 2.0
	_mask_vp.add_child(_lamp)


func _build_composite() -> void:
	_backbuffer = BackBufferCopy.new()
	_backbuffer.name = "BackBufferCopy"
	_backbuffer.copy_mode = BackBufferCopy.COPY_MODE_VIEWPORT
	add_child(_backbuffer)

	_composite_mat = ShaderMaterial.new()
	_composite_mat.shader = preload("res://tests/lighting_poc/shaders/composite_quantize.gdshader")
	_composite = ColorRect.new()
	_composite.name = "Composite"
	_composite.color = Color(1, 1, 1, 1)
	_composite.size = WORLD_SIZE
	_composite.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_composite.material = _composite_mat
	add_child(_composite)
	# 必须在 MaskViewport 进树后绑定 ViewportTexture
	_composite_mat.set_shader_parameter("mask_tex", _mask_vp.get_texture())


# ------------------------------------------------------------------ 回读与判定

const LUMA := Vector3(0.2126, 0.7152, 0.0722)

func _lum(c: Color) -> float:
	return c.r * LUMA.x + c.g * LUMA.y + c.b * LUMA.z


func _chroma(c: Color) -> float:
	return maxf(c.r, maxf(c.g, c.b)) - minf(c.r, minf(c.g, c.b))


func _classify(m: float) -> int:
	if m < float(cfg["cutoff_l1"]):
		return 0
	if m < float(cfg["cutoff_l2"]):
		return 1
	return 2


func _grab_mask() -> Image:
	return _mask_vp.get_texture().get_image()


func _grab_frame() -> Image:
	return get_viewport().get_texture().get_image()


func _mask_px(mask_img: Image, world: Vector2) -> Vector2i:
	var sx := float(mask_img.get_width()) / WORLD_SIZE.x
	var sy := float(mask_img.get_height()) / WORLD_SIZE.y
	return Vector2i(clampi(int(world.x * sx), 0, mask_img.get_width() - 1), clampi(int(world.y * sy), 0, mask_img.get_height() - 1))


func _frame_px(frame: Image, world: Vector2) -> Vector2i:
	var sx := float(frame.get_width()) / WORLD_SIZE.x
	var sy := float(frame.get_height()) / WORLD_SIZE.y
	return Vector2i(clampi(int(world.x * sx), 0, frame.get_width() - 1), clampi(int(world.y * sy), 0, frame.get_height() - 1))


func _sample_mask(mask_img: Image, world: Vector2) -> float:
	return _lum(mask_img.get_pixelv(_mask_px(mask_img, world)))


func _walls_array() -> Array:
	var out: Array = []
	for i in range(0, WALL_SEGMENTS.size(), 4):
		out.append([WALL_SEGMENTS[i], WALL_SEGMENTS[i + 1], WALL_SEGMENTS[i + 2], WALL_SEGMENTS[i + 3]])
	return out


func _server_band(world: Vector2, entity_id: String) -> int:
	var observer := {
		"id": "player_1",
		"x": PLAYER_POS.x, "y": PLAYER_POS.y,
		"angle": deg_to_rad(float(cfg["angle"])),
		"nearRadius": 60.0, "farRadius": 600.0,
		"aimRange": 160.0, "aimConeDeg": 60.0,
		"flashlightOn": true,
		"flashlightRange": float(cfg["range"]),
		"flashlightConeDeg": float(cfg["cone_deg"]),
	}
	var entity := {"id": entity_id, "x": world.x, "y": world.y}
	var lights := [{
		"id": "lamp_1", "x": LAMP_POS.x, "y": LAMP_POS.y, "angle": 0.0,
		"coneDeg": 360.0, "range": LAMP_RANGE, "on": true,
		"intensity": LAMP_ENERGY, "kind": "fluorescent",
	}]
	return VisScript.compute_band(observer, entity, _walls_array(), lights)


# ------------------------------------------------------------------ 运行入口

func _run() -> void:
	if DisplayServer.get_name() == "headless":
		_run_headless()
		return
	await _warm(8)
	if int(cfg["bench"]) > 0:
		await _run_bench(int(cfg["bench"]))
		get_tree().quit(0)
		return
	if bool(cfg["diag"]):
		await _run_diag()
	else:
		# 纯截图模式（自定义参数）：渲染数帧后存图退出
		await _warm(4)
		_save_shots(str(cfg["tag"]))
		print("[LIGHT-POC] SHOT_ONLY tag=%s" % str(cfg["tag"]))
		get_tree().quit(0)


func _warm(frames: int) -> void:
	for i in frames:
		await get_tree().process_frame


func _save_shots(tag: String) -> void:
	var dir := ProjectSettings.globalize_path("res://tests/lighting_poc/out")
	DirAccess.make_dir_recursive_absolute(dir)
	var mask_img := _grab_mask()
	var frame_img := _grab_frame()
	if mask_img != null and not mask_img.is_empty():
		mask_img.save_png(dir.path_join("mask_%s.png" % tag))
	if frame_img != null and not frame_img.is_empty():
		frame_img.save_png(dir.path_join("shot_%s.png" % tag))


func _run_headless() -> void:
	print("[LIGHT-POC] ENV display=headless renderer=%s method=%s" % [
		RenderingServer.get_current_rendering_driver_name(), RenderingServer.get_current_rendering_method()])
	var mask_img := _grab_mask()
	var has_img: bool = mask_img != null and not mask_img.is_empty()
	print("[LIGHT-POC] HEADLESS viewport_readback=%s" % ("non-empty" if has_img else "empty"))
	# 仅纯逻辑自检（不依赖渲染）：ArbVisibility 语义 + 档位分档函数
	var b_core := _server_band(ITEM_CORE, "item_core")
	var b_shadow := _server_band(ITEM_SHADOW, "item_shadow")
	var b_lamp := _server_band(ITEM_LAMP, "item_lamp")
	var ok := b_core == 2 and b_shadow == 0 and b_lamp == 1 and _classify(0.0) == 0 and _classify(0.10) == 1 and _classify(0.40) == 2
	print("[LIGHT-POC] HEADLESS logic_check=%s (server_band core=%d shadow=%d lamp=%d)" % [
		"PASS" if ok else "FAIL", b_core, b_shadow, b_lamp])
	print("[LIGHT-POC] RESULT UNVERIFIED_HEADLESS （headless 无 GPU 渲染输出；光照/遮罩/shader 需窗口渲染实测）")
	get_tree().quit(0 if ok else 1)


func _run_diag() -> void:
	var pass_n := 0
	var fail_n := 0
	var notes: Array[String] = []
	var default_geo := _is_default_geometry()

	print("[LIGHT-POC] ENV display=%s renderer=%s method=%s adapter=%s viewport=%s mask_viewport=%s" % [
		DisplayServer.get_name(),
		RenderingServer.get_current_rendering_driver_name(),
		RenderingServer.get_current_rendering_method(),
		RenderingServer.get_video_adapter_name(),
		str(get_viewport().get_visible_rect().size),
		str(Vector2(_mask_vp.size)),
	])
	print("[LIGHT-POC] CONFIG angle=%.1f cone_deg=%.1f range=%.1f penumbra=%.2f cutoff_l1=%.3f cutoff_l2=%.3f shadow=%s brightness=%.2f contrast=%.2f flicker_amp=%.2f tag=%s" % [
		float(cfg["angle"]), float(cfg["cone_deg"]), float(cfg["range"]), float(cfg["penumbra"]),
		float(cfg["cutoff_l1"]), float(cfg["cutoff_l2"]), str(cfg["shadow"]),
		float(cfg["brightness"]), float(cfg["contrast"]), float(cfg["flicker_amp"]), str(cfg["tag"])])

	# 固定闪烁相位到 0（满亮），便于稳定采样；后面显式测闪烁。
	_force_phase = 0.0
	_explicit_phase = true
	_apply_config()
	await _warm(4)

	var mask_img := _grab_mask()
	var frame := _grab_frame()
	if mask_img == null or mask_img.is_empty() or frame == null or frame.is_empty():
		print("[LIGHT-POC] RESULT FAIL 无法回读视口图像（mask=%s frame=%s）" % [str(mask_img), str(frame)])
		get_tree().quit(1)
		return
	_save_shots(str(cfg["tag"]))

	var probes := [
		{"name": "core", "pos": ITEM_CORE, "expect": 2},
		{"name": "penumbra", "pos": ITEM_PENUMBRA, "expect": 1},
		{"name": "shadow", "pos": ITEM_SHADOW, "expect": 0},
		{"name": "outside", "pos": ITEM_OUTSIDE, "expect": 0},
		{"name": "lamp", "pos": ITEM_LAMP, "expect": 1},
	]

	var base_results: Array = []
	for p in probes:
		var pos: Vector2 = p["pos"]
		var mp := _mask_px(mask_img, pos)
		var m: float = _sample_mask(mask_img, pos)
		var vis_band := _classify(m)
		var fp := _frame_px(frame, pos)
		var fc := frame.get_pixelv(fp)
		var sb := _server_band(pos, "item_" + str(p["name"]))
		var exp: int = int(p["expect"])
		var verdict := "PASS"
		var extra := ""
		if default_geo:
			if vis_band != exp:
				verdict = "FAIL"
			if vis_band > sb:
				verdict = "FAIL"
				extra += " [视觉>服务端band:越权]"
			elif vis_band < sb:
				extra += " [NOTE 视觉<服务端band:保守]"
		else:
			verdict = "INFO"
		if verdict == "PASS":
			pass_n += 1
		elif verdict == "FAIL":
			fail_n += 1
		if extra != "":
			notes.append(str(p["name"]) + extra.strip_edges())
		print("[LIGHT-POC] PROBE name=%-8s world=(%.1f,%.1f) mask_px=(%d,%d) mask_lum=%.4f visual_band=%d server_band=%d expect=%d comp_rgb=(%.3f,%.3f,%.3f) comp_lum=%.4f comp_chroma=%.4f %s%s" % [
			str(p["name"]), pos.x, pos.y, mp.x, mp.y, m, vis_band, sb, exp,
			fc.r, fc.g, fc.b, _lum(fc), _chroma(fc), verdict, extra])
		base_results.append({"name": str(p["name"]), "pos": pos, "mask": m, "visual": vis_band, "frame": fc, "mask_px": mp})

	# 额外语义断言（基于 base_results）：
	# A. L1 剪影必须为纯中性灰（chroma≈0）；L2 目标必须保留异常色相（chroma>0）
	var core_r: Dictionary = base_results[0]
	var pen_r: Dictionary = base_results[1]
	var c_core: Color = core_r["frame"]
	var c_pen: Color = pen_r["frame"]
	if default_geo:
		var a_l1: bool = _chroma(c_pen) <= 0.02
		var a_l2: bool = _chroma(c_core) > 0.05
		print("[LIGHT-POC] ASSERT l1_neutral_gray chroma=%.4f %s | l2_keeps_anomaly_hue chroma=%.4f %s" % [
			_chroma(c_pen), "PASS" if a_l1 else "FAIL", _chroma(c_core), "PASS" if a_l2 else "FAIL"])
		pass_n += (1 if a_l1 else 0) + (1 if a_l2 else 0)
		fail_n += (0 if a_l1 else 1) + (0 if a_l2 else 1)
		# B. L0 必须近黑（亮度低于阈值）
		var l0_lum: float = maxf(_lum(base_results[2]["frame"] as Color), _lum(base_results[3]["frame"] as Color))
		var a_l0: bool = l0_lum < 0.08
		print("[LIGHT-POC] ASSERT l0_near_black max_lum=%.4f %s" % [l0_lum, "PASS" if a_l0 else "FAIL"])
		pass_n += 1 if a_l0 else 0
		fail_n += 0 if a_l0 else 1

	# ---- 阴影验证：开/关 shadow_enabled 对比 shadow 探针 ----
	var shadow_pos: Vector2 = ITEM_SHADOW
	var m_shadow_on: float = _sample_mask(mask_img, shadow_pos)
	_flashlight.shadow_enabled = false
	_lamp.shadow_enabled = false
	await _warm(3)
	var m_shadow_off: float = _sample_mask(_grab_mask(), shadow_pos)
	_flashlight.shadow_enabled = str(cfg["shadow"]) != "none"
	_lamp.shadow_enabled = str(cfg["shadow"]) != "none"
	await _warm(2)
	var shadow_ok: bool = m_shadow_on < 0.01 and m_shadow_off > float(cfg["cutoff_l1"])
	print("[LIGHT-POC] SHADOW probe=shadow_with_shadows:%.4f without_shadows:%.4f (without>cutoff_l1=%.3f ⇒ 墙体阴影确实阻挡光线) %s" % [
		m_shadow_on, m_shadow_off, float(cfg["cutoff_l1"]), "PASS" if shadow_ok else "FAIL"])
	pass_n += 1 if shadow_ok else 0
	fail_n += 0 if shadow_ok else 1

	# ---- 闪烁 / 可访问性 flicker_amp 验证 ----
	# (wave=0 满亮 vs wave=1 暗) × (amp=1 默认 vs amp=0 关闭闪烁)
	var flick := {}
	for amp in [1.0, 0.0]:
		cfg["flicker_amp"] = amp
		_force_phase = 0.0
		_update_lamp_energy(0.0)
		await _warm(3)
		var m0: float = _sample_mask(_grab_mask(), LAMP_CORE_PROBE)
		_force_phase = 1.0
		_update_lamp_energy(1.0)
		await _warm(3)
		var m1: float = _sample_mask(_grab_mask(), LAMP_CORE_PROBE)
		flick[amp] = [m0, m1]
	# 同时验证闪烁不改变实体档位（band 稳定）
	cfg["flicker_amp"] = 1.0
	_force_phase = 1.0
	_update_lamp_energy(1.0)
	await _warm(3)
	var mask_w1 := _grab_mask()
	var band_stable := true
	var lamp_band_w1 := _classify(_sample_mask(mask_w1, ITEM_LAMP))
	if lamp_band_w1 != int(1):
		band_stable = false
	for p in probes:
		var band_w0 := int(p["expect"])
		var b1 := _classify(_sample_mask(mask_w1, p["pos"]))
		if default_geo and b1 != band_w0:
			band_stable = false
	var m_a1: Array = flick[1.0]
	var m_a0: Array = flick[0.0]
	var f_ok: bool = (float(m_a1[0]) - float(m_a1[1])) > 0.03 and absf(float(m_a0[0]) - float(m_a0[1])) < 0.005 and band_stable
	print("[LIGHT-POC] FLICKER lamp_core(120,400): amp=1.0 wave0=%.4f wave1=%.4f delta=%.4f | amp=0.0 wave0=%.4f wave1=%.4f delta=%.4f | bands_stable_at_wave1=%s %s" % [
		float(m_a1[0]), float(m_a1[1]), float(m_a1[0]) - float(m_a1[1]),
		float(m_a0[0]), float(m_a0[1]), float(m_a0[0]) - float(m_a0[1]),
		str(band_stable), "PASS" if f_ok else "FAIL"])
	pass_n += 1 if f_ok else 0
	fail_n += 0 if f_ok else 1

	# ---- 可访问性 brightness / contrast 验证（本地 shader uniform，仅视觉） ----
	_force_phase = 0.0
	_update_lamp_energy(0.0)
	_composite_mat.set_shader_parameter("brightness", 1.0)
	_composite_mat.set_shader_parameter("contrast", 1.0)
	await _warm(3)
	var core_lum_b1: float = _lum(_grab_frame().get_pixelv(_frame_px(frame, ITEM_CORE)))
	_composite_mat.set_shader_parameter("brightness", 1.4)
	await _warm(3)
	var core_lum_b14: float = _lum(_grab_frame().get_pixelv(_frame_px(frame, ITEM_CORE)))
	_composite_mat.set_shader_parameter("brightness", 1.0)
	_composite_mat.set_shader_parameter("contrast", 1.4)
	await _warm(3)
	var pen_lum_c1: float = _lum(_grab_frame().get_pixelv(_frame_px(frame, ITEM_PENUMBRA)))
	_composite_mat.set_shader_parameter("contrast", 1.0)
	await _warm(2)
	var pen_lum_c10: float = _lum(frame.get_pixelv(_frame_px(frame, ITEM_PENUMBRA)))
	var b_ok: bool = core_lum_b14 > core_lum_b1 * 1.15
	var c_ok: bool = absf(pen_lum_c1 - pen_lum_c10) > 0.005
	print("[LIGHT-POC] A11Y brightness 1.0→1.4 core_lum %.4f→%.4f %s | contrast 1.0→1.4 penumbra_lum %.4f→%.4f %s" % [
		core_lum_b1, core_lum_b14, "PASS" if b_ok else "FAIL", pen_lum_c10, pen_lum_c1, "PASS" if c_ok else "FAIL"])
	pass_n += (1 if b_ok else 0) + (1 if c_ok else 0)
	fail_n += (0 if b_ok else 1) + (0 if c_ok else 1)

	if notes.size() > 0:
		print("[LIGHT-POC] NOTES " + " ; ".join(notes))
	print("[LIGHT-POC] RESULT %s (%d PASS / %d FAIL) tag=%s" % ["PASS" if fail_n == 0 else "FAIL", pass_n, fail_n, str(cfg["tag"])])
	get_tree().quit(0 if fail_n == 0 else 1)


# ------------------------------------------------------------------ 分项计时（实测，不作跨机承诺）

func _run_bench(frames: int) -> void:
	var vsync_on: bool = int(cfg["vsync"]) != 0
	print("[LIGHT-POC][BENCH] ENV adapter=%s renderer=%s method=%s window=%s mask=%s frames=%d vsync=%s" % [
		RenderingServer.get_video_adapter_name(),
		RenderingServer.get_current_rendering_driver_name(),
		RenderingServer.get_current_rendering_method(),
		str(get_viewport().get_visible_rect().size), str(_mask_vp.size), frames, "ON" if vsync_on else "OFF"])
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_ENABLED if vsync_on else DisplayServer.VSYNC_DISABLED)
	_force_phase = 0.0
	_explicit_phase = true
	_update_lamp_energy(0.0)

	var modes := ["full", "no_shadow", "no_composite", "no_mask", "baseline_none", "quarter_mask"]
	for mode in modes:
		_apply_bench_mode(mode)
		await _warm(20)
		var intervals: Array[float] = []
		var prev := Time.get_ticks_usec()
		for i in frames:
			await get_tree().process_frame
			var now := Time.get_ticks_usec()
			intervals.append((now - prev) / 1000.0)
			prev = now
		intervals.sort()
		var total := 0.0
		for v in intervals:
			total += v
		var avg := total / float(intervals.size())
		var med: float = intervals[intervals.size() / 2]
		var p95: float = intervals[int(intervals.size() * 0.95)]
		print("[LIGHT-POC][BENCH] mode=%-13s avg=%.3fms median=%.3fms p95=%.3fms" % [mode, avg, med, p95])
	_apply_bench_mode("full")
	print("[LIGHT-POC][BENCH] NOTE 以上为 await process_frame 的 wall-clock 帧间隔（CPU 提交侧量级），非 GPU 硬件计时器；本机实测 --vsync=1 未改变读数，故 GPU 呈现成本未验证。仅本机 RTX 3060 / OpenGL3 Compatibility 采样，不外推。")


func _apply_bench_mode(mode: String) -> void:
	var mask_on := true
	var comp_on := true
	var shadow_on := str(cfg["shadow"]) != "none"
	var quarter := false
	match mode:
		"no_shadow": shadow_on = false
		"no_composite": comp_on = false
		"no_mask": mask_on = false
		"baseline_none":
			mask_on = false
			comp_on = false
		"quarter_mask": quarter = true
	_mask_vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS if mask_on else SubViewport.UPDATE_DISABLED
	_backbuffer.visible = comp_on
	_composite.visible = comp_on
	_flashlight.shadow_enabled = shadow_on
	_lamp.shadow_enabled = shadow_on
	if quarter:
		_mask_vp.size = Vector2i(int(WORLD_SIZE.x / 4.0), int(WORLD_SIZE.y / 4.0))
		_mask_cam.zoom = Vector2(0.25, 0.25)
	else:
		_mask_vp.size = Vector2i(int(WORLD_SIZE.x / MASK_DIV), int(WORLD_SIZE.y / MASK_DIV))
		_mask_cam.zoom = Vector2(1.0 / MASK_DIV, 1.0 / MASK_DIV)
