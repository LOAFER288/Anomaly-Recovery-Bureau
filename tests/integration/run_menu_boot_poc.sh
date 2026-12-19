#!/usr/bin/env bash
# S9-1 主菜单/入房/帮助实测（ADR-017）：真实 main_client.tscn + game_client.tscn（headless 驱动）+ 真实 raid_room_server.gd。
#   P1 探针 tests/integration/menu_boot_poc.gd：菜单就绪 → 非法地址被拒 → 点「开始游戏」→ 切入 game_client（from_menu）
#      → 入局收 state → 设置落盘 → H 开/关帮助浮层（HUD model.help 同步）→ 帮助开着时 Esc 只关帮助不弹退出确认。
#   P2 探针 tests/integration/menu_timeout_poc.gd：客户端指向无人监听的端口（connect-wait=1.2）→ CONNECT_TIMEOUT
#      → 切回主菜单并显示「无法连接」、预填刚才的地址/昵称、旧客户端释放。
# 用法：bash tests/integration/run_menu_boot_poc.sh   （PASS=0 / FAIL 非 0）
set -uo pipefail
GODOT_BIN="${GODOT_BIN:-/c/Users/12491/AppData/Local/Microsoft/WinGet/Packages/GodotEngine.GodotEngine_Microsoft.Winget.Source_8wekyb3d8bbwe/Godot_v4.8-stable_win64_console.exe}"
PROJECT_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
PORT="${MENU_PORT:-8962}"
DEAD_PORT="${MENU_DEAD_PORT:-8969}"
LOG_DIR="$(mktemp -d /tmp/arb_menu_boot_XXXX)"
DB="$LOG_DIR/settle.sqlite3"
FAILED=0
PASS_N=0
SERVER_PID=""
trap 'if [ -n "$SERVER_PID" ]; then kill "$SERVER_PID" 2>/dev/null || true; fi' EXIT
ok()  { PASS_N=$((PASS_N + 1)); echo "[RUNNER] PASS $1"; }
bad() { FAILED=$((FAILED + 1)); echo "[RUNNER] FAIL $1"; }
wait_grep() { local f="$1" pat="$2" tries="${3:-200}"; for _ in $(seq 1 "$tries"); do grep -q "$pat" "$f" 2>/dev/null && return 0; sleep 0.1; done; return 1; }

"$GODOT_BIN" --headless --path "$PROJECT_ROOT" -s res://game/server/raid_room_server.gd -- \
  --port="$PORT" --seed=7 --window-open=60 --window-close=120 --rejoin-grace=2 --tick-limit=3000 \
  --enemy-count=0 --db="$DB" > "$LOG_DIR/server.log" 2>&1 &
SERVER_PID=$!
wait_grep "$LOG_DIR/server.log" "SERVER] READY" 150 || { echo "[RUNNER] FATAL 服务端未就绪"; tail -20 "$LOG_DIR/server.log"; exit 1; }

SETTINGS1="$LOG_DIR/settings.cfg"
timeout 45 "$GODOT_BIN" --headless --path "$PROJECT_ROOT" -s res://tests/integration/menu_boot_poc.gd -- \
  --srv-port="$PORT" --settings-path="$SETTINGS1" > "$LOG_DIR/p1.log" 2>&1
RC1=$?
echo "===== p1.log（MENU_POC/MENU/CLIENT 关键行） ====="
grep -E "MENU_POC\]|MENU\]|CLIENT\] (START|WELCOME|ROOMSTATIC|STATE_FIRST|HELP)" "$LOG_DIR/p1.log" | cut -c1-200 | head -40

[ "$RC1" -eq 0 ] && ok "P1 探针 exit 0" || bad "P1 探针 exit $RC1"
for name in menu_built menu_default_nick_nonempty invalid_addr_rejected scene_switched_to_game \
            from_menu_flag menu_freed joined_and_states settings_saved help_open_by_h hud_model_help_true \
            help_closed_by_h esc_closes_help_only; do
  grep -q "CHECK $name ok=true" "$LOG_DIR/p1.log" && ok "P1 $name" || bad "P1 $name"
done
grep -q "MENU\] READY host=127.0.0.1 port=8920" "$LOG_DIR/p1.log" && ok "菜单默认地址 127.0.0.1:8920" || bad "菜单默认地址非 127.0.0.1:8920"
grep -q "MENU\] START host=127.0.0.1 port=$PORT nick=菜单员" "$LOG_DIR/p1.log" && ok "MENU START 记录（host/port/nick）" || bad "无 MENU START"
grep -q "CLIENT\] START .*from_menu=true" "$LOG_DIR/p1.log" && ok "客户端以 from_menu=true 启动" || bad "客户端未记 from_menu=true"
grep -q "SERVER\] JOIN session=s_01 .*nickname=菜单员" "$LOG_DIR/server.log" && ok "服务端 JOIN s_01（菜单员）" || bad "服务端无菜单员 JOIN"
grep -q 'nickname="菜单员"' "$SETTINGS1" && grep -q "address=\"127.0.0.1:$PORT\"" "$SETTINGS1" && ok "设置已落盘（昵称/地址）" || bad "设置文件内容不符"

SETTINGS2="$LOG_DIR/settings2.cfg"
timeout 30 "$GODOT_BIN" --headless --path "$PROJECT_ROOT" -s res://tests/integration/menu_timeout_poc.gd -- \
  --dead-port="$DEAD_PORT" --settings-path="$SETTINGS2" --connect-wait=1.2 > "$LOG_DIR/p2.log" 2>&1
RC2=$?
echo "===== p2.log（超时回退菜单关键行） ====="
grep -E "MENU_POC\]|CLIENT\] (START|CONNECT_TIMEOUT|RETURN_MENU)|MENU\] (READY|ERROR_SHOWN)" "$LOG_DIR/p2.log" | cut -c1-220 | head -30

[ "$RC2" -eq 0 ] && ok "P2 探针 exit 0" || bad "P2 探针 exit $RC2"
for name in returned_to_menu_within_wait error_shown_in_menu addr_prefilled nick_prefilled \
            client_freed menu_error_meta_consumed menu_interactive; do
  grep -q "CHECK $name ok=true" "$LOG_DIR/p2.log" && ok "P2 $name" || bad "P2 $name"
done
grep -q "CLIENT\] CONNECT_TIMEOUT host=127.0.0.1 port=$DEAD_PORT" "$LOG_DIR/p2.log" && ok "CONNECT_TIMEOUT 记录" || bad "无 CONNECT_TIMEOUT"
grep -q "CLIENT\] RETURN_MENU reason=connect_timeout" "$LOG_DIR/p2.log" && ok "RETURN_MENU reason=connect_timeout" || bad "无 RETURN_MENU"
grep -q "MENU\] ERROR_SHOWN text=无法连接服务器 127.0.0.1:$DEAD_PORT" "$LOG_DIR/p2.log" && ok "菜单显示无法连接原因" || bad "菜单未显示错误"

# P3（S10，ADR-018）：以真实主场景（run/main_scene=main_client）启动，--menu-auto-start=1 保留菜单并走真实
#   「开始游戏」回调（不得出现 AUTO_START reason= 跳过菜单）→ from_menu=true 入局（--auto-walk 透传到对局）→ 退出 0。
SETTINGS3="$LOG_DIR/settings3.cfg"
timeout 40 "$GODOT_BIN" --headless --path "$PROJECT_ROOT" -- \
  --menu-auto-start=1 --default-host=127.0.0.1 --default-port="$PORT" --default-nick=自动员 \
  --settings-path="$SETTINGS3" --auto-walk=1 --quit-after=7 > "$LOG_DIR/p3.log" 2>&1
RC3=$?
echo "===== p3.log（主场景自动开始关键行） ====="
grep -E "MENU\]|CLIENT\] (START|CONNECTED|WELCOME|STATE_FIRST|QUIT)" "$LOG_DIR/p3.log" | cut -c1-200 | head -20

[ "$RC3" -eq 0 ] && ok "P3 主场景经菜单自动开始 exit 0" || bad "P3 exit $RC3"
grep -q "MENU\] READY host=127.0.0.1 port=$PORT" "$LOG_DIR/p3.log" && ok "P3 菜单就绪（预填本局端口）" || bad "P3 菜单未就绪"
grep -q "MENU\] AUTO_START reason=" "$LOG_DIR/p3.log" && bad "P3 被自动跳过菜单（AUTO_START reason=）" || ok "P3 未被跳过菜单（保留主菜单）"
grep -q "MENU\] LAYOUT view=[0-9]*x[0-9]* start=" "$LOG_DIR/p3.log" && ok "P3 打印开始按钮布局（LAYOUT）" || bad "P3 无 LAYOUT"
grep -q "MENU\] AUTO_START_MENU via=arg" "$LOG_DIR/p3.log" && ok "P3 菜单自动点开始（AUTO_START_MENU）" || bad "P3 未自动开始"
grep -q "MENU\] START host=127.0.0.1 port=$PORT nick=自动员" "$LOG_DIR/p3.log" && ok "P3 MENU START（预填值）" || bad "P3 无 MENU START"
grep -q "CLIENT\] START .*host=127.0.0.1 port=$PORT nick=自动员 .*from_menu=true" "$LOG_DIR/p3.log" && ok "P3 客户端 from_menu=true 且用菜单填的地址/昵称" || bad "P3 客户端启动行不符"
grep -q "CLIENT\] CONNECTED" "$LOG_DIR/p3.log" && ok "P3 CONNECTED" || bad "P3 未 CONNECTED"
grep -q "CLIENT\] WELCOME" "$LOG_DIR/p3.log" && grep -q "CLIENT\] STATE_FIRST" "$LOG_DIR/p3.log" && ok "P3 WELCOME+STATE_FIRST" || bad "P3 未入局"
grep -q "CLIENT\] QUIT " "$LOG_DIR/p3.log" && ok "P3 QUIT 行（--auto-walk/--quit-after 透传到对局）" || bad "P3 无 QUIT"
grep -q "SERVER\] JOIN session=s_0[0-9] .*nickname=自动员" "$LOG_DIR/server.log" && ok "P3 服务端 JOIN（自动员）" || bad "P3 服务端无自动员 JOIN"
grep -q 'nickname="自动员"' "$SETTINGS3" && grep -q "address=\"127.0.0.1:$PORT\"" "$SETTINGS3" && ok "P3 设置落盘" || bad "P3 设置未落盘"

kill "$SERVER_PID" 2>/dev/null || true
wait "$SERVER_PID" 2>/dev/null || true
SERVER_PID=""
echo "[RUNNER] SUMMARY pass=$PASS_N fail=$FAILED"
if [ "$FAILED" -eq 0 ]; then echo "[RUNNER] RESULT PASS"; exit 0; else echo "[RUNNER] RESULT FAIL (logs: $LOG_DIR)"; exit 1; fi
