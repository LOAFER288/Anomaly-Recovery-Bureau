#!/usr/bin/env bash
# T6-S2-RACE 灰盒端到端（真实 ENet）：1 服务端（raid_room_server.gd）+ 2 headless bot（game_bot.gd）+ sqlite 账本。
# 断言（graybox_e2e_check.py，逐条 PASS/FAIL）：
#   ① 两 bot 不同 sessionId/identityMark、同 roomSeed、非重叠出生点；
#   ② roomStatic 6–10 房 + colliders/walls/extraction + 键恰为协议 14 字段（无 items/enemies/lights/players/noises），
#      消息顺序 welcome→roomStatic→state；
#   ③ 物品 band 0→1→2：band1 视图键恰 7 stub 字段且无 surface/cue/carrying/healthBand/flashlightOn/alertBand，
#      band2 才有 surface；所有 state 无 band<=0 实体；
#   ④ bot A recover ok >=2 且含 targetCategory，bot B recover ok >=1；ack ok；payload carrying 反映；
#   ⑤ 窗口未开 extract 拒 invalidState/outOfRange；窗口开仅 1 人在区拒 invalidState；两人在区后 extract ok →
#      同 tick 全员 extracted + 各收 settled；
#   ⑥ settled：total == Σrecovered + (任务奖励 20 if complete)、recovered.value 与 BAL economic 一致、
#      A.unlocks 含 battery_pack / B.unlocks == []；sqlite 账本 2 行且 total 一致；
#      重放同 extract 意图 id → 幂等缓存同 extractionId（INTENT_REPLAY），重复 settle 不产生新行；
#   ⑦ 所有 light kind ⊆ {flashlight,fluorescent,emergency}；⑧ 所有 noises 键恰 FIELD_NOISE 7 字段且 kind ∈ NOISE_KINDS（9 类，含 voice）；
#   ⑩ 负面：越距 recover→outOfRange、伪造手势字段→invalidState、合法 gesture_ok/speak/drop/重拾 受理。
# 说明（TEST OVERRIDE，服务端日志均标注）：
#   --window-open=8 --window-close=180（seed=7 共 8 房；两 bot 以 120u/s 真实寻路扫描房间取件+撤离
#     实测约 120–150s 实时（A 需跑 5 个房才集齐 2 件 target）。主理人建议的 close=45 不够走完，见 handoff）；
#   --tick-limit=6000（200s 上限兜底；正常由 settled hold 10s 先退出）；
#   --enemy-count=0（听伥在实时抖动下会引入非确定结果，e2e 关掉；正式默认仍为 1，可用 ENEMY_COUNT=1 观察）。
# 退出码：PASS=0 / FAIL 非 0。
# 用法：bash tests/integration/run_graybox_e2e.sh
set -uo pipefail

GODOT_BIN="${GODOT_BIN:-/c/Users/12491/AppData/Local/Microsoft/WinGet/Packages/GodotEngine.GodotEngine_Microsoft.Winget.Source_8wekyb3d8bbwe/Godot_v4.8-stable_win64_console.exe}"
PROJECT_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
PORT="${E2E_PORT:-8941}"
SEED="${E2E_SEED:-7}"
ENEMY_COUNT="${ENEMY_COUNT:-0}"
WINDOW_OPEN="${WINDOW_OPEN:-8}"
WINDOW_CLOSE="${WINDOW_CLOSE:-180}"
TICK_LIMIT="${TICK_LIMIT:-6000}"
LOG_DIR="${TMPDIR:-/tmp}/arb_graybox_e2e_$$"
mkdir -p "$LOG_DIR"
DB="$LOG_DIR/settle.sqlite3"

echo "[RUNNER] project=$PROJECT_ROOT port=$PORT seed=$SEED log_dir=$LOG_DIR db=$DB"
echo "[RUNNER] TEST_OVERRIDE window_open=$WINDOW_OPEN window_close=$WINDOW_CLOSE tick_limit=$TICK_LIMIT enemy_count=$ENEMY_COUNT"

# ---- 服务端（最多 3 次启动：本机偶发 exe 启动 ENOENT）----
SERVER_PID=""
SERVER_OK=0
for attempt in 1 2 3; do
  "$GODOT_BIN" --headless --path "$PROJECT_ROOT" -s res://game/server/raid_room_server.gd -- \
    --port="$PORT" --seed="$SEED" --window-open="$WINDOW_OPEN" --window-close="$WINDOW_CLOSE" \
    --rejoin-grace=2 --tick-limit="$TICK_LIMIT" --enemy-count="$ENEMY_COUNT" --db="$DB" \
    > "$LOG_DIR/server.log" 2>&1 &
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

# ---- 两个 bot（以日志 BOT] START 视为启动成功，最多 3 次）----
start_bot() {   # $1=role $2=nickname $3=report $4=log  → 设置 BOT_PID
  local role="$1" nick="$2" report="$3" logf="$4"
  BOT_PID=""
  for attempt in 1 2 3; do
    : > "$logf"
    "$GODOT_BIN" --headless --path "$PROJECT_ROOT" -s res://game/client/game_bot.gd -- \
      --port="$PORT" --role="$role" --nickname="$nick" --report="$report" --max-wall=188 \
      >> "$logf" 2>&1 &
    BOT_PID=$!
    for _ in $(seq 1 30); do
      if grep -q "BOT] START" "$logf" 2>/dev/null; then return 0; fi
      if ! kill -0 "$BOT_PID" 2>/dev/null; then break; fi
      sleep 0.1
    done
    echo "[RUNNER] WARN bot($role) 启动失败 attempt=$attempt（重试）: $(tail -1 "$logf" 2>/dev/null)"
    kill "$BOT_PID" 2>/dev/null || true
    sleep 0.5
  done
  return 0
}

start_bot A botA "$LOG_DIR/rep_a.json" "$LOG_DIR/bot_a.log"
BOT_A_PID="$BOT_PID"
sleep 0.3
start_bot B botB "$LOG_DIR/rep_b.json" "$LOG_DIR/bot_b.log"
BOT_B_PID="$BOT_PID"

wait "$BOT_A_PID"; RC_A=$?
wait "$BOT_B_PID"; RC_B=$?
wait "$SERVER_PID"; RC_S=$?

echo "[RUNNER] rc: botA=$RC_A botB=$RC_B server=$RC_S"
echo "===== server.log（关键行） ====="
grep -E "SERVER\] (READY|TEST_OVERRIDE|JOIN |PEER_|INTENT|GESTURE|EXTRACT|SETTLE|PERSIST|PHASE_|DONE|AUDIT|REJOIN)" "$LOG_DIR/server.log" | head -60
echo "===== bot_a.log ====="
grep -E "BOT\] (START|WELCOME|ROOMSTATIC|SCAN_ROOM|SEND_INTENT|ACK |REPLAY|DONE|REPORT)" "$LOG_DIR/bot_a.log" | head -50
echo "===== bot_b.log ====="
grep -E "BOT\] (START|WELCOME|ROOMSTATIC|SCAN_ROOM|SEND_INTENT|ACK |REPLAY|DONE|REPORT)" "$LOG_DIR/bot_b.log" | head -60

echo "===== 断言 ====="
python "$PROJECT_ROOT/tests/integration/graybox_e2e_check.py" \
  --a "$LOG_DIR/rep_a.json" --b "$LOG_DIR/rep_b.json" \
  --server-log "$LOG_DIR/server.log" --db "$DB" --seed "$SEED"
CHECK_RC=$?

if [ "$CHECK_RC" -eq 0 ]; then
  echo "[RUNNER] RESULT PASS"
  exit 0
else
  echo "[RUNNER] RESULT FAIL (logs: $LOG_DIR)"
  exit 1
fi
