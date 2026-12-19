#!/usr/bin/env bash
# S3-2 跨局解锁（profile_unlocks / battery_pack）集成测试：
#   1) unlock_ops_check.py：settle.py 的 unlock_grant / unlocks 语义（幂等、隔离、拒绝非法输入）
#   2) 真实服务端 + 登录探针：已解锁昵称 vet 首登 batteryInit=150；未解锁昵称 rookie=100
# 退出码：PASS=0 / FAIL 非 0。
# 用法：bash tests/integration/run_unlock_persist_poc.sh
set -uo pipefail

GODOT_BIN="${GODOT_BIN:-/c/Users/12491/AppData/Local/Microsoft/WinGet/Packages/GodotEngine.GodotEngine_Microsoft.Winget.Source_8wekyb3d8bbwe/Godot_v4.8-stable_win64_console.exe}"
PROJECT_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
LOG_DIR="${TMPDIR:-/tmp}/arb_unlock_persist_$$"
mkdir -p "$LOG_DIR"
PORT="${UNLOCK_PORT:-8926}"
DB="$LOG_DIR/ledger.sqlite3"
SETTLE="$PROJECT_ROOT/tools/persistence/settle.py"
FAILED=0

echo "[RUNNER] project=$PROJECT_ROOT port=$PORT log_dir=$LOG_DIR"

# ---- 1) settle.py 解锁 ops（独立 DB，不污染服务端测试库）----
python "$PROJECT_ROOT/tests/integration/unlock_ops_check.py" --settle-script "$SETTLE" --db "$LOG_DIR/ops.sqlite3" \
  > "$LOG_DIR/ops.log" 2>&1
OPS_RC=$?
grep -E "\[FAIL\]|UNLOCKOPS\]" "$LOG_DIR/ops.log" | head -20
if [ "$OPS_RC" -ne 0 ]; then
  echo "[RUNNER] FAIL unlock_ops_check rc=$OPS_RC"
  FAILED=1
fi

# ---- 2) 预置：vet 已解锁 battery_pack ----
GRANT_JSON="$(python "$SETTLE" --db "$DB" --json '{"op":"unlock_grant","nickname":"vet","unlocks":["battery_pack"]}' 2>&1)"
echo "[RUNNER] seed grant: $GRANT_JSON"
echo "$GRANT_JSON" | grep -q '"ok": true' || { echo "[RUNNER] FAIL 预置 unlock_grant 失败"; FAILED=1; }

# ---- 3) 真实服务端 + 探针 ----
"$GODOT_BIN" --headless --path "$PROJECT_ROOT" -s res://game/server/raid_room_server.gd -- \
  --port="$PORT" --seed=7 --window-open=5 --window-close=120 --tick-limit=1500 --enemy-count=0 \
  --rejoin-grace=0 --db="$DB" > "$LOG_DIR/server.log" 2>&1 &
SERVER_PID=$!
READY=0
for _ in $(seq 1 100); do
  if grep -q "SERVER] READY" "$LOG_DIR/server.log" 2>/dev/null; then READY=1; break; fi
  if ! kill -0 "$SERVER_PID" 2>/dev/null; then break; fi
  sleep 0.1
done
if [ "$READY" != "1" ]; then
  echo "[RUNNER] FAIL 服务端未就绪"; tail -20 "$LOG_DIR/server.log"; kill "$SERVER_PID" 2>/dev/null || true; exit 1
fi

"$GODOT_BIN" --headless --path "$PROJECT_ROOT" -s res://tests/integration/unlock_join_probe.gd -- \
  --port="$PORT" --nickname=vet > "$LOG_DIR/probe_vet.log" 2>&1
"$GODOT_BIN" --headless --path "$PROJECT_ROOT" -s res://tests/integration/unlock_join_probe.gd -- \
  --port="$PORT" --nickname=rookie > "$LOG_DIR/probe_rookie.log" 2>&1
sleep 0.2
kill "$SERVER_PID" 2>/dev/null || true
wait "$SERVER_PID" 2>/dev/null || true

echo "===== probe_vet.log ====="
grep -E "PROBE\]|SCRIPT ERROR" "$LOG_DIR/probe_vet.log" | head -5
echo "===== probe_rookie.log ====="
grep -E "PROBE\]|SCRIPT ERROR" "$LOG_DIR/probe_rookie.log" | head -5
echo "===== server.log（PROFILE 行） ====="
grep -E "SERVER\] (PROFILE|JOIN |AUDIT|SCRIPT)" "$LOG_DIR/server.log" | head -10

grep -q "PROBE\] WELCOME nickname=vet .*batteryInit=150" "$LOG_DIR/probe_vet.log" || { echo "[RUNNER] FAIL vet 首登电量应为 150"; FAILED=1; }
grep -q "PROBE\] WELCOME nickname=rookie .*batteryInit=100" "$LOG_DIR/probe_rookie.log" || { echo "[RUNNER] FAIL rookie 首登电量应为 100"; FAILED=1; }
grep -q "PROFILE nick=vet unlocks=\[\"battery_pack\"\] batteryInit=150" "$LOG_DIR/server.log" || { echo "[RUNNER] FAIL 服务端 PROFILE 日志不符（vet）"; FAILED=1; }
if grep -q "SCRIPT ERROR\|Parse Error" "$LOG_DIR/server.log" "$LOG_DIR/probe_vet.log" "$LOG_DIR/probe_rookie.log"; then
  echo "[RUNNER] FAIL 存在 SCRIPT ERROR"; FAILED=1
fi

if [ "$FAILED" -eq 0 ]; then
  echo "[RUNNER] RESULT PASS"
else
  echo "[RUNNER] RESULT FAIL"
fi
exit "$FAILED"
