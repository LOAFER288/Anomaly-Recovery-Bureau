# hud_states_shot.gd
# 职责：S5-2 目检夹具（窗口渲染，仅开发自检，不参与导出与回归）——用假 model 直接驱动真实 game_hud.gd，
#   截 4 张 HUD 态：未开窗引导 / 开窗引导 / 退出确认浮层 / settleError 降级结算面板。
# 用法：godot --path . -s res://tests/view_poc/hud_states_shot.gd -- --out-dir=<abs_dir>
extends SceneTree

const HudScript = preload("res://game/client/game_hud.gd")

var out_dir: String = ""
var hud: Control


func _initialize() -> void:
	for arg in OS.get_cmdline_user_args():
		if str(arg).begins_with("--out-dir="):
			out_dir = str(arg).substr(10)
	if out_dir == "":
		out_dir = OS.get_temp_dir()
	root.size = Vector2i(960, 540)
	var layer := CanvasLayer.new()
	layer.layer = 20
	root.add_child(layer)
	hud = HudScript.new()
	layer.add_child(hud)
	call_deferred("_run")


func _active_model(open_win: bool, in_zone: bool, menu: bool) -> Dictionary:
	return {
		"phase": "active",
		"mission": {"id": "m_recover2:echo_canister", "target": "echo_canister", "progress": 1.0,
			"extractionOpen": open_win, "countdown": 201.0 if open_win else 137.0},
		"self": {"sessionId": "s_01", "battery": 82.0, "batteryInit": 100.0, "batteryBand": 2,
			"torchOn": true, "carrying": ["item_echo_canister_0"], "weight": 1.2, "inZone": in_zone},
		"teammates": [{"id": "s_02", "band": 2, "identityMark": 2, "detail": "携带1 手电开 血量3", "down": false}],
		"captions": [{"text": "右 脚步", "distort": false, "age": 0.4}],
		"settled": null,
		"menu": menu,
	}


func _settled_model() -> Dictionary:
	var m: Dictionary = _active_model(false, false, false)
	m["settled"] = {
		"sessionId": "s_01", "missionId": "m_recover2:echo_canister",
		"recovered": [{"itemId": "item_echo_canister_0", "value": 10}, {"itemId": "item_mirror_moss_0", "value": 4}],
		"penalties": [], "total": 34, "unlocks": ["battery_pack"],
		"settleError": "sidecar_timeout after 1.0s",
	}
	return m


func _run() -> void:
	var shots: Array = [
		["hud_guidance_closed.png", _active_model(false, false, false)],
		["hud_guidance_open.png", _active_model(true, true, false)],
		["hud_menu.png", _active_model(false, false, true)],
		["hud_settled_degraded.png", _settled_model()],
	]
	await process_frame
	await process_frame
	for s_v in shots:
		var s: Array = s_v
		hud.set_model(s[1])
		await process_frame
		await process_frame
		await RenderingServer.frame_post_draw
		await RenderingServer.frame_post_draw
		var img: Image = root.get_texture().get_image()
		var p: String = out_dir.path_join(str(s[0]))
		var rc: int = img.save_png(p)
		print("[HUD_SHOT] path=", p, " rc=", rc, " size=%dx%d" % [img.get_width(), img.get_height()])
	quit(0)
