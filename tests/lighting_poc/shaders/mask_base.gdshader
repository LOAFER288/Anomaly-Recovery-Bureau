// mask_base.gdshader — 离屏遮罩 SubViewport 内的受光底面：base=0 纯黑底色，只累加 2D 光源（PointLight2D）的照明量。
// 由 PointLight2D（程序化锥形贴图 + 径向贴图，shadow_enabled 走 LightOccluder2D 原生阴影）在 light() 中累加。
// 输出：RGB 亮度 = 该像素收到的光照量（0 = 无光，即 L0）。
shader_type canvas_item;

uniform float base : hint_range(0.0, 1.0) = 0.0;

void fragment() {
	COLOR = vec4(vec3(base), 1.0);
}

void light() {
	// canvas_item light() 的 LIGHT 为累加量：多光源（手电 + 荧光灯）叠加；衰减/锥形/阴影已烘焙进光源贴图与原生阴影遮挡。
	LIGHT += vec4(LIGHT_COLOR.rgb * LIGHT_ENERGY, 1.0);
}
