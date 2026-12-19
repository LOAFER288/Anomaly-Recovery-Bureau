#!/usr/bin/env bash
# S7-2 旁路进程级硬超时守卫实测（ADR-015）。守卫：tools/persistence/sidecar_guard.py；夹具：sidecar_hang_proxy.py。
# 场景 G1「守卫先于看门狗 kill 挂起进程 → 普通失败路径降级」：
#   --settle-timeout-s=10（看门狗 10s，默认守卫阈值会取 12s）显式 --sidecar-guard-timeout-s=1.5，挂起 30s；窗口 2→4s 关窗失败。
#   期望：入队后约 1.5s 守卫 kill 子进程并返回 guard_timeout → 工作线程正常完成（不走孤儿表）→
#   SETTLE_ERROR detail=guard_timeout after 1.5s (sidecar killed) 恰 1 条、无 SETTLE_TIMEOUT / 无 SETTLE_TIMEOUT_DONE；
#   探针收到 SETTLED(total=0, penalties=1, settleError=guard_timeout…)、探针墙钟 <20s（无守卫走 10s 看门狗需 ≈24s）；
#   账本 0 行；服务端 DONE(settled_hold) rc=0。
# 场景 G2「守卫可关闭（--sidecar-guard-timeout-s=0）回到纯看门狗」：
#   --settle-timeout-s=1 挂起 4s；期望仍走 SETTLE_TIMEOUT + settleError=sidecar_timeout after 1.0s + SETTLE_TIMEOUT_DONE，无 guard_timeout。
# 用法：bash tests/integration/run_sidecar_guard_poc.sh   （PASS=0 / FAIL 非 0）
set -uo pipefail
GODOT_BIN="${GODOT_BIN:-/c/Users/12491/AppData/Local/Microsoft/WinGet/Packages/GodotEngine.GodotEngine_Microsoft.Winget.Source_8wekyb3d8bbwe/Godot_v4.8-stable_win64_console.exe}"
PROJECT_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
PROXY="$PROJECT_ROOT/tests/integration/sidecar_hang_proxy.py"
SETTLE_PY="$PROJECT_ROOT/tools/persistence/settle.py"
LOG_ROOT="$(mktemp -d /tmp/arb_guard_poc_XXXX)"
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

run_case() {  # $1=tag $2=port $3=settle_timeout_s $4=guard_timeout_s $5=hang_s
  local tag="$1" port="$2" stout="$3" guard="$4" hang="$5"
  CASE_DIR="$LOG_ROOT/$tag"
  mkdir -p "$CASE_DIR"
  local db="$CASE_DIR/settle.sqlite3"
  ARB_HANG_S="$hang" ARB_HANG_OP="settle" \
    "$GODOT_BIN" --headless --path "$PROJECT_ROOT" -s res://game/server/raid_room_server.gd -- \
    --port="$port" --seed=7 --window-open=2 --window-close=4 --rejoin-grace=2 --tick-limit=1200 \
    --enemy-count=0 --db="$db" --settle-script="$PROXY" --settle-timeout-s="$stout" --sidecar-guard-timeout-s="$guard" \
    > "$CASE_DIR/server.log" 2>&1 &
  SERVER_PID=$!
  if ! wait_grep "$CASE_DIR/server.log" "SERVER\] READY" 150; then
    echo "[RUNNER] FATAL $tag 服务端未就绪"; tail -20 "$CASE_DIR/server.log"; PRC=99; SRC=99; PROBE_MS=-1; return 1
  fi
  local t0 t1
  t0=$(date +%s%N)
  timeout 30 "$GODOT_BIN" --headless --path "$PROJECT_ROOT" -s res://tests/integration/settle_async_probe.gd -- \
    --port="$port" --nickname=probe > "$CASE_DIR/probe.log" 2>&1
  PRC=$?
  t1=$(date +%s%N)
  PROBE_MS=$(( (t1 - t0) / 1000000 ))
  wait_grep "$CASE_DIR/server.log" "SERVER\] DONE" 300
  for _ in $(seq 1 300); do kill -0 "$SERVER_PID" 2>/dev/null || break; sleep 0.1; done
  if kill -0 "$SERVER_PID" 2>/dev/null; then
    echo "[RUNNER] WARN $tag 服务端 DONE 后 30s 仍未退出（强制结束）"
    kill -9 "$SERVER_PID" 2>/dev/null || true
  fi
  wait "$SERVER_PID" 2>/dev/null
  SRC=$?
  SERVER_PID=""
  return 0
}

# ============ 场景 G1：守卫 1.5s < 看门狗 10s（挂起 30s） ============
echo "[RUNNER] ===== 场景 G1：settle-timeout=10s guard=1.5s hang=30s ====="
run_case G1 8955 10 1.5 30
G1_DIR="$CASE_DIR"
echo "--- G1 probe.log ---"; grep -E "PROBE\]" "$G1_DIR/probe.log" | head -3 | cut -c1-260
echo "--- G1 server.log（结算相关） ---"; grep -E "SERVER\] (READY|TEST_OVERRIDE|JOIN |SETTLE|PHASE_SETTLED|DONE)" "$G1_DIR/server.log" | cut -c1-200 | head -14
grep -q "SERVER\] TEST_OVERRIDE sidecar_guard_timeout_s=1.5" "$G1_DIR/server.log" \
  && ok "G1 守卫阈值生效（TEST_OVERRIDE sidecar_guard_timeout_s=1.5）" || bad "G1 无 TEST_OVERRIDE sidecar_guard_timeout_s=1.5"
[ "$PRC" -eq 0 ] && grep -Eq "PROBE\] SETTLED.*total=0(\.0)? .*penalties=1 reason=lost_cargo .*settleError=guard_timeout after 1\.50?s \(sidecar killed\)" "$G1_DIR/probe.log" \
  && ok "G1 探针收到降级 SETTLED：total=0、penalties=1(lost_cargo)、settleError=guard_timeout after 1.5s (sidecar killed)" \
  || bad "G1 探针 SETTLED 不符 rc=$PRC：$(grep -E 'PROBE\]' "$G1_DIR/probe.log" | tail -1 | cut -c1-260)"
if [ "$PROBE_MS" -gt 0 ] && [ "$PROBE_MS" -lt 20000 ]; then
  ok "G1 探针墙钟 ${PROBE_MS}ms < 20000ms（守卫 1.5s 即降级；无守卫时看门狗 10s 才降级，探针需 ≈23–24s）"
else
  bad "G1 探针墙钟 ${PROBE_MS}ms ≥ 20000ms，疑似走了 10s 看门狗而非 1.5s 守卫"
fi
[ "$(grep -c 'SERVER\] SETTLE_ERROR session=' "$G1_DIR/server.log")" = "1" ] \
  && grep -Eq "SERVER\] SETTLE_ERROR session=s_01 extractionId=x_s_01_0_fail detail=guard_timeout after 1\.50?s \(sidecar killed\)" "$G1_DIR/server.log" \
  && ok "G1 SETTLE_ERROR 恰 1 条且 detail=guard_timeout after 1.5s (sidecar killed)" || bad "G1 SETTLE_ERROR 行不符：$(grep 'SETTLE_ERROR' "$G1_DIR/server.log" | head -2 | cut -c1-240)"
! grep -q "SERVER\] SETTLE_TIMEOUT" "$G1_DIR/server.log" \
  && ok "G1 未触发看门狗（无 SETTLE_TIMEOUT / SETTLE_TIMEOUT_DONE：任务按普通失败完成，未进孤儿表）" || bad "G1 意外出现 SETTLE_TIMEOUT"
! grep -q "SERVER\] SETTLE session=" "$G1_DIR/server.log" && ok "G1 无成功落账行（SETTLE）" || bad "G1 出现 SETTLE 行"
grep -q "SERVER\] PHASE_SETTLED .*outcome=failed" "$G1_DIR/server.log" && grep -q "SERVER\] DONE .*reason=settled_hold" "$G1_DIR/server.log" \
  && [ "$SRC" -eq 0 ] && ok "G1 服务端正常收尾（PHASE_SETTLED outcome=failed → DONE reason=settled_hold，rc=0）" || bad "G1 服务端收尾异常 rc=$SRC"
CNT="$(python "$SETTLE_PY" --db "$G1_DIR/settle.sqlite3" --json '{"op":"count"}' 2>&1)"
echo "$CNT" | grep -q '"rows": 0' && ok "G1 sqlite 账本 0 行（守卫终止未落账）" || bad "G1 sqlite 行数不符：$CNT"

# ============ 场景 G2：守卫关闭（=0）回到纯看门狗 ============
echo "[RUNNER] ===== 场景 G2：settle-timeout=1s guard=0（关闭） hang=4s ====="
run_case G2 8956 1 0 4
G2_DIR="$CASE_DIR"
echo "--- G2 probe.log ---"; grep -E "PROBE\]" "$G2_DIR/probe.log" | head -3 | cut -c1-260
echo "--- G2 server.log（结算相关） ---"; grep -E "SERVER\] (READY|TEST_OVERRIDE|JOIN |SETTLE|PHASE_SETTLED|DONE)" "$G2_DIR/server.log" | cut -c1-200 | head -14
grep -q "SERVER\] TEST_OVERRIDE sidecar_guard_timeout_s=0" "$G2_DIR/server.log" \
  && ok "G2 守卫关闭生效（TEST_OVERRIDE sidecar_guard_timeout_s=0，直调 sidecar）" || bad "G2 无 TEST_OVERRIDE sidecar_guard_timeout_s=0"
[ "$PRC" -eq 0 ] && grep -Eq "PROBE\] SETTLED.*settleError=sidecar_timeout after 1\.0s" "$G2_DIR/probe.log" \
  && ok "G2 探针收到看门狗降级 SETTLED（settleError=sidecar_timeout after 1.0s）" || bad "G2 探针未收到看门狗降级 SETTLED rc=$PRC"
grep -q "SERVER\] SETTLE_TIMEOUT jid=" "$G2_DIR/server.log" && grep -q "SERVER\] SETTLE_TIMEOUT_DONE" "$G2_DIR/server.log" \
  && ok "G2 纯看门狗路径仍工作（SETTLE_TIMEOUT + 迟到任务回收 SETTLE_TIMEOUT_DONE）" || bad "G2 缺 SETTLE_TIMEOUT 或 SETTLE_TIMEOUT_DONE"
! grep -q "guard_timeout after" "$G2_DIR/server.log" "$G2_DIR/probe.log" \
  && ok "G2 日志无 guard_timeout（守卫已关闭，不介入）" || bad "G2 守卫关闭后仍出现 guard_timeout"
CNT2="$(python "$SETTLE_PY" --db "$G2_DIR/settle.sqlite3" --json '{"op":"count"}' 2>&1)"
echo "$CNT2" | grep -q '"rows": 0' && ok "G2 sqlite 账本 0 行" || bad "G2 sqlite 行数不符：$CNT2"

if [ "$FAILED" -eq 0 ]; then echo "[RUNNER] RESULT PASS"; exit 0; else echo "[RUNNER] RESULT FAIL (logs: $LOG_ROOT)"; exit 1; fi
