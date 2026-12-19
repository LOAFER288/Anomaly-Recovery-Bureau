class_name ArbLightingLayer
extends CanvasLayer
## lighting_layer.gd — S2 视觉模块：光照层（CanvasLayer, layer=10）
##
## 职责：把 S1-8 光照 PoC（tests/lighting_poc/）整合成客户端可直接实例化调用的稳定模块。
##   主屏幕（客户端的灰盒/实体/地面）
##     └─ 本 CanvasLayer(layer=10)
##          ├─ BackBufferCopy(copy_mode=VIEWPORT)   把此刻屏幕（含 layer 0 的世界绘制）拷进 screen_texture
##          ├─ Composite  (ColorRect + composite_quantize.gdshader)  采样 mask + screen → L0/L1/L2 三档量化
##          └─ MaskViewport (SubViewport, 主视口 1/2 分辨率)
##               ├─ MaskCamera (Camera2D, position=center, zoom=mask_size/view_size)
##               ├─ MaskBg     (ColorRect + mask_base.gdshader: 黑底 + light() 累加光源)
##               ├─ Occluders  (LightOccluder2D ← configure() 的 walls)
##               └─ Lights     (PointLight2D ← set_lights())
##
## 契约（不得违背，详见 game/client/view/README.md）：
##   - 只按传入数据画；不推导玩法 band、不读 Time 做机制、不写任何游戏状态。
##   - band 玩法语义以服务端 ArbVisibility.compute_band 为准；本模块只做「连续光照 + 三档视觉边界」。
##   - 可访问性参数（brightness/contrast/flicker_amp）只在本地：改 shader uniform / 本地光源视觉能量；
##     不改灯 on/off 权威、不改 band；flicker_amp=0 时视觉能量恒定；闪烁相位不进任何机制。
##   - 视觉档位只允许比服务端 band 更保守（更暗/更少），不得更宽松。
##
## 调用时序（详见 README.md）：
##   进房首包 roomStatic → configure(map_static)（可多次调用：切图/拓扑变化重建）
##   每帧（或 30Hz）→ set_view(center, view_size) + set_lights(lights)
##   可访问性设置变化 → set_a11y({brightness, contrast, flicker_amp})
##   诊断/测试可显式 set_time_sec(t) 冻结闪烁相位
## 注意：configure / set_lights / set_view 在节点进树（_ready）之前调用也可（内部暂存，进树后生效）。

const SHADER_MASK: Shader = preload("res://game/client/view/shaders/mask_base.gdshader")
const SHADER_COMPOSITE: Shader = preload("res://game/client/view/shaders/composite_quantize.gdshader")

## 遮罩 SubViewport 相对主视口的分辨率（1/2）。
const MASK_DIV: float = 2.0
## 墙体线段 → occluder 四边形的默认厚度（世界像素）。
const WALL_THICKNESS: float = 12.0
## 可访问性 flicker_amp=1 且波峰时荧光灯视觉能量降幅（仅视觉）。
const FLICKER_DEPTH: float = 0.35
## 程序化贴图尺寸（半径 = TEX_SIZE * 0.5）。
const TEX_SIZE: int = 256
const TEX_RADIUS: float = 128.0
## 手电锥形贴图的角向内核比例（inner = half * penumbra）。
const CONE_PENUMBRA: float = 0.68
## 径向贴图衰减指数（与 PoC 一致）。
const RADIAL_FALLOFF: float = 1.5

const COL_LIGHT: Color = Color("c8e0d8")        # 荧光青白：手电/荧光灯
const COL_EMERGENCY: Color = Color("d32f2f")    # 应急红（全局最高饱和警示色）
const COL_MIRROR: Color = Color("b9cdc7")       # 镜苔假光源：略偏冷的青白（只做色温微差，不做身份标记）

const CUTOFF_L1: float = 0.05
const CUTOFF_L2: float = 0.24

## 各 kind 的缺省值（字段缺省时使用；显式数据永远优先）。
const KIND_DEFAULTS: Dictionary = {
	"flashlight": {"range": 300.0, "coneDeg": 60.0, "intensity": 1.0},
	"fluorescent": {"range": 180.0, "coneDeg": 0.0, "intensity": 0.60},
	"emergency": {"range": 140.0, "coneDeg": 0.0, "intensity": 0.50},
	"mirror_fake": {"range": 180.0, "coneDeg": 0.0, "intensity": 0.55},
}

## mirror_fake 的观感处理：主光 + 偏移的弱「重影」副光。
## 只改变光斑形状/能量分布（不自然偏移），不做发光标记、不带身份色，不在 L1 给出可辨身份线索。
const MIRROR_GHOST_OFFSET: Vector2 = Vector2(13.0, -7.0)
const MIRROR_GHOST_SCALE: float = 0.82
const MIRROR_GHOST_ENERGY: float = 0.5

var _built: bool = false
var _mask_vp: SubViewport
var _mask_cam: Camera2D
var _mask_bg: ColorRect
var _mask_mat: ShaderMaterial
var _occluders_root: Node2D
var _lights_root: Node2D
var _occluders: Array[LightOccluder2D] = []
var _backbuffer: BackBufferCopy
var _composite: ColorRect
var _composite_mat: ShaderMaterial

var _wall_quads: Array = []            # Array[PackedVector2Array]
var _lights: Dictionary = {}           # id -> {main, ghost, kind, base, on}

var _radial_tex: ImageTexture
var _cone_cache: Dictionary = {}       # key -> ImageTexture

# 视图状态
var _center: Vector2 = Vector2(480.0, 270.0)
var _view_size: Vector2 = Vector2(960.0, 540.0)

# 视觉/可访问性状态
var _time_sec: float = 0.0
var _external_time: bool = false
var _flicker_amp: float = 1.0
var _brightness: float = 1.0
var _contrast: float = 1.0
var _cutoff_l1: float = CUTOFF_L1
var _cutoff_l2: float = CUTOFF_L2
var _shadows_enabled: bool = true

# 进树前的暂存（允许先调 API 再 add_child）
var _pending_map: Dictionary = {}
var _map_pending: bool = false
var _pending_lights: Array = []
var _lights_pending: bool = false
var _pending_angle_deg: bool = false


func _init() -> void:
	layer = 10


func _ready() -> void:
	if not get_viewport().size_changed.is_connected(_on_viewport_resized):
		get_viewport().size_changed.connect(_on_viewport_resized)
	_ensure_built()
	_sync_viewport()
	_apply_composite_params()
	if _map_pending:
		var m: Dictionary = _pending_map
		_map_pending = false
		_pending_map = {}
		configure(m)
	if _lights_pending:
		var ls: Array = _pending_lights
		var deg: bool = _pending_angle_deg
		_lights_pending = false
		_pending_lights = []
		set_lights(ls, deg)
	_apply_composite_params()
	_update_dynamic_energy()


func _process(delta: float) -> void:
	if _external_time:
		return
	_time_sec += delta
	_update_dynamic_energy()


# ====================================================================== 公开 API

## configure(map_static) —— 按静态地图重建墙体遮挡体（可多次调用：切图 / topologyChanged）。
## map_static = {
##   rooms: [{id, x, y, w, h, kind}]      # 仅存档，光照层不据此绘制（灰盒绘制由 graybox_draw 负责）
##   walls: [{ax, ay, bx, by}] 或 [[ax, ay, bx, by], ...]    # 世界坐标线段，+X 右 / +Y 下；门洞 = 线段断口
##   colliders: [{x, y, w, h}]            # 仅存档（灰盒绘制用），光照层不用
##   size: {min_x, min_y, max_x, max_y}   # 仅存档
##   wall_thickness?: float               # 缺省 12.0
##   blocksSight?: bool                   # 缺省 true；false 时不生成 occluder（全部透光，仅诊断用）
## }
func configure(map_static: Dictionary) -> void:
	if not _ensure_built():
		_pending_map = map_static.duplicate(true)
		_map_pending = true
		return
	_build_occluders(map_static)


## set_lights(lights, angle_in_degrees=false) —— 全量刷新光源（按 id 增/改/删，即时生效）。
## 每项：{id, x, y, angle, coneDeg, range, on, intensity, kind}（服务端 LightState 原样即可）。
##   angle：**弧度**（与 ArbVisibility.compute_band 的 LightState.angle 同一约定：0=+X 右，+PI/2=+Y 下）。
##          每项也可用 "angleDeg" 字段（度）覆盖；或整体传 angle_in_degrees=true 把 angle 当度。
##   kind ：正式集合 = "flashlight"（锥形）| "fluorescent"（径向顶灯，细微闪烁；接受任意 x/y/range/intensity，
##          不要求居中；P6：镜苔假光源对外 payload 就是 fluorescent，视觉不做「假」标记）
##          | "emergency"（应急红，低范围）。
##          "mirror_fake" / 协议别名 "fake" 仅保留给 standalone 测试/演示（= 径向 + 偏移副光「重影」，按真实光源参与
##          遮罩与三档）；正式客户端不要发送。未知 kind 按 fluorescent 径向处理。
## 只按传入数据画：不推导 on/off、不改强度、不做玩法判定、不按 kind 给「真实性」做任何视觉标记。
## 正式 kind 集合：flashlight / fluorescent / emergency（P6：镜苔假光源 payload kind = fluorescent）；
## mirror_fake / fake 仅 standalone 测试用。
func set_lights(lights: Array, angle_in_degrees: bool = false) -> void:
	if not _ensure_built():
		_pending_lights = lights.duplicate(true)
		_lights_pending = true
		_pending_angle_deg = angle_in_degrees
		return
	_apply_lights(lights, angle_in_degrees)


## set_view(center, view_size) —— 主相机世界中心 + 可见世界尺寸（世界单位）。
## 遮罩 SubViewport 的 Camera2D 同步：zoom = mask_size / view_size，使遮罩与屏幕映射到同一世界矩形。
func set_view(center: Vector2, view_size: Vector2) -> void:
	_center = center
	if view_size.x > 1.0 and view_size.y > 1.0:
		_view_size = view_size
	if _built:
		_sync_viewport()


## set_a11y({brightness, contrast, flicker_amp}) —— 本地可访问性参数（缺省 1.0）。
##   brightness / contrast → 合成 shader uniform（只改本地画面）；flicker_amp ∈ [0,1] → 荧光灯视觉能量振幅。
## 不改灯 on/off、不改 band、不进协议；flicker_amp=0 时视觉能量恒定。
func set_a11y(params: Dictionary) -> void:
	_brightness = clampf(float(params.get("brightness", _brightness)), 0.5, 2.0)
	_contrast = clampf(float(params.get("contrast", _contrast)), 0.5, 2.0)
	_flicker_amp = clampf(float(params.get("flicker_amp", _flicker_amp)), 0.0, 1.0)
	if _built:
		_apply_composite_params()
		_update_dynamic_energy()


## set_time_sec(t) —— 显式指定视觉时间（秒），用于诊断/截图/测试冻结闪烁相位；调用后本模块不再自增时间。
## 闪烁相位仅参与荧光灯视觉能量调制，绝不进入任何机制。
func set_time_sec(t: float) -> void:
	_time_sec = t
	_external_time = true
	if _built:
		_update_dynamic_energy()


## resolve_time() —— 恢复内部自增时间（每帧 +delta）。
func resolve_time() -> void:
	_external_time = false


## set_cutoffs(l1, l2) —— 高级/诊断：L0/L1、L1/L2 的遮罩亮度阈值（缺省 0.05 / 0.24，S1-8 PoC 标定值）。
func set_cutoffs(l1: float, l2: float) -> void:
	_cutoff_l1 = clampf(l1, 0.0, 1.0)
	_cutoff_l2 = clampf(l2, l1, 1.0)
	if _built:
		_apply_composite_params()


## set_shadows_enabled(enabled) —— 诊断/降级路径：关闭或恢复原生 2D 阴影遮挡（默认 true）。
func set_shadows_enabled(enabled: bool) -> void:
	_shadows_enabled = enabled
	for id in _lights.keys():
		var e: Dictionary = _lights[id]
		(e["main"] as PointLight2D).shadow_enabled = enabled
		if e["ghost"] != null:
			(e["ghost"] as PointLight2D).shadow_enabled = enabled


# ---------------------------------------------------------------------- 查询 / 诊断辅助（只读）

func is_built() -> bool:
	return _built


func get_view_state() -> Dictionary:
	var screen_size: Vector2 = get_viewport().get_visible_rect().size if is_inside_tree() else Vector2.ZERO
	var ms: Vector2i = _mask_vp.size if _built else Vector2i.ZERO
	return {
		"center": _center,
		"view_size": _view_size,
		"mask_size": ms,
		"screen_size": screen_size,
		"zoom": Vector2(float(ms.x) / maxf(_view_size.x, 1.0), float(ms.y) / maxf(_view_size.y, 1.0)),
	}


## world_to_screen(world) —— 世界坐标 → 主视口像素坐标（与当前 set_view 约定一致；仅供调试/测试对齐检查）。
func world_to_screen(world: Vector2) -> Vector2:
	if not is_inside_tree():
		return Vector2.ZERO
	var screen_size: Vector2 = get_viewport().get_visible_rect().size
	return (world - _center) / _view_size * screen_size + screen_size * 0.5


## get_mask_image() —— 回读离屏遮罩（诊断/测试用）。headless 下为空图。
func get_mask_image() -> Image:
	if not _built:
		return null
	return _mask_vp.get_texture().get_image()


## get_light_ids() —— 当前存活的光源 id（不含 mirror_fake 的副光节点）。
func get_light_ids() -> Array:
	return _lights.keys()


func get_occluder_count() -> int:
	return _occluders.size()


func get_wall_quads() -> Array:
	return _wall_quads.duplicate()


# ====================================================================== 内部：构建

func _ensure_built() -> bool:
	if _built:
		return true
	if not is_inside_tree():
		return false
	_build()
	return true


func _build() -> void:
	if _built:
		return
	# ---- 离屏遮罩 SubViewport ----
	_mask_vp = SubViewport.new()
	_mask_vp.name = "MaskViewport"
	_mask_vp.size = Vector2i(480, 270)
	_mask_vp.disable_3d = true
	_mask_vp.transparent_bg = false
	_mask_vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	_mask_vp.gui_disable_input = true
	add_child(_mask_vp)

	_mask_cam = Camera2D.new()
	_mask_cam.name = "MaskCamera"
	_mask_cam.position = _center
	_mask_cam.zoom = Vector2(0.5, 0.5)
	_mask_vp.add_child(_mask_cam)

	_mask_mat = ShaderMaterial.new()
	_mask_mat.shader = SHADER_MASK
	_mask_bg = ColorRect.new()
	_mask_bg.name = "MaskBg"
	_mask_bg.color = Color(1, 1, 1, 1)
	_mask_bg.position = Vector2.ZERO
	_mask_bg.size = Vector2(960, 540)
	_mask_bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_mask_bg.material = _mask_mat
	_mask_vp.add_child(_mask_bg)

	_occluders_root = Node2D.new()
	_occluders_root.name = "Occluders"
	_mask_vp.add_child(_occluders_root)

	_lights_root = Node2D.new()
	_lights_root.name = "Lights"
	_mask_vp.add_child(_lights_root)

	# ---- 主视口合成：BackBufferCopy + 全屏 ColorRect（同一 canvas，位于本 CanvasLayer） ----
	_backbuffer = BackBufferCopy.new()
	_backbuffer.name = "BackBufferCopy"
	_backbuffer.copy_mode = BackBufferCopy.COPY_MODE_VIEWPORT
	_backbuffer.rect = Rect2(Vector2.ZERO, Vector2(960, 540))
	add_child(_backbuffer)

	_composite_mat = ShaderMaterial.new()
	_composite_mat.shader = SHADER_COMPOSITE
	_composite = ColorRect.new()
	_composite.name = "Composite"
	_composite.color = Color(1, 1, 1, 1)
	_composite.position = Vector2.ZERO
	_composite.size = Vector2(960, 540)
	_composite.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_composite.material = _composite_mat
	add_child(_composite)
	# 必须在 MaskViewport 进树后绑定 ViewportTexture
	_composite_mat.set_shader_parameter("mask_tex", _mask_vp.get_texture())
	_built = true
	_apply_composite_params()


func _apply_composite_params() -> void:
	if _composite_mat == null:
		return
	_composite_mat.set_shader_parameter("cutoff_l1", _cutoff_l1)
	_composite_mat.set_shader_parameter("cutoff_l2", _cutoff_l2)
	_composite_mat.set_shader_parameter("brightness", _brightness)
	_composite_mat.set_shader_parameter("contrast", _contrast)


func _on_viewport_resized() -> void:
	if _built:
		_sync_viewport()


func _sync_viewport() -> void:
	if not is_inside_tree():
		return
	var vp_size: Vector2 = get_viewport().get_visible_rect().size
	var ms := Vector2i(maxi(1, int(round(vp_size.x / MASK_DIV))), maxi(1, int(round(vp_size.y / MASK_DIV))))
	if _mask_vp.size != ms:
		_mask_vp.size = ms
	_mask_cam.position = _center
	_mask_cam.zoom = Vector2(float(ms.x) / _view_size.x, float(ms.y) / _view_size.y)
	# 受光底面覆盖当前可见世界（略大一圈，避免边缘漏底）
	_mask_bg.position = _center - _view_size * 0.5 - Vector2(64.0, 64.0)
	_mask_bg.size = _view_size + Vector2(128.0, 128.0)
	# 合成层铺满主视口
	_composite.position = Vector2.ZERO
	_composite.size = vp_size
	_backbuffer.rect = Rect2(Vector2.ZERO, vp_size)


# ====================================================================== 内部：occluder（configure）

func _build_occluders(map_static: Dictionary) -> void:
	_clear_occluders()
	_wall_quads.clear()
	var thickness: float = float(map_static.get("wall_thickness", WALL_THICKNESS))
	var blocks: bool = bool(map_static.get("blocksSight", true))
	var walls: Array = map_static.get("walls", [])
	var half: float = thickness * 0.5
	for w in walls:
		var ax: float = 0.0
		var ay: float = 0.0
		var bx: float = 0.0
		var by: float = 0.0
		if w is Array and w.size() >= 4:
			ax = float(w[0])
			ay = float(w[1])
			bx = float(w[2])
			by = float(w[3])
		elif w is Dictionary:
			ax = float(w.get("ax", 0.0))
			ay = float(w.get("ay", 0.0))
			bx = float(w.get("bx", 0.0))
			by = float(w.get("by", 0.0))
		else:
			continue
		var a := Vector2(ax, ay)
		var b := Vector2(bx, by)
		if a.distance_to(b) < 0.001:
			continue
		var dir: Vector2 = (b - a).normalized()
		var n: Vector2 = Vector2(-dir.y, dir.x) * half
		var ext: Vector2 = dir * half
		var quad := PackedVector2Array([a - ext + n, b + ext + n, b + ext - n, a - ext - n])
		_wall_quads.append(quad)
		if not blocks:
			continue
		var occ := LightOccluder2D.new()
		var poly := OccluderPolygon2D.new()
		poly.polygon = quad
		poly.closed = true
		occ.occluder = poly
		occ.occluder_light_mask = 1
		_occluders_root.add_child(occ)
		_occluders.append(occ)


func _clear_occluders() -> void:
	for occ in _occluders:
		if is_instance_valid(occ):
			if occ.get_parent() != null:
				occ.get_parent().remove_child(occ)
			occ.queue_free()
	_occluders.clear()


# ====================================================================== 内部：光源（set_lights）

func _normalize_kind(k: String) -> String:
	match k:
		"flashlight":
			return "flashlight"
		"emergency":
			return "emergency"
		"mirror_fake", "fake":
			return "mirror_fake"
		"fluorescent":
			return "fluorescent"
		_:
			return "fluorescent"


func _apply_lights(lights: Array, angle_in_degrees: bool) -> void:
	var seen: Dictionary = {}
	for item in lights:
		if not (item is Dictionary):
			continue
		var L: Dictionary = item
		var id: String = str(L.get("id", ""))
		if id == "":
			continue
		seen[id] = true
		_upsert_light(id, L, angle_in_degrees)
	for id in _lights.keys():
		if not seen.has(id):
			_free_light(id)
	_update_dynamic_energy()


func _free_light(id: String) -> void:
	if not _lights.has(id):
		return
	var e: Dictionary = _lights[id]
	_drop_node(e["main"])
	if e["ghost"] != null:
		_drop_node(e["ghost"])
	_lights.erase(id)


func _drop_node(n) -> void:
	if n == null:
		return
	var node: Node = n
	if is_instance_valid(node):
		if node.get_parent() != null:
			node.get_parent().remove_child(node)
		node.queue_free()


func _new_point_light(node_name: String) -> PointLight2D:
	var pl := PointLight2D.new()
	pl.name = node_name
	pl.shadow_filter = Light2D.SHADOW_FILTER_PCF5
	pl.shadow_filter_smooth = 2.0
	pl.shadow_enabled = _shadows_enabled
	pl.energy = 0.0
	_lights_root.add_child(pl)
	return pl


func _upsert_light(id: String, L: Dictionary, angle_in_degrees: bool) -> void:
	var kind: String = _normalize_kind(str(L.get("kind", "fluorescent")))
	var e: Dictionary = _lights.get(id, {})
	if not e.is_empty() and str(e["kind"]) != kind:
		# kind 变化：重建节点（含/不含 mirror 副光节点）
		_free_light(id)
		e = {}
	if e.is_empty():
		var main: PointLight2D = _new_point_light("L_" + id)
		var ghost = null
		if kind == "mirror_fake":
			ghost = _new_point_light("L_" + id + "_ghost")
		e = {"main": main, "ghost": ghost, "kind": kind, "base": 0.0, "on": true}
		_lights[id] = e

	var main: PointLight2D = e["main"]
	var ghost = e["ghost"]
	var d: Dictionary = KIND_DEFAULTS[kind]
	var x: float = float(L.get("x", 0.0))
	var y: float = float(L.get("y", 0.0))
	var rng: float = maxf(float(L.get("range", float(d["range"]))), 1.0)
	var on: bool = bool(L.get("on", true))
	var base: float = float(L.get("intensity", float(d["intensity"])))
	var ang_rad: float = float(L.get("angle", 0.0))
	if angle_in_degrees:
		ang_rad = deg_to_rad(ang_rad)
	if L.has("angleDeg"):
		ang_rad = deg_to_rad(float(L["angleDeg"]))

	main.position = Vector2(x, y)
	main.visible = on
	main.shadow_enabled = _shadows_enabled
	match kind:
		"flashlight":
			var cone: float = clampf(float(L.get("coneDeg", float(d["coneDeg"]))), 5.0, 360.0)
			if cone >= 358.0:
				main.texture = _radial()
				main.rotation = 0.0
			else:
				main.texture = _cone_texture(cone)
				main.rotation = ang_rad
			main.texture_scale = rng / TEX_RADIUS
			main.color = COL_LIGHT
		"fluorescent":
			main.texture = _radial()
			main.rotation = 0.0
			main.texture_scale = rng / TEX_RADIUS
			main.color = COL_LIGHT
		"emergency":
			main.texture = _radial()
			main.rotation = 0.0
			main.texture_scale = rng / TEX_RADIUS
			main.color = COL_EMERGENCY
		"mirror_fake":
			main.texture = _radial()
			main.rotation = 0.0
			main.texture_scale = rng / TEX_RADIUS
			main.color = COL_MIRROR
			if ghost != null:
				var g: PointLight2D = ghost
				var off: Vector2 = Vector2(x, y) + MIRROR_GHOST_OFFSET
				var off_any = L.get("ghostOffset", null)
				if off_any is Vector2:
					off = Vector2(x, y) + (off_any as Vector2)
				g.position = off
				g.visible = on
				g.shadow_enabled = _shadows_enabled
				g.texture = _radial()
				g.rotation = 0.0
				g.texture_scale = (rng * MIRROR_GHOST_SCALE) / TEX_RADIUS
				g.color = COL_MIRROR
	e["base"] = base
	e["on"] = on


# ====================================================================== 内部：闪烁 / 视觉能量

## 视觉闪烁波形（关键帧式跳变 + 缓慢包络），纯视觉函数：不读 Time、不写状态、不进机制。
static func wave_at(t: float) -> float:
	var slow: float = 0.5 + 0.5 * sin(t * TAU * 0.7)
	var tick: float = 1.0 if fmod(t * 9.0, 1.0) < 0.82 else 0.55
	return clampf(slow * tick, 0.0, 1.0)


func _update_dynamic_energy() -> void:
	if not _built:
		return
	var wave: float = wave_at(_time_sec)
	for id in _lights.keys():
		var e: Dictionary = _lights[id]
		var main: PointLight2D = e["main"]
		var base: float = float(e["base"])
		var on: bool = bool(e["on"])
		var kind: String = str(e["kind"])
		var energy: float = 0.0
		if on:
			energy = base
			if kind == "fluorescent":
				# 可访问性：flicker_amp=0 → 视觉能量恒定（不改服务端灯权威/band）
				energy = base * (1.0 - _flicker_amp * FLICKER_DEPTH * wave)
		main.energy = maxf(energy, 0.0)
		if e["ghost"] != null:
			(e["ghost"] as PointLight2D).energy = maxf(energy * MIRROR_GHOST_ENERGY, 0.0)


# ====================================================================== 内部：程序化贴图（不引入外部图片）

func _radial() -> ImageTexture:
	if _radial_tex == null:
		_radial_tex = _make_radial_texture(TEX_SIZE, RADIAL_FALLOFF)
	return _radial_tex


func _cone_texture(cone_deg: float) -> ImageTexture:
	var key: String = str(int(round(cone_deg * 2.0)))
	if not _cone_cache.has(key):
		_cone_cache[key] = _make_cone_texture(TEX_SIZE, cone_deg, CONE_PENUMBRA)
	return _cone_cache[key]


func _make_radial_texture(tex_size: int, falloff_pow: float) -> ImageTexture:
	var img: Image = Image.create(tex_size, tex_size, false, Image.FORMAT_RGBA8)
	var c: float = (tex_size - 1) * 0.5
	var r: float = float(tex_size) * 0.5
	for y in tex_size:
		for x in tex_size:
			var d: float = Vector2(x - c, y - c).length() / r
			var a: float = pow(clampf(1.0 - d, 0.0, 1.0), falloff_pow)
			img.set_pixel(x, y, Color(a, a, a, 1.0))
	return ImageTexture.create_from_image(img)


func _make_cone_texture(tex_size: int, cone_deg: float, penumbra: float) -> ImageTexture:
	# 程序化锥形渐变：+X 为锥中心；角向 penumbra（inner=penumbra*half → half 渐隐）+ 径向衰减；RGB 承载强度（alpha=1）
	var img: Image = Image.create(tex_size, tex_size, false, Image.FORMAT_RGBA8)
	var c: float = (tex_size - 1) * 0.5
	var r: float = float(tex_size) * 0.5
	var half: float = deg_to_rad(cone_deg * 0.5)
	var inner: float = half * penumbra
	for y in tex_size:
		for x in tex_size:
			var dx: float = (x - c) / r
			var dy: float = (y - c) / r
			var dist: float = sqrt(dx * dx + dy * dy)
			var v: float = 0.0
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
