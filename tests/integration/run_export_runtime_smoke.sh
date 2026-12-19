#!/usr/bin/env bash
# S3-6 导出产物运行时冒烟（先导出，再跑本脚本；产物在 build/ 不入库）：
#   A) Windows 单文件 exe（build/windows/AnomalyRecoveryBureau.exe）：直连本机 ENet 服务端，
#      --auto-walk=1 走到 active、截图、干净退出；断言 exit 0 / CONNECTED / STATE_FIRST / SHOT 非全黑 / PNG 落盘 / 服务端 JOIN。
#   B) Web 构建（build/web/，S10 起默认显示主菜单）：COOP/COEP 静态服务 + Chrome（Playwright-Core 驱动）真实加载，
#      等 [MENU] READY/LAYOUT → 截主菜单 → 按按钮坐标用真实鼠标点击「开始游戏」→ ws 连本机 ws 服务端；
#      断言未被 AUTO_START 跳过 / MENU START / from_menu=true / CONNECTED / WELCOME / STATE_FIRST、服务端 JOIN、
#      菜单截图与对局截图均落盘非空。依赖：Chrome + playwright-core（PW_CORE 可覆盖）；缺依赖时打印 SKIP 并只跑 A。
# 用法：bash tests/integration/run_export_runtime_smoke.sh
# 退出码：PASS=0 / FAIL 非 0。须在桌面会话（可创建窗口/Chrome）运行。
set -uo pipefail

GODOT_BIN="${GODOT_BIN:-/c/Users/12491/AppData/Local/Microsoft/WinGet/Packages/GodotEngine.GodotEngine_Microsoft.Winget.Source_8wekyb3d8bbwe/Godot_v4.8-stable_win64_console.exe}"
PROJECT_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SELF_DIR="$PROJECT_ROOT/tests/integration/export_smoke"
OUT_DIR="$PROJECT_ROOT/tests/graybox_poc/out"
EXE="$PROJECT_ROOT/build/windows/AnomalyRecoveryBureau.exe"
WEB_DIR="$PROJECT_ROOT/build/web"
CHROME_EXE="${CHROME_EXE:-/c/Program Files/Google/Chrome/Application/chrome.exe}"
PW_CORE="${PW_CORE:-C:/Users/12491/.workbuddy/binaries/node/versions/22.23.4-6/node_modules/@playwright/cli/node_modules/playwright-core}"
PY="${PYTHON_BIN:-python}"
LOG_DIR="$(mktemp -d /tmp/arb_export_smoke_XXXXXX)"
mkdir -p "$OUT_DIR"
FAILED=0
PASS_N=0
ok()  { PASS_N=$((PASS_N + 1)); echo "[SMOKE] PASS $1"; }
bad() { FAILED=$((FAILED + 1)); echo "[SMOKE] FAIL $1"; }
PIDS=()
cleanup() { for p in "${PIDS[@]:-}"; do kill "$p" 2>/dev/null || true; done; wait 2>/dev/null || true; }
trap cleanup EXIT

echo "[SMOKE] log_dir=$LOG_DIR"

# ---------------- A) Windows exe ----------------
echo "===== A) Windows exe 运行时冒烟 ====="
if [ ! -f "$EXE" ]; then
  bad "缺少 $EXE（先执行 Windows 导出）"
else
  PORT_A=8948
  SHOT_A="$OUT_DIR/client_exe_shot.png"
  rm -f "$SHOT_A"
  "$GODOT_BIN" --headless --path "$PROJECT_ROOT" -s res://game/server/raid_room_server.gd -- \
    --port=$PORT_A --seed=7 --window-open=5 --window-close=120 --rejoin-grace=2 \
    --tick-limit=3000 --enemy-count=0 --db="$LOG_DIR/a.sqlite3" > "$LOG_DIR/server_a.log" 2>&1 &
  PIDS+=($!)
  for _ in $(seq 1 100); do grep -q "SERVER] READY" "$LOG_DIR/server_a.log" 2>/dev/null && break; sleep 0.1; done
  grep -q "SERVER] READY" "$LOG_DIR/server_a.log" || bad "A 服务端未就绪"
  timeout 60 "$EXE" -- --port=$PORT_A --nickname=exeuser --auto-walk=1 \
    --shot-path="$SHOT_A" --shot-after=6 --quit-after=9 > "$LOG_DIR/client_a.log" 2>&1
  RC_A=$?
  echo "[SMOKE] exe exit=$RC_A"
  grep -E "CLIENT\] (CONNECTED|WELCOME|ROOMSTATIC|STATE_FIRST|SHOT|QUIT)" "$LOG_DIR/client_a.log" | cut -c1-200 | head -8
  [ "$RC_A" -eq 0 ] && ok "A exe exit 0" || bad "A exe exit=$RC_A"
  grep -q "CLIENT\] CONNECTED" "$LOG_DIR/client_a.log" && ok "A exe CONNECTED" || bad "A exe 未 CONNECTED"
  grep -q "CLIENT\] STATE_FIRST" "$LOG_DIR/client_a.log" && ok "A exe STATE_FIRST" || bad "A exe 未收到 state"
  grep -q "SERVER\] JOIN " "$LOG_DIR/server_a.log" && ok "A 服务端 JOIN" || bad "A 服务端无 JOIN"
  SHOT_LINE="$(grep -E "CLIENT\] SHOT " "$LOG_DIR/client_a.log" | tail -1)"
  echo "[SMOKE] $SHOT_LINE"
  if [ -s "$SHOT_A" ] && [ "$(head -c 4 "$SHOT_A" | od -An -tx1 | tr -d ' \n')" = "89504e47" ] \
     && SHOT_LINE="$SHOT_LINE" "$PY" - <<'PY'
import os, re, sys
line = os.environ.get("SHOT_LINE", "")
m = re.search(r"rc=(-?\d+)", line); rc = int(m.group(1)) if m else -1
m = re.search(r"mean=([0-9.]+)", line); mean = float(m.group(1)) if m else 0.0
m = re.search(r"bytes=(\d+)", line); nbytes = int(m.group(1)) if m else 0
sys.exit(0 if (rc == 0 and mean >= 0.01 and nbytes > 1024) else 1)
PY
  then ok "A 截图非全黑且 PNG 落盘"; else bad "A 截图异常"; fi
  kill "${PIDS[-1]}" 2>/dev/null || true
fi

# ---------------- B) Web 构建（Chrome 真实加载 → 主菜单 → 真实点击开始 → ws 联机） ----------------
echo "===== B) Web 构建 Chrome 加载 + 主菜单点击 + ws 联机 ====="
NODE_BIN="${NODE_BIN:-$(command -v node 2>/dev/null || true)}"
if [ ! -f "$WEB_DIR/index.html" ]; then
  echo "[SMOKE] SKIP B：缺少 build/web/index.html（先执行 Web 导出）"
elif [ -z "$NODE_BIN" ] || [ ! -x "$CHROME_EXE" ] || [ ! -d "$(dirname "$PW_CORE")" ]; then
  echo "[SMOKE] SKIP B：缺 node/Chrome/playwright-core（NODE_BIN=$NODE_BIN CHROME_EXE=$CHROME_EXE PW_CORE=$PW_CORE）"
else
  SHOT_B_MENU="$OUT_DIR/client_web_menu_shot.png"
  SHOT_B_GAME="$OUT_DIR/client_web_game_shot.png"
  rm -f "$SHOT_B_MENU" "$SHOT_B_GAME"
  "$PY" "$SELF_DIR/coi_server.py" "$WEB_DIR" 8955 > "$LOG_DIR/http_b.log" 2>&1 &
  HB=$!; PIDS+=($HB)
  "$GODOT_BIN" --headless --path "$PROJECT_ROOT" -s res://game/server/raid_room_server.gd -- \
    --port=8920 --transport=ws --seed=7 --window-open=8 --window-close=120 --rejoin-grace=2 \
    --tick-limit=3000 --enemy-count=0 --db="$LOG_DIR/b.sqlite3" > "$LOG_DIR/server_b.log" 2>&1 &
  SB=$!; PIDS+=($SB)
  for _ in $(seq 1 100); do grep -q "SERVER] READY" "$LOG_DIR/server_b.log" 2>/dev/null && break; sleep 0.1; done
  grep -q "TRANSPORT mode=ws" "$LOG_DIR/server_b.log" && ok "B 服务端 ws 就绪" || bad "B 服务端未以 ws 就绪"
  CHROME_EXE="$CHROME_EXE" PW_CORE="$PW_CORE" timeout 110 "$NODE_BIN" "$SELF_DIR/web_cdp_check.js" \
    "$SHOT_B_MENU" "http://127.0.0.1:8955/index.html" 20000 "$SHOT_B_GAME" > "$LOG_DIR/cdp_b.log" 2>&1
  RC_B=$?
  echo "[SMOKE] cdp exit=$RC_B"
  grep -E "\[console\].*(MENU\]|CLIENT\] (START|CONNECTED|WELCOME|ROOMSTATIC|STATE_FIRST))|\[CDP\] (CLICK|RESULT|SHOT)|\[pageerror\]|\[reqfail\]" "$LOG_DIR/cdp_b.log" | cut -c1-220 | head -20
  [ "$RC_B" -eq 0 ] && ok "B Chrome 加载→菜单→点击→进入对局" || bad "B Chrome 流程 exit=$RC_B"
  grep -q "MENU\] READY host=127.0.0.1 port=8920" "$LOG_DIR/cdp_b.log" && ok "B 浏览器显示主菜单（页面主机预填 127.0.0.1:8920）" || bad "B 未显示主菜单或预填不符"
  grep -q "MENU\] AUTO_START reason=" "$LOG_DIR/cdp_b.log" && bad "B 浏览器菜单被 AUTO_START 跳过" || ok "B 未被跳过菜单（保留主菜单）"
  grep -q "MENU\] LAYOUT view=[0-9]*x[0-9]* start=" "$LOG_DIR/cdp_b.log" && ok "B 打印开始按钮布局（LAYOUT）" || bad "B 无 LAYOUT"
  grep -q "MENU\] START host=127.0.0.1 port=8920 nick=回收员" "$LOG_DIR/cdp_b.log" && ok "B 真实点击开始：MENU START（默认昵称）" || bad "B 无 MENU START"
  grep -q "CLIENT\] START .*host=127.0.0.1 port=8920 nick=回收员 .*from_menu=true" "$LOG_DIR/cdp_b.log" && ok "B 浏览器端 from_menu=true" || bad "B 客户端启动行不符"
  grep -q "CLIENT\] CONNECTED" "$LOG_DIR/cdp_b.log" && ok "B 浏览器端 CONNECTED(ws)" || bad "B 浏览器端未 CONNECTED"
  grep -q "CLIENT\] WELCOME" "$LOG_DIR/cdp_b.log" && ok "B 浏览器端 WELCOME" || bad "B 浏览器端无 WELCOME"
  grep -q "CLIENT\] STATE_FIRST" "$LOG_DIR/cdp_b.log" && ok "B 浏览器端 STATE_FIRST" || bad "B 浏览器端无 state"
  grep -q "SERVER\] JOIN session=s_0[0-9] .*nickname=回收员" "$LOG_DIR/server_b.log" && ok "B 服务端 JOIN（回收员）" || bad "B 服务端无 JOIN"
  SZ_M="$(stat -c%s "$SHOT_B_MENU" 2>/dev/null || echo 0)"; SZ_G="$(stat -c%s "$SHOT_B_GAME" 2>/dev/null || echo 0)"
  [ "$SZ_M" -gt 5000 ] && ok "B 主菜单截图落盘（${SZ_M} B）" || bad "B 主菜单截图缺失/过小（${SZ_M} B）"
  [ "$SZ_G" -gt 5000 ] && ok "B 对局截图落盘（${SZ_G} B）" || bad "B 对局截图缺失/过小（${SZ_G} B）"
  kill "$SB" "$HB" 2>/dev/null || true
fi

echo "[SMOKE] SUMMARY pass=$PASS_N fail=$FAILED"
if [ "$FAILED" -eq 0 ]; then echo "[SMOKE] RESULT PASS"; exit 0; else echo "[SMOKE] RESULT FAIL"; exit 1; fi
