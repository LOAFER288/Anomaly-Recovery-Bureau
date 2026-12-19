#!/usr/bin/env python3
"""S5-3 4 人满员并发结算与长局稳定性断言器（Python 3 标准库，ADR-013）。

输入：4 份 game_bot 报告 JSON、raid_room_server 日志、settle.py 的 sqlite 账本、服务端 READY→DONE 墙钟秒数。
断言：
  ① 4 份报告 exitCode=0；会话 s_01..s_04 互异；identityMark 恰为 {1,2,3,4}；roomSeed 一致；
  ② 每份报告收到 settled（settledEvents=1、settled.sessionId 匹配、无 settleError）；
  ③ 服务端 JOIN 恰 4 条；EXTRACT ≥1 条且 missionComplete 一致；SETTLE 恰 4 条 duplicate=false rows=1、会话互异；
  ④ 结算口径：每人 total == Σ recovered.value + (20 if missionComplete)、penalties 空、带出 ≥2 件者解锁 battery_pack；
  ⑤ 账本 rows=4、会话集合与报告一致、逐人 total 一致、total 之和一致；解锁按昵称落库（>=2 件者有 battery_pack）；
  ⑥ 服务端日志无 SETTLE_ERROR/SETTLE_TIMEOUT/PERSIST_ERROR/PROFILE_ERROR/SCRIPT ERROR/AUDIT；
  ⑦ 收尾：DONE reason=settled_hold、outcome=extracted；DONE-PHASE_SETTLED∈[298,330]（10s 保持 + 异步结算收尾）；
  ⑧ 节拍：DONE tick / 30Hz 与墙钟之差 ≤ 2.5s（长局无累积卡顿）。
用法：python tests/integration/fullroom_check.py --reports r1 r2 r3 r4 --server-log server.log --db x.sqlite3 \\
        --settle-script tools/persistence/settle.py --wall-s 123.4 --seed 7
"""
from __future__ import annotations

import argparse
import json
import re
import subprocess
import sys

ECONOMIC = {"echo_canister": 10, "hush_doll": 5, "mirror_moss": 4, "negative_mass_stone": 6}
MISSION_BONUS = 20
UNLOCK_ID = "battery_pack"
TICK_RATE = 30.0

RESULTS: list[tuple[bool, str]] = []


def check(ok: bool, name: str, detail: str = "") -> None:
    RESULTS.append((bool(ok), name))
    print(f"[CHECK] {'PASS' if ok else 'FAIL'} {name}{(' — ' + detail) if detail else ''}")


def load(path: str) -> dict:
    try:
        with open(path, "r", encoding="utf-8") as fh:
            data = json.load(fh)
        return data if isinstance(data, dict) else {}
    except Exception as exc:  # noqa: BLE001
        print(f"[CHECK] FAIL 无法读取报告 {path}: {exc}")
        return {}


def settle_op(settle_py: str, db: str, req: dict) -> dict:
    proc = subprocess.run(
        [sys.executable, settle_py, "--db", db, "--json", json.dumps(req)],
        capture_output=True, text=True,
    )
    try:
        out = json.loads(proc.stdout)
        return out if isinstance(out, dict) else {"ok": False, "raw": proc.stdout}
    except Exception:  # noqa: BLE001
        return {"ok": False, "raw": (proc.stdout + proc.stderr)[:300]}


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--reports", nargs="+", required=True)
    ap.add_argument("--server-log", required=True)
    ap.add_argument("--db", required=True)
    ap.add_argument("--settle-script", default="tools/persistence/settle.py")
    ap.add_argument("--wall-s", type=float, default=-1.0)
    ap.add_argument("--seed", type=int, default=-1)
    args = ap.parse_args()

    try:
        with open(args.server_log, "r", encoding="utf-8", errors="replace") as fh:
            slog = fh.read()
    except Exception as exc:  # noqa: BLE001
        print(f"[CHECK] FAIL 无法读取服务端日志: {exc}")
        return 1

    reports = [load(p) for p in args.reports]
    reports = [r for r in reports if r]
    check(len(reports) == 4, "① 4 份报告可读", f"got={len(reports)}")
    if len(reports) != 4:
        return finish()

    check(all(int(r.get("exitCode", -1)) == 0 for r in reports), "① 4 个机器人 exitCode=0",
          str([r.get("exitCode") for r in reports]))
    sids = sorted(str(r.get("sessionId", "")) for r in reports)
    check(sids == ["s_01", "s_02", "s_03", "s_04"], "① 4 个会话 s_01..s_04 互异", str(sids))
    marks = sorted(int(r.get("identityMark", 0)) for r in reports)
    check(marks == [1, 2, 3, 4], "① identityMark 恰为 1,2,3,4", str(marks))
    seeds = {int(r.get("roomSeed", -1)) for r in reports}
    check(len(seeds) == 1 and (args.seed < 0 or seeds == {args.seed}), "① 4 人同 roomSeed", str(sorted(seeds)))
    roles = [str(r.get("role", "")) for r in reports]
    check(sorted(roles) == ["A", "A", "B", "B"], "① 角色构成 2A+2B", str(roles))

    # ② settled 送达
    settled_ok = True
    detail = []
    for r in reports:
        st = r.get("settled") or {}
        ok = (
            int((r.get("counts") or {}).get("settledEvents", 0)) == 1
            and isinstance(st, dict) and st.get("sessionId") == r.get("sessionId")
            and not st.get("settleError")
        )
        settled_ok = settled_ok and ok
        detail.append(f"{r.get('nickname')}:{st.get('total', '?')}")
    check(settled_ok, "② 4 人均收到 settled（sessionId 匹配、无 settleError）", " ".join(detail))

    # ③ 服务端日志事件
    joins = re.findall(r"SERVER\] JOIN session=(s_\d+) ", slog)
    check(len(joins) == 4 and sorted(joins) == ["s_01", "s_02", "s_03", "s_04"], "③ 服务端 JOIN 恰 4 条", str(sorted(joins)))
    extracts = re.findall(r"SERVER\] EXTRACT session=(s_\d+) id=(\d+) extractionId=(\S+) missionComplete=(true|false) tick=(\d+)", slog)
    mc_vals = sorted({m[3] for m in extracts})
    check(len(extracts) >= 1 and len(mc_vals) == 1, "③ EXTRACT ≥1 条且 missionComplete 一致",
          f"n={len(extracts)} values={mc_vals}")
    mission_complete = (mc_vals[0] == "true") if len(mc_vals) == 1 else False
    # 日志行形如：SETTLE session=s_01 extractionId=x_s_01_4811_1 duplicate=false rows=1.0 total=30.0 unlocks=[] missionId=...
    settles = re.findall(r"SERVER\] SETTLE session=(s_\d+) extractionId=(\S+) duplicate=(true|false) rows=(\d+)(?:\.\d+)? total=(\S+) unlocks=(\[[^\]]*\])", slog)
    settle_sids = sorted(m[0] for m in settles)
    check(settle_sids == ["s_01", "s_02", "s_03", "s_04"], "③ 服务端 SETTLE 恰 4 条且会话互异", str(settle_sids))
    # rows 为 sidecar 返回的账本累计行数（本局第 1/2/3/4 条落账 → 1..4，不要求与 jid 同序）
    rows_seq = sorted(int(m[3]) for m in settles)
    check(len(settles) == 4 and all(m[2] == "false" for m in settles) and rows_seq == [1, 2, 3, 4],
          "③ 4 条 SETTLE 均 duplicate=false，账本累计 rows 为 1..4",
          str([(m[0], m[2], m[3]) for m in settles]))

    # ④ 结算口径
    def total_of(st: dict) -> float:
        t = st.get("total", 0)
        return float(t) if isinstance(t, (int, float)) else 0.0

    calc_ok = True
    unlock_ok = True
    bad = []
    for r in reports:
        st = r.get("settled") or {}
        rec = st.get("recovered") or []
        rec_sum = sum(int(x.get("value", 0)) for x in rec if isinstance(x, dict))
        expected = rec_sum + (MISSION_BONUS if mission_complete else 0)
        pen = st.get("penalties") or []
        if total_of(st) != float(expected) or pen:
            calc_ok = False
            bad.append(f"{r.get('sessionId')}: total={st.get('total')} expected={expected} pen={len(pen)}")
        unlocks = st.get("unlocks") or []
        want_unlock = len(rec) >= 2
        if (UNLOCK_ID in unlocks) != want_unlock:
            unlock_ok = False
            bad.append(f"{r.get('sessionId')}: unlocks={unlocks} rec={len(rec)}")
    check(calc_ok, "④ 每人 total == Σrecovered + (20 if missionComplete) 且无罚项", "; ".join(bad))
    check(unlock_ok, "④ 带出 ≥2 件者 unlocks 含 battery_pack，其余为空", "; ".join(bad))

    # ⑤ 账本
    cnt = settle_op(args.settle_script, args.db, {"op": "count"})
    keys = cnt.get("keys", []) if isinstance(cnt, dict) else []
    check(bool(cnt.get("ok")) and int(cnt.get("rows", -1)) == 4, "⑤ 账本 rows=4", f"rows={cnt.get('rows')} ok={cnt.get('ok')}")
    by_sid = {str(k.get("sessionId")): k for k in keys if isinstance(k, dict)}
    check(sorted(by_sid.keys()) == ["s_01", "s_02", "s_03", "s_04"], "⑤ 账本会话集合与报告一致", str(sorted(by_sid.keys())))
    ledger_ok = True
    ledger_detail = []
    for r in reports:
        sid = str(r.get("sessionId"))
        st = r.get("settled") or {}
        row = by_sid.get(sid)
        if row is None or int(row.get("total", -1)) != int(round(total_of(st))) or row.get("extractionId") != st.get("extractionId"):
            ledger_ok = False
            ledger_detail.append(f"{sid}: row={row} settled={st.get('total')}")
    check(ledger_ok, "⑤ 账本逐人 total/extractionId 与 SETTLED 一致", "; ".join(ledger_detail))
    ledger_sum = sum(int(k.get("total", 0)) for k in keys if isinstance(k, dict))
    settled_sum = sum(int(round(total_of(r.get("settled") or {}))) for r in reports)
    check(ledger_sum == settled_sum, "⑤ 账本 total 之和 == 4 人 SETTLED 之和", f"ledger={ledger_sum} settled={settled_sum}")

    unlock_db_ok = True
    unlock_detail = []
    for r in reports:
        nick = str(r.get("nickname", ""))
        rec = (r.get("settled") or {}).get("recovered") or []
        res = settle_op(args.settle_script, args.db, {"op": "unlocks", "nickname": nick})
        have = UNLOCK_ID in (res.get("unlocks") or []) if isinstance(res, dict) else False
        if have != (len(rec) >= 2):
            unlock_db_ok = False
            unlock_detail.append(f"{nick}: have={have} rec={len(rec)}")
    check(unlock_db_ok, "⑤ 解锁落库：>=2 件者 profile_unlocks 含 battery_pack，其余无", "; ".join(unlock_detail))

    # ⑥ 日志洁净
    forbidden = ["SETTLE_ERROR", "SETTLE_TIMEOUT", "PERSIST_ERROR", "PROFILE_ERROR", "SCRIPT ERROR", "ERROR:"]
    hits = {f: len(re.findall(re.escape(f), slog)) for f in forbidden}
    hits = {k: v for k, v in hits.items() if v > 0}
    check(not hits, "⑥ 服务端日志无 SETTLE_ERROR/SETTLE_TIMEOUT/PERSIST_ERROR/PROFILE_ERROR/SCRIPT ERROR/ERROR", str(hits))
    audits = len(re.findall(r"SERVER\] AUDIT ", slog))
    check(audits == 0, "⑥ 服务端日志无 AUDIT（无重复 seq/缓冲溢出/非法包）", f"audit={audits}")
    warn_overflow = len(re.findall(r"bufferOverflow", slog))
    check(warn_overflow == 0, "⑥ 无输入缓冲溢出", f"n={warn_overflow}")

    # ⑦ 收尾
    ph = re.search(r"SERVER\] PHASE_SETTLED tick=(\d+) outcome=(\S+) complete=(true|false)", slog)
    done = re.search(r"SERVER\] DONE tick=(\d+) reason=(\S+) phase=(\S+) outcome=(\S+) complete=(true|false) settled=(\d+)", slog)
    check(ph is not None and ph.group(2) == "extracted", "⑦ PHASE_SETTLED outcome=extracted",
          ph.group(0) if ph else "missing")
    check(done is not None and done.group(2) == "settled_hold" and done.group(4) == "extracted",
          "⑦ DONE reason=settled_hold outcome=extracted", done.group(0) if done else "missing")
    if ph and done:
        ps_tick = int(ph.group(1))
        done_tick = int(done.group(1))
        hold_diff = done_tick - ps_tick
        check(298 <= hold_diff <= 330, "⑦ DONE-PHASE_SETTLED 在 [298,330]（10s 保持 + 异步结算收尾）", f"diff={hold_diff}")
        # ⑧ 节拍
        if args.wall_s > 0:
            expected_tick = args.wall_s * TICK_RATE
            drift_s = abs(done_tick - expected_tick) / TICK_RATE
            check(drift_s <= 2.5, "⑧ 长局节拍：DONE tick/30Hz 与墙钟偏差 ≤ 2.5s",
                  f"done_tick={done_tick} wall*30={expected_tick:.1f} drift={drift_s:.2f}s")
        else:
            check(False, "⑧ 长局节拍（缺 --wall-s 无法判定）", "")
    else:
        check(False, "⑦ 无法解析 PHASE_SETTLED/DONE", "")
        check(False, "⑧ 长局节拍（缺收尾行）", "")

    return finish()


def finish() -> int:
    passed = sum(1 for ok, _ in RESULTS if ok)
    failed = len(RESULTS) - passed
    print(f"[CHECK] SUMMARY pass={passed} fail={failed}")
    return 0 if failed == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
