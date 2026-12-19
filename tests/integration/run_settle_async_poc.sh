#!/usr/bin/env bash
# S4-2 结算异步化实测（关窗失败 windowExpired 路径）：
#   服务端 --window-open=2 --window-close=5 --enemy-count=0；探针登录后原地不动 → 关窗失败结算 → 探针收到 SETTLED
#   （payload.total=0、penalties[0].reason=lost_cargo）→ 服务端 PHASE_SETTLED + SETTLE 落账 + 10s 保持后 DONE。
# 断言：SETTLE 在 PHASE_SETTLED 之前完成；账本 1 行；无 SETTLE_ERROR/PERSIST_ERROR；探针 exit 0。
# 用法：bash tests/integration/run_settle_async_poc.sh   （PASS=0 / FAIL 非 0）
set -uo pipefail
GODOT_BIN="${GODOT_BIN:-/c/Users/12491/AppData/Local/Microsoft/WinGet/Packages/GodotEngine.GodotEngine_Microsoft.Winget.Source_8wekyb3d8bbwe/Godot_v4.8-stable_win64_console.exe}"
PROJECT_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
PORT="${SA_PORT:-8949}"
LOG_DIR="$(mktemp -d /tmp/arb_settle_async_XXXX)"
DB="$LOG_DIR/settle.sqlite3"
FAILED=0
ok()  { echo "[RUNNER] PASS $1"; }
bad() { echo "[RUNNER] FAIL $1"; FAILED=1; }

"$GODOT_BIN" --headless --path "$PROJECT_ROOT" -s res://game/server/raid_room_server.gd -- \
  --port="$PORT" --seed=7 --window-open=2 --window-close=5 --rejoin-grace=2 \
  --enemy-count=0 --db="$DB" > "$LOG_DIR/server.log" 2>&1 &
SPID=$!
trap 'kill $SPID 2>/dev/null || true; wait $SPID 2>/dev/null || true' EXIT
for _ in $(seq 1 100); do grep -q "SERVER] READY" "$LOG_DIR/server.log" 2>/dev/null && break; sleep 0.1; done
grep -q "SERVER] READY" "$LOG_DIR/server.log" || { tail -20 "$LOG_DIR/server.log"; exit 1; }

timeout 30 "$GODOT_BIN" --headless --path "$PROJECT_ROOT" -s res://tests/integration/settle_async_probe.gd -- \
  --port="$PORT" --nickname=probe > "$LOG_DIR/probe.log" 2>&1
PRC=$?
echo "===== probe.log ====="; grep -E "PROBE\]" "$LOG_DIR/probe.log" | head -5

# 等服务端自身优雅退出（SETTLED_HOLD 10s + 余量）
for _ in $(seq 1 180); do grep -q "SERVER] DONE" "$LOG_DIR/server.log" 2>/dev/null && break; sleep 0.1; done
echo "===== server.log（结算相关） ====="
grep -E "SERVER\] (JOIN|EXTRACT|SETTLE|SETTLE_ERROR|PERSIST_ERROR|PHASE_SETTLED|DONE)" "$LOG_DIR/server.log" | cut -c1-200 | head -12

[ "$PRC" -eq 0 ] && grep -q "PROBE\] SETTLED" "$LOG_DIR/probe.log" && ok "探针收到失败结局 SETTLED 并 exit 0" || bad "探针未收到 SETTLED 或 exit=$PRC"
grep -Eq "PROBE\] SETTLED.*session=s_01.*total=0(\.0)? .*penalties=1 reason=lost_cargo" "$LOG_DIR/probe.log" && ok "SETTLED payload：total=0、penalties=1（lost_cargo）" || bad "SETTLED payload 字段不符"
grep -q "SERVER\] SETTLE session=s_01 .*duplicate=false.*rows=1" "$LOG_DIR/server.log" && ok "SETTLE 落账 1 行（异步任务完成）" || bad "服务端无 SETTLE 行"
! grep -q "SETTLE_ERROR\|PERSIST_ERROR" "$LOG_DIR/server.log" && ok "无 SETTLE_ERROR/PERSIST_ERROR" || bad "出现 SETTLE_ERROR/PERSIST_ERROR"
SETTLE_T="$(grep 'SERVER\] SETTLE session=' "$LOG_DIR/server.log" | head -1 | sed -n 's/.*tick=\([0-9]*\).*/\1/p')"
grep -q "SERVER\] PHASE_SETTLED .*outcome=failed" "$LOG_DIR/server.log" && ok "PHASE_SETTLED outcome=failed" || bad "服务端无 PHASE_SETTLED outcome=failed"
grep -q "SERVER\] DONE .*reason=settled_hold" "$LOG_DIR/server.log" && ok "服务端收尾 DONE(reason=settled_hold)" || bad "服务端未优雅退出"
# 顺序：SETTLE 行必须出现在 PHASE_SETTLED 之前（异步任务完成 → 才开始收尾保持计时）
SET_LINE="$(grep -n 'SERVER\] SETTLE session=' "$LOG_DIR/server.log" | head -1 | cut -d: -f1)"
PS_LINE="$(grep -n 'SERVER\] PHASE_SETTLED' "$LOG_DIR/server.log" | head -1 | cut -d: -f1)"
if [ -n "$SET_LINE" ] && [ -n "$PS_LINE" ] && [ "$SET_LINE" -lt "$PS_LINE" ]; then ok "顺序：SETTLE（行 $SET_LINE）先于 PHASE_SETTLED（行 $PS_LINE）"; else bad "顺序不符 SETTLE=$SET_LINE PHASE_SETTLED=$PS_LINE"; fi
CNT="$(python "$PROJECT_ROOT/tools/persistence/settle.py" --db "$DB" --json '{"op":"count"}' 2>&1)"
echo "[RUNNER] count: $CNT"
echo "$CNT" | grep -q '"rows": 1' && ok "sqlite 账本恰 1 行" || bad "sqlite 账本行数不符"

if [ "$FAILED" -eq 0 ]; then echo "[RUNNER] RESULT PASS"; exit 0; else echo "[RUNNER] RESULT FAIL"; exit 1; fi
