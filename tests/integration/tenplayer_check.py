#!/usr/bin/env python3
"""10 人试玩彩排断言器 + 报告生成（Python 3 标准库）。

读 `<out>/result.json`（由 tests/integration/tenplayer_rehearsal.py 生成）、各场 `server.log` / `rep_*.json`、
共用账本 `<out>/settle.sqlite3`、种子册 `playtest/seed_book.json`，逐条打印 PASS/FAIL 并写 `rehearsal_report.md`。

断言分组：
  ① 排期与规模：15 场（A 6 单人 / B 8 双人 / C 1 四人）、26 人次、10 名受试者、三波并发 10/10/6 人、种子互不重复；
  ② 种子设计：A 链相邻两局与 4 对搭档的两局，§8.4 #6 六项派生 ≥3 项不同（实际 ≥4）；
  ③ 逐场：机器人全部 exit0 且拿到 SETTLED（无 settleError、protocolVersion=2、roomSeed 一致、batteryInit 符合跨局解锁预期）；
     服务端 JOIN×n、EXTRACT×1、PHASE_SETTLED outcome=extracted、DONE reason=settled_hold、SETTLE×n 全部 duplicate=false；
     日志无 SETTLE_ERROR/SETTLE_TIMEOUT/PERSIST_ERROR/PROFILE_ERROR/AUDIT/SCRIPT ERROR；
  ④ 账本：共用 sqlite 共 26 行、幂等键唯一、`rows` 恰为 1..26、逐行 total 与 payload 一致、profile_unlocks == 实际解锁昵称集合；
  ⑤ 跨局解锁：解锁过的受试者在后续场次 batteryInit=150（并统计实例数）。
用法：python tests/integration/tenplayer_check.py --out <dir> [--report <md path>]
退出码：0=全部 PASS / 1=有 FAIL。
"""
from __future__ import annotations

import argparse
import json
import re
import sqlite3
import sys
from pathlib import Path

RESULTS: list[tuple[bool, str]] = []
ATTRS = ["roomCount", "topology", "anomalyRooms", "targetCategory", "blackoutOriginRoom", "enemySpawnRoom"]
ATTR_CN = {"roomCount": "房间数", "topology": "拓扑", "anomalyRooms": "异常房", "targetCategory": "目标类别",
           "blackoutOriginRoom": "停电起点", "enemySpawnRoom": "敌出生房"}
CAT_CN = {"echo_canister": "回声罐", "hush_doll": "噤声偶", "mirror_moss": "镜苔", "negative_mass_stone": "浮石"}
EXPECT_WAVES = {
    1: ["A1_r1", "A2_r1", "P1_r1", "P2_r1", "C_q1"],
    2: ["A1_r2", "A2_r2", "P1_r2", "P2_r2", "P3_r1", "P4_r1"],
    3: ["A1_r3", "A2_r3", "P3_r2", "P4_r2"],
}
ROSTER = ["A1", "A2", "B1a", "B1b", "B2a", "B2b", "B3a", "B3b", "B4a", "B4b"]
GROUP_PLAYERS = {"A1": ["A1"], "A2": ["A2"]}


def check(ok: bool, name: str, detail: str = "") -> bool:
    ok = bool(ok)
    RESULTS.append((ok, name))
    print(f"[CHECK] {'PASS' if ok else 'FAIL'} {name}{(' — ' + detail) if detail else ''}")
    return ok


def read(p: Path) -> str:
    try:
        return p.read_text(encoding="utf-8", errors="replace")
    except OSError:
        return ""


def jload(p: Path) -> dict:
    try:
        return json.loads(p.read_text(encoding="utf-8"))
    except Exception:  # noqa: BLE001
        return {}


def attrs(m: dict) -> dict:
    return {
        "roomCount": m["rooms"],
        "topology": [m["layout"], m["edges"]],
        "anomalyRooms": m["anomalyRooms"],
        "targetCategory": m["targetCategory"],
        "blackoutOriginRoom": m["originRoom"],
        "enemySpawnRoom": m["enemyRoom"],
    }


def diff_fields(a: dict, b: dict) -> list[str]:
    aa, bb = attrs(a), attrs(b)
    return [k for k in ATTRS if aa[k] != bb[k]]


def fnum(x: str) -> float:
    try:
        return float(x)
    except ValueError:
        return float("nan")


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", required=True)
    ap.add_argument("--report", default="")
    args = ap.parse_args()
    out = Path(args.out).resolve()
    doc = jload(out / "result.json")
    if not doc:
        print(f"[CHECK] FAIL 缺少或无法解析 {out / 'result.json'}")
        return 1
    sessions: list[dict] = doc["sessions"]
    smap = {s["id"]: s for s in sessions}
    book = jload(Path(doc.get("seedBook", ""))) if doc.get("seedBook") else {}
    bmap = {s["id"]: s for s in book.get("sessions", [])}
    db_path = out / doc.get("sharedDb", "settle.sqlite3")
    mode = doc.get("mode", "?")

    # ================= ① 排期与规模 =================
    exp_ids = [i for w in (1, 2, 3) for i in EXPECT_WAVES[w]]
    check(len(sessions) == 15 and sorted(smap) == sorted(exp_ids),
          "① 场次齐全：15 场且 ID 与 §8.1 排期一致", f"got={len(sessions)}")
    gA = [s for s in sessions if s["group"] == "A"]
    gB = [s for s in sessions if s["group"] == "B"]
    gC = [s for s in sessions if s["group"] == "C"]
    check(len(gA) == 6 and all(len(s["players"]) == 1 for s in gA)
          and len(gB) == 8 and all(len(s["players"]) == 2 for s in gB)
          and len(gC) == 1 and len(gC[0]["players"]) == 4,
          "① 组别结构：A 单人 6 场×1 人、B 双人 8 场×2 人、C 四人 1 场×4 人",
          f"A={len(gA)} B={len(gB)} C={len(gC)}")
    person_sessions = sum(len(s["players"]) for s in sessions)
    distinct_players = sorted({p for s in sessions for p in s["players"]})
    check(person_sessions == 26 and distinct_players == ROSTER, "① 26 人次、恰好 10 名受试者（A1/A2 + B1a..B4b）",
          f"personSessions={person_sessions} players={distinct_players}")
    c_players = set(gC[0]["players"]) if gC else set()
    b_players = {p for s in gB for p in s["players"]}
    check(len(c_players) == 4 and c_players <= b_players, "① 四人加测复用 B 组 4 人", str(sorted(c_players)))
    # 波次结构
    wave_ok = True
    wave_detail = []
    for wn, ids in EXPECT_WAVES.items():
        got_ids = [s["id"] for s in sessions if s["wave"] == wn]
        people = [p for s in sessions if s["wave"] == wn for p in s["players"]]
        wave_detail.append(f"w{wn}:{len(people)}人/{len(set(got_ids))}房")
        if sorted(got_ids) != sorted(ids) or len(people) != len(set(people)):
            wave_ok = False
    check(wave_ok, "① 三波排期与并发：波 1/2/3 = 10/10/6 人同刻在线、每人每波至多一场", " ".join(wave_detail))
    seeds = [s["seed"] for s in sessions]
    check(len(set(seeds)) == 15, "① 15 场 seed 互不重复", str(len(set(seeds))))
    if bmap:
        seed_match = all(smap[i]["seed"] == bmap[i]["seed"] for i in smap)
        check(seed_match, "① 彩排使用的 seed 与种子册一致")
    # 会话号段
    expect_sids = []
    block_ok = True
    for s in sessions:
        n = len(s["players"])
        exp = [f"s_{s['sessionStart'] + j}" for j in range(n)]
        expect_sids += exp
        if s.get("sessionStart", 0) <= 0:
            block_ok = False
    check(block_ok and len(set(expect_sids)) == 26 and len(expect_sids) == 26,
          "① 15 场会话号段互不重叠（--session-start），共 26 个全局唯一 sessionId", f"{expect_sids[0]}..{expect_sids[-1]}")

    # ================= ② 种子设计（§8.4 #6） =================
    if bmap:
        rel = []
        for chain in ("A1", "A2"):
            for a, b in ((chain + "_r1", chain + "_r2"), (chain + "_r2", chain + "_r3"), (chain + "_r1", chain + "_r3")):
                rel.append((chain, a, b))
        for k in range(1, 5):
            rel.append((f"P{k}", f"P{k}_r1", f"P{k}_r2"))
        for a in ("P3_r1", "P3_r2", "P4_r1", "P4_r2"):
            rel.append(("C", a, "C_q1"))
        diffs = [(who, a, b, diff_fields(bmap[a]["map"], bmap[b]["map"])) for who, a, b in rel]
        min_d = min(len(f) for _, _, _, f in diffs)
        check(min_d >= 3, "② 种子设计：全部对比（A 链 6 + 搭档 4 + 四人局 4）§8.4 #6 六项派生 ≥3 项不同",
              f"min={min_d}/6, max={max(len(f) for _, _, _, f in diffs)}/6")
        pair_d = [len(f) for who, a, b, f in diffs if who.startswith("P")]
        check(all(x >= 4 for x in pair_d), "② 搭档两局六项派生均 ≥4 项不同（规格门槛 ≥3）", str(pair_d))
    else:
        diffs = []
        check(False, "② 种子设计：缺少 seed_book.json")

    # ================= ③ 逐场 =================
    any_fail = False
    sess_info: dict[str, dict] = {}
    all_settle_rows: list[int] = []
    all_bot_totals: list[float] = []
    unlocked_so_far: set[str] = set()
    battery150_hits: list[str] = []
    battery100_hits: int = 0
    for s in sessions:
        sid = s["id"]
        sd = out / s["dir"]
        slog = read(sd / "server.log")
        players = s["players"]
        n = len(players)
        rep_by_player = {p: jload(sd / f"rep_{p}.json") for p in players}
        blog_text = "\n".join(read(sd / f"bot_{p}.log") for p in players)
        joins = re.findall(r"\[SERVER\] JOIN session=(\S+) peer=(\d+) nickname=(\S+) mark=(\d+)", slog)
        extracts = re.findall(r"\[SERVER\] EXTRACT session=(\S+) id=(\d+) extractionId=(\S+) missionComplete=(true|false) tick=(\d+)", slog)
        settles = re.findall(r"\[SERVER\] SETTLE session=(\S+) extractionId=(\S+) duplicate=(true|false) rows=(\S+) total=(\S+) unlocks=(\[[^\]]*\]) missionId=(\S+)", slog)
        ps = re.findall(r"\[SERVER\] PHASE_SETTLED tick=(\d+) outcome=(\S+) complete=(true|false)", slog)
        dones = re.findall(r"\[SERVER\] DONE tick=(\d+) reason=(\S+) phase=(\S+) outcome=(\S+) complete=(true|false) settled=(\d+) sessionOrder=(\[[^\]]*\])", slog)
        grants = re.findall(r"\[SERVER\] UNLOCK_GRANT nick=(\S+) unlocks=(\[[^\]]*\]) ok=(true|false) persisted=(\[[^\]]*\])", slog)
        profiles = re.findall(r"\[SERVER\] PROFILE nick=(\S+) unlocks=(\[[^\]]*\]) batteryInit=(\S+)", slog)
        info = {"id": sid, "joins": joins, "extracts": extracts, "settles": settles, "ps": ps, "dones": dones,
                "grants": grants, "reports": rep_by_player, "wallS": s.get("wallS")}
        sess_info[sid] = info

        # (a) 机器人进程与报告
        rc_ok = all(b["started"] and b["rc"] == 0 for b in s["bots"])
        rep_ok = True
        rep_detail = []
        for p in players:
            r = rep_by_player[p]
            st = r.get("settled", {})
            ok = (r.get("exitCode") == 0 and r.get("protocolVersion") == 3 and r.get("roomSeed") == s["seed"]
                  and isinstance(st, dict) and bool(st) and "settleError" not in st
                  and st.get("sessionId") == r.get("sessionId") and r.get("sessionId", "").startswith("s_")
                  and int(r.get("counts", {}).get("states", 0)) >= 30)
            if not ok:
                rep_ok = False
                rep_detail.append(f"{p}:exit={r.get('exitCode')},seed={r.get('roomSeed')},settled={bool(st)},err={st.get('settleError') if isinstance(st, dict) else None}")
        # (b) 服务端事件
        join_ok = (len(joins) == n and sorted(j[2] for j in joins) == sorted(players)
                   and [j[0] for j in joins] == [f"s_{s['sessionStart'] + k}" for k in range(n)])
        ev_ok = (len(extracts) == 1 and len(ps) == 1 and ps[0][1] == "extracted"
                 and len(dones) == 1 and dones[0][1] == "settled_hold" and dones[0][3] == "extracted"
                 and s.get("serverRc") == 0 and not s.get("timedOut"))
        # (c) SETTLE 行与账本行
        settle_ok = len(settles) == n and all(x[2] == "false" for x in settles) and len({x[0] for x in settles}) == n
        # 一次成功登载全员落账：每人一行账本，但 extractionId 是「逐会话」的 x_<sessionId>_<tick>_<seq>
        # （同 tick 登载时各人 seq 不同；EXTRACT 日志行只打印发起者本人的 xid，不能拿它当全员共用值）。
        # 逐人校验：行内 xid 以 x_<本人 sessionId>_<EXTRACT tick>_ 开头、与机器人报告 settled.extractionId 一致。
        settle_by_sid = {x[0]: x for x in settles}
        extract_tick = extracts[0][4] if len(extracts) == 1 else ""
        if len(extracts) == 1:
            lead_xid = extracts[0][2]
            # 发起者（EXTRACT 会话）自己的行内 xid 必须等于 EXTRACT 行打印的 xid
            if extracts[0][0] in settle_by_sid and lead_xid != settle_by_sid[extracts[0][0]][1]:
                settle_ok = False
        # 逐 bot totals / extractionId 与 SETTLE 行一致
        for p in players:
            r = rep_by_player[p]
            rr = r.get("sessionId", "")
            if rr not in settle_by_sid:
                settle_ok = False
                continue
            row = settle_by_sid[rr]
            row_xid = row[1]
            if not (len(extract_tick) > 0 and row_xid.startswith(f"x_{rr}_{extract_tick}_")
                    and row_xid == (r.get("settled") or {}).get("extractionId")):
                settle_ok = False
            tot_line = fnum(row[4])
            tot_rep = float((r.get("settled") or {}).get("total", -1))
            all_bot_totals.append(tot_rep)
            if abs(tot_line - tot_rep) > 1e-6:
                settle_ok = False
            try:
                all_settle_rows.append(int(float(row[3])))
            except ValueError:
                settle_ok = False
        # (d) 日志卫生
        bad_pat = r"SETTLE_ERROR|SETTLE_TIMEOUT|PERSIST_ERROR|PROFILE_ERROR|\[SERVER\] AUDIT|SCRIPT ERROR|Parse Error|Invalid call|bufferOverflow"
        bad = re.findall(bad_pat, slog + "\n" + blog_text)
        hy_ok = len(bad) == 0
        # (e) batteryInit 跨局预期
        bat_ok = True
        bat_detail = []
        for p in players:
            exp_b = 150.0 if p in unlocked_so_far else 100.0
            got_b = float(rep_by_player[p].get("batteryInit", -1.0))
            if abs(got_b - exp_b) > 0.01:
                bat_ok = False
                bat_detail.append(f"{p}:exp={exp_b},got={got_b}")
            if exp_b == 150.0:
                battery150_hits.append(f"{sid}/{p}")
            else:
                battery100_hits += 1

        ok_all = rc_ok and rep_ok and join_ok and ev_ok and settle_ok and hy_ok and bat_ok
        if not ok_all:
            any_fail = True
        reasons = []
        if not rc_ok:
            reasons.append("rc=" + str([b["rc"] for b in s["bots"]]))
        if not rep_ok:
            reasons.append("report:" + ";".join(rep_detail))
        if not join_ok:
            reasons.append(f"joins={len(joins)}/{n}")
        if not ev_ok:
            reasons.append(f"extract={len(extracts)} ps={ps} done={dones} serverRc={s.get('serverRc')} timedOut={s.get('timedOut')}")
        if not settle_ok:
            reasons.append(f"settles={settles}")
        if not hy_ok:
            reasons.append(f"hygiene={bad[:6]}")
        if not bat_ok:
            reasons.append("battery:" + ";".join(bat_detail))
        outcomes = [float((rep_by_player[p].get("settled") or {}).get("total", 0)) for p in players]
        check(ok_all, f"③ 场次 {sid}（w{s['wave']} · {n} 人 · seed {s['seed']}）：{n}/{n} 撤离结算、账本无重复、日志干净、电量初值符合跨局预期",
              (f"wall={s.get('wallS')}s totals={outcomes}" if ok_all else " | ".join(reasons)))
        # 解锁账本更新（本场结束后，后续场次的 batteryInit 预期）
        for p in players:
            st = rep_by_player[p].get("settled") or {}
            if "battery_pack" in (st.get("unlocks") or []):
                unlocked_so_far.add(p)

    # ================= ④ 共用账本 =================
    ledger_rows: list[tuple] = []
    unlock_rows: list[tuple] = []
    if db_path.exists():
        con = sqlite3.connect(str(db_path))
        try:
            ledger_rows = con.execute("SELECT session_id, extraction_id, mission_id, total, summary_json FROM settlement_ledger ORDER BY id").fetchall()
            unlock_rows = con.execute("SELECT nickname, unlock FROM profile_unlocks ORDER BY nickname, unlock").fetchall()
        finally:
            con.close()
    check(len(ledger_rows) == 26, "④ 共用账本恰好 26 行（26 人次全部落账，无失败/超时降级）", f"rows={len(ledger_rows)}")
    keys = [(r[0], r[1]) for r in ledger_rows]
    check(len(set(keys)) == len(keys) == 26 and len({r[0] for r in ledger_rows}) == 26,
          "④ 幂等键 (sessionId, extractionId) 唯一；26 个 sessionId 跨场无碰撞", f"distinctSessions={len({r[0] for r in ledger_rows})}")
    exp_order = sorted(all_settle_rows)
    check(len(all_settle_rows) == 26 and exp_order == list(range(1, 27)),
          "④ SETTLE 日志 rows 恰为 1..26（并发写库无漏号/重号）", f"got={sorted(all_settle_rows)[:5]}..{sorted(all_settle_rows)[-3:] if all_settle_rows else []}")
    # 账本 payload 不变量 + 与机器人报告 totals 一致
    inv_ok = True
    inv_detail = []
    ledger_total_sum = 0.0
    for sess_id, xid, mid, total, sj in ledger_rows:
        led = json.loads(sj)
        rec = led.get("recovered", [])
        sval = sum(float(x.get("value", 0)) for x in rec)
        if float(total) not in (sval, sval + 20.0):
            inv_ok = False
            inv_detail.append(f"{sess_id}:total={total} nrec={len(rec)}")
        exp_unl = ["battery_pack"] if len(rec) >= 2 else []
        if (led.get("unlocks") or []) != exp_unl:
            inv_ok = False
            inv_detail.append(f"{sess_id}:unlocks={led.get('unlocks')}")
        if "settleError" in led:
            inv_ok = False
            inv_detail.append(f"{sess_id}:settleError")
        if xid != led.get("extractionId") or mid != led.get("missionId"):
            inv_ok = False
            inv_detail.append(f"{sess_id}:key-mismatch")
        ledger_total_sum += float(total)
    reps_total = sum(all_bot_totals)
    check(inv_ok and len(ledger_rows) == 26, "④ 账本每行 payload 自洽（total = Σrecovered 或 +20、unlocks 规则、无 settleError）", ";".join(inv_detail[:5]))
    check(abs(ledger_total_sum - reps_total) < 1e-6 and len(ledger_rows) == 26,
          "④ 账本 total 合计 == 26 份机器人 SETTLED.total 合计", f"ledger={ledger_total_sum:.0f} bots={reps_total:.0f}")
    sid_nick: dict[str, str] = {}
    for s_ in sessions:
        for j in sess_info[s_["id"]]["joins"]:
            sid_nick[j[0]] = j[2]
    exp_unlocked = sorted({sid_nick.get(r[0], "?") for r in ledger_rows
                           if "battery_pack" in (json.loads(r[4]).get("unlocks") or [])})
    led_unl = sorted({r[0] for r in unlock_rows if r[1] == "battery_pack"})
    check(len(unlock_rows) == len(led_unl) and led_unl == exp_unlocked,
          "④ profile_unlocks == 实际达成解锁的昵称集合（agreement with ledger unlocks）",
          f"unlocked={led_unl}")

    # ================= ⑤ 跨局解锁在后续场次生效 =================
    check(len(battery150_hits) >= 1 and battery100_hits >= 1,
          "⑤ 跨局解锁生效：已有解锁记录的受试者在后续场次首登 batteryInit=150（未解锁=100）",
          f"150-hit={len(battery150_hits)} {battery150_hits[:6]} / 100-hit={battery100_hits}")

    # ================= 汇总 =================
    passed = sum(1 for ok, _ in RESULTS if ok)
    total = len(RESULTS)
    print(f"[CHECK] SUMMARY {passed}/{total} PASS  mode={mode}")

    # ================= 报告 =================
    lines: list[str] = []
    lines.append("# 10 人灰盒试玩 · 自动玩家彩排报告（**非真人验收样本**）\n")
    lines.append(f"- 生成：`tests/integration/tenplayer_check.py`（彩排日期 {doc.get('startedAt', '')[:10]}；模式 `{mode}`；总墙钟 {doc.get('elapsedS')} s）")
    lines.append("- **样本纪律**：本报告由自动玩家（headless bot：角色 A 回收 2 件含目标 / 角色 B 回收 1 件非目标）驱动，"
                 "用于验证「排期 / 并发 / 账本 / 跨局解锁 / 种子设计」这套流水线；**不是** `graybox-mvp-spec.md` §8.4 的真人验收数据，不计入 10 人 Go/No-Go。")
    lines.append(f"- 断言：**{passed}/{total} PASS**；15 场共用一本账 `{doc.get('sharedDb')}`，每场独立 `--session-start` 段；"
                 f"覆盖 `--enemy-count=0`（彩排确定性：bot 不会躲敌/救援），窗口时序为"
                 + ("服务端默认规范口径（准备 10s / 300s 开窗 / 540s 关窗）" if mode == "standard" else f"快速调试口径（{doc.get('windowOverride')}）") + "。\n")
    lines.append("## 1. 分波并发\n")
    lines.append("| 波 | 同刻受试者 | 并发房间 | 墙钟（s） | 场次 |")
    lines.append("|---|---|---|---|---|")
    for w in doc.get("waves", []):
        lines.append(f"| {w['wave']} | {w['players']} | {w['rooms']} | {w.get('wallS')} | {', '.join('`' + x + '`' for x in w['sessionIds'])} |")
    lines.append("")
    lines.append("## 2. 逐场结果\n")
    lines.append("| 场次 | 波 | 受试者 | seed | 会话段 | 墙钟 READY→DONE (s) | 机器人 rc | SETTLED total | 解锁 |")
    lines.append("|---|---|---|---|---|---|---|---|---|")
    for s in sessions:
        info = sess_info[s["id"]]
        rcs = ",".join(str(b.get("rc")) for b in s["bots"])
        totals = "/".join(str(int(float((info["reports"][p].get("settled") or {}).get("total", 0)))) for p in s["players"])
        unls = sorted({u for p in s["players"] for u in ((info["reports"][p].get("settled") or {}).get("unlocks") or [])})
        seg = f"s_{s['sessionStart']}…" if len(s["players"]) > 1 else f"s_{s['sessionStart']}"
        lines.append(f"| `{s['id']}` | {s['wave']} | {', '.join(s['players'])} | {s['seed']} | {seg} | {s.get('wallS')} | {rcs} | {totals} | {', '.join(unls) or '—'} |")
    lines.append("")
    lines.append("## 3. 种子设计（§8.4 #6 六项派生差异）\n")
    lines.append("| 受试者/搭档 | 对比 | 不同项数 | 不同项 |")
    lines.append("|---|---|---|---|")
    for who, a, b, f in diffs:
        lines.append(f"| {who} | {a} ↔ {b} | {len(f)} / 6 | {'、'.join(ATTR_CN[x] for x in f)} |")
    lines.append("")
    lines.append("## 4. 跨局解锁与账本\n")
    lines.append(f"- 解锁 `battery_pack` 的昵称：{', '.join(exp_unlocked) or '（无）'}；`profile_unlocks` 行数 {len(unlock_rows)}。")
    lines.append(f"- 在后续场次以 `batteryInit=150` 登录的人次：{len(battery150_hits)}（{', '.join(battery150_hits[:10])}{'…' if len(battery150_hits) > 10 else ''}）；以 100 登录 {battery100_hits} 人次。")
    lines.append(f"- 共用账本：{len(ledger_rows)} 行，total 合计 {ledger_total_sum:.0f}（= 26 份机器人 SETTLED.total 合计 {reps_total:.0f}）；SETTLE 日志 rows = 1..26。")
    lines.append("")
    lines.append("## 5. 口径与未验证\n")
    lines.append("- 彩排替代不了真人：bot 不会做 `DEC-*` 决策、不会填问卷，因此 §8.4 #3/#4/#5/#6（后半：不同决策）/#7 的真人数据仍需 10 名外部受试者按 `playtest/README.md` 与 `playtest/seed_book.md` 实跑。")
    lines.append("- 彩排关闭听伥（`--enemy-count=0`）且所有受试者在同机进程内并发（未跨物理机/未走公网）；Web 端与 `wss` 未纳入本彩排。")
    lines.append("- 彩排把 C 四人局安排在波 1（凑满 10 人同刻在线）；真人场次建议把 C 排在其成员（B3a/B3b/B4a/B4b）的双人局之后。")
    lines.append("")
    report_txt = "\n".join(lines)
    rp = Path(args.report) if args.report else (out / "rehearsal_report.md")
    rp.write_text(report_txt, encoding="utf-8")
    print(f"[CHECK] report {rp}")
    return 0 if passed == total else 1


if __name__ == "__main__":
    sys.exit(main())
