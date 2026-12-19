#!/usr/bin/env bash
# S5-1 结算 sidecar 超时看门狗实测（ADR-011）。夹具：tests/integration/sidecar_hang_proxy.py
#   （op=settle 挂起 ARB_HANG_S 秒后回迟到失败；其余 op 透传真实 settle.py）。
# 场景 A「超时降级 + 孤儿回收」：--settle-timeout-s=1，挂起 4s；窗口 2→4s 关窗失败 → 入队失败结算 → 1s 后
#   SETTLE_TIMEOUT + SETTLE_ERROR(detail=sidecar_timeout after 1.0s) → 探针收到 SETTLED（total=0、penalties=1、
#   settleError=…）→ 迟到任务 4s 后自然结束被回收（SETTLE_TIMEOUT_DONE）→ 10s 保持后 DONE(settled_hold)；账本 0 行。
# 场景 B「收尾不被孤儿阻塞」：--settle-timeout-s=1，挂起 12s；DONE(tick=751) 仍早于无守卫时的自然结束（≈tick 782），
#   即 _finish 不等挂起的 sidecar；账本 0 行。
#   S7-2（ADR-015）起默认开启进程级守卫（阈值 = 看门狗 + 2s = 3s）：挂起子进程被 kill，孤儿任务在 PHASE_SETTLED 之后、
#   DONE 之前完成并被回收（SETTLE_TIMEOUT_DONE 出现，不再遗留到进程退出）；DONE tick 不受影响。
# 用法：bash tests/integration/run_settle_timeout_poc.sh   （PASS=0 / FAIL 非 0）
set -uo pipefail
GODOT_BIN="${GODOT_BIN:-/c/Users/12491/AppData/Local/Microsoft/WinGet/Packages/GodotEngine.GodotEngine_Microsoft.Winget.Source_8wekyb3d8bbwe/Godot_v4.8-stable_win64_console.exe}"
PROJECT_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
PROXY="$PROJECT_ROOT/tests/integration/sidecar_hang_proxy.py"
SETTLE_PY="$PROJECT_ROOT/tools/persistence/settle.py"
LOG_ROOT="$(mktemp -d /tmp/arb_settle_timeout_XXXX)"
FAILED=0
SERVER_PID=""
trap 'if [ -n "$SERVER_PID" ]; then kill "$SERVER_PID" 2>/dev/null || true; fi' EXIT

ok()  { echo "[RUNNER] PASS $1"; }
bad() { echo "[RUNNER] FAIL $1"; FAILED=1; }

wait_grep() {  # $1=file $2=pattern $3=tries(0.1s each)
  local f="$1" pat="$2" tries="${3:-200}"
  for _ in $(seq 1 "$tries"); do
    grep -q "$pat" "$f" 2>/dev/null && return 0
    sleep 0.1
  done
  return 1
}

# 跑一个场景：设置 CASE_DIR / PRC（探针退出码）/ SRC（服务端退出码）
run_case() {  # $1=tag $2=port $3=timeout_s $4=hang_s
  local tag="$1" port="$2" tout="$3" hang="$4"
  CASE_DIR="$LOG_ROOT/$tag"
  mkdir -p "$CASE_DIR"
  local db="$CASE_DIR/settle.sqlite3"
  ARB_HANG_S="$hang" ARB_HANG_OP="settle" \
    "$GODOT_BIN" --headless --path "$PROJECT_ROOT" -s res://game/server/raid_room_server.gd -- \
    --port="$port" --seed=7 --window-open=2 --window-close=4 --rejoin-grace=2 --tick-limit=1200 \
    --enemy-count=0 --db="$db" --settle-script="$PROXY" --settle-timeout-s="$tout" \
    > "$CASE_DIR/server.log" 2>&1 &
  SERVER_PID=$!
  if ! wait_grep "$CASE_DIR/server.log" "SERVER] READY" 100; then
    echo "[RUNNER] FATAL $tag 服务端未就绪"; tail -20 "$CASE_DIR/server.log"; PRC=99; SRC=99; return 1
  fi
  timeout 30 "$GODOT_BIN" --headless --path "$PROJECT_ROOT" -s res://tests/integration/settle_async_probe.gd -- \
    --port="$port" --nickname=probe > "$CASE_DIR/probe.log" 2>&1
  PRC=$?
  wait_grep "$CASE_DIR/server.log" "SERVER] DONE" 250
  for _ in $(seq 1 300); do
    kill -0 "$SERVER_PID" 2>/dev/null || break
    sleep 0.1
  done
  if kill -0 "$SERVER_PID" 2>/dev/null; then
    echo "[RUNNER] WARN $tag 服务端 DONE 后 30s 仍未退出（强制结束）"
    kill "$SERVER_PID" 2>/dev/null || true
  fi
  wait "$SERVER_PID" 2>/dev/null
  SRC=$?
  SERVER_PID=""
  return 0
}

# ============ 场景 A：超时降级 + 孤儿回收 ============
echo "[RUNNER] ===== 场景 A：timeout=1s hang=4s ====="
run_case A 8953 1 4
A_DIR="$CASE_DIR"
echo "--- A probe.log ---"; grep -E "PROBE\]" "$A_DIR/probe.log" | head -3
echo "--- A server.log（结算相关） ---"; grep -E "SERVER\] (READY|TEST_OVERRIDE|JOIN |SETTLE|PHASE_SETTLED|DONE)" "$A_DIR/server.log" | cut -c1-210 | head -14
[ "$PRC" -eq 0 ] && grep -q "PROBE\] SETTLED" "$A_DIR/probe.log" && ok "A 探针收到降级 SETTLED 且 exit 0" || bad "A 探针未收到 SETTLED 或 rc=$PRC"
grep -Eq "PROBE\] SETTLED.*total=0(\.0)? .*penalties=1 reason=lost_cargo .*settleError=sidecar_timeout after 1\.0s" "$A_DIR/probe.log" \
  && ok "A SETTLED 载荷：total=0、penalties=1(lost_cargo)、settleError=sidecar_timeout after 1.0s" || bad "A SETTLED 载荷字段不符"
grep -q "SERVER\] TEST_OVERRIDE settle_timeout_s=1" "$A_DIR/server.log" && ok "A 看门狗阈值生效（settle_timeout_s=1）" || bad "A 无 TEST_OVERRIDE settle_timeout_s=1"
grep -Eq "SERVER\] SETTLE_TIMEOUT jid=1 session=s_01 .*waited_ticks=30 timeout_s=1" "$A_DIR/server.log" && ok "A SETTLE_TIMEOUT（jid=1 s_01，waited_ticks=30=1.0s×30）" || bad "A 无 SETTLE_TIMEOUT 或等待 tick 不符"
grep -Eq "SERVER\] SETTLE_ERROR session=s_01 .*detail=sidecar_timeout after 1\.0s" "$A_DIR/server.log" && ok "A SETTLE_ERROR detail=sidecar_timeout after 1.0s" || bad "A 无 SETTLE_ERROR 超时行"
! grep -q "SERVER\] SETTLE session=" "$A_DIR/server.log" && ok "A 无成功落账行（SETTLE）" || bad "A 出现成功落账 SETTLE 行"
[ "$(grep -c 'SERVER\] SETTLE_ERROR session=' "$A_DIR/server.log")" = "1" ] && ok "A SETTLE_ERROR 恰 1 条（孤儿迟到结果被丢弃，不重复提示）" || bad "A SETTLE_ERROR 条数不为 1"
grep -Eq "SERVER\] SETTLE_TIMEOUT_DONE task=[0-9]+ tick=[0-9]+ timeouts=1" "$A_DIR/server.log" && ok "A 迟到任务自然结束后回收（SETTLE_TIMEOUT_DONE timeouts=1）" || bad "A 无 SETTLE_TIMEOUT_DONE"
grep -q "SERVER\] DONE .*reason=settled_hold" "$A_DIR/server.log" && ok "A 服务端收尾 DONE(reason=settled_hold)" || bad "A 服务端未优雅退出"
T_LINE="$(grep -n 'SERVER\] SETTLE_TIMEOUT jid=' "$A_DIR/server.log" | head -1 | cut -d: -f1)"
P_LINE="$(grep -n 'SERVER\] PHASE_SETTLED' "$A_DIR/server.log" | head -1 | cut -d: -f1)"
O_LINE="$(grep -n 'SERVER\] SETTLE_TIMEOUT_DONE' "$A_DIR/server.log" | head -1 | cut -d: -f1)"
D_LINE="$(grep -n 'SERVER\] DONE ' "$A_DIR/server.log" | head -1 | cut -d: -f1)"
if [ -n "$T_LINE" ] && [ -n "$P_LINE" ] && [ -n "$O_LINE" ] && [ -n "$D_LINE" ] && [ "$T_LINE" -lt "$P_LINE" ] && [ "$O_LINE" -lt "$D_LINE" ]; then
  ok "A 顺序：TIMEOUT($T_LINE) < PHASE_SETTLED($P_LINE)；孤儿回收($O_LINE) < DONE($D_LINE)"
else
  bad "A 顺序不符 TIMEOUT=$T_LINE PS=$P_LINE ORPHAN=$O_LINE DONE=$D_LINE"
fi
CNT="$(python "$SETTLE_PY" --db "$A_DIR/settle.sqlite3" --json '{"op":"count"}' 2>&1)"
echo "$CNT" | grep -q '"rows": 0' && ok "A sqlite 账本 0 行（超时未落账）" || bad "A sqlite 行数不符：$CNT"

# ============ 场景 B：收尾不被挂起任务阻塞 ============
echo "[RUNNER] ===== 场景 B：timeout=1s hang=12s ====="
run_case B 8954 1 12
B_DIR="$CASE_DIR"
echo "--- B probe.log ---"; grep -E "PROBE\]" "$B_DIR/probe.log" | head -3
echo "--- B server.log（结算相关） ---"; grep -E "SERVER\] (READY|TEST_OVERRIDE|JOIN |SETTLE|PHASE_SETTLED|DONE)" "$B_DIR/server.log" | cut -c1-210 | head -14
[ "$PRC" -eq 0 ] && grep -Eq "PROBE\] SETTLED.*settleError=sidecar_timeout after 1\.0s" "$B_DIR/probe.log" && ok "B 探针收到降级 SETTLED 且 exit 0" || bad "B 探针未收到 SETTLED 或 rc=$PRC"
grep -q "SERVER\] DONE .*reason=settled_hold" "$B_DIR/server.log" && ok "B 服务端收尾 DONE(reason=settled_hold)" || bad "B 服务端未优雅退出"
PS_TICK="$(grep 'SERVER\] PHASE_SETTLED' "$B_DIR/server.log" | head -1 | sed -n 's/.*tick=\([0-9]*\).*/\1/p')"
DONE_TICK="$(grep 'SERVER\] DONE ' "$B_DIR/server.log" | head -1 | sed -n 's/.*tick=\([0-9]*\).*/\1/p')"
echo "[RUNNER] B tick: PHASE_SETTLED=$PS_TICK DONE=$DONE_TICK"
if [ -n "$PS_TICK" ] && [ -n "$DONE_TICK" ]; then
  HOLD_DIFF=$((DONE_TICK - PS_TICK))
  # PHASE_SETTLED 行在 phase 变 settled 的下一 tick 打印（见 _physics_process），故 DONE-PHASE_SETTLED 为 299–300。
  if [ "$HOLD_DIFF" -ge 298 ] && [ "$HOLD_DIFF" -le 315 ]; then
    ok "B settled 保持 10s 正常计时（DONE-PHASE_SETTLED=$HOLD_DIFF tick）"
  else
    bad "B 保持计时异常 diff=$HOLD_DIFF"
  fi
  # 入队≈PHASE_SETTLED-30；孤儿自然结束≈入队+12s*30=PS+330。DONE 早于该 tick 即证明未等挂起任务。
  if [ "$DONE_TICK" -lt $((PS_TICK + 330)) ]; then
    ok "B DONE(tick=$DONE_TICK) 早于孤儿自然结束(≈tick $((PS_TICK + 330)))：收尾未被挂起 sidecar 阻塞"
  else
    bad "B DONE(tick=$DONE_TICK) 不早于孤儿结束(≈$((PS_TICK + 330)))：疑似收尾被阻塞"
  fi
else
  bad "B 无法解析 PHASE_SETTLED/DONE tick（PS=$PS_TICK DONE=$DONE_TICK）"
fi
# S7-2（ADR-015）：守卫阈值 3s（看门狗 1s + 2s）→ 挂起子进程被 kill，孤儿在 PHASE_SETTLED 之后、DONE 之前完成并回收。
B_ORPHAN_TICK="$(grep 'SERVER\] SETTLE_TIMEOUT_DONE' "$B_DIR/server.log" | head -1 | sed -n 's/.*tick=\([0-9]*\).*/\1/p')"
if [ -n "$B_ORPHAN_TICK" ] && [ -n "$PS_TICK" ] && [ -n "$DONE_TICK" ] && [ "$B_ORPHAN_TICK" -gt "$PS_TICK" ] && [ "$B_ORPHAN_TICK" -lt "$DONE_TICK" ]; then
  ok "B 守卫 kill 挂起 sidecar 后孤儿被回收（SETTLE_TIMEOUT_DONE tick=$B_ORPHAN_TICK，介于 PHASE_SETTLED 与 DONE 之间）"
else
  bad "B 孤儿回收异常（SETTLE_TIMEOUT_DONE tick=$B_ORPHAN_TICK PS=$PS_TICK DONE=$DONE_TICK）"
fi
CNT_B="$(python "$SETTLE_PY" --db "$B_DIR/settle.sqlite3" --json '{"op":"count"}' 2>&1)"
echo "$CNT_B" | grep -q '"rows": 0' && ok "B sqlite 账本 0 行（超时未落账）" || bad "B sqlite 行数不符：$CNT_B"

if [ "$FAILED" -eq 0 ]; then echo "[RUNNER] RESULT PASS"; exit 0; else echo "[RUNNER] RESULT FAIL (logs: $LOG_ROOT)"; exit 1; fi
