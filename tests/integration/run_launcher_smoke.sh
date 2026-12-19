#!/usr/bin/env bash
# S9-2 一键开局启动器实测（ADR-017）：tools/launcher/play_launcher.py 无窗口路径（--players 0 --bots 2）：
#   - 自动挑空闲 UDP 端口（--port 0）→ 起服务端（PRINT READY）→ 起 2 个 headless 机器人（角色 A/B）；
#   - 短窗口（--window-open 3 --window-close 12）→ 关窗失败结算 → 机器人收到 settled 退出 0 → 服务端走完 settled hold 打 DONE；
#   - 启动器打印 SERVER_DONE（reason=settled_hold / outcome=failed）与 BYE（joined=2, exit=0）；
#   - 防护：--players 0 --bots 0 直接报错退出 1（不残留进程）。
# 用法：bash tests/integration/run_launcher_smoke.sh   （PASS=0 / FAIL 非 0）
set -uo pipefail
PY="${PYTHON_BIN:-python}"
PROJECT_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
GODOT_DEFAULT="/c/Users/12491/AppData/Local/Microsoft/WinGet/Packages/GodotEngine.GodotEngine_Microsoft.Winget.Source_8wekyb3d8bbwe/Godot_v4.8-stable_win64_console.exe"
GODOT_ARG="${GODOT_BIN:-$GODOT_DEFAULT}"
LOG_DIR="$(mktemp -d /tmp/arb_launcher_smoke_XXXX)"
FAILED=0
PASS_N=0
ok()  { PASS_N=$((PASS_N + 1)); echo "[RUNNER] PASS $1"; }
bad() { FAILED=$((FAILED + 1)); echo "[RUNNER] FAIL $1"; }

echo "[RUNNER] log_dir=$LOG_DIR godot=$GODOT_ARG"
OUT="$LOG_DIR/launch.log"
timeout 120 "$PY" "$PROJECT_ROOT/tools/launcher/play_launcher.py" \
  --players 0 --bots 2 --port 0 --seed 7 --window-open 3 --window-close 12 \
  --wall-timeout 90 --run-dir "$LOG_DIR/run" --godot "$GODOT_ARG" > "$OUT" 2>&1
RC=$?
echo "===== launch.log ====="
cut -c1-220 "$OUT" | head -30
echo "===== 服务端日志关键行 ====="
grep -hE "SERVER\] (READY|JOIN session|PHASE_SETTLED|SETTLE session|DONE)" "$LOG_DIR"/run/server_*.log 2>/dev/null | cut -c1-200 | head -12

[ "$RC" -eq 0 ] && ok "启动器退出码 0" || bad "启动器退出码 $RC"
grep -q "LAUNCH\] START round=1 players=0 bots=2" "$OUT" && ok "START 行（round/players/bots）" || bad "无 START 行"
grep -q "LAUNCH\] READY port=" "$OUT" && ok "服务端 READY（自动挑选端口）" || bad "未等服务端 READY"
grep -q "LAUNCH\] READY port=8920 seed=7" "$OUT" && ok "默认从 8920 起挑端口 + 固定 seed=7" || { grep -q "LAUNCH\] READY port=[0-9]* seed=7" "$OUT" && ok "端口被占时顺延（非 8920）+ seed=7" || bad "端口/种子不符"; }
[ "$(grep -c 'LAUNCH\] BOT i=' "$OUT")" -eq 2 ] && ok "启动 2 个机器人（A/B）" || bad "机器人数不符"
grep -q "LAUNCH\] BOT i=1 .* role=A " "$OUT" && grep -q "LAUNCH\] BOT i=2 .* role=B " "$OUT" && ok "角色交替 A/B" || bad "角色分配不符"
grep -q "LAUNCH\] SERVER_DONE tick=" "$OUT" && grep -q "reason=settled_hold" "$OUT" && grep -q "outcome=failed" "$OUT" && ok "SERVER_DONE（settled_hold / outcome=failed）" || bad "缺 SERVER_DONE 或字段不符"
grep -q "LAUNCH\] BYE joined=2 .* exit=0" "$OUT" && ok "BYE joined=2 exit=0" || bad "BYE 行不符"
grep -qE "SERVER\] JOIN session=s_0[12] .*nickname=机器人1" "$LOG_DIR"/run/server_*.log 2>/dev/null && grep -qE "SERVER\] JOIN session=s_0[12] .*nickname=机器人2" "$LOG_DIR"/run/server_*.log 2>/dev/null && ok "服务端 2 人 JOIN（机器人1/2，会话号按读档完成顺序）" || bad "服务端 JOIN 不符"
grep -q "SERVER\] PHASE_SETTLED .*outcome=failed" "$LOG_DIR"/run/server_*.log 2>/dev/null && ok "服务端 PHASE_SETTLED outcome=failed" || bad "无 PHASE_SETTLED"
D1="$(grep -h "BOT\] DONE role=A" "$LOG_DIR"/run/bot_1_*.log 2>/dev/null | tail -1)"
D2="$(grep -h "BOT\] DONE role=B" "$LOG_DIR"/run/bot_2_*.log 2>/dev/null | tail -1)"
echo "$D1" | grep -q "code=0 .*settled=true" && echo "$D2" | grep -q "code=0 .*settled=true" && ok "两机器人 DONE code=0 settled=true" || bad "机器人 DONE 行不符: $D1 | $D2"

# 防护：既无窗口客户端也无机器人 → 快速失败且不残留服务端
OUT2="$LOG_DIR/launch_empty.log"
timeout 30 "$PY" "$PROJECT_ROOT/tools/launcher/play_launcher.py" \
  --players 0 --bots 0 --port 0 --seed 7 --run-dir "$LOG_DIR/run2" --godot "$GODOT_ARG" > "$OUT2" 2>&1
RC2=$?
[ "$RC2" -eq 1 ] && grep -q "没有可等待的客户端" "$OUT2" && ok "空客户端配置立即失败（exit 1）" || bad "空客户端配置未按预期失败 rc=$RC2"

echo "[RUNNER] SUMMARY pass=$PASS_N fail=$FAILED"
if [ "$FAILED" -eq 0 ]; then echo "[RUNNER] RESULT PASS"; exit 0; else echo "[RUNNER] RESULT FAIL (logs: $LOG_DIR)"; exit 1; fi
