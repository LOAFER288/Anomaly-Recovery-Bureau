#!/usr/bin/env bash
# S3-1 集成测试：客户端预测注入 roomStatic.colliders 后贴墙收敛（headless PoC）。
# 断言：带碰撞预测 900 tick 撞墙/滑行/换向 hard=0、diff<0.05、不穿墙、延迟上界内；
#   对照组（无 colliders）穿墙；负重移速本地重算与服务端一致；reset_to 语义。
# 退出码：PASS=0 / FAIL 非 0。
# 用法：bash tests/integration/run_prediction_wall_poc.sh
set -uo pipefail

GODOT_BIN="${GODOT_BIN:-/c/Users/12491/AppData/Local/Microsoft/WinGet/Packages/GodotEngine.GodotEngine_Microsoft.Winget.Source_8wekyb3d8bbwe/Godot_v4.8-stable_win64_console.exe}"
PROJECT_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
LOG_DIR="${TMPDIR:-/tmp}/arb_pred_wall_poc"
mkdir -p "$LOG_DIR"

echo "[RUNNER] project=$PROJECT_ROOT log_dir=$LOG_DIR"
"$GODOT_BIN" --headless --path "$PROJECT_ROOT" -s res://tests/integration/prediction_wall_poc.gd \
  > "$LOG_DIR/pred_wall.log" 2>&1
RC=$?

grep -E "\[FAIL\]|PREDWALL\]|SCRIPT ERROR|Parse Error" "$LOG_DIR/pred_wall.log" | head -40

FAILED=0
if [ "$RC" -ne 0 ]; then
  echo "[RUNNER] FAIL rc=$RC"
  FAILED=1
fi
grep -q "PREDWALL\] RESULT PASS" "$LOG_DIR/pred_wall.log" || { echo "[RUNNER] FAIL 无 RESULT PASS"; FAILED=1; }
if grep -q "\[FAIL\]" "$LOG_DIR/pred_wall.log"; then
  echo "[RUNNER] FAIL 存在 [FAIL] 断言"
  FAILED=1
fi
if grep -q "SCRIPT ERROR" "$LOG_DIR/pred_wall.log"; then
  echo "[RUNNER] FAIL 存在 SCRIPT ERROR"
  FAILED=1
fi
if [ "$FAILED" -eq 0 ]; then
  echo "[RUNNER] RESULT PASS"
else
  echo "[RUNNER] RESULT FAIL"
fi
exit "$FAILED"
