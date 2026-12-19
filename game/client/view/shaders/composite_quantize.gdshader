// composite_quantize.gdshader — 全屏 canvas_item 合成：采样离屏半分辨率遮罩 + 屏幕底色，量化三档 L0/L1/L2
// 契约（与 docs/art/visual-direction.md §1.3 / §6.3 一致）：
//   本 shader 只负责「连续光照衰减 + L1/L2 视觉呈现边界」；玩法 band 以服务端 ArbVisibility.compute_band 为准，
//   不读取、不推导、不写回任何游戏状态；可访问性参数（brightness/contrast）仅本地视觉调节。
// 阈值/增益默认值与 tests/lighting_poc/shaders/composite_quantize.gdshader 实测标定一致（S1-8 PoC）。
// 依赖：mask_tex = 遮罩 SubViewport 的 ViewportTexture；screen_tex = BackBufferCopy 之后的屏幕（hint_screen_texture）。
shader_type canvas_item;
render_mode unshaded;

uniform sampler2D mask_tex : filter_linear, repeat_disable;
uniform sampler2D screen_tex : hint_screen_texture, filter_linear, repeat_disable;

// 三档阈值（作用于遮罩亮度 m；m < cutoff_l1 → L0；cutoff_l1..cutoff_l2 → L1；>= cutoff_l2 → L2）
uniform float cutoff_l1 : hint_range(0.0, 1.0) = 0.05;
uniform float cutoff_l2 : hint_range(0.0, 1.0) = 0.24;
// L1：中性深灰剪影（纯灰度，r=g=b，不带任何异常禁区色 / 色相）
uniform float l1_gain : hint_range(0.0, 2.0) = 0.60;
uniform float l1_ceiling : hint_range(0.0, 1.0) = 0.30;
// L0：近黑，仅保留极暗轮廓暗示（调色板 §1.1 主暗部 #1B2422）
uniform float l0_level : hint_range(0.0, 1.0) = 0.30;
uniform float l0_hint : hint_range(0.0, 0.2) = 0.02;
uniform vec3 l0_tint = vec3(0.106, 0.141, 0.133);
// 可访问性（本地渲染参数，不进协议、不改灯权威、不改 band）
uniform float brightness : hint_range(0.5, 2.0) = 1.0;
uniform float contrast : hint_range(0.5, 2.0) = 1.0;
// 可选后处理层（默认关闭，保持探针像素可复现）
uniform float vignette_strength : hint_range(0.0, 1.0) = 0.0;
uniform float grain_amp : hint_range(0.0, 0.2) = 0.0;

const vec3 LUMA = vec3(0.2126, 0.7152, 0.0722);

void fragment() {
	vec2 uv = SCREEN_UV;
	float m = dot(texture(mask_tex, uv).rgb, LUMA);
	vec3 scene = texture(screen_tex, uv).rgb;
	float lum = dot(scene, LUMA);
	vec3 outc;
	if (m < cutoff_l1) {
		// L0：几乎全黑 + 极暗轮廓暗示
		outc = l0_tint * l0_level + scene * l0_hint;
	} else if (m < cutoff_l2) {
		// L1：中性深灰剪影，只保留明度结构（无颜色、无细节色相）
		float g = clamp(lum * l1_gain, 0.0, l1_ceiling);
		outc = vec3(g);
	} else {
		// L2：完整颜色与细节（异常禁区色只在这一档可见）
		outc = scene;
	}
	// 可访问性后置调节（量态已定档，调节不跨越档位语义）
	outc = (outc - 0.5) * contrast + 0.5;
	outc = outc * brightness;
	if (vignette_strength > 0.0) {
		vec2 d = uv - vec2(0.5);
		outc *= 1.0 - vignette_strength * clamp(dot(d, d) * 2.0, 0.0, 1.0);
	}
	if (grain_amp > 0.0) {
		float n = fract(sin(dot(uv * 917.0 + fract(TIME) * 37.0, vec2(12.9898, 78.233))) * 43758.5453);
		outc += vec3((n - 0.5) * grain_amp);
	}
	COLOR = vec4(clamp(outc, 0.0, 1.0), 1.0);
}
