#!/usr/bin/env python3
"""S3-2 跨局解锁（profile_unlocks）持久化操作测试：直接调用 settle.py 旁路 ops。

覆盖：unknown nickname → 空；unlock_grant 幂等（重复授予 granted=0）；unlocks 读回；昵称隔离；
非法昵称/非法 unlocks 被拒；既有 settle 写入不受新表影响。
用法：python tests/integration/unlock_ops_check.py [--settle-script path] [--db tmp.sqlite3]
退出码：0 全 PASS / 1 有 FAIL。
"""
from __future__ import annotations

import argparse
import json
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


def run(script: str, db: str, payload: dict) -> tuple[int, dict]:
    proc = subprocess.run(
        [sys.executable, script, "--db", db, "--json", json.dumps(payload, ensure_ascii=False)],
        capture_output=True, text=True, encoding="utf-8", timeout=20,
    )
    try:
        out = json.loads(proc.stdout.strip().splitlines()[-1])
    except Exception:  # noqa: BLE001
        out = {"ok": False, "error": f"non-json stdout: {proc.stdout!r} stderr: {proc.stderr!r}"}
    return proc.returncode, out


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--settle-script", default=str(ROOT / "tools" / "persistence" / "settle.py"))
    ap.add_argument("--db", default="")
    args = ap.parse_args()
    tmpdir = None
    db = args.db
    if not db:
        tmpdir = tempfile.TemporaryDirectory(prefix="arb_unlock_ops_")
        db = str(Path(tmpdir.name) / "ledger.sqlite3")

    passed = 0
    failed = 0

    def check(ok: bool, label: str) -> None:
        nonlocal passed, failed
        if ok:
            passed += 1
            print(f"[PASS] {label}")
        else:
            failed += 1
            print(f"[FAIL] {label}")

    rc, res = run(args.settle_script, db, {"op": "init"})
    check(rc == 0 and res.get("ok") is True, "init 建表成功（含 profile_unlocks）")

    rc, res = run(args.settle_script, db, {"op": "unlocks", "nickname": "nobody"})
    check(rc == 0 and res.get("unlocks") == [], "未解锁昵称返回空列表")

    rc, res = run(args.settle_script, db, {"op": "unlock_grant", "nickname": "vet", "unlocks": ["battery_pack"]})
    check(rc == 0 and res.get("ok") and res.get("granted") == 1 and res.get("unlocks") == ["battery_pack"],
          "unlock_grant 首次授予 granted=1")

    rc, res = run(args.settle_script, db, {"op": "unlock_grant", "nickname": "vet", "unlocks": ["battery_pack"]})
    check(rc == 0 and res.get("ok") and res.get("granted") == 0 and res.get("unlocks") == ["battery_pack"],
          "unlock_grant 幂等：重复授予 granted=0 且不重复")

    rc, res = run(args.settle_script, db, {"op": "unlocks", "nickname": "vet"})
    check(rc == 0 and res.get("unlocks") == ["battery_pack"], "unlocks 读回 battery_pack")

    rc, res = run(args.settle_script, db, {"op": "unlocks", "nickname": "rookie"})
    check(rc == 0 and res.get("unlocks") == [], "昵称隔离：其他昵称不受影响")

    rc, res = run(args.settle_script, db, {"op": "unlock_grant", "nickname": "vet", "unlocks": ["battery_pack", "x_extra"]})
    check(res.get("ok") is True and res.get("unlocks") == ["battery_pack", "x_extra"] and res.get("granted") == 1,
          "追加授予合并去重 granted=1")

    rc, res = run(args.settle_script, db, {"op": "unlock_grant", "nickname": "", "unlocks": ["battery_pack"]})
    check(rc != 0 and res.get("ok") is False, "空昵称被拒（rc≠0）")

    rc, res = run(args.settle_script, db, {"op": "unlock_grant", "nickname": "x" * 25, "unlocks": ["battery_pack"]})
    check(rc != 0 and res.get("ok") is False, "昵称超 24 字符被拒")

    rc, res = run(args.settle_script, db, {"op": "unlock_grant", "nickname": "vet", "unlocks": "battery_pack"})
    check(rc != 0 and res.get("ok") is False, "非列表 unlocks 被拒")

    rc, res = run(args.settle_script, db, {"op": "unlocks", "nickname": ""})
    check(rc != 0 and res.get("ok") is False, "unlocks 空昵称被拒")

    rc, res = run(args.settle_script, db, {"op": "count"})
    check(rc == 0 and res.get("rows") == 0, "新表不影响 settlement_ledger 计数（rows=0）")

    print(f"[UNLOCKOPS] SUMMARY pass={passed} fail={failed}")
    print(f"[UNLOCKOPS] RESULT {'PASS' if failed == 0 else 'FAIL'}")
    if tmpdir is not None:
        tmpdir.cleanup()
    return 0 if failed == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
