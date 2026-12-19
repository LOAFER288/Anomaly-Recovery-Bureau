#!/usr/bin/env bash
# S5-2 退出保护/撤离引导实测（ADR-012）：真实 game_client.tscn（headless 驱动）+ 真实 raid_room_server.gd。
#   探针 tests/integration/exit_guard_poc.gd：入局 active → 关窗通知被拦（EXIT_GUARD）→ Esc 关浮层且行动继续 →
#   Esc 再开浮层 → Enter 确认退出（EXIT_CONFIRM + QUIT code=0，进程 exit 0）。
#   断言：客户端日志 6 条信号齐全；服务端 JOIN 有、无 EXTRACT/SETTLE/SETTLE_ERROR；账本 0 行；DONE 优雅退出。
# 用法：bash tests/integration/run_exit_guard_poc.sh   （PASS=0 / FAIL 非 0）
set -uo pipefail
GODOT_BIN="${GODOT_BIN:-/c/Users/12491/AppData/Local/Microsoft/WinGet/Packages/GodotEngine.GodotEngine_Microsoft.Winget.Source_8wekyb3d8bbwe/Godot_v4.8-stable_win64_console.exe}"
PROJECT_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
PORT="${GUARD_PORT:-8955}"
LOG_DIR="$(mktemp -d /tmp/arb_exit_guard_XXXX)"
DB="$LOG_DIR/settle.sqlite3"
FAILED=0
SERVER_PID=""
trap 'if [ -n "$SERVER_PID" ]; then kill "$SERVER_PID" 2>/dev/null || true; fi' EXIT
ok()  { echo "[RUNNER] PASS $1"; }
bad() { echo "[RUNNER] FAIL $1"; FAILED=1; }
wait_grep() { local f="$1" pat="$2" tries="${3:-200}"; for _ in $(seq 1 "$tries"); do grep -q "$pat" "$f" 2>/dev/null && return 0; sleep 0.1; done; return 1; }

"$GODOT_BIN" --headless --path "$PROJECT_ROOT" -s res://game/server/raid_room_server.gd -- \
  --port="$PORT" --seed=7 --window-open=3 --window-close=8 --rejoin-grace=2 --tick-limit=1500 \
  --enemy-count=0 --db="$DB" > "$LOG_DIR/server.log" 2>&1 &
SERVER_PID=$!
wait_grep "$LOG_DIR/server.log" "SERVER] READY" 100 || { echo "[RUNNER] FATAL 服务端未就绪"; tail -20 "$LOG_DIR/server.log"; exit 1; }

timeout 40 "$GODOT_BIN" --headless --path "$PROJECT_ROOT" -s res://tests/integration/exit_guard_poc.gd -- \
  --port="$PORT" --nickname=guard > "$LOG_DIR/probe.log" 2>&1
GRC=$?
echo "===== probe.log（GUARD/CLIENT 信号） ====="
grep -E "GUARD\]|CLIENT\] (EXIT_|QUIT|START|WELCOME|CONNECTED)" "$LOG_DIR/probe.log" | cut -c1-200 | head -30

# 等来服务端自身收尾（关窗失败 → 无人在线 → settled hold 10s → DONE）
wait_grep "$LOG_DIR/server.log" "SERVER] DONE" 400
for _ in $(seq 1 100); do kill -0 "$SERVER_PID" 2>/dev/null || break; sleep 0.1; done
if kill -0 "$SERVER_PID" 2>/dev/null; then kill "$SERVER_PID" 2>/dev/null || true; fi
wait "$SERVER_PID" 2>/dev/null
SERVER_PID=""
echo "===== server.log（关键行） ====="
grep -E "SERVER\] (READY|JOIN |EXTRACT|SETTLE|SETTLE_ERROR|REJOIN_|PHASE_SETTLED|DONE)" "$LOG_DIR/server.log" | cut -c1-200 | head -14

[ "$GRC" -eq 0 ] && ok "探针进程 exit 0（Enter 确认后客户端 _quit(0)）" || bad "探针退出码 $GRC"
P="$LOG_DIR/probe.log"
grep -q "GUARD\] CHECK auto_accept_quit_off ok=true" "$P" && ok "auto_accept_quit 已被客户端关闭" || bad "auto_accept_quit 未关闭"
grep -q "GUARD\] CHECK close_blocked ok=true" "$P" && ok "关窗通知被拦截：menu_open=true 且未退出" || bad "关窗未被拦截"
grep -q "CLIENT\] EXIT_GUARD window_close_blocked phase=active" "$P" && ok "客户端日志 EXIT_GUARD window_close_blocked phase=active" || bad "无 EXIT_GUARD 日志"
grep -q "GUARD\] CHECK esc_cancels_menu ok=true" "$P" && ok "Esc 关闭浮层且仍在线" || bad "Esc 未能关闭浮层"
grep -q "GUARD\] CHECK resumed_after_cancel ok=true" "$P" && ok "取消退出后行动继续（state 计数持续增长）" || bad "取消后 state 未继续"
grep -q "GUARD\] CHECK esc_opens_menu ok=true" "$P" && ok "Esc 可打开退出确认浮层" || bad "Esc 未打开浮层"
grep -q "GUARD\] SEND enter_confirm fails=0" "$P" && ok "探针四项检查全部通过（fails=0）" || bad "探针存在失败检查"
grep -q "CLIENT\] EXIT_CONFIRM phase=active" "$P" && grep -q "CLIENT\] QUIT code=0 phase=active" "$P" && ok "Enter 确认退出：EXIT_CONFIRM + QUIT code=0" || bad "无 EXIT_CONFIRM/QUIT 日志"
[ "$(grep -c 'CLIENT\] EXIT_MENU open=true' "$P")" = "1" ] && [ "$(grep -c 'CLIENT\] EXIT_MENU open=false' "$P")" = "1" ] && ok "EXIT_MENU 日志：open=true ×1（Esc 开）· open=false ×1（Esc 关）" || bad "EXIT_MENU 日志条数不符"
grep -q "SERVER\] JOIN session=s_01 .*nickname=guard" "$LOG_DIR/server.log" && ok "服务端记录 JOIN s_01（guard）" || bad "服务端无 JOIN"
! grep -q "SERVER\] EXTRACT session=" "$LOG_DIR/server.log" && ok "未发生撤离（无 EXTRACT）" || bad "出现 EXTRACT"
! grep -q "SERVER\] SETTLE session=\|SERVER\] SETTLE_ERROR" "$LOG_DIR/server.log" && ok "未落账（无 SETTLE/SETTLE_ERROR）" || bad "出现 SETTLE/SETTLE_ERROR"
CNT="$(python "$PROJECT_ROOT/tools/persistence/settle.py" --db "$DB" --json '{"op":"count"}' 2>&1)"
echo "$CNT" | grep -q '"rows": 0' && ok "sqlite 账本 0 行（中途退出不结算）" || bad "sqlite 行数不符：$CNT"
grep -q "SERVER\] DONE .*reason=settled_hold" "$LOG_DIR/server.log" && ok "服务端收尾 DONE(reason=settled_hold)" || bad "服务端未优雅退出"

if [ "$FAILED" -eq 0 ]; then echo "[RUNNER] RESULT PASS"; exit 0; else echo "[RUNNER] RESULT FAIL (logs: $LOG_DIR)"; exit 1; fi
