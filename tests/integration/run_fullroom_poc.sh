#!/usr/bin/env bash
# S5-3 4 人满员并发结算 + 长局稳定性实测（ADR-013）：1 服务端 + 4 机器人（2A+2B，真实 ENet，30Hz 输入）。
#   窗口 2s 开、300s 关（若 4 人全部在区内发起 extract → 同 tick 全员登载 → 4 个并行异步结算任务串行落账）。
#   断言由 tests/integration/fullroom_check.py 逐条打印（①–⑧，见其文件头）。
# 说明（TEST OVERRIDE，服务端日志均标注）：--window-open=2 --window-close=300 --tick-limit=8400 --enemy-count=0；
#   机器人 --max-wall=290。种子/超时可用环境变量覆盖（FULLROOM_SEED / FULLROOM_OPEN / FULLROOM_CLOSE / FULLROOM_TICK_LIMIT）。
# 用法：bash tests/integration/run_fullroom_poc.sh   （PASS=0 / FAIL 非 0）
set -uo pipefail
GODOT_BIN="${GODOT_BIN:-/c/Users/12491/AppData/Local/Microsoft/WinGet/Packages/GodotEngine.GodotEngine_Microsoft.Winget.Source_8wekyb3d8bbwe/Godot_v4.8-stable_win64_console.exe}"
PROJECT_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
PORT="${FULLROOM_PORT:-8956}"
SEED="${FULLROOM_SEED:-7}"
WINDOW_OPEN="${FULLROOM_OPEN:-2}"
WINDOW_CLOSE="${FULLROOM_CLOSE:-300}"
TICK_LIMIT="${FULLROOM_TICK_LIMIT:-8400}"
MAX_WALL="${FULLROOM_MAX_WALL:-290}"
LOG_DIR="${TMPDIR:-/tmp}/arb_fullroom_$$"
mkdir -p "$LOG_DIR"
DB="$LOG_DIR/settle.sqlite3"
SERVER_PID=""
BOT_PIDS=""
trap 'for p in $BOT_PIDS $SERVER_PID; do kill "$p" 2>/dev/null || true; done' EXIT

echo "[RUNNER] project=$PROJECT_ROOT port=$PORT seed=$SEED log_dir=$LOG_DIR"
echo "[RUNNER] TEST_OVERRIDE window_open=$WINDOW_OPEN window_close=$WINDOW_CLOSE tick_limit=$TICK_LIMIT enemy_count=0 bots=4 max_wall=$MAX_WALL"

# ---- 服务端（最多 3 次启动）----
SERVER_OK=0
T_READY=0
for attempt in 1 2 3; do
  : > "$LOG_DIR/server.log"
  "$GODOT_BIN" --headless --path "$PROJECT_ROOT" -s res://game/server/raid_room_server.gd -- \
    --port="$PORT" --seed="$SEED" --window-open="$WINDOW_OPEN" --window-close="$WINDOW_CLOSE" \
    --rejoin-grace=2 --tick-limit="$TICK_LIMIT" --enemy-count=0 --db="$DB" \
    > "$LOG_DIR/server.log" 2>&1 &
  SERVER_PID=$!
  for _ in $(seq 1 160); do
    if grep -q "SERVER] READY" "$LOG_DIR/server.log" 2>/dev/null; then SERVER_OK=1; T_READY=$(date +%s.%N); break; fi
    if ! kill -0 "$SERVER_PID" 2>/dev/null; then break; fi
    sleep 0.05
  done
  [ "$SERVER_OK" = "1" ] && break
  echo "[RUNNER] WARN 服务端启动失败 attempt=$attempt: $(tail -1 "$LOG_DIR/server.log" 2>/dev/null)"
  kill "$SERVER_PID" 2>/dev/null || true
  sleep 0.5
done
if [ "$SERVER_OK" != "1" ]; then echo "[RUNNER] FATAL 服务端未就绪"; tail -30 "$LOG_DIR/server.log"; exit 1; fi

start_bot() {  # $1=role $2=nickname $3=report $4=log  → 设置 BOT_PID（0 表示启动失败）
  local role="$1" nick="$2" report="$3" logf="$4"
  BOT_PID=""
  for attempt in 1 2 3; do
    : > "$logf"
    "$GODOT_BIN" --headless --path "$PROJECT_ROOT" -s res://game/client/game_bot.gd -- \
      --port="$PORT" --role="$role" --nickname="$nick" --report="$report" --max-wall="$MAX_WALL" \
      >> "$logf" 2>&1 &
    BOT_PID=$!
    for _ in $(seq 1 40); do
      if grep -q "BOT] START" "$logf" 2>/dev/null; then return 0; fi
      if ! kill -0 "$BOT_PID" 2>/dev/null; then break; fi
      sleep 0.1
    done
    echo "[RUNNER] WARN bot($nick) 启动失败 attempt=$attempt: $(tail -1 "$logf" 2>/dev/null)"
    kill "$BOT_PID" 2>/dev/null || true
    sleep 0.5
  done
  BOT_PID=""
  return 1
}

# 4 个机器人错峰 0.3s 入局（2A + 2B）：A1 A2 各带出 2 件含目标；B1 B2 各带出非目标 1 件（物资耗尽者空手随队）
PID_A1=""; PID_B1=""; PID_A2=""; PID_B2=""
start_bot A botA1 "$LOG_DIR/rep_a1.json" "$LOG_DIR/bot_a1.log" && PID_A1="$BOT_PID" && BOT_PIDS="$BOT_PIDS $PID_A1"
sleep 0.3
start_bot B botB1 "$LOG_DIR/rep_b1.json" "$LOG_DIR/bot_b1.log" && PID_B1="$BOT_PID" && BOT_PIDS="$BOT_PIDS $PID_B1"
sleep 0.3
start_bot A botA2 "$LOG_DIR/rep_a2.json" "$LOG_DIR/bot_a2.log" && PID_A2="$BOT_PID" && BOT_PIDS="$BOT_PIDS $PID_A2"
sleep 0.3
start_bot B botB2 "$LOG_DIR/rep_b2.json" "$LOG_DIR/bot_b2.log" && PID_B2="$BOT_PID" && BOT_PIDS="$BOT_PIDS $PID_B2"

# 逐个等机器人退出（各自 --max-wall 兜底）
RC_A1=1; RC_B1=1; RC_A2=1; RC_B2=1
[ -n "$PID_A1" ] && { wait "$PID_A1"; RC_A1=$?; }
[ -n "$PID_B1" ] && { wait "$PID_B1"; RC_B1=$?; }
[ -n "$PID_A2" ] && { wait "$PID_A2"; RC_A2=$?; }
[ -n "$PID_B2" ] && { wait "$PID_B2"; RC_B2=$?; }

# 等服务端 DONE 行并记录墙钟（若未 DONE 则再等其退出，由断言判 FAIL）
T_DONE=0
for _ in $(seq 1 400); do
  if grep -q "SERVER] DONE " "$LOG_DIR/server.log" 2>/dev/null; then T_DONE=$(date +%s.%N); break; fi
  kill -0 "$SERVER_PID" 2>/dev/null || break
  sleep 0.05
done
for _ in $(seq 1 400); do kill -0 "$SERVER_PID" 2>/dev/null || break; sleep 0.05; done
if kill -0 "$SERVER_PID" 2>/dev/null; then echo "[RUNNER] WARN 服务端 DONE 后仍未退出"; kill "$SERVER_PID" 2>/dev/null || true; fi
wait "$SERVER_PID" 2>/dev/null; RC_S=$?
SERVER_PID=""
WALL_S="0"
if [ "$T_DONE" != "0" ]; then WALL_S="$(python -c "print('%.2f' % ($T_DONE - $T_READY))")"; fi

echo "[RUNNER] rc: A1=$RC_A1 B1=$RC_B1 A2=$RC_A2 B2=$RC_B2 server=$RC_S wall=${WALL_S}s"
echo "===== server.log（关键行） ====="
grep -E "SERVER\] (READY|TEST_OVERRIDE|JOIN |INTENT|EXTRACT|SETTLE|SETTLE_ERROR|SETTLE_TIMEOUT|PERSIST|PROFILE|PHASE_|DONE|AUDIT|REJOIN)" "$LOG_DIR/server.log" \
  | grep -v "kind=recover ok=true\|kind=drop ok=true\|kind=speak ok=true\|kind=extract ok=false\|ok=false reason" | cut -c1-200 | head -40
echo "===== 机器人 DONE 行 ====="
grep -h "BOT\] DONE" "$LOG_DIR"/bot_*.log | cut -c1-160

echo "===== 断言 ====="
python "$PROJECT_ROOT/tests/integration/fullroom_check.py" \
  --reports "$LOG_DIR/rep_a1.json" "$LOG_DIR/rep_b1.json" "$LOG_DIR/rep_a2.json" "$LOG_DIR/rep_b2.json" \
  --server-log "$LOG_DIR/server.log" --db "$DB" \
  --settle-script "$PROJECT_ROOT/tools/persistence/settle.py" --wall-s "$WALL_S" --seed "$SEED"
CHECK_RC=$?
if [ "$CHECK_RC" -eq 0 ]; then echo "[RUNNER] RESULT PASS"; exit 0; else echo "[RUNNER] RESULT FAIL (logs: $LOG_DIR)"; exit 1; fi
