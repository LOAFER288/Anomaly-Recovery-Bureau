#!/usr/bin/env bash
# S4-1 回声潮二次放大（异常引擎内部噪声）实测运行器。
# 覆盖：无潮对照（浮石共振 0.30、无 tide 重播）/ 潮期共振 ×2=0.6 + 失真 0.5 + 方向 ±2 + 2 条重播（+0.25/+0.75s、64u、0.6）/
#   阈值 <0.3 不放大 / tide_replay 豁免 / 爆音 1.0 截断上限 / 同种子确定性。
# 用法：bash tests/integration/run_tide_secondary_poc.sh   （PASS=0 / FAIL 非 0）
set -uo pipefail
GODOT_BIN="${GODOT_BIN:-/c/Users/12491/AppData/Local/Microsoft/WinGet/Packages/GodotEngine.GodotEngine_Microsoft.Winget.Source_8wekyb3d8bbwe/Godot_v4.8-stable_win64_console.exe}"
PROJECT_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
LOG_DIR="${TMPDIR:-/tmp}/arb_tide_secondary_poc"
mkdir -p "$LOG_DIR"
"$GODOT_BIN" --headless --path "$PROJECT_ROOT" -s res://tests/integration/tide_secondary_poc.gd > "$LOG_DIR/tide2.log" 2>&1
RC=$?
grep -E "\[PASS\]|\[FAIL\]|TIDE2\]|SCRIPT ERROR" "$LOG_DIR/tide2.log" | head -40
if [ "$RC" -ne 0 ] || grep -q "\[FAIL\]\|SCRIPT ERROR" "$LOG_DIR/tide2.log" || ! grep -q "TIDE2\] RESULT PASS" "$LOG_DIR/tide2.log"; then
  echo "[RUNNER] RESULT FAIL (rc=$RC)"; exit 1
fi
echo "[RUNNER] RESULT PASS"; exit 0
