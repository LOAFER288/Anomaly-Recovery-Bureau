#!/usr/bin/env bash
# Sprint12 共享模拟层回归（ADR-022）：姿态移速/噪声、听伥视觉听觉、装备与护甲、近战/远程/投掷/医疗、可击杀听伥。
#   纯 headless（tests/integration/s12_sim_poc.gd），无服务端/网络。
# 用法：bash tests/integration/run_s12_sim_poc.sh   （PASS=0 / FAIL 非 0）
set -uo pipefail
GODOT_BIN="${GODOT_BIN:-/c/Users/12491/AppData/Local/Microsoft/WinGet/Packages/GodotEngine.GodotEngine_Microsoft.Winget.Source_8wekyb3d8bbwe/Godot_v4.8-stable_win64_console.exe}"
PROJECT_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
LOG_DIR="$(mktemp -d /tmp/arb_s12sim_XXXX)"
echo "[RUNNER] project=$PROJECT_ROOT log_dir=$LOG_DIR"
T0=$(date +%s)
timeout 90 "$GODOT_BIN" --headless --path "$PROJECT_ROOT" -s res://tests/integration/s12_sim_poc.gd > "$LOG_DIR/s12sim.log" 2>&1
RC=$?
T1=$(date +%s)
grep -E "\[S12SIM\] (FAIL|SUMMARY|RESULT)|SCRIPT ERROR|Parse Error" "$LOG_DIR/s12sim.log" | head -30
PASS_CNT=$(grep -c "\[S12SIM\] PASS " "$LOG_DIR/s12sim.log")
FAIL_CNT=$(grep -c "\[S12SIM\] FAIL " "$LOG_DIR/s12sim.log")
echo "[RUNNER] s12_sim rc=$RC pass=$PASS_CNT fail=$FAIL_CNT elapsed=$((T1 - T0))s"
if [ "$RC" -eq 0 ] && [ "$FAIL_CNT" -eq 0 ] && [ "$PASS_CNT" -ge 30 ]; then
  echo "[RUNNER] SUMMARY pass=$PASS_CNT fail=$FAIL_CNT"
  echo "[RUNNER] RESULT PASS"
  exit 0
fi
echo "[RUNNER] FAIL（日志 $LOG_DIR/s12sim.log）"
tail -20 "$LOG_DIR/s12sim.log"
exit 1
