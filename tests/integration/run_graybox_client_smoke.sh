#!/usr/bin/env bash
# T6-S2-RACE 可玩窗口客户端冒烟（必须窗口渲染；headless 渲染为空图，不做替代）：
#   1 服务端（--window-open=5 --window-close=120 --enemy-count=0）+ 窗口客户端 game_client.tscn
#   （--auto-walk=1 自动走动+开手电 → 8s 截图 → 10s 退出）。
# 断言：client exit 0；服务端日志有该客户端 JOIN 与 state；PNG 落盘且文件非空；
#   SHOT 行 mean/主要像素非全黑（mean≥0.01 且 nonblack≥0.05）；PNG 头部魔数为 \x89PNG。
# 退出码：PASS=0 / FAIL 非 0。若本机窗口不可用（无法创建显示），脚本会如实报 FAIL 并打印原因。
# 用法：bash tests/integration/run_graybox_client_smoke.sh
set -uo pipefail

GODOT_BIN="${GODOT_BIN:-/c/Users/12491/AppData/Local/Microsoft/WinGet/Packages/GodotEngine.GodotEngine_Microsoft.Winget.Source_8wekyb3d8bbwe/Godot_v4.8-stable_win64_console.exe}"
PROJECT_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
PORT="${SMOKE_PORT:-8945}"
LOG_DIR="${TMPDIR:-/tmp}/arb_client_smoke_$$"
mkdir -p "$LOG_DIR"
OUT_DIR="$PROJECT_ROOT/tests/graybox_poc/out"
mkdir -p "$OUT_DIR"
SHOT="$OUT_DIR/client_shot.png"
DB="$LOG_DIR/settle.sqlite3"
rm -f "$SHOT"

echo "[RUNNER] project=$PROJECT_ROOT port=$PORT log_dir=$LOG_DIR shot=$SHOT"
echo "[RUNNER] TEST_OVERRIDE window_open=5 window_close=120 enemy_count=0 tick_limit=3000"

SERVER_PID=""
SERVER_OK=0
for attempt in 1 2 3; do
  "$GODOT_BIN" --headless --path "$PROJECT_ROOT" -s res://game/server/raid_room_server.gd -- \
    --port="$PORT" --seed=7 --window-open=5 --window-close=120 --rejoin-grace=2 \
    --tick-limit=3000 --enemy-count=0 --db="$DB" > "$LOG_DIR/server.log" 2>&1 &
  SERVER_PID=$!
  for _ in $(seq 1 80); do
    if grep -q "SERVER] READY" "$LOG_DIR/server.log" 2>/dev/null; then SERVER_OK=1; break; fi
    if ! kill -0 "$SERVER_PID" 2>/dev/null; then break; fi
    sleep 0.1
  done
  if [ "$SERVER_OK" = "1" ]; then break; fi
  echo "[RUNNER] WARN 服务端启动失败 attempt=$attempt（重试）: $(tail -1 "$LOG_DIR/server.log" 2>/dev/null)"
  kill "$SERVER_PID" 2>/dev/null || true
  sleep 0.5
done
if [ "$SERVER_OK" != "1" ]; then
  echo "[RUNNER] FATAL 服务端未就绪"; tail -30 "$LOG_DIR/server.log"; exit 1
fi

# 窗口客户端（非 headless；gl_compatibility 960x540）
"$GODOT_BIN" --path "$PROJECT_ROOT" res://game/client/game_client.tscn -- \
  --port="$PORT" --nickname=smoke --auto-walk=1 \
  --shot-path="$SHOT" --shot-after=8 --quit-after=11 > "$LOG_DIR/client.log" 2>&1
RC_C=$?
sleep 0.2
kill "$SERVER_PID" 2>/dev/null || true
wait "$SERVER_PID" 2>/dev/null || true

echo "[RUNNER] rc: client=$RC_C"
echo "===== client.log（关键行） ====="
grep -E "CLIENT\] (START|CONNECTED|WELCOME|ROOMSTATIC|STATE_FIRST|ACK |EVENT |SETTLED|SHOT|QUIT|FATAL|SERVER_DISCONNECTED|TORCH|RECOVER|INTENT)" "$LOG_DIR/client.log" | head -40
echo "===== server.log（关键行） ====="
grep -E "SERVER\] (READY|JOIN |PEER_|INTENT|AUDIT|DONE)" "$LOG_DIR/server.log" | head -20

echo "===== 断言 ====="
FAILED=0
[ "$RC_C" -eq 0 ] || { echo "[RUNNER] FAIL client exit=$RC_C"; FAILED=1; }
grep -q "CLIENT\] STATE_FIRST" "$LOG_DIR/client.log" || { echo "[RUNNER] FAIL client 未收到 state"; FAILED=1; }
grep -q "SERVER\] JOIN " "$LOG_DIR/server.log" || { echo "[RUNNER] FAIL server 日志无客户端 JOIN"; FAILED=1; }

SHOT_LINE="$(grep -E "CLIENT\] SHOT " "$LOG_DIR/client.log" | tail -1)"
echo "[RUNNER] SHOT_LINE: $SHOT_LINE"
if [ -z "$SHOT_LINE" ]; then
  echo "[RUNNER] FAIL 无 SHOT 行（窗口可能未能创建/渲染）"
  FAILED=1
else
  if ! SHOT_LINE="$SHOT_LINE" SHOT="$SHOT" python - <<'PY'
import os, re, sys
line = os.environ["SHOT_LINE"]
path = os.environ["SHOT"]
m = re.search(r"rc=(-?\d+)", line)
rc = int(m.group(1)) if m else -1
mm = re.search(r"mean=([0-9.]+)", line)
mean = float(mm.group(1)) if mm else 0.0
mn = re.search(r"nonblack=([0-9.]+)", line)
nonblack = float(mn.group(1)) if mn else 0.0
ok = rc == 0 and os.path.isfile(path) and os.path.getsize(path) > 5000 and mean >= 0.01 and nonblack >= 0.05
sig = b""
if os.path.isfile(path):
    with open(path, "rb") as fh:
        sig = fh.read(8)
if not sig.startswith(b"\x89PNG\r\n\x1a\n"):
    ok = False
size = os.path.getsize(path) if os.path.isfile(path) else -1
print(f"[RUNNER] SHOT rc={rc} png_bytes={size} mean={mean:.4f} nonblack={nonblack:.4f} png_sig_ok={sig.startswith(chr(0x89).encode('latin1') + b'PNG') if sig else False}")
print("[RUNNER]", "PASS" if ok else "FAIL", "截图非全黑且 PNG 落盘")
sys.exit(0 if ok else 1)
PY
  then FAILED=1; fi
fi

if [ "$FAILED" -eq 0 ]; then
  echo "[RUNNER] RESULT PASS"
  exit 0
else
  echo "[RUNNER] RESULT FAIL (logs: $LOG_DIR)"
  exit 1
fi
