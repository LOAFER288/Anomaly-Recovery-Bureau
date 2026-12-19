#!/usr/bin/env bash
# S2 视觉模块验证运行器（T6-S2-VIEW，Godot 4.8 / gl_compatibility）。
# 用法：
#   bash tests/view_poc/run_view_poc.sh                 # 默认 diag：窗口渲染 + 全部断言 + 截图（需桌面会话）
#   bash tests/view_poc/run_view_poc.sh diag            # 同上
#   bash tests/view_poc/run_view_poc.sh check           # 仅语法门（--headless --check-only）+ headless 场景冒烟（打印 UNVERIFIED_HEADLESS）
#   bash tests/view_poc/run_view_poc.sh shots           # --no-diag 截图模式（默认全景 + mask）
#   bash tests/view_poc/run_view_poc.sh all             # check + diag
# 退出码：0 = PASS；1 = FAIL / 渲染异常。环境变量 GODOT_BIN 可覆盖 Godot 4.8 console 路径。
set -uo pipefail

GODOT_BIN="${GODOT_BIN:-/c/Users/12491/AppData/Local/Microsoft/WinGet/Packages/GodotEngine.GodotEngine_Microsoft.Winget.Source_8wekyb3d8bbwe/Godot_v4.8-stable_win64_console.exe}"
PROJECT_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SCENE="res://tests/view_poc/view_poc.tscn"
LOG_DIR="${TMPDIR:-/tmp}/arb_view_poc"
mkdir -p "$LOG_DIR"
MODE="${1:-diag}"

SCRIPTS=(
  "res://game/client/view/lighting_layer.gd"
  "res://game/client/view/graybox_draw.gd"
  "res://tests/view_poc/view_poc.gd"
)

run_check() {
  echo "[RUNNER] check: 语法门（--headless --check-only）+ headless 场景冒烟"
  local bad=0
  for s in "${SCRIPTS[@]}"; do
    local log="$LOG_DIR/check_$(basename "$s").log"
    "$GODOT_BIN" --headless --path "$PROJECT_ROOT" --check-only -s "$s" > "$log" 2>&1
    local rc=$?
    local errs
    errs=$(grep -c 'SCRIPT ERROR\|Parse Error\|Failed to load script' "$log" 2>/dev/null || true)
    echo "[RUNNER]   $s rc=$rc errors=$errs"
    if [ "$rc" -ne 0 ] || [ "$errs" -ne 0 ]; then
      bad=1
      grep -E 'SCRIPT ERROR|Parse Error|Failed to load script|error' "$log" | head -12
    fi
  done
  "$GODOT_BIN" --headless --path "$PROJECT_ROOT" "$SCENE" > "$LOG_DIR/check_headless_scene.log" 2>&1
  local rc_head=$?
  grep -E "VIEW-POC" "$LOG_DIR/check_headless_scene.log"
  echo "[RUNNER] headless scene rc=$rc_head  log=$LOG_DIR/check_headless_scene.log"
  if [ "$bad" -ne 0 ] || [ "$rc_head" -ne 0 ]; then
    echo "[RUNNER] CHECK FAIL"
    return 1
  fi
  echo "[RUNNER] CHECK OK（注意：headless 无渲染回读，渲染断言为 UNVERIFIED，须窗口实测）"
  return 0
}

run_diag() {
  echo "[RUNNER] diag: 窗口渲染断言（960x540, gl_compatibility）"
  "$GODOT_BIN" --path "$PROJECT_ROOT" "$SCENE" -- --tag=default > "$LOG_DIR/diag.log" 2>&1
  local rc=$?
  grep -E "VIEW-POC|SHADER ERROR|SCRIPT ERROR" "$LOG_DIR/diag.log"
  echo "[RUNNER] diag rc=$rc  log=$LOG_DIR/diag.log  shots=$PROJECT_ROOT/tests/view_poc/out/"
  if [ "$rc" -ne 0 ]; then
    echo "[RUNNER] DIAG FAIL —— 若日志为'无显示环境/窗口无法创建'，请在带桌面会话的机器运行；headless 无法验证渲染。"
    return 1
  fi
  return 0
}

run_shots() {
  echo "[RUNNER] shots: --no-diag 截图模式"
  "$GODOT_BIN" --path "$PROJECT_ROOT" "$SCENE" -- --no-diag --tag=shots > "$LOG_DIR/shots.log" 2>&1
  local rc=$?
  grep -E "VIEW-POC|SHADER ERROR|SCRIPT ERROR" "$LOG_DIR/shots.log"
  echo "[RUNNER] shots rc=$rc  out=$PROJECT_ROOT/tests/view_poc/out/"
  return $rc
}

FAILED=0
case "$MODE" in
  check) run_check || FAILED=1 ;;
  diag) run_diag || FAILED=1 ;;
  shots) run_shots || FAILED=1 ;;
  all)
    run_check || FAILED=1
    run_diag || FAILED=1
    ;;
  *) echo "[RUNNER] 未知模式: $MODE（可选 check|diag|shots|all）"; exit 2 ;;
esac
if [ "$FAILED" -eq 0 ]; then echo "[RUNNER] RESULT OK ($MODE)"; exit 0; else echo "[RUNNER] RESULT FAIL ($MODE)"; exit 1; fi
