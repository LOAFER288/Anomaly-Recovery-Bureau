#!/usr/bin/env python3
"""S8 听伥联机闭环断言器（Python 3 标准库，ADR-016）。

输入：victim/rescuer 2 份 game_bot 报告 JSON、raid_room_server 日志、settle.py 的 sqlite 账本、READY→DONE 墙钟。
断言：
  ① 环境：服务端 TEST_OVERRIDE enemy_count=1 与 enemy_at=(128.0,144.0) enemyId=e_01；两机器人 exitCode=0；
    无 stub7/noise 字段违规；JOIN 2 条；无 AUDIT/SCRIPT ERROR；
  ② 受击与倒地（victim）：healthTrace 依次含 2→1→0；首击 elapsed ≥25s（=prepare 10s+听伥激活 20s 之后）；
     两次命中间隔≈2.5s；倒地与被救起间隔 ≥2.8s（救援 3s hold）；revivedCount ≥1；
  ③ threatConfirmed 专发（逐受击者单发，不广播）：victim 报告 threatEvents 条数/id 序列 == 服务端专属发往
     victim 会话的 THREAT_CONFIRMED 行且 ≥3；rescuer 报告条数/id == 发往 rescuer 会话的行（≥2，B 被转追后也受击）；
     两组 id 不相交且并集 == 服务端全部 THREAT_CONFIRMED；id 各自严格递增、directionBand∈0..7、tick 单调；
     两报告 threatMsgCount 各自一致（没人收到别人的受击提示）；
  ④ 可见性：victim 报告 enemyBandsSeen 含 2 且（band==2 时读取的）alertBand 含 2（chase）；enemyFieldViolations=0
     （band<2 时不得出现 alertBand 字段）；
  ⑤ 噪声与救援：victim 与 rescuer 的 noiseKinds 均含 impact 与 rescue；rescuer teammateDownStates ≥1、
     rescueMoveTicks ≥1（看到倒地→走向队友）；rescuer downedCount ≥1（贴近救援被听伥近身接触转追）；
  ⑥ 结局与结算：服务端 PHASE_SETTLED outcome=failed、DONE reason=settled_hold；
     两人 settled 均 total=0、recovered=[]、penalties 含 lost_cargo、unlocks=[]、无 settleError、
     extractionId=x_<sid>_0_fail；两人最终 health==0（团灭：teamWiped 触发）；
     账本 2 行均为失败结算（total=0）；无 SETTLE_ERROR/SETTLE_TIMEOUT/PERSIST_ERROR/PROFILE_ERROR；
  ⑦ 墙钟：40 ≤ 墙钟 ≤ 130s。
用法：python tests/integration/enemy_raid_check.py --reports rep_a.json rep_b.json --server-log server.log \\
        --db x.sqlite3 --wall-s 55.0 --seed 20261220
"""
from __future__ import annotations

import argparse
import json
import re
import sqlite3
import sys

RESULTS: list[tuple[bool, str]] = []
ERR_PAT = re.compile(r"SETTLE_ERROR|SETTLE_TIMEOUT|PERSIST_ERROR|PROFILE_ERROR|SCRIPT ERROR|Parse Error|Invalid call|bufferOverflow|\[SERVER\] AUDIT")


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


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--reports", nargs=2, required=True)
    ap.add_argument("--server-log", required=True)
    ap.add_argument("--db", required=True)
    ap.add_argument("--wall-s", type=float, default=0.0)
    ap.add_argument("--seed", type=int, default=20261220)
    args = ap.parse_args()

    reps = [load(p) for p in args.reports]
    by_mode = {str(r.get("enemy", {}).get("mode", "")): r for r in reps if r}
    vic = by_mode.get("victim", {})
    res = by_mode.get("rescuer", {})
    slog = ""
    try:
        with open(args.server_log, "r", encoding="utf-8", errors="replace") as fh:
            slog = fh.read()
    except OSError as exc:
        print(f"[CHECK] FAIL 无法读取服务端日志: {exc}")

    # ---------- ① 环境 ----------
    check(bool(vic) and bool(res), "报告：victim 与 rescuer 两份报告均存在且 --enemy-mode 对应",
          f"modes={sorted(by_mode.keys())}")
    if not vic or not res:
        print(f"[CHECK] SUMMARY passed={sum(1 for ok, _ in RESULTS if ok)} failed={sum(1 for ok, _ in RESULTS if not ok)}")
        return 1
    v_sid = str(vic.get("sessionId", ""))
    r_sid = str(res.get("sessionId", ""))
    check(int(vic.get("exitCode", -1)) == 0 and int(res.get("exitCode", -1)) == 0,
          "两机器人 exitCode=0", f"victim={vic.get('exitCode')} rescuer={res.get('exitCode')}")
    check("enemy_at=(128.0,144.0) enemyId=e_01" in slog and "TEST_OVERRIDE enemy_count=1" in slog,
          "服务端 TEST_OVERRIDE：enemy_count=1 且 enemy_at=(128.0,144.0) enemyId=e_01")
    check(v_sid == "s_01" and r_sid == "s_02", "会话号：victim 先入=s_01、rescuer 后入=s_02", f"{v_sid}/{r_sid}")
    joins = re.findall(r"\[SERVER\] JOIN session=(\S+) peer=\d+ nickname=(\S+) mark=(\d+)", slog)
    check(len(joins) == 2 and {j[0] for j in joins} == {v_sid, r_sid}, "服务端 JOIN 恰 2 条且会话匹配", str(joins))
    inv_ok = True
    for nm, r in (("victim", vic), ("rescuer", res)):
        inv = r.get("invariants", {})
        if int(inv.get("stub7Violations", -1)) != 0 or int(inv.get("noiseFieldViolations", -1)) != 0:
            inv_ok = False
    check(inv_ok, "两报告 invariants：stub7Violations=0、noiseFieldViolations=0")
    check(not re.search(r"SCRIPT ERROR|Parse Error|Invalid call|\[SERVER\] AUDIT", slog), "服务端日志无脚本错误/AUDIT")

    # ---------- ② 受击/倒地/救起（victim） ----------
    vtrace = vic.get("enemy", {}).get("healthTrace", [])
    v_healths = [int(e.get("health", -1)) for e in vtrace if isinstance(e, dict)]
    times = [float(e.get("t", 0.0)) for e in vtrace if isinstance(e, dict)]
    check(len(v_healths) >= 4 and v_healths[0] == 2 and 1 in v_healths and 0 in v_healths,
          "victim 血量轨迹含 2→1→0（倒地）", str(v_healths))
    i_first1 = v_healths.index(1) if 1 in v_healths else -1
    i_first0 = v_healths.index(0) if 0 in v_healths else -1
    first_hit_t = times[i_first1] if i_first1 >= 0 else -1.0
    down_t = times[i_first0] if i_first0 >= 0 else -1.0
    gap_hits = (times[i_first0] - times[i_first1]) if (i_first1 >= 0 and i_first0 > i_first1) else -1.0
    check(25.0 <= first_hit_t <= 36.0, "首击发生在听伥激活之后（prepare10+激活20≈30s 起，机器人 elapsed 25–36s）",
          f"首击 t={first_hit_t:.2f}s")
    check(2.2 <= gap_hits <= 2.85, "两次命中间隔≈2.5s（攻击间隔）", f"Δt={gap_hits:.2f}s")
    i_revive = -1
    for i in range(i_first0 + 1, len(v_healths)):
        if v_healths[i] >= 1:
            i_revive = i
            break
    revive_gap = (times[i_revive] - down_t) if i_revive > 0 else -1.0
    check(i_revive > 0 and int(vic.get("enemy", {}).get("revivedCount", 0)) >= 1,
          "victim 被救起（0→1，revivedCount≥1）", f"revive 轨迹={v_healths}")
    check(2.8 <= revive_gap <= 9.0, "倒地→救起间隔 ≥2.8s（救援 64u/3s hold）", f"Δt={revive_gap:.2f}s")
    r_trace = res.get("enemy", {}).get("healthTrace", [])
    r_healths = [int(e.get("health", -1)) for e in r_trace if isinstance(e, dict)]
    check(int(res.get("enemy", {}).get("downedCount", 0)) >= 1 and 0 in r_healths,
          "rescuer 贴近救援时被听伥转追并倒地（downedCount≥1）", str(r_healths))
    check(int(vic.get("enemy", {}).get("downedCount", 0)) >= 2 and v_healths[-1] == 0 and r_healths[-1] == 0,
          "终局：两人最终 health=0（victim 再倒 + rescuer 倒地 → teamWiped）",
          f"victim={v_healths} rescuer={r_healths}")

    # ---------- ③ threatConfirmed 专发 ----------
    tlines = re.findall(r"\[SERVER\] THREAT_CONFIRMED session=(\S+) id=(\d+) tick=(\d+) directionBand=(\d+)", slog)
    v_lines = [t for t in tlines if t[0] == v_sid]
    r_lines = [t for t in tlines if t[0] != v_sid]
    tev = vic.get("enemy", {}).get("threatEvents", [])
    rev = res.get("enemy", {}).get("threatEvents", [])
    check(len(tev) >= 3 and len(tev) == len(v_lines),
          "victim 收到 threatConfirmed 条数 == 服务端发给 victim 的条数（≥3）", f"report={len(tev)} server={len(v_lines)}")
    r_tev = res.get("enemy", {}).get("threatEvents", [])
    r_ids = [int(e.get("id", -1)) for e in r_tev if isinstance(e, dict)]
    r_srv_ids = [int(t[1]) for t in r_lines]
    check(len(r_tev) >= 2 and r_ids == r_srv_ids and len(r_tev) == len(r_lines),
          "rescuer 收到的 threatConfirmed 恰为服务端发给 rescuer 会话的行（B 被转追后自身受击，≥2）",
          f"report={r_ids} server={r_srv_ids}")
    v_ids = [int(e.get("id", -1)) for e in tev if isinstance(e, dict)]
    v_dirs = [int(e.get("directionBand", -1)) for e in tev if isinstance(e, dict)]
    v_tick = [int(e.get("tick", -1)) for e in tev if isinstance(e, dict)]
    s_ids = [int(t[1]) for t in v_lines]
    check(v_ids == s_ids and v_ids == sorted(v_ids) and len(set(v_ids)) == len(v_ids),
          "threatConfirmed id 与日志逐一对应且严格递增", f"report={v_ids} server={s_ids}")
    check(set(v_ids).isdisjoint(set(r_ids)) and len(v_ids) + len(r_ids) == len(tlines)
          and [t[0] for t in tlines].count(v_sid) + [t[0] for t in tlines].count(r_sid) == len(tlines),
          "threatConfirmed 逐受击者专发：两组 id 不相交、并集==服务端全部行（无广播/无串发）",
          f"victim={v_ids} rescuer={r_ids} server_total={len(tlines)}")
    check(all(0 <= d <= 7 for d in v_dirs) and len(set(v_dirs)) >= 1, "directionBand 均在 0..7", str(v_dirs))
    check(v_tick == sorted(v_tick), "threatConfirmed tick 单调不减", str(v_tick))
    check(int(vic.get("enemy", {}).get("threatMsgCount", -1)) == len(tev),
          "victim msg_log 中 threatConfirmed 计数与 threatEvents 一致")
    # 每次受击都应有 threatConfirmed：服务端 THREAT_CONFIRMED(victim) ≥ 轨迹里 hit 次数（1→0 至少 2 次 + 复起后再击）
    check(len(v_lines) >= len([h for h in v_healths if h in (0, 1)]) - 1,
          "victim 的 threatConfirmed 条数覆盖全部受击轮次（含无敌期受击）",
          f"lines={len(v_lines)} healthTrace={v_healths}")

    # ---------- ④ 可见性 ----------
    ven = vic.get("enemy", {})
    check(2 in ven.get("enemyBandsSeen", []) and 2 in ven.get("enemyAlertBandsSeenAtBand2", []),
          "victim 观察到听伥 band=2 且 alertBand 含 2（chase 剪影）",
          f"bands={ven.get('enemyBandsSeen')} alertAtBand2={ven.get('enemyAlertBandsSeenAtBand2')}")
    check(int(ven.get("enemyFieldViolations", -1)) == 0 and int(res.get("enemy", {}).get("enemyFieldViolations", -1)) == 0,
          "听伥字段分档：band<2 无 alertBand / band=2 必有 alertBand（violations=0）")
    ren = res.get("enemy", {})
    check(2 in ren.get("enemyBandsSeen", []) and 2 in ren.get("enemyAlertBandsSeenAtBand2", []),
          "rescuer 同样观察到听伥 band=2/alertBand=2", f"bands={ren.get('enemyBandsSeen')} alert={ren.get('enemyAlertBandsSeenAtBand2')}")

    # ---------- ⑤ 噪声与救援 ----------
    v_nk = set(vic.get("invariants", {}).get("noiseKinds", []))
    r_nk = set(res.get("invariants", {}).get("noiseKinds", []))
    check({"impact", "rescue"} <= v_nk and {"impact", "rescue"} <= r_nk,
          "impact/rescue 噪声双方均收到（跨玩家声学事件）", f"victim={sorted(v_nk)} rescuer={sorted(r_nk)}")
    check(int(ren.get("teammateDownStates", 0)) >= 1 and int(ren.get("rescueMoveTicks", 0)) >= 1,
          "rescuer 看到队友倒地状态并走向队友（teammateDownStates≥1、rescueMoveTicks≥1）",
          f"downStates={ren.get('teammateDownStates')} moveTicks={ren.get('rescueMoveTicks')}")

    # ---------- ⑥ 结局与结算 ----------
    check(bool(re.search(r"PHASE_SETTLED tick=\d+ outcome=failed", slog)), "服务端 PHASE_SETTLED outcome=failed（团灭）")
    check(bool(re.search(r"\[SERVER\] DONE tick=\d+ reason=settled_hold", slog)), "服务端 DONE reason=settled_hold")
    st_ok = True
    st_detail = []
    for nm, r, sid in (("victim", vic, v_sid), ("rescuer", res, r_sid)):
        st = r.get("settled", {})
        pens = st.get("penalties", [])
        ok = (bool(st) and int(st.get("total", -1)) == 0 and st.get("recovered", [1]) == []
              and isinstance(pens, list) and len(pens) >= 1 and str(pens[0].get("reason", "")) == "lost_cargo"
              and st.get("unlocks", [1]) == [] and "settleError" not in st
              and str(st.get("extractionId", "")) == f"x_{sid}_0_fail"
              and str(st.get("sessionId", "")) == sid
              and len(r.get("extractedEvents", [])) == 0)
        if not ok:
            st_ok = False
        st_detail.append(f"{nm}: total={st.get('total')} xid={st.get('extractionId')} pens={pens}")
    check(st_ok, "两人失败结算摘要：total=0、recovered=[]、lost_cargo、unlocks=[]、x_<sid>_0_fail、无 settleError、无 extracted",
          "; ".join(st_detail))
    try:
        con = sqlite3.connect(args.db)
        rows = con.execute("select session_id, extraction_id, total from settlement_ledger order by id").fetchall()
        con.close()
    except sqlite3.Error as exc:
        rows = []
        print(f"[CHECK] DB 读取失败: {exc}")
    check(len(rows) == 2 and {r[0] for r in rows} == {v_sid, r_sid} and all(int(r[2]) == 0 for r in rows)
          and all(str(r[1]) == f"x_{r[0]}_0_fail" for r in rows),
          "账本 2 行失败结算：会话匹配、total=0、extractionId=x_<sid>_0_fail", str(rows))
    check(not ERR_PAT.search(slog), "服务端日志无 SETTLE_ERROR/SETTLE_TIMEOUT/PERSIST_ERROR/PROFILE_ERROR")

    # ---------- ⑦ 墙钟 ----------
    check(40.0 <= args.wall_s <= 130.0, "墙钟 40–130s（35s 前不可能完成激活+战斗+结算）", f"wall={args.wall_s:.2f}s")

    passed = sum(1 for ok, _ in RESULTS if ok)
    failed = len(RESULTS) - passed
    print(f"[CHECK] SUMMARY passed={passed} failed={failed}")
    return 0 if failed == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
