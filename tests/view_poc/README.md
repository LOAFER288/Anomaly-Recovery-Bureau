# S2 视觉模块验证（tests/view_poc）· T6-S2-VIEW

> 负责人：林绘澄（art-director）· Godot 4.8 stable（`4.8.stable.official.6b1d9928d`）· `gl_compatibility`（OpenGL 3.3）
> 目的：用**伪造的 `view_model` + `lights`**（不需要服务端/模拟层）在 960×540 多房间灰盒小地图上，对
> `game/client/view/lighting_layer.{tscn,gd}` 与 `graybox_draw.gd` 做**真实窗口渲染**断言（采样离屏遮罩 + 合成帧像素，不靠肉眼/不靠打印）。
> 结果：**53 PASS / 0 FAIL**（`bash tests/view_poc/run_view_poc.sh diag`，exit 0）。
> 说明：场景中 `lamp_mirror` 用 `kind="mirror_fake"` 仅作 standalone 演示（P6：正式 payload 的假光源是 `kind="fluorescent"`，见 §4 C 的 `formal_*` 三条断言）。
> 边界：只记录**本机实测**，不外推；`band` 玩法语义以服务端 `ArbVisibility.compute_band` 为准，本场景只验证视觉层。

## 1. 文件

| 文件 | 作用 |
|---|---|
| `view_poc.tscn` / `view_poc.gd` | 独立验证场景：`Node2D` 根 → `MainCamera`(Camera2D，模拟客户端主相机) + `Graybox`(ArbGrayboxDraw, layer 0) + `LightingLayer`(CanvasLayer 10) |
| `run_view_poc.sh` | 一键运行：`diag`（窗口断言 + 截图）/ `check`（语法门 + headless 冒烟）/ `shots`（`--no-diag` 截图）/ `all` |
| `out/` | 运行时截图与遮罩回读（`.gitignore` 已忽略 `out/`，可复跑重建） |

## 2. 运行方式

```bash
# 窗口渲染断言 + 截图（需桌面会话；本机 Windows + RTX 3060）—— PASS→exit 0 / FAIL→exit 1
bash tests/view_poc/run_view_poc.sh diag

# 仅语法门（--headless --check-only，三个脚本）+ headless 场景冒烟（打印 UNVERIFIED_HEADLESS，退出 0）
bash tests/view_poc/run_view_poc.sh check

# --no-diag 截图模式（默认全景 + mask，不跑断言）
bash tests/view_poc/run_view_poc.sh shots
```

直接调用（`GODOT_BIN` 可覆盖脚本内绝对路径）：

```bash
<GODOT> --path . res://tests/view_poc/view_poc.tscn -- --tag=default        # diag
<GODOT> --path . res://tests/view_poc/view_poc.tscn -- --no-diag --tag=shots
```

参数：`--no-diag`（只渲染存图）；`--tag=name`（日志标签）。退出码：`0` 全部断言 PASS；`1` 有 FAIL 或回读为空；headless 退出 0 但打印 `UNVERIFIED_HEADLESS`（**不冒充通过**）。

## 3. 场景（伪造数据）

世界 960×540（+X 右 / +Y 下），2×2 房间 + 四处 48px 门洞 + 封死暗室；墙体 13 段（外边界 4 + 内隔墙 8 + x=760 封死竖隔墙 1，厚 12px）；3 个箱体 collider。
`map_static.walls` 与 `vm.map.colliders` 由**同一公式**（`_wall_quads()`）生成 → 灰盒绘制与 occluder 零偏差。

| 房间 | 范围 | 光照 |
|---|---|---|
| archive（archive） | (24,24) 420×216 | 荧光灯 `lamp_archive` (150,120) range 260 **intensity 0.62** → L2 芯（半径≈107）+ L1 环；自玩家手电 `fl_self` (110,160) 朝向 0rad、cone 60°、range 200 |
| lab（lab） | (444,24) 492×216 | 无顶灯（暗）；只有 **`lamp_mirror`（mirror_fake）**(620,130) range 180 intensity 0.55 → 假光源挖开黑暗 |
| hall（corridor） | (24,240) 420×276 | 弱荧光 `lamp_hall` (224,380) range 400 **intensity 0.20** → 整片 L1（手势/徽记演示区） |
| extract（extraction） | (444,240) 492×276 | 左室：应急红 `lamp_emergency` (720,360) range 170 **intensity 1.4**（红芯遮罩 0.41）+ 撤离区矩形 (560,290,170,130)；右室（x>766）：**封死暗室**（L0） |

`_vm_overview()`（主视图）：自己 `p_self`（冷青，pose_stand，朝向 0，band 2）；队友 `p_2` (205,85) pose_stand 朝向 6 徽记 2 band 2 carrying=[…]；`p_3` (330,195) `gesture_danger` 朝向 2 徽记 3 **band 1**；`p_4` (315,55) `pose_down` 朝向 0 徽记 4 **band 1**；敌人 `e_1` (95,65) **band 2 alertBand 2**（追猎）；物品 `item_core` (205,140) metal band 2、`item_glass` (632,175) glass band 2、`item_l1` (60,215) **band 1 无 surface**；`mission{progress 1/3, extractionOpen}`。

`_vm_sheet()`（手势/姿态/徽记演示表，**全 band 1**，位于 hall 的 L1 区，仅 `lamp_hall` 一盏灯）：
- row A y=312：4 个 `pose_stand` + `identityMark` 1/2/3/4（x=110/162/214/266）
- row B y=410：`gesture_stop`(76) / `gesture_follow`(132) / `gesture_danger`(188) / `gesture_ok`(244) / `gesture_rescue`(300) / `gesture_look`(368)
- row C：`pose_down`(150,484) / `pose_trapped`(260,486)（行距 ≥18px，徽记与上一行不重叠）

探针（世界坐标）：

| 名称 | 坐标 | 期望 | 说明 |
|---|---|---|---|
| core | (205,140) | L2 | 荧光 L2 芯 + 手电锥内；异常物品 metal 中心 |
| l1_item | (60,215) | L1 | 荧光 L1 环、手电锥外；band=1 物品 |
| p4 | (315,55) | L1 | 队友 pose_down（band 1） |
| p3_head / p3_floor | (330,171) / (310,171) | L1 / L1 | 队友头部（中性灰）与旁侧地板（对比度基线） |
| p2_head | (205,61) | L2 | 队友 L2 头部（保留冷青灰） |
| l0_far | (420,50) | L0 | 灯照不到的远处 |
| l0_sealed | (850,350) | L0 | 封死暗室 |
| shadow | (782,372) | L0（开阴影） | 隔墙后、应急灯几何覆盖内 |
| mirror / mirror_ring | (620,130) / (730,130) | L2 / L1 | 镜苔假光源芯 / L1 环 |
| lamp_archive | (150,120) | ≈0.527 | 荧光灯芯（闪烁/能量标定；= 0.62 × lum(#c8e0d8)=0.860 × 0.992） |
| emergency | (720,360) | L2 | 应急红芯（mask 0.413 = 1.4 × lum(#d32f2f)=0.321 × 0.992） |
| extract | (690,350) | L2 | 撤离区内（闭：灰斜纹；开：红脉动） |
| extra | (850,350) | 动态 | 新增临时光源落点（封死暗室） |

## 4. 断言清单（53 条，全部真实窗口渲染采样）

**A · 三档量化 / 颜色边界 / L1 剪影（11 条）**

| # | 断言 | 判据 | 实测 |
|---|---|---|---|
| 1 | `quantize_l2_core` | core mask ∈ [0.24, ∞) → 档位 2 | mask 0.7225 → L2 PASS |
| 2 | `quantize_l1_item` | l1_item → 档位 1 | mask 0.1866 → L1 PASS |
| 3 | `quantize_l1_pose` | p4 → 档位 1 | mask 0.0953 → L1 PASS |
| 4 | `quantize_l0_far` | l0_far → 档位 0 | mask 0.0000 → L0 PASS |
| 5 | `quantize_l0_sealed` | l0_sealed → 档位 0 | mask 0.0000 → L0 PASS |
| 6 | `lamp_energy_at_TIME_FULL` | 灯芯 mask = 0.62×lum(#c8e0d8)±0.02（验证冻结相位 wave=0） | 0.5273（期望 0.5308）PASS |
| 7 | `l2_keeps_anomaly_hue` | L2 异常品帧色 chroma > 0.05 | 0.4275 PASS |
| 8 | `l2_teammate_colored` | L2 队友头部帧色 chroma > 0.03 | 0.0941 PASS |
| 9 | `l1_neutral_gray` | L1 队友头部 chroma ≤ 0.02 且档位 1 | chroma 0.0000 PASS |
| 10 | `l1_silhouette_readable` | L1 剪影帧亮度 > 0.25 且比旁侧 L1 地板高 ≥0.05 | 0.2980 vs 0.1922（Δ0.1059）PASS |
| 11 | `l0_near_black` | L0 帧亮度 < 0.08 | max 0.0443 PASS |

**B · `configure` occluder 遮挡（4 条）**：`configure_builds_occluders`（occluders=13=walls）；`occluder_blocks_wall`（墙后探针 0.0000 < 0.05）；`shadow_off_reveals`（`set_shadows_enabled(false)` 后同点 **0.2197** > 0.05 → 遮挡确实来自 occluder）；`shadow_restore`（恢复后 0.0000）。

**C · 假光源（镜苔）与 kind 语义（7 条，含 P6）**

| 断言 | 判据 | 实测 |
|---|---|---|
| `mirror_baseline_dark` | 撤掉镜苔光源：芯与环都 < 0.05 | 0.0000 / 0.0000 PASS |
| `mirror_carves_darkness` | `mirror_fake` 接入后芯 ≥ 0.24 且 > 基线+0.20（L0→L2） | **0.6127** PASS |
| `mirror_l1_ring` | 环带 → L1 且 > 基线+0.03 | 0.1415 → L1 PASS |
| `alias_kind_fake_equiv_mirror_fake` | 协议别名 `kind="fake"` ≡ `mirror_fake`（差 <0.01） | 0.6127 vs 0.6127 PASS |
| `formal_fluorescent_offcenter_carves_darkness` | **P6**：正式 `kind="fluorescent"` 放在非居中 (620,130)、range 180、intensity 0.55 也能挖开黑暗（≥0.24 且 > 基线+0.20） | **0.4662**（基线 0.0000 → L2）PASS |
| `formal_fluorescent_is_symmetric_no_ghost` | 正式 `fluorescent` 关于光心对称（左右 20px 两点差 < 0.015）→ 不带"假"标记 | 0.3978 vs 0.3900（差 0.0078，0.5px 像素栅格级）PASS |
| `standalone_mirror_fake_ghost_asymmetry` | 仅 standalone 的 `mirror_fake` 有偏移副光重影：副光侧 (634,123) vs 关于主光对称侧 (606,137) 差 > 0.03 | 0.5861 vs 0.5331（差 **0.0530**）PASS |

> P6（主理人拍板）：镜苔假光源对外 payload 的 `kind` 映射为 `"fluorescent"`（服务端内部记 fake，不暴露在 payload）。因此正式接入时 `mirror_fake` 不会出现；视觉不靠 `kind` 做「这是假的」标记，欺骗性来自位置/参数本身。`mirror_fake`/`fake` 仅保留给本场景的 standalone 演示与协议兼容。

**D · 闪烁振幅 / brightness / contrast（6 条）**

| 断言 | 判据 | 实测 |
|---|---|---|
| `flicker_amp0_stable` | `flicker_amp=0`，TIME_FULL vs TIME_DIM 灯芯差 < 0.004 且 >0.5 | 0.5273 / 0.5273 Δ0.0000 PASS |
| `flicker_amp1_varies` | `flicker_amp=1`，两相位差 > 0.03 | 0.5273 → 0.3407 Δ0.1866 PASS |
| `flicker_not_change_bands` | TIME_FULL 与 TIME_DIM 对 (core, l1_item, l0_far) 档位一致且 = [2,1,0] | [2,1,0] / [2,1,0] PASS |
| `a11y_brightness_rises` | brightness 1.0→1.4：L2 帧亮度 > ×1.15 | 0.5606 → 0.7875（×1.40）PASS |
| `a11y_contrast_shifts_l1` | contrast 1.0→1.4：L1 中性灰变化 > 0.012 | 0.2980 → 0.2196（Δ0.0784）PASS |
| `a11y_not_change_bands` | brightness1.4+contrast1.4+amp0：遮罩档位仍 [2,1,0]，且 L0 帧亮度 < 0.10 | [2,1,0]；L0 0.0000 PASS |

**G · `set_lights` 增/删/开关即时生效（6 条）**：`light_toggle_off`（应急灯 0.4133 → `on=false` 后 0.0000）；`light_toggle_on_restores`（0.4133，差 <0.01）；`light_remove`（id 5→4，0.0000）；`light_add`（5→6，封死暗室落点 **0.5046** ≥ 0.24）；`light_add_then_remove`（回到 5，0.0000）；`flashlight_angleDeg_orients_cone`（`angleDeg=90`：南侧 (110,230) **0.4438** L2，东侧 (180,160) **0.0000** L0 → 锥随 angle 旋转）。

**H · 撤离区状态（4 条）**：`extraction_in_l2`（0.3347 → L2，红色只在 L2 可见）；`extraction_closed_not_red`（redness −0.0549 < 0.08，暗灰斜纹）；`extraction_open_red`（redness **0.4902** > 0.12，警示红脉动）；`extraction_open_keeps_l0`（open 后封死暗室帧亮度 0.0443 < 0.08）。

**E · `set_view` 对齐（7 条，2× 主相机缩放，中心=(150,120) view=(480,270) → 遮罩 480×270、zoom 1.0，关闭手电只留 archive 荧光灯）**

| 断言 | 判据 | 实测 |
|---|---|---|
| `align_mask_center_is_lamp` | 遮罩中心 = 0.62×lum(#c8e0d8) ±0.02 | 0.5273 PASS |
| `align_screen_center_is_l2` | 屏幕中心帧色 = L2 地板色（chroma>0.02, lum>0.28） | chroma 0.0431 lum≈0.323 PASS |
| `align_world_to_screen_center` | `world_to_screen(center)` = 屏幕中心 ±0.6px | (480,270) PASS |
| `align_row_dy0_screen_vs_mask` | 世界 y=120 行：屏幕侧 L2 边界 vs 遮罩侧边界（换算回世界坐标）差 ≤ 3px | 257.25 vs 257.50（**0.25px**）PASS |
| `align_row_dy0_vs_energy_model` | 遮罩边界 vs 能量模型 `0.62×0.860×(1-d/260)^1.5=0.24` ≤ 4px | 257.50 vs 256.84（0.66px）PASS |
| `align_row_dy30_screen_vs_mask` | 世界 y=150 行（偏移 30 → 检验 y 映射）同上 | 252.75 vs 252.50（**0.25px**）PASS |
| `align_row_dy30_vs_energy_model` | 同上能量模型（弦长） | 252.50 vs 252.54（0.04px）PASS |

**F · 手势 / 姿态 / 徽记在 L1 下的可辨性（8 条）** — 像素签名：在合成帧上取世界矩形（手势/姿态 56×66 世界 px → 12×12 二值网格；徽记 23×23 → 13×13 网格；每格 3×3 子采样均值 > 0.255，L1 下地板灰 0.19–0.21、剪影/徽记 0.30）

| 断言 | 判据 | 实测 |
|---|---|---|
| `sheet_all_l1` | 12 个演示体中心 mask 全部 ∈ [0.05,0.24) | PASS |
| `sheet_figures_neutral_gray` | 12 个演示体躯干帧色 chroma ≤ 0.02 且 lum > 0.25 | PASS |
| `gesture_sigs_pairwise_distinct` | 六手势两两汉明距离最小 ≥ 8/144 | **15**（g_ok~g_rescue）PASS |
| `gesture_sigs_vs_stand` | 六手势 vs pose_stand 最小 ≥ 8/144 | 14 PASS |
| `pose_sigs_distinct` | pose_stand / pose_down / pose_trapped 两两最小 ≥ 8/144 | **34** PASS |
| `marks_nonempty_in_l1` | 四徽记点亮格数 ∈ [10,90]/169 | [27, 29, 49, 27] PASS |
| `marks_sigs_pairwise_distinct` | 圆/三角/方/横杠 两两最小 ≥ 8/169 | **18**（m1~m2）PASS |
| `mark_anchor_on_shoulder` | 徽记锚点帧 lum>0.25 且 chroma≤0.02 | 0.2980 / 0.0000 PASS |

各手势签名点亮格数（12×12，参考）：g_stop 33 / g_follow 34 / g_danger 35 / g_ok 29 / g_rescue 34 / g_look 22；pose_stand 31 / pose_down 43 / pose_trapped 41。

## 5. 截图证据（`out/`，可复跑重建）

| 文件 | 内容 |
|---|---|
| `shot_overview.png` | 默认全景：archive L2 芯（自己冷青 / 队友淡青灰+三角徽记+携带包 / 敌人暗剪影追猎 / 异常品洋红+青）+ L1 环（pose_down+横杠徽记、gesture_danger+方徽记、band1 物品空心菱形）+ 手电锥；lab 镜苔假光源池 + glass 异常品；hall 弱 L1；extract 应急红池 + 撤离区（closed 斜纹）；右侧封死暗室 L0 |
| `mask_overview.png` | 同帧离屏遮罩（480×270）：锥形手电、径向顶灯/镜苔/应急红（红芯因颜色亮度只有 ≈0.32×energy）、逐墙遮挡与门洞漏光 |
| `shot_gesture_sheet.png` | 2× 特写：row A 四徽记（● ▲ ■ ▬）、row B 六手势（T / 举手+方掌 / 头顶大 X / 圆环 / 双竖臂圆手 / 前指大箭头）、row C pose_down / pose_trapped —— 全部 L1 中性灰 |
| `mask_gesture_sheet.png` | 同帧遮罩（hall 整片 ≈0.08–0.15） |
| `shot_overview_extraction_open.png` | 撤离区 `open=true`：红色斜纹 + 脉动 + 四角括号；封死暗室仍 L0 |
| `shot_a11y_bright.png` | `brightness=1.4, contrast=1.4, flicker_amp=0`：整体提亮、无闪烁；档位不变、L0 仍近黑 |
| `shot_overview_flicker_dim.png` | `flicker_amp=1` + 闪烁波峰（TIME_DIM）：archive 荧光池收缩（视觉能量 ×0.65），L2/L1 档位不升 |
| `shot_alignment_zoom2.png` / `mask_alignment_zoom2.png` | 对齐相位（2× 缩放中心=(150,120)）：屏幕与遮罩同一世界矩形 |

主截图：`tests/view_poc/out/shot_overview.png`、`tests/view_poc/out/shot_gesture_sheet.png`（均已人工目检确认：灰阶/三档/徽记/手势/假光/撤离区可读）。

## 6. 已验证 / 未验证

**已验证（本机窗口渲染实测，2026-12-19）**
- `ArbLightingLayer` 作为 `CanvasLayer(layer=10)`：`BackBufferCopy(VIEWPORT)` 在 CanvasLayer 内可拷贝 layer 0 世界；`Composite` 全屏量化；`MaskViewport`(480×270) + `Camera2D(zoom=mask/view)` 与主相机 2× 缩放下对齐误差 **0.25 世界 px**。
- 三档量化（L2 保色 chroma 0.43 / L1 纯灰 chroma 0.000 / L0 近黑 0.044）、可读性对比（0.298 vs 0.192）。
- `configure` 线段→厚四边形 occluder（13 个），开关阴影对照 0.0000 vs 0.2197；4 种 kind（flashlight 锥 / fluorescent / emergency 红 / mirror_fake 含重影副光）+ 未知 kind 兜底；`set_lights` 全量刷新（增/删/开关/kind 重建）即时生效；alias `fake`。
- **P6 语义**：正式 `kind="fluorescent"` 以任意非居中 x/y/range/intensity 到达时照样按数据挖开黑暗（0.4662 → L2），关于光心对称、不带"假"标记；仅 standalone 的 `mirror_fake` 有偏移重影（对称两侧差 0.0530）。
- `mirror_fake` 按真实光源参与遮罩（0.6127 vs 基线 0 → L2）。
- 可访问性：`flicker_amp=0` 能量恒定（Δ0.0000）、`=1` 随相位变化（Δ0.1866）；brightness/contrast 本地生效且**不改遮罩档位**、L0 仍近黑。
- 灰盒绘制：房间/墙体（与 colliders 同源）/撤离区 closed↔open/5 类 surface 异常物（L2 异常色，L1 空心菱形占位）/自己 vs 队友配色/3 姿态 + 6 手势 + 4 徽记在 L1 中性灰下的二值签名可辨（汉明距离见 §4 F）。
- `run_view_poc.sh check`（`--headless --check-only` 三脚本 + headless 冒烟 `UNVERIFIED_HEADLESS`，rc 0）/ `diag`（53 PASS / 0 FAIL，rc 0）/ `shots`（rc 0）。

**未验证 / 已知限制（如实标注）**
- **GPU 分项耗时未验证**（沿用 S1-8：只有 CPU 提交侧 wall-clock 量级；本机无 GPU 硬件计时入口）。本场景 5 个主光源 + 1 个镜苔副光（共 6 个 PointLight2D）+ 13 occluder + 480×270 遮罩：**未做 bench，不承诺帧率**；`docs/art/visual-direction.md` §7.1 的 2ms/1ms/0.5ms 预算数字仍为未实测。
- **"4 光源极限"未测**：本场景用了 6 个 PointLight2D（含 mirror 副光），没有做光源数量扫描或降级档位对比。
- **真实联机接入未测**：没有接 `raid_server`/`roomStatic` 解码/30Hz 下发/预测插值；本场景用 `_lights_overview()` 伪造 `LightState`、用 `_vm_overview()/_vm_sheet()` 伪造 view_model。`topologyChanged` 增量 → 再次 `configure` 的时机未在真实网络流里跑过。
- 仅测 `gl_compatibility`（项目设定）；`forward_plus` / Web / 低配机 / 其它分辨率（非 960×540）未测（窗口 resize 逻辑写了 `size_changed` 同步，但**未实测 resize**）。
- 敌人 `alertBand` 三档轮廓只在源码里实现；本场景的 overview 只放了 `alertBand=2`（band 2）一个敌人，**`alertBand=0/1` 轮廓与 `band=1` 时忽略 alertBand 的行为未做像素断言**（未验证）。
- 敌人/物品在 **L1 band=1 下的签名可辨性**未单独断言（物品 L1 只画占位菱形，已目检但未量化；敌人 L1 通用剪影未采样）。
- `pose_down` 等姿态的 `facingBand` 旋转、`gesture_look` 在非 0 朝向（如朝上/朝西）下的箭头位置**只在朝向 0 下测过**；其它朝向未断言（设计上锚点 `-26,-40` 对所有朝向都不重叠，但未逐一采样）。
- 闪烁波峰时部分 L1 区域会降到 L0（视觉能量 ×0.65，属"只降不升"的保守方向；可访问性 `flicker_amp=0` 恒定）——这是设计预期，未在任何档位断言里要求"闪烁时档位不变"以外的语义。
- `brightness > 1` 时 L0 会被后置提亮（实测 ×1.4 后 <0.10，仍近黑）；没有测更极端的 `brightness=2.0` 是否仍满足"近黑"观感。
