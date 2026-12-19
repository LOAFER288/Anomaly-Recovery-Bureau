#!/usr/bin/env bash
# S10 启动器真窗口闭环实测（ADR-018）：用 tools/launcher/play_launcher.py 真实打开窗口客户端（非 headless），
# 经「主菜单（--menu-auto-start=1：保留菜单、走真实「开始游戏」回调）→ 入局 → 自动行走 → 关窗失败结算 →
# 收到 SETTLED → --quit-after 自退」整条玩家路径，验证「双击就能玩」在真机窗口上的闭环：
#   L1 单窗口 + 1 机器人 + --loop 两轮（stdin 喂一个 Enter）：两轮都结算并收尾 exit=0，第二轮换新随机种子；
#   L2 两窗口 + 1 机器人 = 3 人（玩家1/玩家2/机器人1；各自 settings_p1/p2.cfg 落盘）；
#   L3 导出 exe（build/windows/AnomalyRecoveryBureau.exe，需先导出）当窗口客户端，经菜单进入并结算。
# 依赖：桌面会话（能开窗口）；L3 需 build/windows exe。缺 exe 时 L3 相关断言记 FAIL。
# 用法：bash tests/integration/run_launcher_live.sh   （PASS=0 / FAIL 非 0）
set -uo pipefail
PY="${PYTHON_BIN:-python}"
PROJECT_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
GODOT_DEFAULT="/c/Users/12491/AppData/Local/Microsoft/WinGet/Packages/GodotEngine.GodotEngine_Microsoft.Winget.Source_8wekyb3d8bbwe/Godot_v4.8-stable_win64_console.exe"
GODOT_ARG="${GODOT_BIN:-$GODOT_DEFAULT}"
EXE="$PROJECT_ROOT/build/windows/AnomalyRecoveryBureau.exe"
LAUNCHER="$PROJECT_ROOT/tools/launcher/play_launcher.py"
LOG_DIR="$(mktemp -d /tmp/arb_launcher_live_XXXX)"
FAILED=0
PASS_N=0
ok()  { PASS_N=$((PASS_N + 1)); echo "[RUNNER] PASS $1"; }
bad() { FAILED=$((FAILED + 1)); echo "[RUNNER] FAIL $1"; }
WAIT_GROUP="--pass-arg=--menu-auto-start=1 --pass-arg=--auto-walk=1 --pass-arg=--quit-after=25"

echo "[RUNNER] log_dir=$LOG_DIR exe=$EXE"

# ---------------- L1 单窗口 + 1 机器人 + --loop 两轮 ----------------
OUT1="$LOG_DIR/l1.log"
printf '\n' | timeout 220 "$PY" "$LAUNCHER" \
  --players 1 --bots 1 --loop --port 0 --window-open 2 --window-close 8 --wall-timeout 70 \
  $WAIT_GROUP --run-dir "$LOG_DIR/run1" --godot "$GODOT_ARG" > "$OUT1" 2>&1
RC1=$?
echo "===== L1 launch.log（关键行） ====="
grep -E "LAUNCH\] (START|READY|CLIENT |BOT |SERVER_DONE|BYE|TIMEOUT|FATAL)|按 Enter" "$OUT1" | cut -c1-200 | head -20
[ "$RC1" -eq 0 ] && ok "L1 退出码 0" || bad "L1 退出码 $RC1"
[ "$(grep -c 'LAUNCH\] START round=' "$OUT1")" -eq 2 ] && ok "L1 --loop 跑了两轮（2 条 START）" || bad "L1 轮数不符"
grep -q "LAUNCH\] START round=1 players=1 bots=1 " "$OUT1" && grep -q "LAUNCH\] START round=2 players=1 bots=1 " "$OUT1" && ok "L1 两轮 players=1 bots=1" || bad "L1 START 行不符"
SEEDS="$(grep 'LAUNCH\] START round=' "$OUT1" | sed -n 's/.*seed=\([0-9][0-9]*\).*/\1/p' | tr '\n' ' ')"
S_A="$(echo $SEEDS | awk '{print $1}')"; S_B="$(echo $SEEDS | awk '{print $2}')"
[ -n "$S_A" ] && [ -n "$S_B" ] && [ "$S_A" != "$S_B" ] && ok "L1 第二轮换新随机种子（$S_A → $S_B）" || bad "L1 两轮种子未变或缺失（$SEEDS）"
[ "$(grep -o '按 Enter 再来一局' "$OUT1" | wc -l | tr -d ' ')" -ge 2 ] && ok "L1 每局结算后询问再来一局（≥2 次）" || bad "L1 无再来一局提示"
[ "$(grep -c 'LAUNCH\] BYE joined=2 .* exit=0' "$OUT1")" -eq 2 ] && ok "L1 两轮 BYE joined=2 exit=0" || bad "L1 BYE 行不符"

for f in "$LOG_DIR"/run1/client_1_*.log; do
  [ -f "$f" ] || { bad "L1 缺窗口客户端日志"; break; }
  tag="$(basename "$f" .log)"
  grep -q "MENU\] READY host=127.0.0.1 port=" "$f" && ok "L1 $tag 主菜单就绪（预填本局端口）" || bad "L1 $tag 菜单未就绪"
  grep -q "MENU\] AUTO_START reason=" "$f" && bad "L1 $tag 被跳过菜单" || ok "L1 $tag 保留主菜单（未 AUTO_START 跳过）"
  grep -q "MENU\] AUTO_START_MENU via=arg" "$f" && grep -q "MENU\] START host=127.0.0.1 port=" "$f" && ok "L1 $tag 菜单自动点开始（MENU START）" || bad "L1 $tag 无 MENU START"
  grep -q "CLIENT\] START .*from_menu=true" "$f" && ok "L1 $tag from_menu=true" || bad "L1 $tag 非 from_menu"
  grep -q "CLIENT\] WELCOME " "$f" && grep -q "CLIENT\] STATE_FIRST " "$f" && ok "L1 $tag WELCOME+STATE_FIRST" || bad "L1 $tag 未入局"
  grep -q "CLIENT\] SETTLED " "$f" && ok "L1 $tag 收到结算（SETTLED）" || bad "L1 $tag 无 SETTLED"
  grep -q "CLIENT\] QUIT code=0" "$f" && ok "L1 $tag 干净退出（QUIT code=0）" || bad "L1 $tag 未干净退出"
done
[ "$(ls "$LOG_DIR"/run1/client_1_*.log 2>/dev/null | wc -l | tr -d ' ')" -eq 2 ] && ok "L1 两轮各有一份窗口客户端日志" || bad "L1 窗口客户端日志数不是 2"

for f in "$LOG_DIR"/run1/server_*.log; do
  [ -f "$f" ] || { bad "L1 缺服务端日志"; break; }
  tag="$(basename "$f" .log)"
  grep -qE "SERVER\] JOIN session=s_0[0-9] .*nickname=回收员" "$f" && grep -qE "SERVER\] JOIN session=s_0[0-9] .*nickname=机器人1" "$f" && ok "L1 $tag 窗口玩家（回收员）+ 机器人1 入房" || bad "L1 $tag JOIN 不符"
  grep -q "SERVER\] PHASE_SETTLED .*outcome=failed" "$f" && ok "L1 $tag 关窗失败结算（outcome=failed）" || bad "L1 $tag 无 PHASE_SETTLED failed"
done
grep -q 'nickname="回收员"' "$LOG_DIR/run1/settings.cfg" 2>/dev/null && grep -q 'address="127.0.0.1:' "$LOG_DIR/run1/settings.cfg" && ok "L1 菜单设置落盘（回收员 / 127.0.0.1:端口）" || bad "L1 settings.cfg 不符"

# ---------------- L2 两窗口 + 1 机器人 = 3 人 ----------------
OUT2="$LOG_DIR/l2.log"
timeout 140 "$PY" "$LAUNCHER" \
  --players 2 --bots 1 --port 0 --window-open 2 --window-close 8 --wall-timeout 70 \
  $WAIT_GROUP --run-dir "$LOG_DIR/run2" --godot "$GODOT_ARG" > "$OUT2" 2>&1
RC2=$?
echo "===== L2 launch.log（关键行） ====="
grep -E "LAUNCH\] (START|READY|CLIENT |BOT |SERVER_DONE|BYE|TIMEOUT|FATAL)" "$OUT2" | cut -c1-200 | head -16
[ "$RC2" -eq 0 ] && ok "L2 退出码 0" || bad "L2 退出码 $RC2"
grep -q "LAUNCH\] START round=1 players=2 bots=1 " "$OUT2" && ok "L2 START players=2 bots=1" || bad "L2 START 行不符"
[ "$(grep -c 'LAUNCH\] CLIENT i=' "$OUT2")" -eq 2 ] && ok "L2 开 2 个窗口客户端" || bad "L2 窗口客户端数不符"
grep -q "LAUNCH\] CLIENT i=1 .* nick=玩家1 " "$OUT2" && grep -q "LAUNCH\] CLIENT i=2 .* nick=玩家2 " "$OUT2" && ok "L2 窗口昵称 玩家1/玩家2" || bad "L2 昵称不符"
grep -q "LAUNCH\] BYE joined=3 .* exit=0" "$OUT2" && ok "L2 BYE joined=3 exit=0" || bad "L2 BYE 行不符"
SLOG2="$(ls "$LOG_DIR"/run2/server_*.log 2>/dev/null | head -1)"
grep -q "SERVER\] PHASE_SETTLED .*outcome=failed" "$SLOG2" 2>/dev/null && ok "L2 服务端失败结算" || bad "L2 服务端无 PHASE_SETTLED"
for nick in 玩家1 玩家2 机器人1; do
  grep -qE "SERVER\] JOIN session=s_0[0-9] .*nickname=$nick" "$SLOG2" 2>/dev/null && ok "L2 服务端 JOIN $nick" || bad "L2 服务端无 $nick JOIN"
done
grep -q 'nickname="玩家1"' "$LOG_DIR/run2/settings_p1.cfg" 2>/dev/null && grep -q 'nickname="玩家2"' "$LOG_DIR/run2/settings_p2.cfg" 2>/dev/null && ok "L2 两个窗口各自设置文件（settings_p1/p2.cfg）" || bad "L2 窗口设置文件不符"
N_GAME=0
for f in "$LOG_DIR"/run2/client_*_*.log; do
  grep -q "CLIENT\] START .*from_menu=true" "$f" && grep -q "CLIENT\] SETTLED " "$f" && grep -q "CLIENT\] QUIT code=0" "$f" && N_GAME=$((N_GAME + 1))
done
[ "$N_GAME" -eq 2 ] && ok "L2 两窗口均 from_menu → SETTLED → QUIT 0" || bad "L2 两窗口完整走完的数量=$N_GAME"

# ---------------- L3 导出 exe 当客户端（经菜单） ----------------
OUT3="$LOG_DIR/l3.log"
if [ ! -f "$EXE" ]; then
  bad "L3 缺导出 exe（先执行 godot --headless --path . --export-release \"Windows Desktop\" build/windows/AnomalyRecoveryBureau.exe）"
else
  timeout 140 "$PY" "$LAUNCHER" \
    --exe "$EXE" --players 1 --bots 1 --port 0 --window-open 2 --window-close 8 --wall-timeout 70 \
    $WAIT_GROUP --run-dir "$LOG_DIR/run3" --godot "$GODOT_ARG" > "$OUT3" 2>&1
  RC3=$?
  echo "===== L3 launch.log（关键行） ====="
  grep -E "LAUNCH\] (START|READY|CLIENT |BOT |SERVER_DONE|BYE|TIMEOUT|FATAL)" "$OUT3" | cut -c1-200 | head -12
  [ "$RC3" -eq 0 ] && ok "L3 退出码 0" || bad "L3 退出码 $RC3"
  grep -q "LAUNCH\] START round=1 players=1 bots=1 " "$OUT3" && ok "L3 START players=1 bots=1" || bad "L3 START 行不符"
  grep -q "LAUNCH\] BYE joined=2 .* exit=0" "$OUT3" && ok "L3 BYE joined=2 exit=0" || bad "L3 BYE 行不符"
  SLOG3="$(ls "$LOG_DIR"/run3/server_*.log 2>/dev/null | head -1)"
  grep -qE "SERVER\] JOIN session=s_0[0-9] .*nickname=回收员" "$SLOG3" 2>/dev/null && grep -qE "SERVER\] JOIN session=s_0[0-9] .*nickname=机器人1" "$SLOG3" 2>/dev/null && ok "L3 exe 玩家（回收员）+ 机器人1 入房" || bad "L3 JOIN 不符"
  CLOG3="$(ls "$LOG_DIR"/run3/client_1_*.log 2>/dev/null | head -1)"
  grep -q "MENU\] READY host=127.0.0.1 port=" "$CLOG3" 2>/dev/null && ok "L3 exe 显示主菜单（预填端口）" || bad "L3 exe 无菜单 READY"
  grep -q "MENU\] START host=127.0.0.1 port=" "$CLOG3" 2>/dev/null && ok "L3 exe 菜单点开始（MENU START）" || bad "L3 exe 无 MENU START"
  grep -q "CLIENT\] START .*from_menu=true" "$CLOG3" 2>/dev/null && ok "L3 exe from_menu=true" || bad "L3 exe 非 from_menu"
  grep -q "CLIENT\] SETTLED " "$CLOG3" 2>/dev/null && grep -q "CLIENT\] QUIT code=0" "$CLOG3" 2>/dev/null && ok "L3 exe 结算并干净退出" || bad "L3 exe 未结算/未干净退出"
fi

echo "[RUNNER] SUMMARY pass=$PASS_N fail=$FAILED"
if [ "$FAILED" -eq 0 ]; then echo "[RUNNER] RESULT PASS"; exit 0; else echo "[RUNNER] RESULT FAIL (logs: $LOG_DIR)"; exit 1; fi
