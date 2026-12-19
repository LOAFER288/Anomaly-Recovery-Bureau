#!/usr/bin/env bash
# T5-S1-ANOMALY（S1-9）异常规则引擎 PoC 运行器（headless，无 gdUnit4）。
# 运行：bash tests/integration/run_anomaly_poc.sh
# 退出码：PASS=0 / FAIL 非 0。
set -uo pipefail

GODOT_BIN="${GODOT_BIN:-/c/Users/12491/AppData/Local/Microsoft/WinGet/Packages/GodotEngine.GodotEngine_Microsoft.Winget.Source_8wekyb3d8bbwe/Godot_v4.8-stable_win64_console.exe}"
PROJECT_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
LOG_DIR="${TMPDIR:-/tmp}/arb_anomaly_poc"
mkdir -p "$LOG_DIR"

echo "[RUNNER] project=$PROJECT_ROOT log_dir=$LOG_DIR"
"$GODOT_BIN" --headless --path "$PROJECT_ROOT" -s res://tests/integration/anomaly_poc.gd \
  > "$LOG_DIR/anomaly.log" 2>&1
ANOMALY_RC=$?

echo "===== anomaly.log ====="
grep -E "ANOMALY\]|\[PASS\]|\[FAIL\]|SCRIPT ERROR|ERROR:" "$LOG_DIR/anomaly.log" | head -80

FAILED=0
if [ "$ANOMALY_RC" -ne 0 ]; then
  echo "[RUNNER] FAIL anomaly_poc rc=$ANOMALY_RC"
  FAILED=1
fi
grep -q "ANOMALY\] RESULT PASS" "$LOG_DIR/anomaly.log" || { echo "[RUNNER] FAIL 无 ANOMALY RESULT PASS"; FAILED=1; }
if grep -q "\[FAIL\]" "$LOG_DIR/anomaly.log"; then
  echo "[RUNNER] FAIL 存在 [FAIL] 断言"
  FAILED=1
fi

echo "===== 回归：schema_validate.py ====="
python "$PROJECT_ROOT/tools/ci/schema_validate.py" --project-root "$PROJECT_ROOT" > "$LOG_DIR/schema.log" 2>&1
SCHEMA_RC=$?
tail -2 "$LOG_DIR/schema.log"
if [ "$SCHEMA_RC" -ne 0 ]; then
  echo "[RUNNER] FAIL schema 校验 rc=$SCHEMA_RC"
  FAILED=1
else
  echo "[RUNNER] PASS schema 校验"
fi

if [ "$FAILED" -eq 0 ]; then
  echo "[RUNNER] RESULT PASS"
  exit 0
else
  echo "[RUNNER] RESULT FAIL"
  exit 1
fi
