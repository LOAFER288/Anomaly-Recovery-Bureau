// mask_base.gdshader — 离屏遮罩 SubViewport 内的受光底面：base=0 纯黑底色，只累加 2D 光源（PointLight2D）的照明量。
// 由 PointLight2D（程序化锥形贴图 + 径向贴图，shadow_enabled 走 LightOccluder2D 原生阴影）在 light() 中累加。
// 输出：RGB 亮度 = 该像素收到的光照量（0 = 无光，即 L0）。
// 说明：gl_compatibility 下默认材质不受 2D 光照，受光底面必须挂本 shader（S1-8 PoC 实测）。
//       多个光源（手电 / 荧光灯 / 应急灯 / 镜苔假光源）在 light() 里以 LIGHT += 累加；量化只在合成 shader 做。
shader_type canvas_item;

uniform float base : hint_range(0.0, 1.0) = 0.0;

void fragment() {
	COLOR = vec4(vec3(base), 1.0);
}

void light() {
	LIGHT += vec4(LIGHT_COLOR.rgb * LIGHT_ENERGY, 1.0);
}
