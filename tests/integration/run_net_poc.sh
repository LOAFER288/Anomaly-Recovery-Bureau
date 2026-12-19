#!/usr/bin/env bash
# T5-S1-NET 集成测试：1 headless 服务端 + 2 headless 客户端（真实 ENet / 30Hz / send_bytes payload）。
# 断言：
#   1) 两客户端都收到对方位置，且与权威服务端快照一致（对比 tick=45 快照）；
#   2) 服务端 clamp 超大输入，接收方观测到的每 tick 位移 <= 120/30 = 4.0001；
#   3) 阶段 B（tick 65-85，墙遮挡 band=0）payload 中不含对方实体；
#   4) 阶段 C 恢复可见；退出码 PASS=0 / FAIL 非 0。
# 用法：bash tests/integration/run_net_poc.sh
set -uo pipefail

GODOT_BIN="${GODOT_BIN:-/c/Users/12491/AppData/Local/Microsoft/WinGet/Packages/GodotEngine.GodotEngine_Microsoft.Winget.Source_8wekyb3d8bbwe/Godot_v4.8-stable_win64_console.exe}"
PROJECT_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
LOG_DIR="${TMPDIR:-/tmp}/arb_net_poc"
mkdir -p "$LOG_DIR"

echo "[RUNNER] project=$PROJECT_ROOT log_dir=$LOG_DIR"
"$GODOT_BIN" --headless --path "$PROJECT_ROOT" -s res://game/server/raid_server.gd \
  > "$LOG_DIR/server.log" 2>&1 &
SERVER_PID=$!

for _ in $(seq 1 40); do
  if grep -q "SERVER] READY" "$LOG_DIR/server.log" 2>/dev/null; then break; fi
  sleep 0.1
done
if ! grep -q "SERVER] READY" "$LOG_DIR/server.log" 2>/dev/null; then
  echo "[RUNNER] FATAL 服务端未就绪：$LOG_DIR/server.log"
  kill "$SERVER_PID" 2>/dev/null || true
  exit 1
fi

"$GODOT_BIN" --headless --path "$PROJECT_ROOT" -s res://game/client/net_client.gd -- --input=normal \
  > "$LOG_DIR/client_a.log" 2>&1 &
CLIENT_A_PID=$!
"$GODOT_BIN" --headless --path "$PROJECT_ROOT" -s res://game/client/net_client.gd -- --input=oversize \
  > "$LOG_DIR/client_b.log" 2>&1 &
CLIENT_B_PID=$!

wait "$CLIENT_A_PID"; RC_A=$?
wait "$CLIENT_B_PID"; RC_B=$?
wait "$SERVER_PID" || true

echo "===== server.log（关键行） ====="
grep -E "SERVER\] (READY|PHYSICS|PEER_CONNECTED|AUDIT|TICK (15|30|45|60|75|90|105|120) |DONE)" "$LOG_DIR/server.log"
echo "===== client_a.log（结论） ====="
grep -E "CLIENT\] (WELCOME|EVAL|PASS|FAIL|RESULT|SNAP tick=(30|45|60|105))" "$LOG_DIR/client_a.log"
echo "===== client_b.log（结论） ====="
grep -E "CLIENT\] (WELCOME|EVAL|PASS|FAIL|RESULT|SNAP tick=(30|45|60|105))" "$LOG_DIR/client_b.log"

FAILED=0
[ "$RC_A" -eq 0 ] || { echo "[RUNNER] FAIL client_a rc=$RC_A"; FAILED=1; }
[ "$RC_B" -eq 0 ] || { echo "[RUNNER] FAIL client_b rc=$RC_B"; FAILED=1; }
grep -q "CLIENT\] RESULT PASS" "$LOG_DIR/client_a.log" || { echo "[RUNNER] FAIL client_a 无 RESULT PASS"; FAILED=1; }
grep -q "CLIENT\] RESULT PASS" "$LOG_DIR/client_b.log" || { echo "[RUNNER] FAIL client_b 无 RESULT PASS"; FAILED=1; }

# 断言 1：两客户端 + 服务端在 tick=45（阶段 A，无墙）快照一致
SNAP_A="$(grep -m1 'CLIENT\] SNAP tick=45 ' "$LOG_DIR/client_a.log" | sed 's/.*tick=45 //')"
SNAP_B="$(grep -m1 'CLIENT\] SNAP tick=45 ' "$LOG_DIR/client_b.log" | sed 's/.*tick=45 //')"
SNAP_S="$(grep -m1 'SERVER\] TICK 45 ' "$LOG_DIR/server.log" | sed 's/.*wall=[a-z]* //')"
if [ -n "$SNAP_A" ] && [ "$SNAP_A" = "$SNAP_B" ] && [ "$SNAP_A" = "$SNAP_S" ]; then
  echo "[RUNNER] PASS 三端 tick=45 快照一致：$SNAP_A"
else
  echo "[RUNNER] FAIL 三端 tick=45 快照不一致："
  echo "  server : $SNAP_S"
  echo "  clientA: $SNAP_A"
  echo "  clientB: $SNAP_B"
  FAILED=1
fi

# 断言 2：服务端确实 clamp 了超大输入
if grep -q "SERVER\] AUDIT clamp" "$LOG_DIR/server.log"; then
  echo "[RUNNER] PASS 服务端 clamp 审计日志存在"
else
  echo "[RUNNER] FAIL 未发现服务端 clamp 审计日志"
  FAILED=1
fi

if [ "$FAILED" -eq 0 ]; then
  echo "[RUNNER] RESULT PASS"
  exit 0
else
  echo "[RUNNER] RESULT FAIL"
  exit 1
fi
