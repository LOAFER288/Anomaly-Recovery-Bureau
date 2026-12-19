#!/usr/bin/env bash
# S7-1 入房读档异步化实测（ADR-015）。夹具：tests/integration/sidecar_slow_proxy.py（只对 vet/vet2 的 unlocks 延迟 1000ms）。
# 场景：预置 vet 已解锁 battery_pack；tick-limit=240（8s，无撤离窗/无结算）。
#   1) vet 登录 → 服务端 JOIN_DEFER（读档中，不占 tick）；延迟 ~1s 后 JOIN_RESUME → JOIN / PROFILE(batteryInit=150) → welcome 150；
#   2) vet 等待期间 late2 登录（读档即时）→ 其 JOIN tick 严格落在 vet 的 [JOIN_DEFER tick, JOIN_RESUME tick] 之间
#      → 证明读档挂起在主线程之外，tick 与其它入房照常推进；
#   3) vet2 登录后立刻被断线 → JOIN_CANCELLED（不分配 session、不 JOIN、不刷 AUDIT）；
#   4) 服务器 tick_limit 正常退出；账本 0 行。
# 用法：bash tests/integration/run_join_async_poc.sh   （PASS=0 / FAIL 非 0）
set -uo pipefail
GODOT_BIN="${GODOT_BIN:-/c/Users/12491/AppData/Local/Microsoft/WinGet/Packages/GodotEngine.GodotEngine_Microsoft.Winget.Source_8wekyb3d8bbwe/Godot_v4.8-stable_win64_console.exe}"
PROJECT_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
PROXY="$PROJECT_ROOT/tests/integration/sidecar_slow_proxy.py"
SETTLE_PY="$PROJECT_ROOT/tools/persistence/settle.py"
PROBE="res://tests/integration/unlock_join_probe.gd"
LOG_DIR="$(mktemp -d /tmp/arb_join_async_XXXX)"
PORT=8968
DB="$LOG_DIR/settle.sqlite3"
FAILED=0
SERVER_PID=""
trap 'if [ -n "$SERVER_PID" ]; then kill -9 "$SERVER_PID" 2>/dev/null || true; fi' EXIT

ok()  { echo "[RUNNER] PASS $1"; }
bad() { echo "[RUNNER] FAIL $1"; FAILED=1; }
wait_grep() {  # $1=file $2=regex $3=tries(0.1s)
  local f="$1" pat="$2" tries="${3:-200}"
  for _ in $(seq 1 "$tries"); do
    grep -Eq "$pat" "$f" 2>/dev/null && return 0
    sleep 0.1
  done
  return 1
}

echo "[RUNNER] log_dir=$LOG_DIR port=$PORT"
python "$SETTLE_PY" --db "$DB" --json '{"op":"unlock_grant","nickname":"vet","unlocks":["battery_pack"]}' > "$LOG_DIR/seed.log" 2>&1
grep -q '"ok": true' "$LOG_DIR/seed.log" && grep -q 'battery_pack' "$LOG_DIR/seed.log" \
  && ok "准备：profile_unlocks 预置 vet 解锁 battery_pack" || bad "准备失败：$(cat "$LOG_DIR/seed.log")"

ARB_JOIN_DELAY_MS=1000 ARB_JOIN_DELAY_NICK="vet,vet2" \
  "$GODOT_BIN" --headless --path "$PROJECT_ROOT" -s res://game/server/raid_room_server.gd -- \
  --port="$PORT" --seed=7 --tick-limit=240 --enemy-count=0 --db="$DB" --settle-script="$PROXY" \
  > "$LOG_DIR/server.log" 2>&1 &
SERVER_PID=$!
if ! wait_grep "$LOG_DIR/server.log" "SERVER\] READY" 150; then
  echo "[RUNNER] FATAL 服务端未就绪"; tail -20 "$LOG_DIR/server.log"; exit 1
fi

# ---- 1) vet（慢读档，后台探针） ----
"$GODOT_BIN" --headless --path "$PROJECT_ROOT" -s "$PROBE" -- --port="$PORT" --nickname=vet > "$LOG_DIR/vet.log" 2>&1 &
VET_PID=$!
if wait_grep "$LOG_DIR/server.log" "SERVER\] JOIN_DEFER peer=[0-9]+ nick=vet job=1 tick=[0-9]+" 60; then
  ok "vet 入房先 JOIN_DEFER（读档转到工作线程，job=1）"
else
  bad "vet 未出现 JOIN_DEFER"
fi
sleep 0.35

# ---- 2) late2（快读档，vet 仍在读档中） ----
T_L2_S=$(date +%s%N)
"$GODOT_BIN" --headless --path "$PROJECT_ROOT" -s "$PROBE" -- --port="$PORT" --nickname=late2 > "$LOG_DIR/late2.log" 2>&1
L2RC=$?
T_L2_E=$(date +%s%N)
L2_MS=$(( (T_L2_E - T_L2_S) / 1000000 ))
wait "$VET_PID" 2>/dev/null
VETRC=$?

[ "$L2RC" -eq 0 ] && grep -q "PROBE\] WELCOME nickname=late2 .*batteryInit=100" "$LOG_DIR/late2.log" \
  && ok "late2 探针 exit 0，welcome batteryInit=100（未解锁，耗时 ${L2_MS}ms）" || bad "late2 探针失败 rc=$L2RC：$(cat "$LOG_DIR/late2.log" | tail -2)"
[ "$VETRC" -eq 0 ] && grep -q "PROBE\] WELCOME nickname=vet .*batteryInit=150" "$LOG_DIR/vet.log" \
  && ok "vet 探针 exit 0，welcome batteryInit=150（异步读档后生效）" || bad "vet 探针失败 rc=$VETRC：$(cat "$LOG_DIR/vet.log" | tail -2)"

V_DEF="$(grep -E "SERVER\] JOIN_DEFER peer=[0-9]+ nick=vet " "$LOG_DIR/server.log" | head -1)"
V_RES="$(grep -E "SERVER\] JOIN_RESUME peer=[0-9]+ nick=vet " "$LOG_DIR/server.log" | head -1)"
V_DONE="$(grep -E "SERVER\] JOIN_ASYNC_DONE session=\S+ peer=[0-9]+ nick=vet " "$LOG_DIR/server.log" | head -1)"
L2_JOIN="$(grep -E "SERVER\] JOIN session=\S+ peer=[0-9]+ nickname=late2 " "$LOG_DIR/server.log" | head -1)"
D_TICK="$(echo "$V_DEF" | sed -n 's/.* tick=\([0-9]*\)$/\1/p')"
R_TICK="$(echo "$V_RES" | sed -n 's/.* tick=\([0-9]*\) waited_ticks=\([0-9]*\)$/\1/p')"
W_TICK="$(echo "$V_RES" | sed -n 's/.* waited_ticks=\([0-9]*\)$/\1/p')"
L2_TICK="$(echo "$L2_JOIN" | sed -n 's/.* tick=\([0-9]*\)$/\1/p')"
echo "[RUNNER] vet: DEFER tick=$D_TICK → RESUME tick=$R_TICK waited=$W_TICK ; late2 JOIN tick=$L2_TICK"

if [ -n "$D_TICK" ] && [ -n "$R_TICK" ] && [ -n "$W_TICK" ]; then
  if [ "$W_TICK" -ge 10 ] && [ "$R_TICK" -eq $((D_TICK + W_TICK)) ]; then
    ok "vet 等待读数一致：waited_ticks=$W_TICK（≥10）且 JOIN_RESUME tick = DEFER tick + waited"
  else
    bad "vet waited_ticks/tick 不自洽：D=$D_TICK R=$R_TICK W=$W_TICK"
  fi
else
  bad "缺少 vet JOIN_DEFER/JOIN_RESUME 行"
fi
if [ -n "$D_TICK" ] && [ -n "$R_TICK" ] && [ -n "$L2_TICK" ] && [ "$L2_TICK" -gt "$D_TICK" ] && [ "$L2_TICK" -lt "$R_TICK" ]; then
  ok "vet 读档期间 late2 完成入房（DEFER $D_TICK < late2 JOIN $L2_TICK < RESUME $R_TICK）：读档不阻塞 tick"
else
  bad "late2 JOIN tick 未落在 vet 等待窗口内（D=$D_TICK L2=$L2_TICK R=$R_TICK）"
fi
grep -q "SERVER\] PROFILE nick=late2 unlocks=\[\] batteryInit=100" "$LOG_DIR/server.log" \
  && ok "late2 PROFILE：unlocks=[] batteryInit=100" || bad "late2 PROFILE 行不符"
grep -q "SERVER\] PROFILE nick=vet unlocks=\[\"battery_pack\"\] batteryInit=150" "$LOG_DIR/server.log" \
  && ok "vet PROFILE：unlocks=[\"battery_pack\"] batteryInit=150" || bad "vet PROFILE 行不符"
[ -n "$V_DONE" ] && grep -q "SERVER\] JOIN session=\S* peer=[0-9]* nickname=vet " "$LOG_DIR/server.log" \
  && ok "vet 完成入房：JOIN_ASYNC_DONE + JOIN 行" || bad "vet 缺 JOIN_ASYNC_DONE 或 JOIN 行"

# ---- 3) vet2（读档中掉线 → 取消；探针发 hello 后 250ms 主动断线） ----
"$GODOT_BIN" --headless --path "$PROJECT_ROOT" -s "$PROBE" -- --port="$PORT" --nickname=vet2 --drop-after-ms=250 > "$LOG_DIR/vet2.log" 2>&1 &
VET2_PID=$!
if wait_grep "$LOG_DIR/server.log" "SERVER\] JOIN_DEFER peer=[0-9]+ nick=vet2 job=[0-9]+ " 60; then
  if wait_grep "$LOG_DIR/server.log" "SERVER\] JOIN_CANCELLED peer=[0-9]+ nick=vet2 job=[0-9]+ tick=[0-9]+ waited_ticks=[0-9]+" 80; then
    ok "vet2 读档中掉线 → JOIN_CANCELLED（任务回收、不分配 session）"
  else
    bad "vet2 未出现 JOIN_CANCELLED"
  fi
else
  bad "vet2 未进入 JOIN_DEFER"
fi
wait "$VET2_PID" 2>/dev/null
! grep -q "SERVER\] JOIN session=\S* peer=[0-9]* nickname=vet2 " "$LOG_DIR/server.log" \
  && ok "vet2 无 JOIN 行（未入房）" || bad "vet2 意外入房"
[ "$(grep -c 'SERVER\] JOIN session=' "$LOG_DIR/server.log")" = "2" ] \
  && ok "本局 JOIN 行恰 2 条（late2、vet）" || bad "JOIN 行数不为 2：$(grep -c 'SERVER\] JOIN session=' "$LOG_DIR/server.log")"

# ---- 4) 收尾与日志卫生 ----
for _ in $(seq 1 120); do kill -0 "$SERVER_PID" 2>/dev/null || break; sleep 0.1; done
wait "$SERVER_PID" 2>/dev/null
SRC=$?
SERVER_PID=""
[ "$SRC" -eq 0 ] && grep -q "SERVER\] DONE tick=240 reason=tick_limit" "$LOG_DIR/server.log" \
  && ok "服务端 tick_limit 正常收尾（DONE tick=240 reason=tick_limit, rc=0）" || bad "服务端收尾异常 rc=$SRC：$(tail -3 "$LOG_DIR/server.log")"
BADHITS="$(grep -E "SERVER\] (AUDIT|PERSIST_ERROR|PROFILE_ERROR|SETTLE_ERROR|SETTLE_TIMEOUT)|SCRIPT ERROR|Parse Error|Invalid call|bufferOverflow" "$LOG_DIR/server.log" | head -5)"
[ -z "$BADHITS" ] && ok "服务端日志无 AUDIT/PERSIST_ERROR/PROFILE_ERROR/SETTLE_ERROR/SCRIPT ERROR" || bad "服务端日志异常：$BADHITS"
CNT="$(python "$SETTLE_PY" --db "$DB" --json '{"op":"count"}' 2>&1)"
echo "$CNT" | grep -q '"rows": 0' && ok "tick_limit 收尾未触结算，账本 0 行" || bad "账本行数不符：$CNT"

echo "--- server.log（入房相关） ---"
grep -E "SERVER\] (READY|TEST_OVERRIDE|JOIN|PROFILE|PEER_DISCONNECTED|PEER_CONNECTED|DONE|JOIN_REJECT|AUDIT)" "$LOG_DIR/server.log" | cut -c1-190 | head -24
if [ "$FAILED" -eq 0 ]; then echo "[RUNNER] RESULT PASS"; exit 0; else echo "[RUNNER] RESULT FAIL (logs: $LOG_DIR)"; exit 1; fi
