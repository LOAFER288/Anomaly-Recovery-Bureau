#!/usr/bin/env bash
# 可见性裁剪 PoC 一键运行器（headless，Windows Git Bash / Linux 均可）。
# 用法：
#   bash tests/integration/run_visibility_poc.sh            # 回退方案（推荐，预期 PASS）
#   bash tests/integration/run_visibility_poc.sh sync       # 双同步器方案（预期 L1 泄露 FAIL）
# 前置：服务端端口 8910 空闲；GODOT_BIN 可覆盖 Godot 4.8 console 版路径。
set -uo pipefail

GODOT_BIN="${GODOT_BIN:-/c/Users/12491/AppData/Local/Microsoft/WinGet/Packages/GodotEngine.GodotEngine_Microsoft.Winget.Source_8wekyb3d8bbwe/Godot_v4.8-stable_win64_console.exe}"
PROJECT_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
MODE="${1:-fallback}"
LOG_DIR="${TMPDIR:-/tmp}/arb_visibility_poc"
mkdir -p "$LOG_DIR"

if [ "$MODE" = "fallback" ]; then
  CLIENT_ARGS=(-- --fallback)
else
  CLIENT_ARGS=(-- --use-update-visibility)
fi

echo "[RUNNER] mode=$MODE project=$PROJECT_ROOT"
"$GODOT_BIN" --headless --path "$PROJECT_ROOT" -s res://game/server/visibility_poc.gd "${CLIENT_ARGS[@]}" \
  > "$LOG_DIR/server.log" 2>&1 &
SERVER_PID=$!

# 等服务端 READY（最多 4 秒）。
for _ in $(seq 1 40); do
  if grep -q "SERVER] READY" "$LOG_DIR/server.log" 2>/dev/null; then break; fi
  sleep 0.1
done
if ! grep -q "SERVER] READY" "$LOG_DIR/server.log" 2>/dev/null; then
  echo "[RUNNER] FATAL 服务端未就绪，日志：$LOG_DIR/server.log"
  kill "$SERVER_PID" 2>/dev/null || true
  exit 1
fi

"$GODOT_BIN" --headless --path "$PROJECT_ROOT" -s res://tests/integration/visibility_poc_client.gd "${CLIENT_ARGS[@]}" \
  > "$LOG_DIR/client_a.log" 2>&1 &
CLIENT_A_PID=$!
"$GODOT_BIN" --headless --path "$PROJECT_ROOT" -s res://tests/integration/visibility_poc_client.gd "${CLIENT_ARGS[@]}" \
  > "$LOG_DIR/client_b.log" 2>&1 &
CLIENT_B_PID=$!

wait "$CLIENT_A_PID"; RC_A=$?
wait "$CLIENT_B_PID"; RC_B=$?
wait "$SERVER_PID" || true

echo "===== server.log ====="; tail -20 "$LOG_DIR/server.log"
echo "===== client_a.log (结论) ====="; grep -E "CLIENT\] (PASS|FAIL|RESULT|EVAL|PACKET)" "$LOG_DIR/client_a.log"
echo "===== client_b.log (结论) ====="; grep -E "CLIENT\] (PASS|FAIL|RESULT|EVAL|PACKET)" "$LOG_DIR/client_b.log"
echo "[RUNNER] rc_client_a=$RC_A rc_client_b=$RC_B log_dir=$LOG_DIR"

if [ "$RC_A" -eq 0 ] && [ "$RC_B" -eq 0 ]; then
  echo "[RUNNER] RESULT PASS"
  exit 0
else
  echo "[RUNNER] RESULT FAIL"
  exit 1
fi
