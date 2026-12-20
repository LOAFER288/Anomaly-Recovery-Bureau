#!/usr/bin/env python3
"""Sprint12 经济/商店持久化测试（ADR-022）：直接调用 tools/persistence/settle.py 旁路 ops。

覆盖：
  - unlocks 携带 starter（新兵装）：首次入库、重复读档不重复；返回钱包/高价值次数/已拥有装备；
  - shop_buy：余额不足被拒且不扣钱；锁定（requiresHv）被拒；成功扣货币并入库；重复购买 alreadyOwned；非法参数被拒；
  - settle 携带 profile：同一事务按昵称入账（currency += total、extractions+1、高价值计数、lifetime 累加）并发放里程碑装备；
    同一 (sessionId, extractionId) 重复结算不重复入账/发装备；幂等键跨昵称隔离；
  - 昵称隔离；不带 profile 的旧口径 settle 兼容（不入账）。
用法：python tests/integration/shop_econ_check.py [--settle-script path] [--db tmp.sqlite3]
退出码：0 全 PASS / 1 有 FAIL。
"""
from __future__ import annotations

import argparse
import json
import sqlite3
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
STARTER = ["armor_padded", "melee_pipe", "ranged_nailgun", "throwable_bottle", "medkit_small"]
MILESTONES = [
    {"count": 1, "gear": "throwable_canister"},
    {"count": 2, "gear": "medkit_large"},
    {"count": 3, "gear": "armor_heavy"},
    {"count": 4, "gear": "ranged_shotgun"},
]


def run(script: str, db: str, payload: dict) -> tuple[int, dict]:
    proc = subprocess.run(
        [sys.executable, script, "--db", db, "--json", json.dumps(payload, ensure_ascii=False)],
        capture_output=True, text=True, encoding="utf-8", timeout=20,
    )
    try:
        out = json.loads(proc.stdout.strip().splitlines()[-1])
    except Exception:  # noqa: BLE001
        out = {"ok": False, "error": f"non-json: {proc.stdout!r} {proc.stderr!r}"}
    return proc.returncode, out


def summary(ext: str, total: int, recovered: list[tuple[str, int]], mission: str = "m_recover2:echo_canister") -> dict:
    return {
        "extractionId": ext, "sessionId": "s_01", "missionId": mission,
        "recovered": [{"itemId": i, "value": v} for i, v in recovered],
        "penalties": [], "total": total, "durabilityChanges": [], "serverTime": 1, "unlocks": [],
    }


def credit(nick: str, rec_value: int, high: bool, milestones: list[dict] | None = None) -> dict:
    return {
        "nickname": nick, "recoveredValue": rec_value, "highValue": high,
        "milestones": MILESTONES if milestones is None else milestones,
    }


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--settle-script", default=str(ROOT / "tools" / "persistence" / "settle.py"))
    ap.add_argument("--db", default="")
    args = ap.parse_args()
    tmpdir = None
    db = args.db
    if not db:
        tmpdir = tempfile.TemporaryDirectory(prefix="arb_shop_econ_")
        db = str(Path(tmpdir.name) / "ledger.sqlite3")

    passed = 0
    failed = 0

    def check(ok: bool, label: str, detail: str = "") -> None:
        nonlocal passed, failed
        if ok:
            passed += 1
            print(f"[SHOPCHK] PASS {label}")
        else:
            failed += 1
            print(f"[SHOPCHK] FAIL {label}{(' — ' + detail) if detail else ''}")

    rc, res = run(args.settle_script, db, {"op": "init"})
    check(rc == 0 and res.get("ok") is True, "init 建表成功")
    con = sqlite3.connect(db)
    tables = {r[0] for r in con.execute("SELECT name FROM sqlite_master WHERE type='table'")}
    con.close()
    check({"profile_economy", "profile_gear", "profile_unlocks", "settlement_ledger"} <= tables,
          "新表 profile_economy / profile_gear 已建（旧表保留）", str(sorted(tables)))

    # ---- 1) 新兵装自动入库 ----
    rc, res = run(args.settle_script, db, {"op": "unlocks", "nickname": "试玩员", "starter": STARTER})
    check(rc == 0 and res.get("ok") is True and sorted(res.get("gear", [])) == sorted(STARTER),
          "首次读档：starter 新兵装 5 件自动入库", str(res.get("gear")))
    check(res.get("currency") == 0 and res.get("highValueExtractions") == 0 and res.get("extractions") == 0,
          "新档案钱包 0 / 高价值撤离 0 / 撤离 0")
    rc, res = run(args.settle_script, db, {"op": "unlocks", "nickname": "试玩员", "starter": STARTER})
    check(rc == 0 and len(res.get("gear", [])) == 5, "重复读档 starter 不重复入库（仍 5 件）")

    # ---- 2) 余额不足 / 锁定 / 非法输入 ----
    rc, res = run(args.settle_script, db, {"op": "shop_buy", "nickname": "试玩员", "gearId": "melee_axe", "price": 90})
    check(rc != 0 and res.get("ok") is False and res.get("error") == "insufficient",
          "余额 0 购买 90 消防斧被拒 insufficient")
    rc, res = run(args.settle_script, db, {"op": "unlocks", "nickname": "试玩员"})
    check(res.get("currency") == 0 and "melee_axe" not in res.get("gear", []), "购买失败不扣钱不入库")
    rc, res = run(args.settle_script, db, {"op": "shop_buy", "nickname": "试玩员", "gearId": "x_locked",
                                           "price": 0, "requiresHv": 5})
    check(rc != 0 and res.get("error") == "needHighValue", "高价值门槛不足（hv 0 < 5）被拒 needHighValue")
    rc, res = run(args.settle_script, db, {"op": "shop_buy", "nickname": "试玩员", "gearId": "melee_axe", "price": -1})
    check(rc != 0 and res.get("ok") is False, "负价格被拒")
    rc, res = run(args.settle_script, db, {"op": "shop_buy", "nickname": "", "gearId": "melee_axe", "price": 1})
    check(rc != 0 and res.get("ok") is False, "空昵称购买被拒")

    # ---- 3) 成功结算入账 + 里程碑 ----
    s1 = summary("x_s01_1", 35, [("item_echo_canister_1", 10), ("item_hush_doll_2", 5)])
    rc, res = run(args.settle_script, db, {"op": "settle", "summary": s1, "profile": credit("试玩员", 15, True)})
    cr = res.get("credit", {})
    check(rc == 0 and res.get("ok") is True and res.get("duplicate") is False
          and cr.get("currency") == 35 and cr.get("highValueExtractions") == 1
          and cr.get("newGear") == ["throwable_canister"],
          "成功撤离 total=35 入账、高价值 +1、里程碑 1 发雷管罐", str(cr))

    # 重复结算（同 extractionId）不重复入账/发装备
    rc, res = run(args.settle_script, db, {"op": "settle", "summary": s1, "profile": credit("试玩员", 15, True)})
    cr2 = res.get("credit", {})
    check(rc == 0 and res.get("duplicate") is True and cr2.get("duplicateCredit") is True
          and cr2.get("currency") == 35 and cr2.get("newGear") == [] and cr2.get("highValueExtractions") == 1,
          "同 extractionId 重复结算：不重复加钱/不重复发装备", str(cr2))
    con = sqlite3.connect(db)
    econ = con.execute("SELECT currency, extractions, high_value_extractions, lifetime_value "
                       "FROM profile_economy WHERE nickname=?", ("试玩员",)).fetchone()
    gear_rows = [r[0] for r in con.execute("SELECT gear_id FROM profile_gear WHERE nickname=? ORDER BY gear_id",
                                           ("试玩员",)).fetchall()]
    con.close()
    check(econ == (35, 1, 1, 15), "DB economy = (35, 1, 1, 15)", str(econ))
    check(len(gear_rows) == 6 and "throwable_canister" in gear_rows, "DB gear = starter 5 + 雷管罐", str(gear_rows))

    # 第二次结算（非高价值）：只加钱不加 hv
    s2 = summary("x_s01_2", 40, [("item_echo_canister_3", 10)])
    rc, res = run(args.settle_script, db, {"op": "settle", "summary": s2, "profile": credit("试玩员", 10, False)})
    cr = res.get("credit", {})
    check(cr.get("currency") == 75 and cr.get("highValueExtractions") == 1 and cr.get("newGear") == [],
          "第二次结算 total=40（非高价值）→ 钱包 75、hv 仍 1", str(cr))

    # ---- 4) 购买成功 / 重复购买 ----
    rc, res = run(args.settle_script, db, {"op": "shop_buy", "nickname": "试玩员", "gearId": "melee_axe", "price": 90})
    check(rc != 0 and res.get("error") == "insufficient", "钱包 75 买 90 仍 insufficient")
    s3 = summary("x_s01_3", 20, [("item_mirror_moss_4", 4)])
    run(args.settle_script, db, {"op": "settle", "summary": s3, "profile": credit("试玩员", 4, False)})
    rc, res = run(args.settle_script, db, {"op": "shop_buy", "nickname": "试玩员", "gearId": "melee_axe", "price": 90})
    check(rc == 0 and res.get("ok") is True and res.get("currency") == 5 and "melee_axe" in res.get("gear", []),
          "钱包 95 购买消防斧 90 成功 → 余额 5、装备入库", str(res.get("currency")))
    check(res.get("extractions") == 3 and res.get("highValueExtractions") == 1, "购买不改撤离次数/高价值计数")
    rc, res = run(args.settle_script, db, {"op": "shop_buy", "nickname": "试玩员", "gearId": "melee_axe", "price": 90})
    check(rc != 0 and res.get("error") == "alreadyOwned", "重复购买同装备被拒 alreadyOwned")
    rc, res = run(args.settle_script, db, {"op": "unlocks", "nickname": "试玩员"})
    check(res.get("currency") == 5 and len(res.get("gear", [])) == 7, "失败购买不扣钱（余额仍 5，7 件装备）")

    # ---- 5) 里程碑 2（急救包）与已拥有跳过 ----
    s4 = summary("x_s01_4", 30, [("item_echo_canister_5", 10), ("item_negative_mass_stone_6", 6)])
    rc, res = run(args.settle_script, db, {"op": "settle", "summary": s4, "profile": credit("试玩员", 16, True)})
    cr = res.get("credit", {})
    check(cr.get("currency") == 35 and cr.get("highValueExtractions") == 2 and cr.get("newGear") == ["medkit_large"],
          "第 2 次高价值撤离 → 里程碑发急救包（钱包 35，hv=2）", str(cr))
    rc, res = run(args.settle_script, db, {"op": "shop_buy", "nickname": "试玩员", "gearId": "medkit_large", "price": 30})
    check(rc != 0 and res.get("error") == "alreadyOwned", "里程碑已发的急救包不能再买（alreadyOwned）")
    s5 = summary("x_s01_5", 10, [("item_hush_doll_7", 5)])
    rc, res = run(args.settle_script, db, {"op": "settle", "summary": s5,
                                           "profile": credit("试玩员", 15, True, [{"count": 2, "gear": "medkit_large"}])})
    cr = res.get("credit", {})
    check(cr.get("currency") == 45 and cr.get("highValueExtractions") == 3 and cr.get("newGear") == [],
          "里程碑装备已拥有时不重复发（newGear=[]），hv=3、钱包 45", str(cr))

    # ---- 6) 昵称隔离、旧口径兼容、非法 profile ----
    rc, res = run(args.settle_script, db, {"op": "unlocks", "nickname": "路人乙", "starter": STARTER})
    check(res.get("currency") == 0 and sorted(res.get("gear", [])) == sorted(STARTER),
          "昵称隔离：另一个昵称只有新兵装、钱包 0")
    s_old = summary("x_s01_6", 100, [("item_echo_canister_8", 100)])
    rc, res = run(args.settle_script, db, {"op": "settle", "summary": s_old})
    check(rc == 0 and res.get("ok") is True and "credit" not in res, "不带 profile 的旧口径 settle 仍成功且不入账")
    rc, res = run(args.settle_script, db, {"op": "unlocks", "nickname": "试玩员"})
    check(res.get("currency") == 45, "旧口径结算不影响钱包（仍 45）")
    rc, res = run(args.settle_script, db, {"op": "settle", "summary": summary("x_s01_7", 1, []),
                                           "profile": {"nickname": "", "recoveredValue": 0, "highValue": False}})
    check(rc != 0 and res.get("ok") is False, "profile.nickname 为空被拒")
    rc, res = run(args.settle_script, db, {"op": "settle", "summary": summary("x_s01_8", 1, []),
                                           "profile": {"nickname": "试玩员", "recoveredValue": -3, "highValue": False}})
    check(rc != 0 and res.get("ok") is False, "profile.recoveredValue 为负被拒")
    con = sqlite3.connect(db)
    ledger_rows = int(con.execute("SELECT COUNT(*) FROM settlement_ledger").fetchone()[0])
    con.close()
    check(ledger_rows == 6, "账本行数 = 6（5 条入账结算单 + 1 条旧口径；重复/非法未增行）", str(ledger_rows))

    print(f"[SHOPCHK] SUMMARY pass={passed} fail={failed}")
    print(f"[SHOPCHK] RESULT {'PASS' if failed == 0 else 'FAIL'}")
    if tmpdir is not None:
        tmpdir.cleanup()
    return 0 if failed == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
