#!/usr/bin/env bash
# T5-S1-INTENT（S1-10 + S1-3）集成测试：1 服务端 + 2 headless 客户端 + Python sqlite3 旁路。
# 断言：
#   1) 合法 recover → ok:true；各非法原因码（cooldown/rateLimited/outOfRange/notOwner/invalidState）各由真实分支返回；
#   2) 不可见物品与不存在物品返回同一原因码（不泄露 L0 存在性）；
#   3) extract 生成 extractionId 并结算；重放同一意图返回同一 extractionId；
#   4) sqlite ledger：同一 (session_id, extraction_id) 重复 settle 只有 1 条流水（直接重放幂等键验证）；
#   5) 回归：anomaly PoC、prediction/net PoC、schema 51+ 项通过。
# 退出码：PASS=0 / FAIL 非 0。
# 用法：bash tests/integration/run_intent_settle_poc.sh
set -uo pipefail

GODOT_BIN="${GODOT_BIN:-/c/Users/12491/AppData/Local/Microsoft/WinGet/Packages/GodotEngine.GodotEngine_Microsoft.Winget.Source_8wekyb3d8bbwe/Godot_v4.8-stable_win64_console.exe}"
PROJECT_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
LOG_DIR="${TMPDIR:-/tmp}/arb_intent_poc"
mkdir -p "$LOG_DIR"
# 每次运行使用唯一 DB 文件，避免 Windows 下 TMPDIR 反斜杠路径导致 rm 清理失败而读到旧流水。
DB="$LOG_DIR/settle_$$.sqlite3"

echo "[RUNNER] project=$PROJECT_ROOT log_dir=$LOG_DIR db=$DB"
"$GODOT_BIN" --headless --path "$PROJECT_ROOT" -s res://game/server/intent_server.gd -- --db="$DB" \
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

"$GODOT_BIN" --headless --path "$PROJECT_ROOT" -s res://game/client/intent_client.gd > "$LOG_DIR/client_a.log" 2>&1 &
CLIENT_A_PID=$!
"$GODOT_BIN" --headless --path "$PROJECT_ROOT" -s res://game/client/intent_client.gd > "$LOG_DIR/client_b.log" 2>&1 &
CLIENT_B_PID=$!

wait "$CLIENT_A_PID"; RC_A=$?
wait "$CLIENT_B_PID"; RC_B=$?
wait "$SERVER_PID" || true

echo "===== server.log（关键行） ====="
grep -E "SERVER\] (READY|PEER_CONNECTED|INTENT|INTENT_REPLAY|EXTRACT|SETTLE_ERROR|PERSIST |DONE|AUDIT)" "$LOG_DIR/server.log" | head -50
echo "===== client_a.log（结论） ====="
grep -E "CLIENT\] (WELCOME|ACK|EVENT|PASS|FAIL|RESULT)" "$LOG_DIR/client_a.log" | head -50
echo "===== client_b.log（结论） ====="
grep -E "CLIENT\] (WELCOME|ACK|EVENT|PASS|FAIL|RESULT)" "$LOG_DIR/client_b.log" | head -40

FAILED=0
[ "$RC_A" -eq 0 ] || { echo "[RUNNER] FAIL client_a rc=$RC_A"; FAILED=1; }
[ "$RC_B" -eq 0 ] || { echo "[RUNNER] FAIL client_b rc=$RC_B"; FAILED=1; }
grep -q "RESULT PASS" "$LOG_DIR/client_a.log" || { echo "[RUNNER] FAIL client_a 无 RESULT PASS"; FAILED=1; }
grep -q "RESULT PASS" "$LOG_DIR/client_b.log" || { echo "[RUNNER] FAIL client_b 无 RESULT PASS"; FAILED=1; }
grep -q "INTENT_REPLAY" "$LOG_DIR/server.log" || { echo "[RUNNER] FAIL 服务端未见 INTENT_REPLAY（幂等缓存未命中）"; FAILED=1; }
grep -q "SETTLE_ERROR" "$LOG_DIR/server.log" && { echo "[RUNNER] FAIL 服务端出现 SETTLE_ERROR"; FAILED=1; }

echo "===== DB 幂等断言 ====="
COUNT_JSON="$(python "$PROJECT_ROOT/tools/persistence/settle.py" --db "$DB" --json '{"op":"count"}')"
echo "[RUNNER] count: $COUNT_JSON"
if ! COUNT_JSON="$COUNT_JSON" python - <<'PY'
import json, os, sys
data = json.loads(os.environ["COUNT_JSON"])
ok = bool(data.get("ok")) and data.get("rows") == 1
keys = data.get("keys", [])
if len(keys) != 1 or keys[0].get("sessionId") != "s_02" or keys[0].get("total", -1) != 10:
    ok = False
print("[RUNNER]", "PASS" if ok else "FAIL", "ledger 行数=1 且 key=(s_02,total=10)（实际 rows=%s keys=%s）" % (data.get("rows"), keys))
sys.exit(0 if ok else 1)
PY
then FAILED=1; fi

EXTRACT_ID="$(grep -o 'extractionId=x_[A-Za-z0-9_]*' "$LOG_DIR/client_b.log" | head -1 | cut -d= -f2)"
echo "[RUNNER] extractionId from client_b: [$EXTRACT_ID]"
if [ -z "$EXTRACT_ID" ]; then
  echo "[RUNNER] FAIL 未能从 client_b 日志取得 extractionId"
  FAILED=1
else
  SUMMARY="{\"extractionId\":\"$EXTRACT_ID\",\"sessionId\":\"s_02\",\"missionId\":\"m_01\",\"recovered\":[{\"itemId\":\"e_s02\",\"value\":10}],\"penalties\":[],\"total\":10,\"durabilityChanges\":[],\"serverTime\":0}"
  DUP_JSON="$(python "$PROJECT_ROOT/tools/persistence/settle.py" --db "$DB" --json "{\"op\":\"settle\",\"summary\":$SUMMARY}")"
  echo "[RUNNER] replay settle: $DUP_JSON"
  if ! DUP_JSON="$DUP_JSON" python - <<'PY'
import json, os, sys
data = json.loads(os.environ["DUP_JSON"])
ok = bool(data.get("ok")) and data.get("duplicate") is True and data.get("rows") == 1
print("[RUNNER]", "PASS" if ok else "FAIL", "重复提交同一幂等键：duplicate=true 且 rows 仍为 1（实际 duplicate=%s rows=%s）" % (data.get("duplicate"), data.get("rows")))
sys.exit(0 if ok else 1)
PY
  then FAILED=1; fi
fi

if [ "${SKIP_REGRESSION:-0}" != "1" ]; then
  echo "===== 回归：anomaly PoC ====="
  bash "$PROJECT_ROOT/tests/integration/run_anomaly_poc.sh" > "$LOG_DIR/anomaly_regression.log" 2>&1
  if [ $? -ne 0 ]; then echo "[RUNNER] FAIL anomaly PoC 回归"; FAILED=1; else echo "[RUNNER] PASS anomaly PoC 回归"; fi
  echo "===== 回归：prediction + net PoC + schema ====="
  bash "$PROJECT_ROOT/tests/integration/run_prediction_poc.sh" > "$LOG_DIR/pred_regression.log" 2>&1
  if [ $? -ne 0 ]; then echo "[RUNNER] FAIL prediction/net PoC 回归"; FAILED=1; else echo "[RUNNER] PASS prediction/net PoC 回归"; fi
  echo "===== 回归：schema ====="
  python "$PROJECT_ROOT/tools/ci/schema_validate.py" --project-root "$PROJECT_ROOT" > "$LOG_DIR/schema.log" 2>&1
  if [ $? -ne 0 ]; then echo "[RUNNER] FAIL schema 校验"; FAILED=1; else tail -2 "$LOG_DIR/schema.log"; echo "[RUNNER] PASS schema 校验"; fi
fi

if [ "$FAILED" -eq 0 ]; then
  echo "[RUNNER] RESULT PASS"
  exit 0
else
  echo "[RUNNER] RESULT FAIL"
  exit 1
fi
