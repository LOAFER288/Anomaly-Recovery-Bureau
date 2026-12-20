#!/usr/bin/env bash
# Sprint11 程序化占位音效层实测（ADR-020）：零外部音频资产、运行时合成 PCM（AudioStreamWAV）+ 真实事件接入。
#   A1 单测 tests/integration/audio_poc.gd（headless，无服务端）：18 cue 名称/格式/时长/数据长度/幅度(RMS/峰值)、
#      环境底噪循环 LOOP_FORWARD/接缝平滑、两次实例化逐字节确定性、播放池 stream 赋值、静音不播放+环境暂停、
#      toggle_mute 恢复、未知 cue 不崩；打印 SYNTH_MS 与 SUMMARY。
#   A2 探针 tests/integration/audio_client_probe.gd（真实 game_client.tscn + 真服务端 --window-open=2 --window-close=8）：
#      入局 → F（torch）→ M 静音/解除 → active 后 T（speak 意图 ACK ok → speak）→ 开窗（extract_open + extract_warn）
#      → 关窗失败结算（settle_fail）→ 客户端 --quit-after=27 自行 QUIT code=0。
#      （extract_close 仅在 state 里 extractionOpen true→false 时触发；关窗即失败结算时 state 仍为 true，故不断言。）
# 用法：bash tests/integration/run_audio_poc.sh   （PASS=0 / FAIL 非 0）
set -uo pipefail
GODOT_BIN="${GODOT_BIN:-/c/Users/12491/AppData/Local/Microsoft/WinGet/Packages/GodotEngine.GodotEngine_Microsoft.Winget.Source_8wekyb3d8bbwe/Godot_v4.8-stable_win64_console.exe}"
PROJECT_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
PORT="${AUDIO_PORT:-8974}"
LOG_DIR="$(mktemp -d /tmp/arb_audio_XXXX)"
DB="$LOG_DIR/a.sqlite3"
FAILED=0
PASS_N=0
SERVER_PID=""
trap 'if [ -n "$SERVER_PID" ]; then kill "$SERVER_PID" 2>/dev/null || true; fi' EXIT
ok()  { PASS_N=$((PASS_N + 1)); echo "[RUNNER] PASS $1"; }
bad() { FAILED=$((FAILED + 1)); echo "[RUNNER] FAIL $1"; }
wait_grep() { local f="$1" pat="$2" tries="${3:-200}"; for _ in $(seq 1 "$tries"); do grep -q "$pat" "$f" 2>/dev/null && return 0; sleep 0.1; done; return 1; }

# ---- A1 音效层单测（无服务端） ----
T0=$(date +%s)
timeout 45 "$GODOT_BIN" --headless --path "$PROJECT_ROOT" -s res://tests/integration/audio_poc.gd > "$LOG_DIR/a1.log" 2>&1
RC1=$?
T1=$(date +%s)
echo "===== a1.log（AUDIO_POC / AUDIO 关键行） ====="
grep -E "AUDIO_POC\] (SYNTH_MS|SUMMARY|FAIL)|AUDIO\] (READY|MUTE|UNKNOWN)" "$LOG_DIR/a1.log" | cut -c1-200 | head -30
[ "$RC1" -eq 0 ] && ok "A1 audio_poc exit 0（$((T1 - T0))s）" || bad "A1 audio_poc exit $RC1"
grep -q "AUDIO_POC\] SYNTH_MS [0-9]" "$LOG_DIR/a1.log" && ok "A1 打印合成耗时 SYNTH_MS" || bad "A1 无 SYNTH_MS"
grep -q "AUDIO_POC\] SUMMARY pass=[0-9]* fail=0" "$LOG_DIR/a1.log" && ok "A1 SUMMARY fail=0" || bad "A1 SUMMARY 有失败"
grep -qF "AUDIO] READY cues=18 muted=false ambient=true" "$LOG_DIR/a1.log" && ok "A1 READY cues=18（单测实例）" || bad "A1 无 READY cues=18"
grep -qF "AUDIO] MUTE muted=true" "$LOG_DIR/a1.log" && grep -qF "AUDIO] MUTE muted=false" "$LOG_DIR/a1.log" \
  && ok "A1 MUTE muted=true/false" || bad "A1 MUTE 日志缺"
grep -qF "AUDIO] UNKNOWN name=nope" "$LOG_DIR/a1.log" && ok "A1 UNKNOWN 日志（未知 cue 不崩）" || bad "A1 无 UNKNOWN 日志"

# ---- A2 真客户端 + 真服务端端到端 ----
"$GODOT_BIN" --headless --path "$PROJECT_ROOT" -s res://game/server/raid_room_server.gd -- \
  --port="$PORT" --seed=7 --window-open=2 --window-close=8 --rejoin-grace=2 --tick-limit=3000 \
  --enemy-count=0 --db="$DB" > "$LOG_DIR/server.log" 2>&1 &
SERVER_PID=$!
wait_grep "$LOG_DIR/server.log" "SERVER] READY" 150 || { echo "[RUNNER] FATAL 服务端未就绪"; tail -20 "$LOG_DIR/server.log"; exit 1; }

T2=$(date +%s)
timeout 60 "$GODOT_BIN" --headless --path "$PROJECT_ROOT" -s res://tests/integration/audio_client_probe.gd -- \
  --host=127.0.0.1 --port="$PORT" --nickname=音频员 --quit-after=27 > "$LOG_DIR/a2.log" 2>&1
RC2=$?
T3=$(date +%s)
echo "===== a2.log（AUDIO_PROBE / AUDIO / CLIENT 关键行） ====="
grep -E "AUDIO_PROBE\]|AUDIO\]|CLIENT\] (START|CONNECTED|WELCOME|STATE_FIRST|TORCH|ACK|INTENT|SETTLED|QUIT)" "$LOG_DIR/a2.log" | cut -c1-220 | head -60
echo "===== server.log（关键行） ====="
grep -E "SERVER\] (READY|JOIN |PHASE_SETTLED|SETTLE |SETTLE_ERROR)" "$LOG_DIR/server.log" | cut -c1-200 | head -12

[ "$RC2" -eq 0 ] && ok "A2 探针 exit 0（$((T3 - T2))s）" || bad "A2 探针 exit $RC2"
grep -q "AUDIO_PROBE\] SEND checks=[0-9]* fails=0" "$LOG_DIR/a2.log" && ok "A2 探针全部检查通过（fails=0）" || bad "A2 探针有失败检查"
grep -q "CLIENT\] START .*mute=false" "$LOG_DIR/a2.log" && ok "A2 CLIENT START 行追加 mute=false" || bad "A2 CLIENT START 行不符"
grep -qF "AUDIO] READY cues=18" "$LOG_DIR/a2.log" && ok "A2 READY cues=18（客户端）" || bad "A2 客户端无 READY cues=18"
grep -qF "CLIENT] CONNECTED" "$LOG_DIR/a2.log" && ok "A2 CLIENT CONNECTED" || bad "A2 未 CONNECTED"
grep -qF "AUDIO] CUE name=torch" "$LOG_DIR/a2.log" && ok "A2 CUE torch（F 手电）" || bad "A2 无 CUE torch"
grep -qF "AUDIO] MUTE muted=true" "$LOG_DIR/a2.log" && ok "A2 MUTE muted=true（M）" || bad "A2 无 MUTE true"
grep -qF "AUDIO] MUTE muted=false" "$LOG_DIR/a2.log" && ok "A2 MUTE muted=false（M 解除）" || bad "A2 无 MUTE false"
grep -qF "AUDIO] CUE name=speak" "$LOG_DIR/a2.log" && ok "A2 CUE speak（T 喊话 ACK ok）" || bad "A2 无 CUE speak"
grep -qF "AUDIO] CUE name=extract_open" "$LOG_DIR/a2.log" && ok "A2 CUE extract_open（开窗）" || bad "A2 无 CUE extract_open"
grep -qF "AUDIO] CUE name=extract_warn" "$LOG_DIR/a2.log" && ok "A2 CUE extract_warn（倒计时 ≤30s）" || bad "A2 无 CUE extract_warn"
grep -qF "AUDIO] CUE name=settle_fail" "$LOG_DIR/a2.log" && ok "A2 CUE settle_fail（关窗失败结算）" || bad "A2 无 CUE settle_fail"
grep -qF "CLIENT] QUIT code=0" "$LOG_DIR/a2.log" && ok "A2 CLIENT QUIT code=0（--quit-after 正常退出）" || bad "A2 无 QUIT code=0"
! grep -qF "AUDIO] UNKNOWN" "$LOG_DIR/a2.log" && ok "A2 正常流程无 UNKNOWN" || bad "A2 出现 UNKNOWN"
! grep -qE "SCRIPT ERROR|Parse Error" "$LOG_DIR/a2.log" && ok "A2 无 SCRIPT ERROR / Parse Error" || bad "A2 日志有脚本错误"
grep -q "SERVER\] SETTLE session=" "$LOG_DIR/server.log" && ok "A2 服务端 SETTLE（失败结算落账）" || bad "A2 服务端无 SETTLE"

kill "$SERVER_PID" 2>/dev/null || true
wait "$SERVER_PID" 2>/dev/null || true
SERVER_PID=""
echo "[RUNNER] SUMMARY pass=$PASS_N fail=$FAILED"
if [ "$FAILED" -eq 0 ]; then echo "[RUNNER] RESULT PASS"; exit 0; else echo "[RUNNER] RESULT FAIL (logs: $LOG_DIR)"; exit 1; fi
