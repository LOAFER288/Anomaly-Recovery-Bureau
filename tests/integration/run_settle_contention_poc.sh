#!/usr/bin/env bash
# S5-6 共用账本并发落账压测（ADR-014）：26 并发 settle ×3 轮 + 幂等重放 + 并发 unlock_grant（约 5 秒）。
#   复现并守护 Windows 上 WAL 并发时的 `attempt to write a readonly database` 瞬时冲突（settle.py 已加锁/只读类重试）。
# 用法：bash tests/integration/run_settle_contention_poc.sh [--rounds 3] [--workers 26]
set -uo pipefail
PROJECT_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
python -u "$PROJECT_ROOT/tests/integration/settle_contention_check.py" "$@"
RC=$?
if [ "$RC" -eq 0 ]; then echo "[RUNNER] RESULT PASS"; else echo "[RUNNER] RESULT FAIL"; fi
exit "$RC"
