# game/client/view — S2 视觉模块（光照层 + 灰盒世界绘制器）

> 负责人：林绘澄（art-director）· Sprint2 · T6-S2-VIEW · Godot 4.8 stable / `gl_compatibility`
> 来源：把 S1-8 光照 PoC（`tests/lighting_poc/`，12 PASS）整合为客户端可直接实例化调用的视觉模块，并新增灰盒世界绘制器。
> 边界：本目录**只做视觉**。玩法 `band` 以服务端 `ArbVisibility.compute_band` 逐 tick 下发为准；可访问性参数只在本地；不引入任何外部图片/字体。

| 文件 | 职责 |
|---|---|
| `lighting_layer.tscn` / `lighting_layer.gd` | `ArbLightingLayer`（`CanvasLayer`, `layer=10`）：离屏半分辨率遮罩 + 全屏量化合成 + occluder/光源生命周期 + 可访问性参数 |
| `graybox_draw.gd` | `ArbGrayboxDraw`（`Node2D`, layer 0）：灰盒地图/撤离区/异常物品/玩家（徽记+姿态+六手势）/敌人（alertBand）的程序化 `_draw()` |
| `shaders/composite_quantize.gdshader` | 全屏合成：`mask`（ViewportTexture）+ `screen`（BackBufferCopy）→ L0/L1/L2 三档量化（阈值/增益与 PoC 实测标定一致） |
| `shaders/mask_base.gdshader` | 遮罩底色：`base=0` 黑底 + `light()` 以 `LIGHT += LIGHT_COLOR.rgb * LIGHT_ENERGY` 累加 |
| 验证 | `tests/view_poc/`（窗口渲染断言 50 条 + 截图）；`docs/art/visual-direction.md` §7.1「S2 视觉模块实测」 |

---

## 1. 节点结构

```
<客户端世界节点> (Node2D, canvas layer 0)
  ├─ ArbGrayboxDraw               world space；必须位于 LightingLayer 之下（layer 0 即可，靠后为佳）
  ├─ 其它世界层（可选）            同样在 layer 0，会被一起量化
  ├─ ArbLightingLayer (CanvasLayer, layer = 10)
  │    ├─ MaskViewport  (SubViewport, 主视口 1/2 分辨率, UPDATE_ALWAYS, disable_3d)
  │    │    ├─ MaskCamera (Camera2D: position=center, zoom = mask_size / view_size)
  │    │    ├─ MaskBg     (ColorRect + mask_base.gdshader 受光底面)
  │    │    ├─ Occluders  (LightOccluder2D ← configure() 的 walls)
  │    │    └─ Lights     (PointLight2D ← set_lights()；mirror_fake 额外带一个 `_ghost` 副光)
  │    ├─ BackBufferCopy (copy_mode = VIEWPORT, rect = 主视口)
  │    └─ Composite      (ColorRect 铺满主视口 + composite_quantize.gdshader)
  └─ HUD / UI（建议放 layer >= 20）  在合成层之上，不被三档量化（HUD 保持可读）
```

- 子节点全部在 `_ready()` 内**程序化创建**（`lighting_layer.tscn` 只有根节点 + 脚本）。
- `BackBufferCopy` + `Composite` 必须在**同一个 CanvasLayer 内**（本模块实测：在 layer=10 的 CanvasLayer 里 `COPY_MODE_VIEWPORT` 能正确拷贝 layer 0 已绘制的世界；Composite 之后绘制的 HUD 层级不受影响）。
- 遮罩 `SubViewport` 的相机与主相机的**可见世界矩形一致**：`zoom = mask_size / view_size`，中心 = `center`。
- 主视口尺寸变化（窗口 resize）由 `get_viewport().size_changed` 自动同步遮罩分辨率（取主视口 1/2，`round`）。

---

## 2. 调用时序

```gdscript
# ---- 进房：roomStatic 到达（含 walls 线段）→ 一次性建 occluder ----
lighting.configure({
    "rooms": rooms_from_map,            # 仅存档（本模块不绘制房间）
    "walls": walls_pairs,               # [[ax,ay,bx,by], ...] 或 [{ax,ay,bx,by}]；门洞 = 线段断口
    "colliders": colliders,             # 仅存档（灰盒绘制用）
    "size": {"min_x": 24, "min_y": 24, "max_x": 936, "max_y": 516},
    "wall_thickness": 12.0,             # 可选，缺省 12
})

# ---- 每帧（或与 30Hz 快照同频）----
lighting.set_view(camera.position, main_viewport_size / camera.zoom)   # 主相机世界中心 + 可见世界尺寸
lighting.set_lights(state.lights_as_array)                             # 服务端 LightState 原样（angle 为弧度）
graybox.set_view_model(vm)                                             # 每快照一次（vm 见 §4）

# ---- 切图 / topologyChanged：再次 configure（清旧 occluder 重建，即时生效）----
lighting.configure(new_map_static)

# ---- 可访问性设置变化（本地，不进协议）----
lighting.set_a11y({"brightness": 1.0, "contrast": 1.0, "flicker_amp": 1.0})
```

- 三个 setter（`configure` / `set_lights` / `set_view`）**在节点进树前也可调用**：内部暂存，`_ready()` 时应用。
- `set_lights` 是**全量刷新**（按 `id` 增/改/删）：同一 `id` 原地更新属性；消失的 `id` 立即释放节点；`on=false` → 该灯能量 0、节点隐藏。
- `set_view` 与主相机必须同步调用（本模块不读主相机；主相机 zoom 变化时 `view_size = 主视口尺寸 / zoom`）。
- 想冻结/回放视觉时间（截图、测试）：`set_time_sec(t)`；恢复自增：`resolve_time()`。

---

## 3. 字段契约

### 3.1 `configure(map_static)`

| 字段 | 类型 | 说明 |
|---|---|---|
| `walls` | `Array<Array>` 或 `Array<Dictionary>` | 世界坐标墙体线段 `[ax,ay,bx,by]` 或 `{ax,ay,bx,by}`；`+X 右 / +Y 下`；门洞 = 线段断口（**不要**把门洞补上）；每条线段 → 厚 `wall_thickness`（缺省 12）四边形 → 一个 `LightOccluder2D` |
| `wall_thickness` | float，可选 | 缺省 `12.0`（世界像素）。**正式接入请传 `wall_thickness: 16`（与 `roomStatic.colliders` 同厚 16）**；缺省 12 仅适用于 `tests/view_poc` 自生成 quads 的场景 |
| `blocksSight` | bool，可选 | 缺省 `true`；`false` 时不建 occluder（诊断用，全部透光） |
| `rooms` / `colliders` / `size` | — | 仅存档，本模块不使用（房间/碰撞体绘制归 `graybox_draw`） |

- 与 `wall_quads` 的关系：线段 → 沿方向外扩 `half`、垂直外扩 `half` 的四边形；`graybox_draw` 的 `colliders` 用**同一公式**生成 AABB 即可与 occluder 零偏差（`tests/view_poc/view_poc.gd::_wall_quads()` 是参考实现）。
- **正式接入：`configure({..., "wall_thickness": 16})`** —— `roomStatic.colliders` 厚度为 16，occluder 用同厚才能与灰盒 `colliders` 零偏差（`tests/view_poc` 自生成 quads 用 12 只是测试场景约定，正式客户端不要沿用缺省 12）。厚度只影响 occluder 四边形与遮挡边界，不影响三档阈值。
- 可多次调用：先移除旧 occluder 节点再重建（同帧内 `remove_child` + `queue_free`，不受延迟释放影响）。

### 3.2 `set_lights(lights, angle_in_degrees := false)`

每项字段（缺省值见 `KIND_DEFAULTS`）：

| 字段 | 说明 |
|---|---|
| `id` | 必填；按 id 复用/释放节点（`mirror_fake` 的副光 id 为 `<id>_ghost`，不计入 `get_light_ids()`） |
| `x`, `y` | 世界坐标 |
| `angle` | **弧度**，与 `ArbVisibility.compute_band` 的 `LightState.angle` 同一约定：`0 = +X 右`，`+PI/2 = +Y 下`。若某条记录带 `angleDeg`（度）则以它为准；或整体传 `angle_in_degrees = true` 把 `angle` 当度。 |
| `coneDeg` | 仅 `flashlight` 使用（`5..360`；`>=358` 退化为全向径向）；`0`/缺省 → 全向 |
| `range` | 世界像素半径；`texture_scale = range / 128` |
| `on` | 缺省 `true`；`false` → 能量 0 且节点隐藏 |
| `intensity` | 缺省：flashlight 1.0 / fluorescent 0.60 / emergency 0.50 / mirror_fake 0.55 |
| `kind` | **正式集合：`"flashlight"` \| `"fluorescent"` \| `"emergency"`**（见下方 §3.2.1）。`"mirror_fake"` / 协议别名 `"fake"` 仅保留给 standalone 测试/演示（等价）；未知值按 `fluorescent` 径向处理 |

### 3.2.1 正式 kind 集合与 P6（主理人拍板）—— 假光源对外伪装为 `fluorescent`

- **正式 payload 只会出现 `flashlight` / `fluorescent` / `emergency` 三种 kind。**
- 灰盒规格 **P6**：镜苔的假光源在对外 payload 里映射为 **`kind = "fluorescent"`**（服务端内部仍记 fake 用于 AI/优先级，不在 payload 暴露）。因此正式接入时本模块**收不到 `mirror_fake`**——假光源以普通 `fluorescent`（例如 160u / 0.6 / 全向）参数到达。
- 所以：**视觉不得靠 `kind` 做「这是假的」标记**。`fluorescent` 路径只按传入数据画（任意 `x/y/range/intensity`，**不要求必须在房间中心，也不要求是整间房的顶灯**），无任何"假光"特殊处理；欺骗性来自位置/参数本身（贴在墙角/走廊的灯、"看起来像灯的光"），由服务端数据与设计侧承担（对应 visual-direction §1.3「线索而非标签」）。
- `mirror_fake` / `fake` 只用于 `tests/view_poc` 的 standalone 演示与协议兼容：它额外画一个偏移副光"重影"（仅对比度/能量分布差异，不是发光标记），实测与 `fluorescent` 一样能挖开黑暗（0.6127 vs 0.4662，都到 L2），且其重影不对称（对称两侧差 0.053 vs `fluorescent` 0.008）。**正式客户端不要发送 `mirror_fake`。**

各 kind 的视觉行为：

| kind | 贴图 | 颜色 | 阴影 | 闪烁 | 备注 |
|---|---|---|---|---|---|
| `flashlight` | 程序化锥形（角向 penumbra 0.68 + 径向 `(1-d)^1.5`），节点 `rotation = angle` | `#c8e0d8` | 开 | 无 | 锥形/射程全部来自数据；**绝不用 `facingBand` 推光锥** |
| `fluorescent` | 径向 `(1-d)^1.5` | `#c8e0d8` | 开 | **有**（见 §6） | 顶灯；**只按数据画**：任意 `x/y/range/intensity` 都接受（不要求居中）。P6 后镜苔假光源也以本 kind 到达（见 §3.2.1） |
| `emergency` | 径向 | `#d32f2f`（应急红） | 开 | 无 | 低范围；**注意红色亮度只占能量的 ≈0.32**（见 §7） |
| `mirror_fake` / `fake` | 径向 ×2：主光 + 偏移 `(13, -7)`、半径 ×0.82、能量 ×0.5 的**副光「重影」** | `#b9cdc7`（略偏冷青白） | 开 | 无 | **仅 standalone 测试/演示**（P6：正式 payload 的假光源是 `fluorescent`，见 §3.2.1）。按真实光源处理：参与遮罩累加、参与三档、被 occluder 遮挡；不给身份发光标记、不带身份色；重影只是光斑形状偏移（L2 细节里才能感到"不对劲"） |

> 只按传入数据画：不推导 on/off、不改强度、不做 band 判定。服务端 `LightState` 里镜苔假光源必须在 `lights` 里（协议 `kind="fake"`），本模块才会画。

### 3.3 `set_a11y(params)`

| 参数 | 缺省 | 作用点 | 说明 |
|---|---|---|---|
| `brightness` | 1.0（夹 0.5–2.0） | 合成 shader `uniform brightness` | 对**已定档**的像素做后置提亮（L0 也被提亮但仍近黑：实测 ×1.4 后 L0 帧亮度 < 0.10） |
| `contrast` | 1.0（夹 0.5–2.0） | 合成 shader `uniform contrast` | 同上，作用在已定档像素 |
| `flicker_amp` | 1.0（夹 0–1） | 荧光灯 `energy = base × (1 − flicker_amp × 0.35 × wave)` | `0` → 视觉能量恒定（无闪烁）。**只降视觉振幅**，不改灯 `on/off`、不改 band |

- 三个参数**都不进遮罩**：遮罩值与档位判定与可访问性参数无关（实测 `brightness 1.4 + contrast 1.4 + flicker_amp 0` 下档位仍为 `[2,1,0]`）。
- 闪烁相位（`wave_at(t)`）只参与荧光灯视觉能量；不进协议、不进任何机制、不作为任何判定输入。**关闭闪烁不会改变可玩信息**（视觉档位随闪烁只降不升，最保守）。

### 3.4 其它 API（查询 / 诊断）

```gdscript
set_time_sec(t: float) -> void      # 冻结视觉时间（闪烁相位）；之后不自增
resolve_time() -> void              # 恢复每帧自增
set_cutoffs(l1: float, l2: float)   # 高级/诊断：L0/L1 与 L1/L2 阈值，缺省 0.05 / 0.24（PoC 标定值，非必要不要改）
set_shadows_enabled(enabled: bool)  # 诊断/降级路径：开关原生 2D 阴影（缺省 true）
is_built() -> bool
get_view_state() -> Dictionary      # {center, view_size, mask_size, screen_size, zoom}
world_to_screen(world: Vector2) -> Vector2   # 世界 → 主视口像素（与 set_view 约定一致）
get_mask_image() -> Image           # 回读离屏遮罩（诊断/测试；headless 为空图）
get_light_ids() -> Array            # 当前存活光源 id
get_occluder_count() -> int
get_wall_quads() -> Array           # configure 生成的四边形（PackedVector2Array）
static wave_at(t: float) -> float   # 纯函数闪烁波形（0..1）
```

---

## 4. `graybox_draw.set_view_model(vm)` 契约

```gdscript
vm = {
  "self_id": "s_01",
  "map": {
    "rooms": [{"id","x","y","w","h","kind"}],          # kind: corridor/archive/lab/extraction/…（决定地面基调，均低对比）
    "colliders": [{"x","y","w","h"}],                  # 墙体/障碍 AABB（建议由 walls 线段同公式生成，与 occluder 一致）
    "extraction": {"x","y","w","h","open": false},     # 撤离区；open=true → 红色脉动（本地时间驱动，纯视觉）
  },
  "players": [{"id","x","y","angle"?,"silhouetteId","facingBand","identityMark","band","carrying"?}],
  "enemies": [{"id","x","y","alertBand"?,"band","silhouetteId"?,"facingBand"?}],
  "items":   [{"id","x","y","surface"?,"band"}],
  "mission"?: {"progress","required","extractionOpen","countdown"},   # 本绘制器只把 extractionOpen 当 extraction.open 的兜底，不画 HUD
}
```

- `players` / `enemies` / `items` 既接受 **Array**，也接受 **以 id 为键的 Dictionary**（缺 `id` 时自动补键）。
- `mission.extractionOpen` 仅作兜底：`map.extraction.open` 优先（当前实现只看 `extraction.open`）。
- **不传 `band` 的实体按 `band = 1`（最保守）处理；`band <= 0` 不画。**

### 4.1 band 语义边界（视觉只保守、不越权）

| band | 允许画的 | 禁止画的 |
|---|---|---|
| 0 | 不画（服务端也不下发） | 任何东西 |
| 1 | 中性灰（`#b9c0be` 系）剪影 / 轮廓、`identityMark` 形状徽记、facing 朝向楔 | 颜色身份、`surface` 类型细节、`carrying`、`alertBand` 差异、异常色 |
| 2 | 全部：自己冷青 / 队友淡青灰 / 异常物品表面色（洋红+青）/ 携带包 / 敌人 alertBand 轮廓 | 真实规则/类型标签（协议本就不给） |

- **实体的 band 由服务端给，灰盒绘制器只据此选"画多少"**；画面还再经遮罩三档（`mask < 0.05` → L0、`< 0.24` → L1 灰、其余 L2 全色）。两者是两把锁：`band=1` 的实体即使站在 L2 亮区，也只会画成中性灰；`band=2` 的实体站在暗处依然被遮成 L0/L1（视觉保守于授权）。
- 敌人：`alertBand` 只在 `band == 2` 时读取（0 静止 / 1 警觉 / 2 追猎三套剪影）；`band < 2` 一律画通用"似人非人"剪影，不泄露警觉度。
- 异常物品 `surface`（L2）：`metal` / `paper` / `glass` / `ceramic` / `fabric` 五种表面 + 未知非空 → 异常菱形；空/缺省 或 `band<2` → 中性灰空心菱形占位。L2 物品有 <1px 的缓慢漂移（§3.4 允许的低强度线索，纯视觉）。

### 4.2 玩家剪影（`silhouetteId`）

- 约定：`facingBand` `0..7` → `dir = (cos(b*PI/4), sin(b*PI/4))`（`0=+X 右`，递增朝 `+Y 下`），与服务端 `silhouette_server._facing_band = round(angle/(PI/4)) % 8` 一致。**只表达剪影朝向**。
- 朝向表现：头部「朝向楔」（小三角，形状非颜色）；`pose_down` 整体沿朝向躺倒；`gesture_look/gesture_point` 的箭头臂指向朝向。
- 未知键回退 `pose_stand`（不崩、不泄露）。

| 键 | 轮廓（全部大几何，L1 中性灰二值化后保留） |
|---|---|
| `pose_stand` | 头 + 躯干 + 双腿 + 自然下垂双臂 |
| `pose_down` | 沿朝向躺倒的长躯干 + 头（带朝向楔）+ 摊开不对称双臂 + 双腿 |
| `pose_trapped` | 蜷缩小身体 + 四面围困栏杆（框架轮廓） |
| `gesture_stop` | 停：双臂水平外展成大 **T**（两端圆手） |
| `gesture_follow` | 跟我走：单臂垂直高举过头 + 方形手掌 |
| `gesture_danger` | 危险：头顶上方独立的双臂交叉大 **X** |
| `gesture_ok` | 我没事：举起的手画成大**圆环**（OK 环） |
| `gesture_rescue` | 需救援：双臂垂直上举（双竖条 + 双手） |
| `gesture_look` / `gesture_point` | 照这边：单臂沿朝向前伸 + **大箭头** |

### 4.3 身份徽记 `identityMark ∈ {1,2,3,4}`（非颜色形状，正交字段）

| 值 | 形状 | 尺寸（世界 px） |
|---|---|---|
| 1 | 圆 | 半径 5.4 |
| 2 | 三角（上尖下平） | 宽 15.2 × 高 13 |
| 3 | 方 | 13.2 × 13.2 |
| 4 | 横杠 | 16 × 5.2 |
| 0 / 缺省 | 不画（自己不带徽记） | — |

- 锚点：`MARK_OFFSET = (-26, -40)`，即实体坐标的**左肩外侧上方**（屏幕系固定偏移，不随朝向/姿态旋转）。
- **任何姿态/手势下持续叠加**：所有手势/姿态几何都在锚点区域（`x∈[-35.5,-16.5], y∈[-49.5,-30.5]`）之外——`gesture_rescue` 左臂、`gesture_danger` 左臂端、`gesture_ok` 圆环、`gesture_look` 箭头（任意朝向下）均不遮蔽或粘连徽记；锚点右缘 `x+8` 不碰头部（头左缘在 `x=-8`，间隔 ≥10px）。
- 徽记颜色 = 该实体剪影色（L1 下与剪影同为中性灰亮形，靠形状而非颜色区分）；L2 队友与自己的徽记同色。

### 4.4 自己的绘制

- `id == self_id` → 冷青 `#8fded0`（L2）并画朝向楔；`identityMark` 若给了也会画（正常为 0）。
- 队友：`band==2` → 淡青灰 `#c8e0d8` + `carrying` 非空时在背后画携带包；`band<=1` → 中性灰 `#b9c0be`（无携带包、无颜色）。
- 敌人：暗剪影 `#101615`（不描边、不发光）——L2 下在亮地板上是"暗形"，L1 下仍为暗灰中性形。

---

## 5. 视觉语义（与 `docs/art/visual-direction.md` §1.3 一致，PoC 实测标定）

- 遮罩值 `m = 光源色亮度 × energy × 径向/角向衰减`（多光源 `LIGHT +=` 加性线性累加，实测两灯 0.4+0.4 在交点 = 0.62 ✓）。
- `m < 0.05` → **L0**：`l0_tint×0.30 + scene×0.02`（近黑 + 极暗轮廓暗示；实测帧亮度 ≈0.044）。
- `0.05 ≤ m < 0.24` → **L1**：`vec3(clamp(lum×0.60, 0, 0.30))` 纯中性灰（实测 chroma = 0.0000；剪影灰 0.298 vs 地板灰 0.192）。
- `m ≥ 0.24` → **L2**：原样输出场景色（实测异常色 chroma = 0.4275，队友淡青灰 chroma = 0.0941）。
- 量化只在合成 shader 做（不在 `light()` 里逐光源阈值化）。
- 墙体遮挡：原生 `LightOccluder2D` + `PointLight2D.shadow_enabled`（PCF5, smooth 2.0）。实测：墙后探针开阴影 0.0000 / 关阴影 0.2197。

---

## 6. 性能注意

- **贴图**：径向贴图 1 张（256²）共享；锥形贴图按 `coneDeg` 缓存（1° 粒度，最多几十张；生成一次 65k 像素循环 ~ 几十 ms，**不要每帧传不同的小数 `coneDeg`**，否则缓存膨胀）。
- **`set_lights` 每次全量刷新属性**（≤8 盏灯的属性赋值，廉价）；只有 id 集合变化才创建/释放 `PointLight2D`。**请保持 `id` 稳定**，不要每帧换 id。
- **`set_view_model` 只保存引用 + `queue_redraw()`**；`_draw()` 约 150–300 个 draw 调用（房间地砖棋盘是大头，约 200 个矩形）。仅当存在「L2 物品（微漂移）」或「撤离区 open（脉动）」时逐帧重绘；否则只有 vm 变更时重绘一次。
- **窗口 resize** 触发 `_sync_viewport()`：改遮罩分辨率 + zoom + 合成 rect，不重建节点。
- 实测环境：Windows 桌面会话 / RTX 3060 Laptop / OpenGL 3.3 Compatibility / 960×540 / 遮罩 480×270。**GPU 分项耗时仍未验证**（沿用 S1-8 结论：仅 CPU 提交侧亚毫秒量级）；4 光源 + 大量 occluder 的压力场景、低配机、`forward_plus`/Web 未测。
- 降级路径（只动视觉，不动 band 语义与可访问性基线）：①遮罩 1/2→1/3→1/4（改 `MASK_DIV`）；②`set_shadows_enabled(false)`；③减少 occluder 数。

---

## 7. 引擎实测备注（供工程侧/文档归档）

- **遮罩亮度 = 光源颜色亮度 × energy**：遮罩受光底面 `LIGHT += LIGHT_COLOR.rgb * LIGHT_ENERGY`，合成时再取 `dot(rgb, LUMA)`。`COL_LIGHT #c8e0d8` 的亮度 ≈ **0.860**，所以 `fluorescent intensity=0.62` 的灯芯遮罩 ≈ **0.533**（不是 0.62）；`emergency` 红 `#d32f2f` 的亮度只有 ≈ **0.321**，同样 `intensity` 下对遮罩的贡献只有白光的三分之一——**要拿到 L2（≥0.24）红芯，`intensity` 需 ≈ 1.2 以上**（验证场景用 1.4 → 芯 0.41、L2 红池半径约 58px @ range 170）。多光源直接相加（无夹取，>1 也可）。
- `BackBufferCopy(COPY_MODE_VIEWPORT)` 放在 `CanvasLayer(layer=10)` 内可正确拷贝 layer 0 已绘制的世界；同一 CanvasLayer 内其后的 `Composite` 覆盖在 layer 0 之上、layer≥20 的 HUD 又在其上（验证场景实测：世界被量化、合成帧可回读）。
- `canvas_item` 的 `light()` 只有 `LIGHT` 可写；`gl_compatibility` 下默认材质不受 2D 光照，受光底面必须挂自定义 `light()` shader（沿用 S1-8）。
- `PointLight2D.texture` 强度取 RGB（alpha 不参与）；`texture_scale = range / 128`（256² 贴图半径 128）。
- `SubViewport.get_texture().get_image()` 在窗口渲染下可回读（480×270）；**headless 为空**。
- `Camera2D.zoom > 1` 放大（看到更少世界）；遮罩相机在 2× 主相机缩放下 `zoom ≈ 1`（1 mask px = 1 世界 px），遮罩边界与屏幕边界实测对齐误差 **0.25 世界 px**（见 `tests/view_poc/README.md` 对齐断言）。
- 闪烁相位约定（`wave_at(t)`）：`t=1.0714286` → wave=0（能量=base）；`t=0.3571429` → wave=1（能量=0.65×base）。

---

## 8. 与工程侧对接清单（下一轮正式客户端接入点）

1. `roomStatic.walls`（`PackedVector2Array` 成对 `ax,ay,bx,by`）→ 直接 `configure({... "walls": raw_pairs})`（`PackedVector2Array` 也可按 `w[i], w[i+1] …` 转成数组）。**门洞保持断口**，客户端不要自行补墙——occluder 与 `graybox_draw` 的 `colliders` 用同一份线段生成。**正式接入传 `wall_thickness: 16`（与 `roomStatic.colliders` 同厚 16）；缺省 12 仅适用于 `tests/view_poc` 自生成 quads。**
2. `LightState` 数组（`protocol.FIELD_LIGHT` 七字段 + `kind`）→ 直接 `set_lights`；`angle` 弧度、`coneDeg` 度。**正式 kind 集合 = `flashlight` / `fluorescent` / `emergency`**（P6：镜苔假光源在 payload 里是 `fluorescent`，视觉不做"假"标记，见 §3.2.1；`mirror_fake`/`fake` 仅 standalone 测试）。**本地手电朝向可预测**：把预测后的 `angle` 放进本地玩家那条 `LightState` 即可；远端走你们的插值。`fluorescent` 接受任意 `x/y/range/intensity`（不要求房间中心）。
3. 每帧 `set_view(camera.position, visible_world_size)`；`visible_world_size = 主视口像素尺寸 / camera.zoom`（若主相机固定 960×540、zoom=1 即 `(960,540)`）。
4. band 逐客户端裁剪在服务端完成；客户端把收到的实体拼成 `vm`（L1 只有 stub 字段 → `graybox_draw` 自动只画灰剪影；L2 带 `surface`/`carrying`/`alertBand`）。
5. 可访问性设置存本地 `RendererSettings`，变化时调 `set_a11y`；**不要**把这三个字段塞进任何协议消息。
6. HUD 放 layer ≥ 20；若 HUD 需要风格化滤镜，请自行在 HUD 层做，不要塞进本模块的合成 shader（那是世界量化层）。
