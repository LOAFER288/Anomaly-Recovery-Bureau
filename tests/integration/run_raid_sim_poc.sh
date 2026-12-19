#!/usr/bin/env bash
# T6-S2-SIM（S2-SIM）共享模拟层 PoC 运行器（headless，无 gdUnit4）。
# 覆盖：地图确定性/房型/连通/物理可达/投放约束、手电电量与档位射程、负重公式/槽位/浮石、
#   浮石共振序列与清零、镜苔蓄能/余辉/冷却/假光诱敌(P6)、回声罐 latch 回放诱敌、噤声偶衰减/voice drop/爆音诱敌、
#   连锁停电跳数/应急灯/不恢复/band 降级、回声潮 N/放大/延迟重播/豁免/冷却、听伥 AI 两击倒地/掉落/3s 救援/无敌、
#   任务进度/300s 开窗/登载协议全员同 tick 撤离/关窗失败/团灭、可见性 L0/L1/L2 payload 与噪声事件契约、确定性。
# 运行：bash tests/integration/run_raid_sim_poc.sh
# 退出码：PASS=0 / FAIL 非 0。
# 回归：SKIP_REGRESSION=1 仅本 PoC + schema；默认含 anomaly/prediction/net/intent/silhouette/visibility 全量回归。
set -uo pipefail

GODOT_BIN="${GODOT_BIN:-/c/Users/12491/AppData/Local/Microsoft/WinGet/Packages/GodotEngine.GodotEngine_Microsoft.Winget.Source_8wekyb3d8bbwe/Godot_v4.8-stable_win64_console.exe}"
PROJECT_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
LOG_DIR="${TMPDIR:-/tmp}/arb_raid_sim_poc"
mkdir -p "$LOG_DIR"

echo "[RUNNER] project=$PROJECT_ROOT log_dir=$LOG_DIR"
"$GODOT_BIN" --headless --path "$PROJECT_ROOT" -s res://tests/integration/raid_sim_poc.gd \
  > "$LOG_DIR/raid_sim.log" 2>&1
SIM_RC=$?

echo "===== raid_sim.log (failures + summary) ====="
grep -E "\[FAIL\]|RAIDSIM\]|SCRIPT ERROR" "$LOG_DIR/raid_sim.log" | head -60
grep -E "SUMMARY|RESULT" "$LOG_DIR/raid_sim.log"

FAILED=0
if [ "$SIM_RC" -ne 0 ]; then
  echo "[RUNNER] FAIL raid_sim_poc rc=$SIM_RC"
  FAILED=1
fi
grep -q "RAIDSIM\] RESULT PASS" "$LOG_DIR/raid_sim.log" || { echo "[RUNNER] FAIL 无 RAIDSIM RESULT PASS"; FAILED=1; }
if grep -q "\[FAIL\]" "$LOG_DIR/raid_sim.log"; then
  echo "[RUNNER] FAIL 存在 [FAIL] 断言"
  FAILED=1
fi
if grep -q "SCRIPT ERROR" "$LOG_DIR/raid_sim.log"; then
  echo "[RUNNER] FAIL 存在 SCRIPT ERROR"
  FAILED=1
fi

echo "===== schema_validate.py ====="
python "$PROJECT_ROOT/tools/ci/schema_validate.py" --project-root "$PROJECT_ROOT" > "$LOG_DIR/schema.log" 2>&1
SCHEMA_RC=$?
tail -2 "$LOG_DIR/schema.log"
if [ "$SCHEMA_RC" -ne 0 ]; then
  echo "[RUNNER] FAIL schema 校验 rc=$SCHEMA_RC"
  FAILED=1
else
  echo "[RUNNER] PASS schema 校验"
fi

if [ "${SKIP_REGRESSION:-0}" != "1" ]; then
  for t in run_anomaly_poc.sh run_prediction_poc.sh run_intent_settle_poc.sh run_silhouette_poc.sh run_visibility_poc.sh; do
    echo "===== 回归：$t ====="
    bash "$PROJECT_ROOT/tests/integration/$t" > "$LOG_DIR/${t}.log" 2>&1
    rc=$?
    tail -2 "$LOG_DIR/${t}.log"
    if [ "$rc" -ne 0 ]; then
      echo "[RUNNER] FAIL 回归 $t rc=$rc"
      FAILED=1
    else
      echo "[RUNNER] PASS 回归 $t"
    fi
  done
fi

if [ "$FAILED" -eq 0 ]; then
  echo "[RUNNER] RESULT PASS"
  exit 0
else
  echo "[RUNNER] RESULT FAIL"
  exit 1
fi
