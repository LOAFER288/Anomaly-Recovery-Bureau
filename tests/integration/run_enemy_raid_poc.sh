#!/usr/bin/env bash
# S8 听伥联机闭环实测（ADR-016）：1 服务端（听伥 1 只，默认强度）+ 2 机器人（victim 站桩开手电 / rescuer 见倒地队友走近救援）。
#   时间线（种子 20261220，听伥经 TEST_OVERRIDE 摆在 A 出生点西侧 80u）：
#   prepare 10s → active 20s 听伥激活 → chase → 命中×2（healthBand 2→1→0 倒地，只给受击者发 threatConfirmed）→
#   B 走近 A 30u 内站定 → 3s 救起（healthBand=1 + 4s 无敌 + rescue 噪声）→ 听伥近身接触转追 B → B 倒地 → A 再倒 → teamWiped。
#   断言全部条目由 tests/integration/enemy_raid_check.py 打印（①–⑦，见其文件头）。
# 说明（TEST OVERRIDE，服务端日志均标注）：--enemy-count=1 --enemy-at=128,144 --tick-limit=3600 --rejoin-grace=2 --starter-gear=0
#   （S12 起入局默认发新兵装；本 S8 受击/救援用例保持裸装口径：--starter-gear=0 关闭装备，护甲不吸收伤害）。
#   机器人的 --torch=1 / --enemy-mode=victim|rescuer 为 S8 新增受控行为（默认空=旧行为）。
# 用法：bash tests/integration/run_enemy_raid_poc.sh   （PASS=0 / FAIL 非 0）
set -uo pipefail
GODOT_BIN="${GODOT_BIN:-/c/Users/12491/AppData/Local/Microsoft/WinGet/Packages/GodotEngine.GodotEngine_Microsoft.Winget.Source_8wekyb3d8bbwe/Godot_v4.8-stable_win64_console.exe}"
PROJECT_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
PORT="${ENEMY_PORT:-8959}"
SEED="${ENEMY_SEED:-20261220}"
ENEMY_AT="${ENEMY_AT:-128,144}"
TICK_LIMIT="${ENEMY_TICK_LIMIT:-3600}"
MAX_WALL="${ENEMY_MAX_WALL:-150}"
LOG_DIR="${TMPDIR:-/tmp}/arb_enemy_raid_$$"
mkdir -p "$LOG_DIR"
DB="$LOG_DIR/settle.sqlite3"
SERVER_PID=""
BOT_PIDS=""
trap 'for p in $BOT_PIDS $SERVER_PID; do kill "$p" 2>/dev/null || true; done' EXIT

echo "[RUNNER] project=$PROJECT_ROOT port=$PORT seed=$SEED log_dir=$LOG_DIR"
echo "[RUNNER] TEST_OVERRIDE enemy_count=1 enemy_at=$ENEMY_AT tick_limit=$TICK_LIMIT bots=2 (victim+rescuer) max_wall=$MAX_WALL"

# ---- 服务端（最多 3 次启动）----
SERVER_OK=0
T_READY=0
for attempt in 1 2 3; do
  : > "$LOG_DIR/server.log"
  "$GODOT_BIN" --headless --path "$PROJECT_ROOT" -s res://game/server/raid_room_server.gd -- \
    --port="$PORT" --seed="$SEED" --enemy-count=1 --enemy-at="$ENEMY_AT" --rejoin-grace=2 \
    --starter-gear=0 --tick-limit="$TICK_LIMIT" --db="$DB" \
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

start_bot() {  # $1=role $2=nickname $3=report $4=log $5=mode $6=torch  → 设置 BOT_PID（空=启动失败）
  local role="$1" nick="$2" report="$3" logf="$4" emode="$5" torch="$6"
  BOT_PID=""
  for attempt in 1 2 3; do
    : > "$logf"
    "$GODOT_BIN" --headless --path "$PROJECT_ROOT" -s res://game/client/game_bot.gd -- \
      --port="$PORT" --role="$role" --nickname="$nick" --report="$report" --max-wall="$MAX_WALL" \
      --enemy-mode="$emode" --torch="$torch" \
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

# A（victim）先入 → s_01 / 徽记 1；B（rescuer）后入 → s_02 / 徽记 2
PID_A=""; PID_B=""
start_bot A enemyA "$LOG_DIR/rep_a.json" "$LOG_DIR/bot_a.log" victim 1 && PID_A="$BOT_PID" && BOT_PIDS="$BOT_PIDS $PID_A"
sleep 0.3
start_bot B enemyB "$LOG_DIR/rep_b.json" "$LOG_DIR/bot_b.log" rescuer 0 && PID_B="$BOT_PID" && BOT_PIDS="$BOT_PIDS $PID_B"

RC_A=1; RC_B=1
[ -n "$PID_A" ] && { wait "$PID_A"; RC_A=$?; }
[ -n "$PID_B" ] && { wait "$PID_B"; RC_B=$?; }

# 等服务端 DONE 行并记录墙钟
T_DONE=0
for _ in $(seq 1 1200); do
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

echo "[RUNNER] rc: A=$RC_A B=$RC_B server=$RC_S wall=${WALL_S}s"
echo "===== server.log（听伥/结算关键行） ====="
grep -E "SERVER\] (READY|TEST_OVERRIDE|JOIN |THREAT_CONFIRMED|SETTLE|SETTLE_ERROR|SETTLE_TIMEOUT|PERSIST|PROFILE|PHASE_|DONE|AUDIT|REJOIN)" "$LOG_DIR/server.log" \
  | cut -c1-200 | head -40
echo "===== 机器人 DONE 行 ====="
grep -h "BOT] DONE" "$LOG_DIR"/bot_*.log | cut -c1-160

echo "===== 断言 ====="
python "$PROJECT_ROOT/tests/integration/enemy_raid_check.py" \
  --reports "$LOG_DIR/rep_a.json" "$LOG_DIR/rep_b.json" \
  --server-log "$LOG_DIR/server.log" --db "$DB" --wall-s "$WALL_S" --seed "$SEED"
CHECK_RC=$?
if [ "$CHECK_RC" -eq 0 ]; then echo "[RUNNER] RESULT PASS"; exit 0; else echo "[RUNNER] RESULT FAIL (logs: $LOG_DIR)"; exit 1; fi
