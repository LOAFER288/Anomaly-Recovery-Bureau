#!/usr/bin/env bash
# T5-S1-SILHOUETTE（S1-11）集成测试：1 服务端 + 2 headless 客户端。
# 覆盖：L1 stub 仅七字段、姿态 stand→down→trapped→stand、六类手势逐一可通过、
#   冷却/非法手势/伪造 silhouetteId/同 tick 刷屏被拒且不广播、identityMark 正交不变；
#   首步另跑 silhouette_window_poc.gd（纯核心）：seen_seqs 300 条滑窗裁剪（第 301 条驱逐第 1 条、窗口≤300）。
# 回归：run_intent_settle_poc.sh（内部含 anomaly / prediction / net / schema）。
# 退出码：PASS=0 / FAIL 非 0。
# 用法：bash tests/integration/run_silhouette_poc.sh
set -uo pipefail

GODOT_BIN="${GODOT_BIN:-/c/Users/12491/AppData/Local/Microsoft/WinGet/Packages/GodotEngine.GodotEngine_Microsoft.Winget.Source_8wekyb3d8bbwe/Godot_v4.8-stable_win64_console.exe}"
PROJECT_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
LOG_DIR="${TMPDIR:-/tmp}/arb_silhouette_poc"
mkdir -p "$LOG_DIR"

echo "[RUNNER] project=$PROJECT_ROOT log_dir=$LOG_DIR"

# ---- 首步：seen_seqs 300 滑窗定向断言（纯核心；T6-S2-HARDEN 新增，见 silhouette_window_poc.gd）----
echo "===== seen_seqs 300 滑窗断言（silhouette_window_poc.gd）====="
WIN_RC=1
for attempt in 1 2 3; do
  "$GODOT_BIN" --headless --path "$PROJECT_ROOT" -s res://tests/integration/silhouette_window_poc.gd > "$LOG_DIR/window.log" 2>&1
  WIN_RC=$?
  if grep -q "\[WINDOW\] RESULT" "$LOG_DIR/window.log" 2>/dev/null; then break; fi
  echo "[RUNNER] WARN 滑窗断言启动失败 attempt=$attempt（重试）"
  sleep 0.3
done
grep -E "\[WINDOW\] (PASS|FAIL|SUMMARY|RESULT)" "$LOG_DIR/window.log" | head -20

"$GODOT_BIN" --headless --path "$PROJECT_ROOT" -s res://game/server/silhouette_server.gd \
  > "$LOG_DIR/server.log" 2>&1 &
SERVER_PID=$!

for _ in $(seq 1 40); do
  if grep -q "SERVER] READY" "$LOG_DIR/server.log" 2>/dev/null; then break; fi
  sleep 0.1
done
if ! grep -q "SERVER] READY" "$LOG_DIR/server.log" 2>/dev/null; then
  echo "[RUNNER] FATAL 服务端未就绪：$LOG_DIR/server.log"
  tail -20 "$LOG_DIR/server.log"
  kill "$SERVER_PID" 2>/dev/null || true
  exit 1
fi

"$GODOT_BIN" --headless --path "$PROJECT_ROOT" -s res://game/client/silhouette_client.gd > "$LOG_DIR/client_a.log" 2>&1 &
CLIENT_A_PID=$!
"$GODOT_BIN" --headless --path "$PROJECT_ROOT" -s res://game/client/silhouette_client.gd > "$LOG_DIR/client_b.log" 2>&1 &
CLIENT_B_PID=$!

wait "$CLIENT_A_PID"; RC_A=$?
wait "$CLIENT_B_PID"; RC_B=$?
wait "$SERVER_PID" || true

echo "===== server.log（关键行） ====="
grep -E "SERVER\] (READY|PEER_CONNECTED|GESTURE|DONE|AUDIT)" "$LOG_DIR/server.log" | head -60
echo "===== client_a.log（结论） ====="
grep -E "CLIENT\] (WELCOME|ACK|PASS|FAIL|RESULT)" "$LOG_DIR/client_a.log" | head -50
echo "===== client_b.log（结论） ====="
grep -E "CLIENT\] (WELCOME|PASS|FAIL|RESULT)" "$LOG_DIR/client_b.log" | head -30

FAILED=0
[ "$WIN_RC" -eq 0 ] || { echo "[RUNNER] FAIL 滑窗断言 rc=$WIN_RC"; FAILED=1; }
grep -q "\[WINDOW\] RESULT PASS" "$LOG_DIR/window.log" || { echo "[RUNNER] FAIL 滑窗断言无 RESULT PASS"; FAILED=1; }
[ "$RC_A" -eq 0 ] || { echo "[RUNNER] FAIL client_a rc=$RC_A"; FAILED=1; }
[ "$RC_B" -eq 0 ] || { echo "[RUNNER] FAIL client_b rc=$RC_B"; FAILED=1; }
grep -q "RESULT PASS" "$LOG_DIR/client_a.log" || { echo "[RUNNER] FAIL client_a 无 RESULT PASS"; FAILED=1; }
grep -q "RESULT PASS" "$LOG_DIR/client_b.log" || { echo "[RUNNER] FAIL client_b 无 RESULT PASS"; FAILED=1; }
grep -q "accepted=6" "$LOG_DIR/server.log" || { echo "[RUNNER] FAIL 服务端未记录 accepted=6"; FAILED=1; }
grep -q "forged_rejected=1" "$LOG_DIR/server.log" || { echo "[RUNNER] FAIL 服务端未记录 forged_rejected=1"; FAILED=1; }

if [ "${SKIP_REGRESSION:-0}" != "1" ]; then
  echo "===== 回归：intent/anomaly/prediction/net/schema ====="
  bash "$PROJECT_ROOT/tests/integration/run_intent_settle_poc.sh" > "$LOG_DIR/regression.log" 2>&1
  REG_RC=$?
  tail -12 "$LOG_DIR/regression.log"
  if [ "$REG_RC" -ne 0 ]; then
    echo "[RUNNER] FAIL 回归 rc=$REG_RC"
    FAILED=1
  else
    echo "[RUNNER] PASS 回归"
  fi
fi

if [ "$FAILED" -eq 0 ]; then
  echo "[RUNNER] RESULT PASS"
  exit 0
else
  echo "[RUNNER] RESULT FAIL"
  exit 1
fi
