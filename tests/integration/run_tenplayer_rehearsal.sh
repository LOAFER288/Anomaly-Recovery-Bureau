#!/usr/bin/env bash
# 10 人试玩彩排（自动玩家，ADR-014）：按 playtest/seed_book.json 的 §8.1 排期分 3 波并发跑 15 场（26 人次）。
#   调度：tests/integration/tenplayer_rehearsal.py（真实 raid_room_server + headless game_bot；15 场共用一本账）
#   断言/报告：tests/integration/tenplayer_check.py（写入 <out>/rehearsal_report.md）
#   **仅流程/并发/落账/种子验证，不计入 §8.4 人工验收样本**。
# 用法：bash tests/integration/run_tenplayer_rehearsal.sh [--mode=standard|quick] [--out=<dir>] [--waves=1,2,3] [--port-base=8960]
#   standard：默认时长（准备 10s / 300s 开窗 / 540s 关窗），3 波约 17 分钟；quick：30s 开窗 / 150s 关窗，调试调度器用。
set -uo pipefail
GODOT_BIN="${GODOT_BIN:-/c/Users/12491/AppData/Local/Microsoft/WinGet/Packages/GodotEngine.GodotEngine_Microsoft.Winget.Source_8wekyb3d8bbwe/Godot_v4.8-stable_win64_console.exe}"
PROJECT_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
MODE="standard"
OUT=""
WAVES="1,2,3"
PORT_BASE="8960"
while [ $# -gt 0 ]; do
  case "$1" in
    --mode=*) MODE="${1#*=}" ;;
    --mode) MODE="$2"; shift ;;
    --out=*) OUT="${1#*=}" ;;
    --out) OUT="$2"; shift ;;
    --waves=*) WAVES="${1#*=}" ;;
    --waves) WAVES="$2"; shift ;;
    --port-base=*) PORT_BASE="${1#*=}" ;;
    *) echo "[RUNNER] unknown arg: $1"; exit 2 ;;
  esac
  shift
done
if [ -z "$OUT" ]; then OUT="${TMPDIR:-/tmp}/arb_tenplayer_$(date +%s)"; fi
mkdir -p "$OUT"
cd "$PROJECT_ROOT" || exit 1
echo "[RUNNER] project=$PROJECT_ROOT mode=$MODE waves=$WAVES out=$OUT port_base=$PORT_BASE"
echo "[RUNNER] NOTE 自动玩家彩排（非真人验收样本）；enemy_count=0 为彩排覆盖"
python -u "$PROJECT_ROOT/tests/integration/tenplayer_rehearsal.py" \
  --godot "$GODOT_BIN" --mode "$MODE" --out "$OUT" --waves "$WAVES" --port-base "$PORT_BASE"
ORC=$?
if [ ! -f "$OUT/result.json" ]; then
  echo "[RUNNER] FAIL 调度器未产出 result.json (rc=$ORC)"
  exit 1
fi
python -u "$PROJECT_ROOT/tests/integration/tenplayer_check.py" --out "$OUT"
CHK=$?
if [ "$CHK" -eq 0 ]; then
  echo "[RUNNER] RESULT PASS log_dir=$OUT"
else
  echo "[RUNNER] RESULT FAIL log_dir=$OUT"
fi
exit "$CHK"
