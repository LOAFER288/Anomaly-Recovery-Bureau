#!/usr/bin/env bash
# Sprint12 经济/商店持久化回归（ADR-022）：新兵装入库 / 钱包入账 / 高价值里程碑 / 购买扣款 / 幂等。
#   纯 Python 直调 tools/persistence/settle.py（tests/integration/shop_econ_check.py），无 Godot/网络。
# 用法：bash tests/integration/run_shop_econ_poc.sh   （PASS=0 / FAIL 非 0）
set -uo pipefail
PROJECT_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
LOG_DIR="$(mktemp -d /tmp/arb_shopecon_XXXX)"
echo "[RUNNER] project=$PROJECT_ROOT log_dir=$LOG_DIR"
python "$PROJECT_ROOT/tests/integration/shop_econ_check.py" \
  --settle-script "$PROJECT_ROOT/tools/persistence/settle.py" --db "$LOG_DIR/econ.sqlite3" > "$LOG_DIR/shop.log" 2>&1
RC=$?
grep -E "\[SHOPCHK\] (FAIL|SUMMARY|RESULT)" "$LOG_DIR/shop.log" | head -20
PASS_CNT=$(grep -c "\[SHOPCHK\] PASS " "$LOG_DIR/shop.log")
FAIL_CNT=$(grep -c "\[SHOPCHK\] FAIL " "$LOG_DIR/shop.log")
echo "[RUNNER] shop_econ rc=$RC pass=$PASS_CNT fail=$FAIL_CNT"
if [ "$RC" -eq 0 ] && [ "$FAIL_CNT" -eq 0 ] && [ "$PASS_CNT" -ge 15 ]; then
  echo "[RUNNER] SUMMARY pass=$PASS_CNT fail=$FAIL_CNT"
  echo "[RUNNER] RESULT PASS"
  exit 0
fi
echo "[RUNNER] FAIL（日志 $LOG_DIR/shop.log）"
cat "$LOG_DIR/shop.log" | tail -25
exit 1
