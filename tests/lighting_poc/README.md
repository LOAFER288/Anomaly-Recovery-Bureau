# S1-8 光照 PoC（T5-S1-LIGHT）

> 负责人：林绘澄（art-director）· Godot 4.8 stable（`4.8.stable.official.6b1d9928d`）· `gl_compatibility`（OpenGL 3.3）
> 目标：用最小可运行场景验证 `docs/art/visual-direction.md` §1.3 / §7.1 选定的光照路径——
> **离屏半分辨率 SubViewport 遮罩 + 全屏 canvas_item shader 量化 L0/L1/L2 + 手电锥形直画 + LightOccluder2D 遮挡 + 本地可访问性参数**。
> 边界：本文只记录**本机实测**结果，不作跨机/跨引擎承诺；`band` 玩法语义以服务端 `ArbVisibility.compute_band` 为准，shader 只做视觉。

## 1. 文件清单

| 文件 | 作用 |
|---|---|
| `lighting_poc.tscn` | 最小场景：`Node2D` 根 + `lighting_poc.gd`（子节点全部程序化构建） |
| `lighting_poc.gd` | 驱动/诊断/计时：建场景、建遮罩、采样回读、输出 `[LIGHT-POC]` 诊断与截图 |
| `shaders/composite_quantize.gdshader` | 全屏合成：`mask_tex`（ViewportTexture）+ `screen_tex`（BackBufferCopy）→ 三档量化 |
| `shaders/mask_base.gdshader` | 离屏遮罩底色：`base=0` 黑色 + `light()` 累加 2D 光源照明量 |
| `run_lighting_poc.sh` | 一键运行：`check`（headless 语法/逻辑）/ `diag`（窗口诊断）/ `bench`（计时）/ `shots` / `all` |
| `out/` | 运行时截图证据（`shot_*.png` 最终合成；`mask_*.png` 离屏遮罩 480x270） |

## 2. 架构（与 visual-direction §1.3 对应）

```
主视口（窗口 960x540，1:1）
  ├─ WorldLayer       地面/瓷砖/墙/玩家/L2观察目标/L1边缘目标/墙后目标/灯区目标（调色板 §1.1 纯色块）
  ├─ BackBufferCopy   copy_mode=VIEWPORT（把上面的场景拷进 screen_texture）
  └─ Composite        ColorRect + composite_quantize.gdshader（全屏 canvas_item shader）
                        m = 遮罩亮度；m<0.05 → L0 近黑+极暗轮廓；0.05..0.24 → L1 中性深灰剪影；≥0.24 → L2 全色
                        可访问性 uniform：brightness / contrast / vignette / grain（仅本地视觉）
离屏遮罩 MaskViewport（480x270 = 1/2 分辨率，Camera2D zoom 0.5 覆盖同一 960x540 世界）
  ├─ MaskBg           ColorRect(黑) + mask_base.gdshader：fragment 黑底，light() 里 LIGHT += LIGHT_COLOR*LIGHT_ENERGY
  ├─ Occluders×5      LightOccluder2D + OccluderPolygon2D（由 roomStatic 风格墙体线段 ax,ay,bx,by 生成 12px 厚四边形）
  ├─ Flashlight       PointLight2D：程序化锥形渐变贴图（角向 penumbra + 径向衰减），旋转节点=朝向；shadow_enabled
  └─ Lamp             PointLight2D：径向贴图荧光灯；energy 随闪烁相位 × flicker_amp（视觉）调制
```

- **手电锥形"直画"**：不依赖引擎 spot 角度参数——锥形（含 penumbra）烘焙进程序化贴图（256×256，`+X` 为锥中心），`texture_scale = range/128`，节点 `rotation = angle`。
- **遮挡**：原生 `LightOccluder2D`/`OccluderPolygon2D` + `PointLight2D.shadow_enabled`（`shadow_filter = PCF5`，可切 `none/pcf13`）。隐藏墙体阴影由引擎 2D 阴影完成，未自算射线。
- **量化位置**：只在合成 shader 做（不在 `light()` 里逐光源量化）。
- **契约**：`lighting_poc.gd` 里 `_server_band()` 调用 `res://game/shared/visibility.gd` 的 `compute_band()` 仅用于**对照打印**；shader 不读取任何 band 字段，闪烁相位/可访问性参数不进入 band 计算。

### 场景几何（默认参数，世界坐标 +X 右 / +Y 下）

| 名称 | 坐标 | 说明 |
|---|---|---|
| 玩家/手电 | (200, 300)，angle=0°，coneDeg=80°，range=360，penumbra=0.68 | 朝向可 `--angle=` 调 |
| 遮挡竖墙 | (430,150)–(430,420) | `roomStatic` 风格线段（含 4 条房间边界墙） |
| core 目标 | (340, 285) | 光锥核心，期望 L2（服务端 band 2） |
| penumbra 目标 | (359.35, 196.52) | 锥半影（-33°/190px），视觉 L1；服务端 band 2 → 视觉更保守 |
| shadow 目标 | (480, 300) | 墙后，期望 L0（服务端 band 0） |
| outside 目标 | (150, 140) | 锥外无光，期望 L0（服务端 band 0） |
| lamp 目标 | (120, 320) | 荧光灯弱光区，期望 L1（服务端 band 1） |
| 荧光灯 | (120, 440)，range=200，energy=0.60 | `kind=fluorescent`；闪烁探针在 (120, 400) |

## 3. 运行方式

```bash
# 语法门 + headless 逻辑自检（无显示环境也可跑；headless 渲染回读为空 → UNVERIFIED）
bash tests/lighting_poc/run_lighting_poc.sh check

# 窗口渲染诊断（需要显示会话；本机为 Windows 桌面会话 + RTX 3060）
bash tests/lighting_poc/run_lighting_poc.sh diag        # 产物：tests/lighting_poc/out/shot_default.png 等

# 分项计时（wall-clock 帧间隔）
bash tests/lighting_poc/run_lighting_poc.sh bench

# 额外角度/亮度截图
bash tests/lighting_poc/run_lighting_poc.sh shots
```

直接调用 Godot（runner 内已封装绝对路径，`GODOT_BIN` 可覆盖）：

```bash
<GODOT> --path . res://tests/lighting_poc/lighting_poc.tscn -- --tag=default
<GODOT> --path . res://tests/lighting_poc/lighting_poc.tscn -- --no-diag --angle=-40 --tag=angle_neg40
<GODOT> --path . res://tests/lighting_poc/lighting_poc.tscn -- --bench=120
```

### 参数（`--` 之后的用户参数）

| 参数 | 默认 | 含义 |
|---|---|---|
| `--angle=deg` | 0 | 手电朝向（度） |
| `--cone-deg=` / `--range=` / `--penumbra=` | 80 / 360 / 0.68 | 手电锥几何（PoC 里由本地参数代替服务端 `LightState`） |
| `--cutoff-l1=` / `--cutoff-l2=` | 0.05 / 0.24 | 遮罩亮度→L0/L1/L2 阈值（合成 shader uniform） |
| `--brightness=` / `--contrast=` | 1.0 / 1.0 | 可访问性：亮度/对比度（仅合成 shader，本地视觉） |
| `--flicker-amp=` | 1.0 | 可访问性：视觉闪烁振幅（0=关闭闪烁；不改灯权威/band） |
| `--flicker-phase=` | -1 | ≥0 时冻结闪烁波形（诊断用）；-1 为按 `Time` 动画 |
| `--shadow=none\|pcf5\|pcf13` | pcf5 | 原生 2D 阴影滤镜档位 |
| `--bench=N` | 0 | 分项计时采样帧数（>0 时进入 bench 模式） |
| `--no-diag` | — | 仅渲染 + 存图（配合自定义参数） |
| `--tag=name` | default | 截图文件名后缀 |

退出码：`0` 诊断/自检 PASS；`1` FAIL 或渲染异常；headless 场景运行返回 `0` 但打印 `RESULT UNVERIFIED_HEADLESS`（无渲染输出，不冒充通过）。

## 4. 本机实测结果（2026-12-19，Windows 桌面会话，`--path .` 窗口渲染）

环境（实测输出）：`display=Windows renderer=opengl3 method=gl_compatibility adapter=NVIDIA GeForce RTX 3060 Laptop GPU viewport=(960,540) mask_viewport=(480,270)`。

### 4.1 诊断输出摘录（默认参数，12 PASS / 0 FAIL）

```
[LIGHT-POC] PROBE name=core     world=(340.0,285.0) mask_px=(170,142) mask_lum=0.4045 visual_band=2 server_band=2 expect=2 comp_rgb=(0.231,0.659,0.557) comp_lum=0.5606 comp_chroma=0.4275 PASS
[LIGHT-POC] PROBE name=penumbra world=(359.4,196.5) mask_px=(179,98)  mask_lum=0.1603 visual_band=1 server_band=2 expect=1 comp_rgb=(0.298,0.298,0.298) comp_lum=0.2980 comp_chroma=0.0000 PASS [NOTE 视觉<服务端band:保守]
[LIGHT-POC] PROBE name=shadow   world=(480.0,300.0) mask_px=(240,150) mask_lum=0.0000 visual_band=0 server_band=0 expect=0 comp_rgb=(0.035,0.055,0.051) comp_lum=0.0505 comp_chroma=0.0196 PASS
[LIGHT-POC] PROBE name=outside  world=(150.0,140.0) mask_px=(75,70)   mask_lum=0.0000 visual_band=0 server_band=0 expect=0 comp_rgb=(0.035,0.055,0.051) comp_lum=0.0505 comp_chroma=0.0196 PASS
[LIGHT-POC] PROBE name=lamp     world=(120.0,320.0) mask_px=(60,160)  mask_lum=0.1305 visual_band=1 server_band=1 expect=1 comp_rgb=(0.188,0.188,0.188) comp_lum=0.1882 comp_chroma=0.0000 PASS
[LIGHT-POC] ASSERT l1_neutral_gray chroma=0.0000 PASS | l2_keeps_anomaly_hue chroma=0.4275 PASS
[LIGHT-POC] ASSERT l0_near_black max_lum=0.0505 PASS
[LIGHT-POC] SHADOW probe=shadow_with_shadows:0.0000 without_shadows:0.0874 (without>cutoff_l1=0.050 ⇒ 墙体阴影确实阻挡光线) PASS
[LIGHT-POC] FLICKER lamp_core(120,400): amp=1.0 wave0=0.3701 wave1=0.2407 delta=0.1294 | amp=0.0 wave0=0.3701 wave1=0.3701 delta=0.0000 | bands_stable_at_wave1=true PASS
[LIGHT-POC] A11Y brightness 1.0→1.4 core_lum 0.5606→0.7875 PASS | contrast 1.0→1.4 penumbra_lum 0.2980→0.2196 PASS
[LIGHT-POC] RESULT PASS (12 PASS / 0 FAIL) tag=default
```

逐条对应验收点：

| 验收点 | 证据（实测值） | 结论 |
|---|---|---|
| 半分辨率离屏遮罩合成 | `mask_viewport=(480,270)`；`world (340,285) → mask_px (170,142)` | 通过（1/2 分辨率、坐标对齐） |
| 三档量化 L0/L1/L2 | core 0.4045→L2；penumbra 0.1603→L1；shadow/outside 0.0000→L0 | 通过 |
| 手电锥形直画 | 锥形贴图 + 旋转；`shot_default.png` / `mask_default.png` | 通过（见 out/ 截图） |
| LightOccluder2D 遮挡 | 开阴影 0.0000 vs 关阴影 0.0874（同一探针） | 通过（阴影确实来自原生 occluder） |
| L1 中性深灰不带异常色 | penumbra/lamp 合成 chroma=0.0000（r=g=b） | 通过 |
| 异常禁区色仅 L2 可见 | core 合成 chroma=0.4275（青/洋红保留） | 通过 |
| L0 近黑 | L0 合成亮度 0.0505（且仅极暗轮廓） | 通过 |
| 可访问性：闪烁振幅 | amp=1：wave0 0.3701→wave1 0.2407（Δ0.1294）；amp=0：0.3701→0.3701（Δ0） | 通过 |
| 闪烁/调节不改 band | `bands_stable_at_wave1=true`；视觉档位=`server_band` 对照（见下） | 通过 |
| 可访问性：亮度/对比度 | brightness 1.0→1.4：已定档像素 0.5606→0.7875；contrast 1.0→1.4：0.2980→0.2196 | 通过 |
| 朝向参数化 | `--angle=-40` / `--angle=25` 截图（`out/shot_angle_*.png`） | 通过 |

**视觉档位 vs 服务端 `ArbVisibility.compute_band` 对照**（同一份墙线段/观察者/光源状态）：
core 2=2；shadow 0=0；outside 0=0；lamp 1=1；penumbra 视觉 1 < 服务端 2 —— **视觉比授权更保守（少显示），不越权**；PoC 的 PASS 规则为"视觉 > 服务端 band 即 FAIL"。

截图（`out/`，可复跑重建）：`shot_default.png` / `mask_default.png`（默认）、`shot_angle_neg40.png`（-40°）、`shot_angle_pos25_bright125.png`（+25°、brightness 1.25）。

### 4.2 分项计时（`run_lighting_poc.sh bench`，120 帧/模式，wall-clock 帧间隔）

```
[LIGHT-POC][BENCH] ENV adapter=NVIDIA GeForce RTX 3060 Laptop GPU renderer=opengl3 method=gl_compatibility window=(960,540) mask=(480,270) frames=120 vsync=OFF
mode=full          avg=0.497ms median=0.479ms p95=0.603ms
mode=no_shadow     avg=0.477ms median=0.432ms p95=0.653ms
mode=no_composite  avg=0.482ms median=0.464ms p95=0.653ms
mode=no_mask       avg=0.384ms median=0.363ms p95=0.497ms
mode=baseline_none avg=0.352ms median=0.334ms p95=0.432ms
mode=quarter_mask  avg=0.510ms median=0.498ms p95=0.616ms
```

**如实说明（重要）**：
- 上表测的是 `await process_frame` 的 **wall-clock 帧间隔（CPU 提交侧量级）**，**不是 GPU 硬件计时**。本机再跑 `--bench=120 --vsync=1` 读数基本一致（0.50ms 量级）→ 说明该采样口径无法反映 GPU 呈现成本。
- **结论仅限**：本机 RTX 3060 / OpenGL 3.3 Compatibility / 960x540 / 1/2 遮罩下，CPU 侧每帧提交开销为亚毫秒量级，各消融模式差异（~0.1ms）小于该口径的噪声/调度波动；`quarter_mask` 未见更低（噪声内），故**不宣称** GPU 侧分辨率收益。
- **未验证**：GPU 各 pass 的分项耗时（离屏遮罩 pass / 原生 2D 阴影 PCF5 vs PCF13 / 合成 pass / BackBufferCopy）——本机未找到可直接读取的 GPU 硬件计时器入口；`docs/art/visual-direction.md` §7.1 的 2ms/1ms/0.5ms 预算数字**仍为未实测，不承诺**。需要 GPU 计时工具（如 RenderDoc / Nsight / 引擎内 GPU timestamp）的机器再补测。
- 工程侧接入真实世界（更多 occluder、4 光源、全屏分辨率、更多实体）后的开销须重新实测。

## 5. 已验证 / 未验证

**已验证（本机窗口渲染实测）**
- Godot 4.8 `gl_compatibility` 下可用：`SubViewport`(480x270) + `Camera2D(zoom=0.5, 居中)` 映射 960x540 世界；`ViewportTexture` 作为 shader `sampler2D`；`BackBufferCopy(copy_mode=VIEWPORT)` + `hint_screen_texture` 在 `canvas_item` shader 中可读到合成前画面。
- `PointLight2D` + 自定义 `canvas_item light()`（`LIGHT += LIGHT_COLOR.rgb * LIGHT_ENERGY`）在遮罩 SubViewport 内生效、多光源累加；`Light2D` 贴图强度按 **RGB** 采样（alpha 不参与），故锥形/径向强度写入 RGB。
- 原生阴影：`LightOccluder2D` + `OccluderPolygon2D(四边形)` + `PointLight2D.shadow_enabled=true` / `shadow_filter=PCF5` 确实投射墙体阴影并可被遮挡（开/关对照见 4.1）。
- 合成 shader 三档量化、L1 纯中性灰（去色）、L2 保留异常色、L0 近黑；亮度/对比度/闪烁振幅作为本地 uniform/光源能量参数生效且不改档位。
- `--headless --check-only` 语法门退出码 0；headless 场景运行能完成场景构建与 `compute_band` 逻辑自检（`logic_check=PASS`），但 `viewport_readback=empty` → 打印 `UNVERIFIED_HEADLESS`。

**未验证 / 已知限制**
- headless 无渲染回读（引擎 dummy 渲染器）；headless 运行会打印一条引擎级 `ERROR: Parameter "t" is null (texture_remove_from_texture_atlas)` 噪声日志（dummy 渲染器纹理图集清理，退出码仍为 0，不影响窗口渲染结果）。
- GPU 分项耗时、vsync 下的帧呈现节奏（见 4.2）。
- 仅测了 `gl_compatibility`（项目设定）；`forward_plus`/`mobile`、Web 导出、4K/低配机、4 光源 + 大量 occluder + 全分辨率遮罩的压力场景未测。
- 真实工程接入点未接：`roomStatic` 线段解码为 occluder、`topologyChanged` 增量、`LightState` 30Hz 下发/远端插值、`visibilityChanged` 时序（PoC 用本地常量/参数替代）。
- 精灵/LOD/反光层/贴花/VFX 未纳入本 PoC（仅纯色块场景层）。
- penumbra 区域视觉效果为 L1，而服务端 `compute_band` 对锥内按硬角度判 L2（视觉保守，不越权）——真实接入时如希望视觉档位与授权完全一致，由服务端 band 决定数据下发，视觉边界仍由遮罩阈值控制，属可接受偏差。

## 6. 需要工程侧配合的接口点（PoC 消费的数据形态）

1. **墙体线段 → occluder**：`roomStatic { roomSeed, units:"world_units", origin, cellSize, walls: PackedVector2Array(ax,ay,bx,by 成对), blocksSight }`；PoC 用 `WALL_SEGMENTS` 常量同构（5 段：4 边界 + 1 竖墙），客户端一次性生成 `OccluderPolygon2D`（12px 厚四边形）；拓扑变化需 `topologyChanged` 增量事件（未在 PoC 验证）。服务端可见性裁剪用同一份线段；客户端 occluder 只做视觉。
2. **光源状态**：`LightState { id, x, y, angle, coneDeg, range, on, intensity, kind }`——PoC 里手电用本地 `--angle/--cone-deg/--range/--penumbra`，灯用常量；接入时锥贴图/`texture_scale`/`rotation` 与 `energy` 取服务端权威字段（`facingBand` 绝不作为光锥几何来源）。
3. **band 时序**：PoC 只在诊断里调用 `ArbVisibility.compute_band()` 做对照；真实客户端由服务端随状态下发 band（L0 不下发实体数据），shader/screen 层不做 band 判定，也不得在 L2 字段到达前呈现细节。
4. **可访问性参数**：`brightness/contrast/flicker_amp` 只留在本地 `RendererSettings` → shader uniform / 本地光源视觉能量；不进协议、不改灯权威/band/闪烁相位机制输入（与 `docs/art/visual-direction.md` §6.3 一致）。
5. **剪影**：PoC 未涉及 `silhouetteId`/`identityMark`（L1 为遮罩去色灰阶的通用剪影效果）；六手势/徽记二值化可辨性由 S1-11 另行验证。

## 7. 引擎实测备注（供 engine-reference 归档参考）

- `canvas_item` 的 `light()` 可用输出变量是 `LIGHT`（`+=` 累加）；**不存在** `DIFFUSE_LIGHT` / `ATTENUATION`（写这两个会 shader 编译报错）。
- `gl_compatibility` 下 `ColorRect` 等**默认材质不受 2D 光照影响**（探针实测：黑色底色不同 shader 时恒为原色）；必须给受光底面挂自定义 `canvas_item` shader 并在 `light()` 里累加。
- `PointLight2D.texture` 强度取 **RGB** 通道（探针：RGB=1、A 渐变 → 输出恒 1），alpha 不参与衰减；`texture_scale` 缩放贴图实际像素尺寸（半径 = 贴图半宽 × `texture_scale`）。
- `SubViewport` 内 `Camera2D.zoom` 为放大倍率：要显示 960x540 世界到 480x270 视口，用 `zoom=Vector2(0.5, 0.5)` 且 `position=(480,270)`。
