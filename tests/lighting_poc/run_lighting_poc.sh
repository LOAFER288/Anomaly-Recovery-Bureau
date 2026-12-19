#!/usr/bin/env bash
# S1-8 光照 PoC 运行器（Godot 4.8 / gl_compatibility）。
# 用法：
#   bash tests/lighting_poc/run_lighting_poc.sh            # 默认：窗口渲染诊断（需显示环境）+ 出图
#   bash tests/lighting_poc/run_lighting_poc.sh check      # 仅语法门 + headless 逻辑自检（无显示环境也可跑）
#   bash tests/lighting_poc/run_lighting_poc.sh bench      # 分项计时采样（需显示环境）
#   bash tests/lighting_poc/run_lighting_poc.sh all        # check + diag + bench
#   bash tests/lighting_poc/run_lighting_poc.sh shots      # 额外角度/亮度截图（angle=-40 / angle=25 + brightness=1.25）
# 环境变量：GODOT_BIN 可覆盖 Godot 4.8 console 版路径。
set -uo pipefail

GODOT_BIN="${GODOT_BIN:-/c/Users/12491/AppData/Local/Microsoft/WinGet/Packages/GodotEngine.GodotEngine_Microsoft.Winget.Source_8wekyb3d8bbwe/Godot_v4.8-stable_win64_console.exe}"
PROJECT_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SCENE="res://tests/lighting_poc/lighting_poc.tscn"
SCRIPT="res://tests/lighting_poc/lighting_poc.gd"
LOG_DIR="${TMPDIR:-/tmp}/arb_lighting_poc"
mkdir -p "$LOG_DIR"
MODE="${1:-diag}"

run_check() {
  echo "[RUNNER] check: 语法门 (--headless --check-only) + headless 场景加载/逻辑自检"
  "$GODOT_BIN" --headless --path "$PROJECT_ROOT" --check-only -s "$SCRIPT" > "$LOG_DIR/check_syntax.log" 2>&1
  local rc_syn=$?
  echo "[RUNNER] syntax_check rc=$rc_syn ($(grep -c 'SCRIPT ERROR\|Parse Error' "$LOG_DIR/check_syntax.log" 2>/dev/null) error lines)"
  "$GODOT_BIN" --headless --path "$PROJECT_ROOT" "$SCENE" > "$LOG_DIR/check_headless.log" 2>&1
  local rc_head=$?
  grep -E "LIGHT-POC" "$LOG_DIR/check_headless.log"
  echo "[RUNNER] headless rc=$rc_head  log=$LOG_DIR/check_headless.log"
  if [ "$rc_syn" -ne 0 ] || [ "$rc_head" -ne 0 ]; then
    echo "[RUNNER] CHECK FAIL"
    return 1
  fi
  echo "[RUNNER] CHECK OK（注意：headless 渲染回读为空，光照效果为 UNVERIFIED，须窗口渲染实测）"
  return 0
}

run_diag() {
  echo "[RUNNER] diag: 窗口渲染诊断（960x540, gl_compatibility）"
  "$GODOT_BIN" --path "$PROJECT_ROOT" "$SCENE" -- --tag=default > "$LOG_DIR/diag.log" 2>&1
  local rc=$?
  grep -E "LIGHT-POC|SHADER ERROR|SCRIPT ERROR" "$LOG_DIR/diag.log"
  echo "[RUNNER] diag rc=$rc  log=$LOG_DIR/diag.log  shots=$PROJECT_ROOT/tests/lighting_poc/out/"
  if [ "$rc" -ne 0 ]; then
    echo "[RUNNER] DIAG FAIL —— 若为'无显示环境/窗口无法创建'，请在带桌面会话的机器上运行；headless 无法验证渲染。"
    return 1
  fi
  return 0
}

run_bench() {
  echo "[RUNNER] bench: 分项计时（wall-clock 帧间隔，vsync 关闭）"
  "$GODOT_BIN" --path "$PROJECT_ROOT" "$SCENE" -- --bench=120 > "$LOG_DIR/bench.log" 2>&1
  local rc=$?
  grep -E "LIGHT-POC" "$LOG_DIR/bench.log"
  echo "[RUNNER] bench rc=$rc  log=$LOG_DIR/bench.log"
  return $rc
}

run_shots() {
  echo "[RUNNER] shots: 额外参数截图"
  "$GODOT_BIN" --path "$PROJECT_ROOT" "$SCENE" -- --no-diag --angle=-40 --tag=angle_neg40 > "$LOG_DIR/shot1.log" 2>&1
  grep -E "LIGHT-POC" "$LOG_DIR/shot1.log"
  "$GODOT_BIN" --path "$PROJECT_ROOT" "$SCENE" -- --no-diag --angle=25 --brightness=1.25 --tag=angle_pos25_bright125 > "$LOG_DIR/shot2.log" 2>&1
  grep -E "LIGHT-POC" "$LOG_DIR/shot2.log"
  echo "[RUNNER] shots 输出：$PROJECT_ROOT/tests/lighting_poc/out/"
}

FAILED=0
case "$MODE" in
  check) run_check || FAILED=1 ;;
  diag) run_diag || FAILED=1 ;;
  bench) run_bench || FAILED=1 ;;
  shots) run_shots || FAILED=1 ;;
  all)
    run_check || FAILED=1
    run_diag || FAILED=1
    run_bench || FAILED=1
    run_shots || FAILED=1
    ;;
  *) echo "[RUNNER] 未知模式: $MODE（可选 check|diag|bench|shots|all）"; exit 2 ;;
esac
if [ "$FAILED" -eq 0 ]; then echo "[RUNNER] RESULT OK ($MODE)"; exit 0; else echo "[RUNNER] RESULT FAIL ($MODE)"; exit 1; fi
