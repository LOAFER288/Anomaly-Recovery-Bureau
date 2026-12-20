#!/usr/bin/env bash
# S10 修订（ADR-019）：play.bat / play.sh 的「Python 解释器探测」实测（仅 Windows / Git Bash 可跑，其它平台 SKIP）。
# 背景：双击 play.bat 只弹黑窗口停在「请按任意键继续」的根因——PATH 里排在前面的 `python` 是旧 Python 2.x
#       （本机 E:\CADD\autodock4.2.6\python.exe = 2.7.11）或微软商店占位符；旧脚本只 `where python` →
#       用 Python 2.7 跑 play_launcher.py 直接 SyntaxError → pause，鼠标点「继续」无效。
# 覆盖：
#   P1 play.bat：伪 python（模拟旧 2.7）排在 PATH 最前 → 被跳过，选中真 Python 3 → 短局机器人跑通；
#      并验证服务端结算旁路（OS.execute("python", settle.py)）用的是 Python 3（SETTLE 成功、无错误）。
#   P2 play.sh ：同样在 PATH 最前放伪 python/python3 → 被跳过，真 Python 3 跑通短局。
# 用法：bash tests/integration/run_play_bat_pick.sh
set -uo pipefail
PY="${PYTHON_BIN:-python}"
PROJECT_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
GODOT_DEFAULT="/c/Users/12491/AppData/Local/Microsoft/WinGet/Packages/GodotEngine.GodotEngine_Microsoft.Winget.Source_8wekyb3d8bbwe/Godot_v4.8-stable_win64_console.exe"
GODOT_ARG="${GODOT_BIN:-$GODOT_DEFAULT}"
FAILED=0
PASS_N=0
ok()  { PASS_N=$((PASS_N + 1)); echo "[RUNNER] PASS $1"; }
bad() { FAILED=$((FAILED + 1)); echo "[RUNNER] FAIL $1"; }

if [ ! -f /c/Windows/System32/cmd.exe ] || ! command -v cygpath >/dev/null 2>&1; then
  echo "[RUNNER] SKIP 非 Windows/Git Bash（play.bat 仅 Windows）"
  exit 0
fi

REAL_PY="$(command -v python3 || command -v python || true)"
if [ -z "$REAL_PY" ]; then
  echo "[RUNNER] SKIP 本机 PATH 里找不到可用的 Python 3（先设置 PYTHON_BIN/PATH）"
  exit 0
fi
REAL_DIR="$(dirname "$REAL_PY")"
if ! "$REAL_PY" -c 'import sys; raise SystemExit(0 if sys.version_info >= (3, 8) else 3)' >/dev/null 2>&1; then
  echo "[RUNNER] SKIP $REAL_PY 不是 Python 3.8+"
  exit 0
fi

LOG_DIR="$(mktemp -d /tmp/arb_playbat_pick_XXXX)"
# 注意：给子进程换 PATH 后 `timeout` 会命中 C:\Windows\System32\timeout.exe → 先记下 Git Bash 的 GNU timeout
TIMEOUT_BIN="$(command -v timeout || true)"
[ -n "$TIMEOUT_BIN" ] || { echo "[RUNNER] SKIP 缺 coreutils timeout"; exit 0; }
echo "[RUNNER] log_dir=$LOG_DIR real_py=$REAL_PY godot=$GODOT_ARG timeout=$TIMEOUT_BIN"

# 伪 python：模拟旧 Python 2.7 / 坏解释器——--version 像 2.7，-c 版本检查返回 3，被真正拿来跑脚本时打标记并失败。
FAKE1="$LOG_DIR/fakebin"
mkdir -p "$FAKE1"
{
  printf '@echo off\r\n'
  printf 'if "%%1"=="--version" (echo Python 2.7.11 ^& exit /b 0)\r\n'
  printf 'if "%%1"=="-c" exit /b 3\r\n'
  printf 'echo FAKE_PY2_RAN\r\n'
  printf 'exit /b 1\r\n'
} > "$FAKE1/python.bat"

# ---------------- P1: play.bat ----------------
RUN1="$(cygpath -w "$LOG_DIR/run_bat")"
OUT1="$LOG_DIR/p1_play_bat.log"
PATH="$FAKE1:$REAL_DIR:/c/Windows/system32:/c/Windows:/c/Windows/System32/Wbem" \
  "$TIMEOUT_BIN" 100 cmd //c "play.bat --players 0 --bots 1 --port 0 --seed 7 --enemy-count 0 --window-open 2 --window-close 8 --wall-timeout 60 --run-dir $RUN1" > "$OUT1" 2>&1
RC1=$?
echo "===== P1 play.bat 输出 ====="
cut -c1-200 "$OUT1" | head -18
[ "$RC1" -eq 0 ] && ok "P1 play.bat 退出码 0" || bad "P1 play.bat 退出码 $RC1"
grep -q '^\[play\] python: ' "$OUT1" && ok "P1 打印选中的解释器" || bad "P1 无 [play] python: 行"
grep -q '^\[play\] python: ' "$OUT1" && ! grep -q '^\[play\] python: .*fakebin' "$OUT1" && ok "P1 跳过伪 python（旧 2.7 占位），未选 fakebin" || bad "P1 选中了伪 python"
! grep -q "FAKE_PY2_RAN" "$OUT1" && ok "P1 伪 python 从未真正执行启动器" || bad "P1 伪 python 被执行（逻辑未生效）"
grep -q "LAUNCH\] PY interpreter=.* version=3\." "$OUT1" && ok "P1 启动器跑在 Python 3 上" || bad "P1 启动器解释器不是 Python 3"
grep -q "LAUNCH\] START round=1 players=0 bots=1" "$OUT1" && grep -q "LAUNCH\] READY port=" "$OUT1" && ok "P1 起服 READY" || bad "P1 未起服/无 READY"
grep -q "LAUNCH\] SERVER_DONE tick=.* outcome=failed" "$OUT1" && ok "P1 SERVER_DONE outcome=failed" || bad "P1 无 SERVER_DONE"
grep -q "LAUNCH\] BYE joined=1 .* exit=0" "$OUT1" && ok "P1 BYE joined=1 exit=0" || bad "P1 BYE 不符"
SLOG1="$(ls "$LOG_DIR"/run_bat/server_*.log 2>/dev/null | head -1)"
if [ -n "$SLOG1" ]; then
  grep -q "SERVER\] SETTLE session=s_01 .* rows=1" "$SLOG1" && ok "P1 服务端结算旁路成功（settle.py 用 Python 3 落账）" || bad "P1 服务端无成功 SETTLE 行"
  ! grep -qE "SETTLE_ERROR|Traceback|SyntaxError|sidecar_spawn_failed|invalid json" "$SLOG1" && ok "P1 服务端旁路无 Python 错误/编码错误" || bad "P1 服务端旁路报错"
else
  bad "P1 缺服务端日志"
fi
BLOG1="$(ls "$LOG_DIR"/run_bat/bot_*.log 2>/dev/null | head -1)"
if [ -n "$BLOG1" ]; then
  grep -q "BOT\] DONE role=A .* code=0 .* settled=true" "$BLOG1" && ok "P1 机器人 DONE code=0 settled=true" || bad "P1 机器人未正常结算退出"
else
  bad "P1 缺机器人日志"
fi

# ---------------- P2: play.sh ----------------
FAKE2="$LOG_DIR/fakebin_sh"
mkdir -p "$FAKE2"
printf '#!/bin/sh\necho FAKE_SH_PY_OLD >&2\nexit 3\n' > "$FAKE2/python3"
printf '#!/bin/sh\necho FAKE_SH_PY_OLD >&2\nexit 3\n' > "$FAKE2/python"
chmod +x "$FAKE2/python3" "$FAKE2/python"
RUN2="$(cygpath -w "$LOG_DIR/run_sh")"
OUT2="$LOG_DIR/p2_play_sh.log"
PATH="$FAKE2:$REAL_DIR:/usr/bin:/bin" "$TIMEOUT_BIN" 100 bash "$PROJECT_ROOT/play.sh" \
  --players 0 --bots 1 --port 0 --seed 7 --enemy-count 0 --window-open 2 --window-close 8 \
  --wall-timeout 60 --run-dir "$RUN2" --godot "$GODOT_ARG" > "$OUT2" 2>&1
RC2=$?
echo "===== P2 play.sh 输出 ====="
cut -c1-200 "$OUT2" | head -18
[ "$RC2" -eq 0 ] && ok "P2 play.sh 退出码 0" || bad "P2 play.sh 退出码 $RC2"
grep -q '^\[play\] python: ' "$OUT2" && ! grep -q '^\[play\] python: .*fakebin_sh' "$OUT2" && ok "P2 跳过伪 python3/python" || bad "P2 选中了伪 python"
! grep -q "FAKE_SH_PY_OLD" "$OUT2" && ok "P2 伪 python 从未真正执行启动器" || bad "P2 伪 python 被执行"
grep -q "LAUNCH\] BYE joined=1 .* exit=0" "$OUT2" && ok "P2 BYE joined=1 exit=0" || bad "P2 BYE 不符"
SLOG2="$(ls "$LOG_DIR"/run_sh/server_*.log 2>/dev/null | head -1)"
[ -n "$SLOG2" ] && grep -q "SERVER\] SETTLE session=s_01 .* rows=1" "$SLOG2" && ok "P2 服务端结算旁路成功" || bad "P2 服务端无成功 SETTLE 行"

echo "[RUNNER] SUMMARY pass=$PASS_N fail=$FAILED"
if [ "$FAILED" -eq 0 ]; then echo "[RUNNER] RESULT PASS"; exit 0; else echo "[RUNNER] RESULT FAIL (logs: $LOG_DIR)"; exit 1; fi
