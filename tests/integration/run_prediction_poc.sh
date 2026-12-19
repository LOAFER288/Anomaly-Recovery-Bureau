#!/usr/bin/env bash
# T5-S1-PRED 集成测试：1 服务端 + 2 预测客户端，并回归 net PoC 与 schema。
# 断言：
#   1) 确定性：同输入序列两次预测结果一致（客户端内 DETERMINISM 检查）
#   2) 和解收敛：延迟 3 tick 处理权威快照 + 注入一次预测误差，smooth/hard 均出现，
#      最终本地预测与权威位置差 <= 0.05 且 pending 清空
#   3) 远端插值：100ms 缓冲产生严格中间值、无越界、相邻 tick 无跳变
#   4) 不回归：run_net_poc.sh PASS；schema_validate.py 51/51 PASS
# 退出码：PASS=0 / FAIL 非 0。
# 用法：bash tests/integration/run_prediction_poc.sh
set -uo pipefail

GODOT_BIN="${GODOT_BIN:-/c/Users/12491/AppData/Local/Microsoft/WinGet/Packages/GodotEngine.GodotEngine_Microsoft.Winget.Source_8wekyb3d8bbwe/Godot_v4.8-stable_win64_console.exe}"
PROJECT_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
LOG_DIR="${TMPDIR:-/tmp}/arb_pred_poc"
mkdir -p "$LOG_DIR"

DELAY_TICKS="${DELAY_TICKS:-3}"
INJECT_TICK="${INJECT_TICK:-40}"

echo "[RUNNER] project=$PROJECT_ROOT log_dir=$LOG_DIR"
"$GODOT_BIN" --headless --path "$PROJECT_ROOT" -s res://game/server/raid_server.gd \
  > "$LOG_DIR/server.log" 2>&1 &
SERVER_PID=$!

for _ in $(seq 1 40); do
  if grep -q "SERVER] READY" "$LOG_DIR/server.log" 2>/dev/null; then break; fi
  sleep 0.1
done
if ! grep -q "SERVER] READY" "$LOG_DIR/server.log" 2>/dev/null; then
  echo "[RUNNER] FATAL 服务端未就绪：$LOG_DIR/server.log"
  kill "$SERVER_PID" 2>/dev/null || true
  exit 1
fi

CLIENT_ARGS=(-- --input=normal --delay-ticks="$DELAY_TICKS" --inject-error-tick="$INJECT_TICK")
"$GODOT_BIN" --headless --path "$PROJECT_ROOT" -s res://game/client/prediction_client.gd "${CLIENT_ARGS[@]}" \
  > "$LOG_DIR/client_a.log" 2>&1 &
CLIENT_A_PID=$!
"$GODOT_BIN" --headless --path "$PROJECT_ROOT" -s res://game/client/prediction_client.gd "${CLIENT_ARGS[@]}" \
  > "$LOG_DIR/client_b.log" 2>&1 &
CLIENT_B_PID=$!

wait "$CLIENT_A_PID"; RC_A=$?
wait "$CLIENT_B_PID"; RC_B=$?
wait "$SERVER_PID" || true

echo "===== client_a.log（关键行） ====="
grep -E "CLIENT\] (START|DETERMINISM|WELCOME|INJECT|RECON|EVAL|PASS|FAIL|RESULT)" "$LOG_DIR/client_a.log" | head -30
echo "===== client_b.log（关键行） ====="
grep -E "CLIENT\] (DETERMINISM|WELCOME|INJECT|EVAL|PASS|FAIL|RESULT)" "$LOG_DIR/client_b.log" | head -20

FAILED=0
[ "$RC_A" -eq 0 ] || { echo "[RUNNER] FAIL client_a rc=$RC_A"; FAILED=1; }
[ "$RC_B" -eq 0 ] || { echo "[RUNNER] FAIL client_b rc=$RC_B"; FAILED=1; }
grep -q "CLIENT\] RESULT PASS" "$LOG_DIR/client_a.log" || { echo "[RUNNER] FAIL client_a 无 RESULT PASS"; FAILED=1; }
grep -q "CLIENT\] RESULT PASS" "$LOG_DIR/client_b.log" || { echo "[RUNNER] FAIL client_b 无 RESULT PASS"; FAILED=1; }
grep -q "DETERMINISM PASS" "$LOG_DIR/client_a.log" || { echo "[RUNNER] FAIL 缺少 DETERMINISM PASS"; FAILED=1; }
grep -q "INJECT_PREDICTION_ERROR" "$LOG_DIR/client_a.log" || { echo "[RUNNER] FAIL 缺少误差注入记录"; FAILED=1; }
grep -q "mode=hard" "$LOG_DIR/client_a.log" || { echo "[RUNNER] FAIL 未观测到 hard 校正"; FAILED=1; }
grep -q "mode=smooth" "$LOG_DIR/client_a.log" || { echo "[RUNNER] FAIL 未观测到 smooth 吸收"; FAILED=1; }

if [ "${SKIP_REGRESSION:-0}" != "1" ]; then
  echo "===== 回归：run_net_poc.sh ====="
  bash "$PROJECT_ROOT/tests/integration/run_net_poc.sh" > "$LOG_DIR/net_regression.log" 2>&1
  NET_RC=$?
  tail -6 "$LOG_DIR/net_regression.log"
  if [ "$NET_RC" -ne 0 ]; then
    echo "[RUNNER] FAIL net PoC 回归 rc=$NET_RC"
    FAILED=1
  else
    echo "[RUNNER] PASS net PoC 回归"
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
fi

if [ "$FAILED" -eq 0 ]; then
  echo "[RUNNER] RESULT PASS"
  exit 0
else
  echo "[RUNNER] RESULT FAIL"
  exit 1
fi
