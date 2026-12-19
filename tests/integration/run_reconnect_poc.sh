#!/usr/bin/env bash
# T6-S2-RACE 断线宽限 / 重连 PoC（真实 ENet）：1 服务端 + 1 headless bot（game_bot.gd --mode=reconnect）。
# 流程：连接 → 取 1 件 → 断线 → 0.8s 后带 token 重连（--rejoin-grace=2，宽限内）→ 再断线 → 3.0s 后带同 token 重连（宽限已过期）。
# 断言见 graybox_reconnect_check.py（R0–R3d）。退出码：PASS=0 / FAIL 非 0。
# 用法：bash tests/integration/run_reconnect_poc.sh
set -uo pipefail

GODOT_BIN="${GODOT_BIN:-/c/Users/12491/AppData/Local/Microsoft/WinGet/Packages/GodotEngine.GodotEngine_Microsoft.Winget.Source_8wekyb3d8bbwe/Godot_v4.8-stable_win64_console.exe}"
PROJECT_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
PORT="${RC_PORT:-8943}"
SEED="${RC_SEED:-7}"
LOG_DIR="${TMPDIR:-/tmp}/arb_reconnect_poc_$$"
mkdir -p "$LOG_DIR"
DB="$LOG_DIR/settle.sqlite3"

echo "[RUNNER] project=$PROJECT_ROOT port=$PORT seed=$SEED log_dir=$LOG_DIR"
echo "[RUNNER] TEST_OVERRIDE window_open=6 window_close=90 rejoin_grace=2 tick_limit=2400 enemy_count=0"

# 启动服务端（最多 3 次：本机偶发 exe 启动 ENOENT，重试即可）
SERVER_PID=""
SERVER_OK=0
for attempt in 1 2 3; do
  "$GODOT_BIN" --headless --path "$PROJECT_ROOT" -s res://game/server/raid_room_server.gd -- \
    --port="$PORT" --seed="$SEED" --window-open=6 --window-close=90 --rejoin-grace=2 \
    --tick-limit=2400 --enemy-count=0 --db="$DB" > "$LOG_DIR/server.log" 2>&1 &
  SERVER_PID=$!
  for _ in $(seq 1 80); do
    if grep -q "SERVER] READY" "$LOG_DIR/server.log" 2>/dev/null; then SERVER_OK=1; break; fi
    if ! kill -0 "$SERVER_PID" 2>/dev/null; then break; fi
    sleep 0.1
  done
  if [ "$SERVER_OK" = "1" ]; then break; fi
  echo "[RUNNER] WARN 服务端启动失败 attempt=$attempt（重试）: $(tail -1 "$LOG_DIR/server.log" 2>/dev/null)"
  kill "$SERVER_PID" 2>/dev/null || true
  sleep 0.5
done
if [ "$SERVER_OK" != "1" ]; then
  echo "[RUNNER] FATAL 服务端未就绪"
  tail -30 "$LOG_DIR/server.log"
  exit 1
fi

# 启动 bot（同样最多 3 次；以日志出现 BOT] START 视为启动成功）
BOT_PID=""
BOT_OK=0
for attempt in 1 2 3; do
  : > "$LOG_DIR/bot.log"
  "$GODOT_BIN" --headless --path "$PROJECT_ROOT" -s res://game/client/game_bot.gd -- \
    --port="$PORT" --mode=reconnect --role=R --nickname=reconn --report="$LOG_DIR/rep.json" --max-wall=100 \
    >> "$LOG_DIR/bot.log" 2>&1 &
  BOT_PID=$!
  for _ in $(seq 1 30); do
    if grep -q "BOT] START" "$LOG_DIR/bot.log" 2>/dev/null; then BOT_OK=1; break; fi
    if ! kill -0 "$BOT_PID" 2>/dev/null; then break; fi
    sleep 0.1
  done
  if [ "$BOT_OK" = "1" ]; then break; fi
  echo "[RUNNER] WARN bot 启动失败 attempt=$attempt（重试）: $(tail -1 "$LOG_DIR/bot.log" 2>/dev/null)"
  kill "$BOT_PID" 2>/dev/null || true
  sleep 0.5
done

wait "$BOT_PID"; RC_BOT=$?
sleep 0.3
kill "$SERVER_PID" 2>/dev/null || true
wait "$SERVER_PID" 2>/dev/null || true

echo "[RUNNER] rc: bot=$RC_BOT"
echo "===== server.log（关键行） ====="
grep -E "SERVER\] (READY|TEST_OVERRIDE|JOIN |PEER_|REJOIN|INTENT|EXTRACT|SETTLE|PHASE_|DONE|AUDIT)" "$LOG_DIR/server.log" | head -50
echo "===== bot.log ====="
grep -E "BOT\] (START|WELCOME|ROOMSTATIC|SCAN_ROOM|SEND_INTENT|ACK |DISCONNECT|DONE|REPORT)" "$LOG_DIR/bot.log" | head -40

echo "===== 断言 ====="
python "$PROJECT_ROOT/tests/integration/graybox_reconnect_check.py" \
  --report "$LOG_DIR/rep.json" --server-log "$LOG_DIR/server.log"
CHECK_RC=$?

if [ "$CHECK_RC" -eq 0 ]; then
  echo "[RUNNER] RESULT PASS"
  exit 0
else
  echo "[RUNNER] RESULT FAIL (logs: $LOG_DIR)"
  exit 1
fi
