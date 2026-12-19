#!/usr/bin/env bash
# S3-3（ADR-006 / D2'）WebSocket 传输通道 PoC：
#   raid_room_server --transport=ws（WebSocketMultiplayerPeer.create_server）+
#   探针 --transport=ws 登录 + 机器人 --transport=ws 打完一局并结算。
# 断言：服务端 TRANSPORT mode=ws；探针收到 welcome；bot 报告 exitCode=0 且 settledEvents=1、JOIN 成功；
#   无 SCRIPT ERROR。退出码：PASS=0 / FAIL 非 0。
# 用法：bash tests/integration/run_ws_transport_poc.sh
set -uo pipefail

GODOT_BIN="${GODOT_BIN:-/c/Users/12491/AppData/Local/Microsoft/WinGet/Packages/GodotEngine.GodotEngine_Microsoft.Winget.Source_8wekyb3d8bbwe/Godot_v4.8-stable_win64_console.exe}"
PROJECT_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
LOG_DIR="${TMPDIR:-/tmp}/arb_ws_poc_$$"
mkdir -p "$LOG_DIR"
PORT="${WS_PORT:-8927}"
DB="$LOG_DIR/ledger.sqlite3"
REPORT="$LOG_DIR/bot_ws.json"
FAILED=0

echo "[RUNNER] project=$PROJECT_ROOT port=$PORT log_dir=$LOG_DIR"

"$GODOT_BIN" --headless --path "$PROJECT_ROOT" -s res://game/server/raid_room_server.gd -- \
  --transport=ws --port="$PORT" --seed=7 --window-open=8 --window-close=180 --rejoin-grace=2 \
  --tick-limit=6000 --enemy-count=0 --db="$DB" > "$LOG_DIR/server.log" 2>&1 &
SERVER_PID=$!
READY=0
for _ in $(seq 1 100); do
  if grep -q "SERVER] READY" "$LOG_DIR/server.log" 2>/dev/null; then READY=1; break; fi
  if ! kill -0 "$SERVER_PID" 2>/dev/null; then break; fi
  sleep 0.1
done
if [ "$READY" != "1" ]; then
  echo "[RUNNER] FAIL 服务端未就绪"; tail -25 "$LOG_DIR/server.log"; kill "$SERVER_PID" 2>/dev/null || true; exit 1
fi

"$GODOT_BIN" --headless --path "$PROJECT_ROOT" -s res://tests/integration/unlock_join_probe.gd -- \
  --transport=ws --port="$PORT" --nickname=wsprobe > "$LOG_DIR/probe.log" 2>&1
"$GODOT_BIN" --headless --path "$PROJECT_ROOT" -s res://game/client/game_bot.gd -- \
  --transport=ws --port="$PORT" --role=A --nickname=wsbot --report="$REPORT" --max-wall=188 \
  > "$LOG_DIR/bot.log" 2>&1
BOT_RC=$?
sleep 0.3
kill "$SERVER_PID" 2>/dev/null || true
wait "$SERVER_PID" 2>/dev/null || true

echo "===== probe.log ====="
grep -E "PROBE\]|SCRIPT ERROR" "$LOG_DIR/probe.log" | head -4
echo "===== bot.log（关键行） ====="
grep -E "BOT\] (START|CONNECTED|WELCOME|DONE|FATAL)|SCRIPT ERROR" "$LOG_DIR/bot.log" | head -8
echo "===== server.log（关键行） ====="
grep -E "SERVER\] (TRANSPORT|READY|JOIN |SETTLE |UNLOCK_GRANT|AUDIT)" "$LOG_DIR/server.log" | head -10

grep -q "SERVER\] TRANSPORT mode=ws" "$LOG_DIR/server.log" || { echo "[RUNNER] FAIL 服务端非 ws 传输"; FAILED=1; }
grep -q "PROBE\] WELCOME nickname=wsprobe" "$LOG_DIR/probe.log" || { echo "[RUNNER] FAIL WS 探针未收到 welcome"; FAILED=1; }
REPORT_CHECK="$(python - "$REPORT" <<'PY'
import json, sys
try:
    r = json.load(open(sys.argv[1], encoding="utf-8"))
except Exception as exc:
    print(f"bad-report {exc}"); sys.exit(0)
ok = r.get("exitCode") == 0 and int(r.get("counts", {}).get("settledEvents", 0)) == 1
print("ok" if ok else f"exitCode={r.get('exitCode')} settled={r.get('counts', {}).get('settledEvents')}")
PY
)"
echo "[RUNNER] report check: $REPORT_CHECK (bot rc=$BOT_RC)"
[ "$REPORT_CHECK" = "ok" ] || { echo "[RUNNER] FAIL ws 机器人未完成结算局"; FAILED=1; }
grep -q "SERVER\] JOIN .*nickname=wsbot" "$LOG_DIR/server.log" || { echo "[RUNNER] FAIL 服务端无 wsbot JOIN"; FAILED=1; }
if grep -q "SCRIPT ERROR\|Parse Error" "$LOG_DIR/server.log" "$LOG_DIR/probe.log" "$LOG_DIR/bot.log"; then
  echo "[RUNNER] FAIL 存在 SCRIPT ERROR"; FAILED=1
fi

if [ "$FAILED" -eq 0 ]; then
  echo "[RUNNER] RESULT PASS"
else
  echo "[RUNNER] RESULT FAIL"
fi
exit "$FAILED"
