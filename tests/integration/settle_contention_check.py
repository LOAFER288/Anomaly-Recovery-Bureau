#!/usr/bin/env python3
"""S5-6 共用账本并发落账压测（ADR-014，Python 3 标准库）。

复现并守护「多服务端进程共用同一 sqlite（10 人试玩 15 场一本账）」时暴露的瞬时冲突：
  - 26 个 settle.py 进程同刻并发（= 一波 10 人彩排的极限：26 人次在 ~1s 内齐发落账）时，
    Windows 上 WAL 的 -wal/-shm 在最后一个连接关闭时被删、与同时新开的连接竞争 →
    `sqlite3.OperationalError: attempt to write a readonly database`（修复前 3 轮回放每轮 1–5 个失败）。
  - 修复：settle.py 对 locked/busy/readonly 类瞬时错误整体重试（重连 + 重跑幂等操作，≤12 次退避）。
本脚本：新建空库 → op=init → 3 轮 × 26 并发 settle → 一批幂等重放（duplicate=true）→ 一批并发 unlock_grant →
读回账本断言 rows 连续 1..N、无重复、无失败、合计一致。退出码 0=全部 PASS。
用法：python tests/integration/settle_contention_check.py [--rounds 3] [--workers 26]
"""
from __future__ import annotations

import argparse
import concurrent.futures
import json
import sqlite3
import subprocess
import sys
import tempfile
import time
from pathlib import Path

PROJECT_ROOT = Path(__file__).resolve().parents[2]
SETTLE = PROJECT_ROOT / "tools" / "persistence" / "settle.py"
RESULTS: list[tuple[bool, str]] = []


def check(ok: bool, name: str, detail: str = "") -> bool:
    ok = bool(ok)
    RESULTS.append((ok, name))
    print(f"[CHECK] {'PASS' if ok else 'FAIL'} {name}{(' — ' + detail) if detail else ''}", flush=True)
    return ok


def run_req(db: Path, tmp: Path, tag: str, req: dict) -> tuple[int, dict, str]:
    rp = tmp / f"req_{tag}.json"
    rp.write_text(json.dumps(req, ensure_ascii=False), encoding="utf-8")
    p = subprocess.run([sys.executable, str(SETTLE), "--db", str(db), "--json-file", str(rp)],
                       capture_output=True, text=True, timeout=90)
    out = (p.stdout or "").strip()
    try:
        parsed = json.loads(out) if out else {}
    except json.JSONDecodeError:
        parsed = {}
    return p.returncode, parsed, ((p.stderr or "")[-300:] + out[-200:]).strip()


def make_summary(idx: int) -> dict:
    return {
        "extractionId": f"x_stress_{idx:03d}_1", "sessionId": f"s_{90000 + idx}", "missionId": "m_recover2:hush_doll",
        "recovered": [{"itemId": "item_hush_doll", "value": 5}], "penalties": [], "total": 25,
        "durabilityChanges": [], "serverTime": 5000 + idx, "unlocks": [],
    }


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--rounds", type=int, default=3)
    ap.add_argument("--workers", type=int, default=26)
    args = ap.parse_args()
    with tempfile.TemporaryDirectory(prefix="arb_contend_") as td:
        tmp = Path(td)
        db = tmp / "settle.sqlite3"
        rc, res, err = run_req(db, tmp, "init", {"op": "init"})
        check(rc == 0 and res.get("ok") is True, "init：空库建表成功", err[:120])

        # ---- 1) rounds × workers 并发 settle ----
        all_rows: list[int] = []
        round_walls: list[float] = []
        bad: list[str] = []
        for rnd in range(args.rounds):
            base = rnd * args.workers

            def job(i: int):
                idx = base + i
                rc_, res_, err_ = run_req(db, tmp, f"r{rnd}_{i}", {"op": "settle", "summary": make_summary(idx)})
                return idx, rc_, res_, err_

            t0 = time.time()
            with concurrent.futures.ThreadPoolExecutor(max_workers=args.workers) as ex:
                outs = list(ex.map(job, range(args.workers)))
            round_walls.append(round(time.time() - t0, 2))
            for idx, rc_, res_, err_ in outs:
                if rc_ != 0 or res_.get("ok") is not True or res_.get("duplicate") is not False:
                    bad.append(f"{idx}:rc={rc_}:{err_[:160]}")
                else:
                    all_rows.append(int(res_.get("rows", -1)))
        total = args.rounds * args.workers
        check(len(bad) == 0, f"{args.rounds} 轮 × {args.workers} 并发 settle：全部 ok=true duplicate=false",
              f"bad={len(bad)} {bad[:2]} walls={round_walls}s")
        check(sorted(all_rows) == list(range(1, total + 1)),
              f"并发落账 rows 恰为 1..{total}（无漏号 / 重号 / duplicate）",
              f"got={sorted(all_rows)[:3]}..{sorted(all_rows)[-2:] if all_rows else []}")

        # ---- 2) 幂等重放（前 8 个已成功 key 再并发提交一次）----
        with concurrent.futures.ThreadPoolExecutor(max_workers=8) as ex:
            dup_out = list(ex.map(lambda i: run_req(db, tmp, f"dup_{i}", {"op": "settle", "summary": make_summary(i)}), range(8)))
        dup_ok = all(rc_ == 0 and res_.get("ok") is True and res_.get("duplicate") is True for rc_, res_, _ in dup_out)
        check(dup_ok, "幂等重放：8 个已落账 key 并发重复提交 → 全部 ok=true duplicate=true（不新增行）",
              str([(rc_, res_.get("duplicate")) for rc_, res_, _ in dup_out][:3]))

        # ---- 3) 并发 unlock_grant（含同昵称重复授予）----
        def grant_job(i: int):
            nick = f"U{i % 8:02d}"
            return run_req(db, tmp, f"grant_{i}", {"op": "unlock_grant", "nickname": nick, "unlocks": ["battery_pack"]})

        with concurrent.futures.ThreadPoolExecutor(max_workers=12) as ex:
            g_outs = list(ex.map(grant_job, range(12)))
        g_ok = all(rc_ == 0 and res_.get("ok") is True for rc_, res_, _ in g_outs)
        check(g_ok, "并发 unlock_grant：12 路（8 昵称含重复）全部 ok=true",
              "; ".join(f"rc={rc_}:{str(res_.get('error', ''))[:60]}" for rc_, res_, _ in g_outs if rc_ != 0)[:200])

        # ---- 4) 读回账本 ----
        con = sqlite3.connect(str(db))
        try:
            n_rows = int(con.execute("SELECT COUNT(*) FROM settlement_ledger").fetchone()[0])
            n_keys = int(con.execute("SELECT COUNT(DISTINCT session_id || '|' || extraction_id) FROM settlement_ledger").fetchone()[0])
            tot = float(con.execute("SELECT COALESCE(SUM(total), 0) FROM settlement_ledger").fetchone()[0])
            unl = sorted(r[0] for r in con.execute("SELECT nickname FROM profile_unlocks WHERE unlock = 'battery_pack'").fetchall())
        finally:
            con.close()
        check(n_rows == total and n_keys == total, f"账本最终行数 = {total}，幂等键全部唯一", f"rows={n_rows} keys={n_keys}")
        check(abs(tot - total * 25.0) < 1e-6, f"账本 total 合计 = {total * 25}", f"got={tot}")
        check(unl == [f"U{i:02d}" for i in range(8)], "profile_unlocks 恰为 8 个昵称 × battery_pack（重复授予幂等）", str(unl))

    passed = sum(1 for ok, _ in RESULTS if ok)
    print(f"[CHECK] SUMMARY {passed}/{len(RESULTS)} PASS", flush=True)
    return 0 if passed == len(RESULTS) else 1


if __name__ == "__main__":
    sys.exit(main())
