#!/usr/bin/env python3
"""T6-S2-RACE 灰盒 e2e 断言器（Python 3 标准库）。

读：bot A / bot B 的 JSON 报告、raid_room_server 日志、settle.py 的 sqlite 账本。
断言 ①–⑩（见 tests/integration/run_graybox_e2e.sh 头注释），逐条打印 PASS/FAIL，任一 FAIL 退出码 1。
用法：
    python tests/integration/graybox_e2e_check.py --a rep_a.json --b rep_b.json \
        --server-log server.log --db /tmp/x.sqlite3 [--settle-script tools/persistence/settle.py] [--seed 7]
"""
from __future__ import annotations

import argparse
import json
import re
import subprocess
import sys
from pathlib import Path

STUB_FIELDS = sorted(["id", "x", "y", "silhouetteId", "facingBand", "identityMark", "band"])
NOISE_FIELDS = sorted(["t", "id", "tick", "directionBand", "intensity", "kind", "distortion"])
ROOM_STATIC_FIELDS = sorted([
    "t", "protocolVersion", "roomSeed", "units", "origin", "cellSize", "walls", "blocksSight",
    "silhouetteRegistryVersion", "tickRate", "rooms", "colliders", "extraction", "size",
])
LIGHT_KINDS = {"flashlight", "fluorescent", "emergency"}
# 主理人拍板（T6-S2-HARDEN）：NOISE_KINDS 9 类，含 speak 产生的公开噪声 kind="voice"
NOISE_KINDS = {"step", "replay", "burst", "resonance", "trip", "tide", "impact", "rescue", "voice"}
ECONOMIC = {"echo_canister": 10, "hush_doll": 5, "mirror_moss": 4, "negative_mass_stone": 6}
MISSION_BONUS = 20
UNLOCK_ID = "battery_pack"
FORBIDDEN_STATIC_KEYS = {"items", "enemies", "lights", "players", "noises"}

RESULTS: list[tuple[bool, str]] = []


def check(ok: bool, name: str, detail: str = "") -> None:
    RESULTS.append((bool(ok), name))
    print(f"[CHECK] {'PASS' if ok else 'FAIL'} {name}{(' — ' + detail) if detail else ''}")


def kind_of(item_id: str) -> str:
    for k in ECONOMIC:
        if item_id == "item_" + k or item_id.startswith("item_" + k + "_"):
            return k
    return ""


def load(path: str) -> dict:
    try:
        with open(path, "r", encoding="utf-8") as fh:
            return json.load(fh)
    except Exception as exc:  # noqa: BLE001
        print(f"[CHECK] FAIL 无法读取报告 {path}: {exc}")
        return {}


def find_intents(rep: dict, *, kind: str | None = None, tag: str | None = None, ok: bool | None = None) -> list[dict]:
    out = []
    for it in rep.get("intents", []):
        if kind is not None and it.get("kind") != kind:
            continue
        if tag is not None and it.get("tag") != tag:
            continue
        if ok is not None and bool(it.get("ok")) != ok:
            continue
        out.append(it)
    return out


def normalize_summary(s: dict) -> dict:
    """JSON 报告里的数字经 Godot JSON 往返后变成 float；settle.py 要求 int 字段 → 还原。"""
    out = dict(s)
    if "total" in out:
        out["total"] = int(out["total"])
    if "serverTime" in out:
        out["serverTime"] = int(out["serverTime"])
    if isinstance(out.get("recovered"), list):
        out["recovered"] = [{"itemId": r.get("itemId"), "value": int(r.get("value", 0))} for r in out["recovered"]]
    if isinstance(out.get("penalties"), list):
        out["penalties"] = [{"reason": p.get("reason"), "value": int(p.get("value", 0))} for p in out["penalties"]]
    return out


def settle_cli(settle_py: str, db: str, payload: dict) -> dict:
    proc = subprocess.run(
        [sys.executable, settle_py, "--db", db, "--json", json.dumps(payload, ensure_ascii=False)],
        capture_output=True, text=True,
    )
    try:
        return json.loads(proc.stdout.strip().splitlines()[-1])
    except Exception:  # noqa: BLE001
        return {"ok": False, "raw": proc.stdout + proc.stderr}


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--a", required=True)
    ap.add_argument("--b", required=True)
    ap.add_argument("--server-log", required=True)
    ap.add_argument("--db", required=True)
    ap.add_argument("--settle-script", default="")
    ap.add_argument("--seed", type=int, default=7)
    args = ap.parse_args()

    root = Path(__file__).resolve().parents[2]
    settle_py = args.settle_script or str(root / "tools" / "persistence" / "settle.py")
    A = load(args.a)
    B = load(args.b)
    slog = Path(args.server_log).read_text(encoding="utf-8", errors="replace") if Path(args.server_log).is_file() else ""
    if not A or not B:
        check(False, "0. 报告可读", "A/B 报告缺失")
        return 1

    # ---------- ① 会话 / 出生点 ----------
    check(A.get("exitCode") == 0 and B.get("exitCode") == 0, "1a. 两 bot 正常退出 (exitCode=0)",
          f"A={A.get('exitCode')} B={B.get('exitCode')}")
    check(A.get("sessionId") != B.get("sessionId") and A.get("sessionId", "") != "" and B.get("sessionId", "") != "",
          "1b. 两 bot 不同 sessionId", f"A={A.get('sessionId')} B={B.get('sessionId')}")
    ma, mb = int(A.get("identityMark", 0)), int(B.get("identityMark", 0))
    check(ma != mb and 1 <= ma <= 4 and 1 <= mb <= 4, "1c. identityMark 不同且 ∈1..4", f"A={ma} B={mb}")
    check(int(A.get("roomSeed", -1)) == args.seed and int(B.get("roomSeed", -2)) == args.seed,
          "1d. 同 roomSeed == --seed", f"A={A.get('roomSeed')} B={B.get('roomSeed')} seed={args.seed}")
    sa, sb = A.get("spawn", [0, 0]), B.get("spawn", [0, 0])
    dist = ((sa[0] - sb[0]) ** 2 + (sa[1] - sb[1]) ** 2) ** 0.5
    check(dist >= 40.0, "1e. 出生点非重叠", f"A=({sa[0]:.0f},{sa[1]:.0f}) B=({sb[0]:.0f},{sb[1]:.0f}) dist={dist:.1f}")

    # ---------- ② roomStatic ----------
    for name, rep in (("A", A), ("B", B)):
        st = rep.get("static", {})
        check(st.get("keys") == ROOM_STATIC_FIELDS, f"2a.{name} roomStatic 键 == 协议 14 字段",
              f"实际={st.get('keys')}")
        check(not (set(st.get("keys", [])) & FORBIDDEN_STATIC_KEYS), f"2b.{name} roomStatic 无 items/enemies/lights/players/noises")
        check(6 <= int(st.get("roomCount", 0)) <= 10, f"2c.{name} 房间数 6..10", f"={st.get('roomCount')}")
        check(int(st.get("colliderCount", 0)) > 0 and int(st.get("wallCount", 0)) > 0,
              f"2d.{name} colliders/walls 非空", f"colliders={st.get('colliderCount')} walls={st.get('wallCount')}")
        ex = st.get("extraction", {})
        check(all(k in ex for k in ("x", "y", "w", "h")) and float(ex.get("w", 0)) > 0,
              f"2e.{name} extraction 含 x/y/w/h", f"={ex}")
        check(int(st.get("protocolVersion", 0)) == 2 and int(st.get("tickRate2", 0)) == 30
              and int(st.get("silhouetteRegistryVersion", 0)) == 1 and float(st.get("cellSize", 0)) == 64.0
              and float(st.get("units", 0)) == 32.0 and bool(st.get("hasBlocksSight")) and bool(st.get("hasOrigin")),
              f"2f.{name} roomStatic 常量字段 (v2/tickRate30/registry1/cell64/units32/blocksSight/origin)")
        check(rep.get("msgOrder", [])[:3] == ["welcome", "roomStatic", "state"],
              f"2g.{name} 消息顺序 welcome→roomStatic→state", f"={rep.get('msgOrder', [])[:4]}")

    # ---------- ③ band 三档与 stub 七字段 ----------
    all_items: dict[str, dict] = {}
    for name, rep in (("A", A), ("B", B)):
        inv = rep.get("invariants", {})
        check(int(inv.get("band0Count", -1)) == 0, f"3a.{name} 所有 state 无 band<=0 实体", f"count={inv.get('band0Count')}")
        check(int(inv.get("stub7Violations", -1)) == 0, f"3b.{name} 每个 band1 视图键恰为 7 字段 stub", f"violations={inv.get('stub7Violations')}")
        for iid, obs in rep.get("items", {}).items():
            all_items.setdefault(iid, obs)
            if obs.get("sawBand1"):
                check(obs.get("band1Keys") == STUB_FIELDS, f"3c.{name} {iid} band1 键 == STUB 7 字段", f"={obs.get('band1Keys')}")
                check(not obs.get("band1HasSurface"), f"3d.{name} {iid} band1 无 surface/cue/carrying/healthBand/flashlightOn/alertBand")
            if obs.get("sawBand2"):
                check(bool(obs.get("band2HasSurface")), f"3e.{name} {iid} band2 才有 surface", f"surface={obs.get('surface')}")
            check(int(obs.get("firstBand", 0)) in (1, 2), f"3f.{name} {iid} 首次观测 band ∈ {{1,2}}", f"firstBand={obs.get('firstBand')}")
    saw1_before_2 = [iid for iid, o in all_items.items() if o.get("sawBand1") and o.get("sawBand2")]
    check(len(saw1_before_2) >= 1, "3g. 至少 1 件物品在 band2 之前先观测到 band1（0→1→2）", f"items={sorted(saw1_before_2)}")

    # ---------- ⑦ 灯 kind / ⑧ noise 字段 ----------
    for name, rep in (("A", A), ("B", B)):
        inv = rep.get("invariants", {})
        lk = set(inv.get("lightKinds", []))
        check(len(lk) > 0 and lk <= LIGHT_KINDS, f"7.{name} 所有 light kind ⊆ {{flashlight,fluorescent,emergency}}", f"={sorted(lk)}")
        nk = set(inv.get("noiseKinds", []))
        check(nk <= NOISE_KINDS,
              f"8a.{name} 所有 noise kind ∈ NOISE_KINDS（9 类，含 voice）", f"={sorted(nk)}")
        check(int(inv.get("noiseFieldViolations", -1)) == 0, f"8b.{name} 所有 noises 键恰为 FIELD_NOISE 7 字段",
              f"violations={inv.get('noiseFieldViolations')}")

    # ---------- ④ recover ----------
    a_rec_ok = find_intents(A, kind="recover", ok=True)
    b_rec_ok = find_intents(B, kind="recover", ok=True)
    a_items = [it["extra"].get("itemId", "") for it in a_rec_ok]
    b_items = [it["extra"].get("itemId", "") for it in b_rec_ok]
    mission_id = str(A.get("settled", {}).get("missionId", ""))
    target = mission_id.split(":")[1] if ":" in mission_id else ""
    a_target_n = sum(1 for i in a_items if kind_of(i) == target)
    check(len(a_items) >= 2 and a_target_n >= 1, "4a. bot A recover ok >=2 且含 target 类别",
          f"items={a_items} target={target}")
    check(len(b_items) >= 1, "4b. bot B recover ok >=1", f"items={b_items}")
    for name, rep, recs in (("A", A, a_rec_ok), ("B", B, b_rec_ok)):
        cc = {c.get("itemId") for c in rep.get("carryChecks", [])}
        for it in recs:
            iid = it["extra"].get("itemId", "")
            check(iid in cc, f"4c.{name} recover ok 后 payload 携带反映含 {iid}", f"carryChecks={sorted(cc)}")

    # ---------- ⑤/⑩ 负面原因码 ----------
    negs = {}
    for name, rep in (("A", A), ("B", B)):
        for it in rep.get("intents", []):
            negs.setdefault(it.get("tag", ""), []).append((name, it))
    cw = negs.get("neg_extract_closed", [])
    check(len(cw) >= 1 and all(not it["ok"] and it["reason"] in ("invalidState", "outOfRange") for _, it in cw),
          "5a. 窗口未开时 extract 被拒（invalidState/outOfRange）", f"={[(n, it['ok'], it['reason']) for n, it in cw]}")
    al = negs.get("neg_extract_alone", [])
    check(len(al) == 1 and (not al[0][1]["ok"]) and al[0][1]["reason"] == "invalidState",
          "5b. 窗口开但仅 1 人在撤离区 → extract 拒 invalidState（登载协议）", f"={[(n, it['ok'], it['reason']) for n, it in al]}")
    forged = negs.get("neg_gesture_forged", [])
    check(len(forged) == 1 and not forged[0][1]["ok"] and forged[0][1]["reason"] == "invalidState",
          "10a. gesture 伪造字段（silhouetteId）被拒 invalidState", f"={[(it['ok'], it['reason']) for _, it in forged]}")
    gok = negs.get("gesture_ok", [])
    check(len(gok) == 1 and gok[0][1]["ok"], "10b. 合法手势 gesture_ok 受理", f"={[(it['ok'], it['reason']) for _, it in gok]}")
    spk = negs.get("speak", [])
    check(len(spk) == 1 and spk[0][1]["ok"], "10c. speak 意图受理", f"={[(it['ok'], it['reason']) for _, it in spk]}")
    dro = negs.get("drop_own", [])
    check(len(dro) == 1 and dro[0][1]["ok"], "10d. drop 自己的携带物受理", f"={[(it['ok'], it['reason']) for _, it in dro]}")
    rrd = negs.get("recover_after_drop", [])
    check(len(rrd) == 1 and rrd[0][1]["ok"], "10e. drop 后重新 recover 受理", f"={[(it['ok'], it['reason']) for _, it in rrd]}")
    oob = []
    for name, rep in (("A", A), ("B", B)):
        for it in find_intents(rep, tag="neg_oob"):
            oob.append((name, it["ok"], it["reason"]))
    check(len(oob) >= 1 and all((not ok) and reason == "outOfRange" for _, ok, reason in oob),
          "10f. 距离 > INTERACT_RADIUS 的 recover 拒 outOfRange（越距负例）", f"={oob}")
    # 服务端日志侧交叉验证（原因码由真实分支返回）
    for reason in ("invalidState", "outOfRange"):
        check(f"reason={reason}" in slog, f"10g. 服务端日志出现 reason={reason} 的真实拒绝行")

    # ---------- ⑥ 撤离 / 结算 / 账本 ----------
    a_ext_ok = find_intents(A, kind="extract", ok=True, tag="extract")
    check(len(a_ext_ok) >= 1 and re.match(r"^x_s_\d+_\d+_1$", a_ext_ok[0].get("extractionId", "")) is not None,
          "6a. A 的 extract ok 且 extractionId 形如 x_<sid>_<tick>_1",
          f"={[it.get('extractionId') for it in a_ext_ok]}")
    xid_a = a_ext_ok[0].get("extractionId", "") if a_ext_ok else ""
    for name, rep in (("A", A), ("B", B)):
        ev = rep.get("extractedEvents", [])
        bys = sorted(e.get("by", "") for e in ev)
        ticks = {int(e.get("tick", -1)) for e in ev}
        check(len(ev) == 2 and bys == sorted([A.get("sessionId"), B.get("sessionId")]) and len(ticks) == 1,
              f"6b.{name} 同 tick 收到 2 条 extracted（全员）", f"bys={bys} ticks={sorted(ticks)}")
    check(len(A.get("extractedEvents", [])) == 2 and len(B.get("extractedEvents", [])) == 2
          and {e.get("tick") for e in A.get("extractedEvents", [])} == {e.get("tick") for e in B.get("extractedEvents", [])},
          "6c. 两 bot 看到同一 tick 的全员 extracted")
    sa_set, sb_set = A.get("settled", {}), B.get("settled", {})
    check(bool(sa_set) and bool(sb_set), "6d. 两 bot 都收到 settled")
    check(sa_set.get("sessionId") == A.get("sessionId") and sb_set.get("sessionId") == B.get("sessionId"),
          "6e. settled.sessionId 与各自会话一致")
    a_ev_xids = sorted(str(e.get("extractionId", "")) for e in A.get("extractedEvents", []))
    b_ev_xids = sorted(str(e.get("extractionId", "")) for e in B.get("extractedEvents", []))
    check(a_ev_xids == b_ev_xids and len(a_ev_xids) == 2 and str(sa_set.get("extractionId", "")) in a_ev_xids
          and str(sb_set.get("extractionId", "")) in a_ev_xids,
          "6f. 两 bot 的 extracted 事件 extractionId 一致（各 2 条）且 settled.extractionId 命中",
          f"A={a_ev_xids} B={b_ev_xids} settledA={sa_set.get('extractionId')} settledB={sb_set.get('extractionId')}")
    check(mission_id == f"m_recover2:{target}" and target != "", "6g. missionId == m_recover2:<targetCategory>", f"={mission_id}")
    mc = "missionComplete=true" in slog
    for name, rep, s in (("A", A, sa_set), ("B", B, sb_set)):
        rec = s.get("recovered", [])
        vals_ok = all(ECONOMIC.get(kind_of(r.get("itemId", "")), None) == int(r.get("value", -1)) for r in rec)
        check(vals_ok, f"6h.{name} recovered.value 与 BAL economic 表一致", f"={[(r.get('itemId'), r.get('value')) for r in rec]}")
        exp_total = sum(int(r.get("value", 0)) for r in rec) + (MISSION_BONUS if mc else 0)
        check(int(s.get("total", -1)) == exp_total, f"6i.{name} settled.total == Σrecovered + (任务奖励 20 if complete)",
              f"total={s.get('total')} expected={exp_total} complete={mc}")
        check(isinstance(s.get("unlocks"), list), f"6j.{name} unlocks 为 string[]", f"={s.get('unlocks')}")
    check(int(sa_set.get("total", 0)) > 0 and len(sa_set.get("recovered", [])) >= 2, "6k. A settled total>0 且 recovered>=2",
          f"total={sa_set.get('total')} recovered={sa_set.get('recovered')}")
    check(len(sb_set.get("recovered", [])) >= 1, "6l. B settled recovered>=1", f"={sb_set.get('recovered')}")
    check(UNLOCK_ID in (sa_set.get("unlocks") or []), "6m. A unlocked: unlocks 含 battery_pack", f"={sa_set.get('unlocks')}")
    check((sb_set.get("unlocks") or []) == [], "6n. B 仅带出 1 件 → unlocks 为空", f"={sb_set.get('unlocks')}")
    check(sa_set.get("penalties") == [] and sb_set.get("penalties") == [], "6o. 成功撤离 penalties=[]")
    replay = A.get("extractReplay", {})
    check(int(replay.get("intentId", -1)) > 0 and bool(replay.get("ack", {}).get("ok")) and
          str(replay.get("ack", {}).get("extractionId", "")) == str(sa_set.get("extractionId", "")),
          "6p. 重放同一 extract 意图 id → 命中幂等缓存，ack 带同一 extractionId",
          f"replayId={replay.get('intentId')} ack={replay.get('ack')}")
    check("INTENT_REPLAY" in slog, "6q. 服务端日志出现 INTENT_REPLAY（幂等缓存命中，未二次结算）")
    check("SETTLE_ERROR" not in slog and "PERSIST_ERROR" not in slog, "6r. 服务端日志无 SETTLE_ERROR/PERSIST_ERROR")
    settle_lines = [ln for ln in slog.splitlines() if "[SERVER] SETTLE session=" in ln]
    check(len(settle_lines) == 2 and all("duplicate=false" in ln for ln in settle_lines),
          "6s. 服务端恰 2 条 SETTLE（A/B 各 1，duplicate=false）", f"lines={len(settle_lines)}")
    check("[SERVER] DONE" in slog and "PHASE_SETTLED" in slog, "6t. 服务端 PHASE_SETTLED 且 DONE 优雅退出")

    # 账本（settle.py op_count）
    cnt = settle_cli(settle_py, args.db, {"op": "count"})
    keys = cnt.get("keys", [])
    db_ok = bool(cnt.get("ok")) and int(cnt.get("rows", -1)) == 2 and len(keys) == 2
    detail = f"rows={cnt.get('rows')} keys={keys}"
    if db_ok:
        by_sid = {k.get("sessionId"): k for k in keys}
        arow = by_sid.get(A.get("sessionId"), {})
        brow = by_sid.get(B.get("sessionId"), {})
        db_ok = (int(arow.get("total", -1)) == int(sa_set.get("total", -2))
                 and int(brow.get("total", -1)) == int(sb_set.get("total", -2)))
        detail += f" | A.total={arow.get('total')} vs {sa_set.get('total')}; B.total={brow.get('total')} vs {sb_set.get('total')}"
    check(db_ok, "6u. sqlite 账本 2 行（A/B 各 1，total 与 settled 一致）", detail)
    # 直接重放 A 的 settled 摘要 → 幂等键命中，rows 不变
    dup = settle_cli(settle_py, args.db, {"op": "settle", "summary": normalize_summary(sa_set)}) if sa_set else {"ok": False}
    cnt2 = settle_cli(settle_py, args.db, {"op": "count"})
    check(bool(dup.get("ok")) and dup.get("duplicate") is True and int(cnt2.get("rows", -1)) == 2,
          "6v. 同 (sessionId, extractionId) 摘要重复 settle → duplicate=true 且账本仍 2 行",
          f"duplicate={dup.get('duplicate')} rows_after={cnt2.get('rows')}")

    n_fail = sum(1 for ok, _ in RESULTS if not ok)
    print(f"[CHECK] SUMMARY pass={len(RESULTS) - n_fail} fail={n_fail}")
    return 0 if n_fail == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
