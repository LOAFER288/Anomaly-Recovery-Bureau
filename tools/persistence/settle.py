#!/usr/bin/env python3
"""结算持久化旁路（Python 3.13 标准库 sqlite3，无第三方依赖）。

协议：`python tools/persistence/settle.py --db <sqlite 路径> --json '<json>'`
（或 `--json-file <path>`；也可从 stdin 读取，方便 CI/手工调试）。
单次调用 → stdout 输出一行 JSON；exit 0 成功，exit 1 失败。

支持的 op：
  {"op": "init"}                                  建表（WAL）
  {"op": "settle", "summary": SettlementSummary}   幂等写入（唯一约束 session_id + extraction_id）
  {"op": "count"}                                  返回 ledger 流水行数与幂等键列表
  {"op": "get", "sessionId": "...", "extractionId": "..."}  按幂等键取回 summary
  {"op": "unlocks", "nickname": "...", "starter"?: ["armor_padded", ...]}
      读跨局解锁 + 钱包 + 已拥有装备（S12；starter 为新兵装列表，首次读档自动入库）
  {"op": "shop_buy", "nickname": "...", "gearId": "...", "price": 90, "requiresHv"?: 0}
      补给商店购买（S12）：校验余额/高价值次数/未拥有 → 扣货币并入档（BEGIN IMMEDIATE 原子）

幂等语义：同一 (sessionId, extractionId) 重复 settle 只保留一条 ledger 行，
返回首次写入的 summary；不会重复发奖。事务使用 BEGIN IMMEDIATE。
"""

from __future__ import annotations

import argparse
import json
import sqlite3
import sys
import time
from pathlib import Path

FORBIDDEN_KEYS = {"anomalyType", "alertValue", "healthExact", "类型", "血量精确值"}
REQUIRED_SUMMARY_KEYS = (
    "extractionId", "sessionId", "missionId", "recovered",
    "penalties", "total", "durabilityChanges", "serverTime",
)

SCHEMA_SQL = """
CREATE TABLE IF NOT EXISTS settlement_ledger (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    session_id TEXT NOT NULL,
    extraction_id TEXT NOT NULL,
    mission_id TEXT NOT NULL,
    total INTEGER NOT NULL,
    summary_json TEXT NOT NULL,
    created_at TEXT NOT NULL DEFAULT (datetime('now')),
    UNIQUE (session_id, extraction_id)
);
CREATE INDEX IF NOT EXISTS idx_settlement_ledger_session ON settlement_ledger(session_id);
CREATE TABLE IF NOT EXISTS profile_unlocks (
    nickname TEXT NOT NULL,
    unlock TEXT NOT NULL,
    granted_at TEXT NOT NULL DEFAULT (datetime('now')),
    PRIMARY KEY (nickname, unlock)
);
CREATE TABLE IF NOT EXISTS profile_economy (
    nickname TEXT PRIMARY KEY,
    currency INTEGER NOT NULL DEFAULT 0,
    extractions INTEGER NOT NULL DEFAULT 0,
    high_value_extractions INTEGER NOT NULL DEFAULT 0,
    lifetime_value INTEGER NOT NULL DEFAULT 0
);
CREATE TABLE IF NOT EXISTS profile_gear (
    nickname TEXT NOT NULL,
    gear_id TEXT NOT NULL,
    acquired_at TEXT NOT NULL DEFAULT (datetime('now')),
    PRIMARY KEY (nickname, gear_id)
);
"""


def _fail(message: str) -> dict:
    return {"ok": False, "error": message}


def _connect(db_path: str) -> sqlite3.Connection:
    Path(db_path).parent.mkdir(parents=True, exist_ok=True)
    conn = sqlite3.connect(db_path, timeout=15.0, isolation_level=None)
    conn.execute("PRAGMA busy_timeout=15000")
    conn.execute("PRAGMA journal_mode=WAL")
    conn.execute("PRAGMA synchronous=NORMAL")
    return conn


def _ensure_schema(conn: sqlite3.Connection) -> None:
    conn.executescript(SCHEMA_SQL)


def _contains_forbidden(value) -> bool:
    if isinstance(value, dict):
        for key, item in value.items():
            if key in FORBIDDEN_KEYS:
                return True
            if _contains_forbidden(item):
                return True
    elif isinstance(value, list):
        return any(_contains_forbidden(item) for item in value)
    return False


def _is_transient_sqlite_error(message: str) -> bool:
    low = (message or "").lower()
    return any(tok in low for tok in ("locked", "busy", "readonly"))


def _validate_summary(summary) -> str | None:
    if not isinstance(summary, dict):
        return "summary must be an object"
    for key in REQUIRED_SUMMARY_KEYS:
        if key not in summary:
            return f"summary missing field: {key}"
    if not isinstance(summary["extractionId"], str) or not summary["extractionId"]:
        return "extractionId must be a non-empty string"
    if not isinstance(summary["sessionId"], str) or not summary["sessionId"]:
        return "sessionId must be a non-empty string"
    if not isinstance(summary["total"], int):
        return "total must be an integer"
    if "unlocks" in summary:
        unlocks = summary["unlocks"]
        if not isinstance(unlocks, list) or any(not isinstance(x, str) for x in unlocks):
            return "unlocks must be a list of strings"
    if _contains_forbidden(summary):
        return "summary contains forbidden field"
    return None


def _read_economy(conn: sqlite3.Connection, nickname: str, create: bool = False) -> dict:
    if create:
        conn.execute("INSERT OR IGNORE INTO profile_economy (nickname) VALUES (?)", (nickname,))
    row = conn.execute(
        "SELECT currency, extractions, high_value_extractions, lifetime_value FROM profile_economy WHERE nickname = ?",
        (nickname,),
    ).fetchone()
    if row is None:
        return {"currency": 0, "extractions": 0, "highValueExtractions": 0, "lifetimeValue": 0}
    return {
        "currency": int(row[0]), "extractions": int(row[1]),
        "highValueExtractions": int(row[2]), "lifetimeValue": int(row[3]),
    }


def _gear_list(conn: sqlite3.Connection, nickname: str) -> list[str]:
    rows = conn.execute(
        "SELECT gear_id FROM profile_gear WHERE nickname = ? ORDER BY gear_id", (nickname,)
    ).fetchall()
    return [str(r[0]) for r in rows]


def _validate_profile_credit(profile) -> str | None:
    if not isinstance(profile, dict):
        return "profile must be an object"
    nickname = str(profile.get("nickname", "")).strip()
    if not nickname or len(nickname) > 24:
        return "profile.nickname must be 1..24 chars"
    if not isinstance(profile.get("recoveredValue", 0), int) or int(profile.get("recoveredValue", 0)) < 0:
        return "profile.recoveredValue must be a non-negative integer"
    milestones = profile.get("milestones", [])
    if not isinstance(milestones, list):
        return "profile.milestones must be a list"
    for m in milestones:
        if not isinstance(m, dict) or not isinstance(m.get("gear"), str) or not m.get("gear"):
            return "profile.milestones item invalid"
        if not isinstance(m.get("count"), int) or int(m.get("count")) <= 0:
            return "profile.milestones count invalid"
    return None


def op_settle(conn: sqlite3.Connection, summary: dict, profile: dict | None = None) -> dict:
    error = _validate_summary(summary)
    if error:
        return _fail(error)
    if profile is not None:
        perr = _validate_profile_credit(profile)
        if perr:
            return _fail(perr)
    session_id = summary["sessionId"]
    extraction_id = summary["extractionId"]
    summary_json = json.dumps(summary, ensure_ascii=False, sort_keys=True)
    conn.execute("BEGIN IMMEDIATE")
    try:
        row = conn.execute(
            "SELECT id, summary_json FROM settlement_ledger WHERE session_id = ? AND extraction_id = ?",
            (session_id, extraction_id),
        ).fetchone()
        if row is not None:
            duplicate = True
            ledger_id = int(row[0])
            stored_summary = json.loads(row[1])
        else:
            cursor = conn.execute(
                "INSERT INTO settlement_ledger (session_id, extraction_id, mission_id, total, summary_json) "
                "VALUES (?, ?, ?, ?, ?)",
                (session_id, extraction_id, str(summary["missionId"]), int(summary["total"]), summary_json),
            )
            duplicate = False
            ledger_id = int(cursor.lastrowid)
            stored_summary = summary
        rows = int(conn.execute("SELECT COUNT(*) FROM settlement_ledger").fetchone()[0])
        credit = None
        if profile is not None:
            nickname = str(profile.get("nickname", "")).strip()
            econ = _read_economy(conn, nickname, create=True)
            new_gear: list[str] = []
            if not duplicate:
                high_value = bool(profile.get("highValue", False))
                recovered_value = max(0, int(profile.get("recoveredValue", 0)))
                currency = econ["currency"] + int(summary["total"])
                extractions = econ["extractions"] + 1
                hv_count = econ["highValueExtractions"] + (1 if high_value else 0)
                lifetime = econ["lifetimeValue"] + recovered_value
                conn.execute(
                    "UPDATE profile_economy SET currency = ?, extractions = ?, high_value_extractions = ?, lifetime_value = ? "
                    "WHERE nickname = ?",
                    (currency, extractions, hv_count, lifetime, nickname),
                )
                milestones = sorted(profile.get("milestones", []), key=lambda x: int(x.get("count", 0)))
                for m in milestones:
                    if hv_count >= int(m.get("count", 0)):
                        cur = conn.execute(
                            "INSERT OR IGNORE INTO profile_gear (nickname, gear_id) VALUES (?, ?)",
                            (nickname, str(m["gear"])),
                        )
                        if cur.rowcount > 0:
                            new_gear.append(str(m["gear"]))
                econ = {"currency": currency, "extractions": extractions,
                        "highValueExtractions": hv_count, "lifetimeValue": lifetime}
            credit = {
                "nickname": nickname, "currency": econ["currency"],
                "highValueExtractions": econ["highValueExtractions"],
                "newGear": new_gear, "duplicateCredit": duplicate,
            }
        conn.execute("COMMIT")
    except Exception as exc:  # noqa: BLE001 - 事务回滚后把错误结构化返回
        conn.execute("ROLLBACK")
        return _fail(f"sqlite error: {exc}")
    result = {
        "ok": True, "duplicate": duplicate, "ledgerId": ledger_id,
        "rows": rows, "summary": stored_summary,
    }
    if credit is not None:
        result["credit"] = credit
    return result


def op_count(conn: sqlite3.Connection) -> dict:
    rows = conn.execute(
        "SELECT session_id, extraction_id, total, id FROM settlement_ledger ORDER BY id"
    ).fetchall()
    return {
        "ok": True,
        "rows": len(rows),
        "keys": [
            {"sessionId": r[0], "extractionId": r[1], "total": int(r[2]), "ledgerId": int(r[3])}
            for r in rows
        ],
    }


def op_get(conn: sqlite3.Connection, session_id: str, extraction_id: str) -> dict:
    row = conn.execute(
        "SELECT summary_json FROM settlement_ledger WHERE session_id = ? AND extraction_id = ?",
        (session_id, extraction_id),
    ).fetchone()
    if row is None:
        return _fail("not found")
    return {"ok": True, "summary": json.loads(row[0])}


def op_unlock_grant(conn: sqlite3.Connection, nickname: str, unlocks: list) -> dict:
    """S3-2：按昵称持久化解锁（跨局生效）。幂等：重复授予不改变已有行。"""
    nickname = (nickname or "").strip()
    if not nickname or len(nickname) > 24:
        return _fail("nickname must be 1..24 chars")
    if not isinstance(unlocks, list) or any(not isinstance(x, str) or not x for x in unlocks):
        return _fail("unlocks must be a list of non-empty strings")
    conn.execute("BEGIN IMMEDIATE")
    try:
        before = int(conn.execute("SELECT COUNT(*) FROM profile_unlocks WHERE nickname = ?", (nickname,)).fetchone()[0])
        for u in unlocks:
            conn.execute(
                "INSERT OR IGNORE INTO profile_unlocks (nickname, unlock) VALUES (?, ?)",
                (nickname, u),
            )
        rows = conn.execute(
            "SELECT unlock FROM profile_unlocks WHERE nickname = ? ORDER BY unlock", (nickname,)
        ).fetchall()
        conn.execute("COMMIT")
    except Exception as exc:  # noqa: BLE001
        conn.execute("ROLLBACK")
        return _fail(f"sqlite error: {exc}")
    all_unlocks = [str(r[0]) for r in rows]
    return {"ok": True, "nickname": nickname, "unlocks": all_unlocks, "granted": len(all_unlocks) - before}


def op_unlocks(conn: sqlite3.Connection, nickname: str, starter=None) -> dict:
    nickname = (nickname or "").strip()
    if not nickname:
        return _fail("nickname required")
    if len(nickname) > 24:
        return _fail("nickname must be 1..24 chars")
    starter_list = starter if starter is not None else []
    if not isinstance(starter_list, list) or any(not isinstance(x, str) or not x for x in starter_list):
        return _fail("starter must be a list of non-empty strings")
    conn.execute("BEGIN IMMEDIATE")
    try:
        econ = _read_economy(conn, nickname, create=True)
        for gid in starter_list:
            # 新兵装：首次读档入库；已拥有不重复
            conn.execute(
                "INSERT OR IGNORE INTO profile_gear (nickname, gear_id) VALUES (?, ?)",
                (nickname, gid),
            )
        rows = conn.execute(
            "SELECT unlock FROM profile_unlocks WHERE nickname = ? ORDER BY unlock", (nickname,)
        ).fetchall()
        gear = _gear_list(conn, nickname)
        conn.execute("COMMIT")
    except Exception as exc:  # noqa: BLE001
        conn.execute("ROLLBACK")
        return _fail(f"sqlite error: {exc}")
    out = {"ok": True, "nickname": nickname, "unlocks": [str(r[0]) for r in rows], "gear": gear}
    out.update(econ)
    return out


def op_shop_buy(conn: sqlite3.Connection, nickname: str, gear_id: str, price, requires_hv=0) -> dict:
    """S12（ADR-022）：补给商店购买——价格/门槛/装备 id 由服务端（GDScript 目录）提供，旁路校验余额并原子入档。"""
    nickname = (nickname or "").strip()
    gear_id = (gear_id or "").strip()
    if not nickname or len(nickname) > 24:
        return _fail("nickname must be 1..24 chars")
    if not gear_id or len(gear_id) > 48:
        return _fail("gearId invalid")
    try:
        price_i = int(price)
        req_i = int(requires_hv or 0)
    except (TypeError, ValueError):
        return _fail("price/requiresHv must be integers")
    if price_i < 0 or req_i < 0:
        return _fail("price/requiresHv must be >= 0")
    conn.execute("BEGIN IMMEDIATE")
    try:
        econ = _read_economy(conn, nickname, create=True)
        owned = conn.execute(
            "SELECT 1 FROM profile_gear WHERE nickname = ? AND gear_id = ?", (nickname, gear_id)
        ).fetchone()
        if owned is not None:
            conn.execute("ROLLBACK")
            return {"ok": False, "error": "alreadyOwned"}
        if econ["highValueExtractions"] < req_i:
            conn.execute("ROLLBACK")
            return {"ok": False, "error": "needHighValue"}
        if econ["currency"] < price_i:
            conn.execute("ROLLBACK")
            return {"ok": False, "error": "insufficient"}
        new_currency = econ["currency"] - price_i
        conn.execute("UPDATE profile_economy SET currency = ? WHERE nickname = ?", (new_currency, nickname))
        conn.execute("INSERT INTO profile_gear (nickname, gear_id) VALUES (?, ?)", (nickname, gear_id))
        econ2 = _read_economy(conn, nickname)
        gear = _gear_list(conn, nickname)
        conn.execute("COMMIT")
    except Exception as exc:  # noqa: BLE001
        conn.execute("ROLLBACK")
        return _fail(f"sqlite error: {exc}")
    out = {"ok": True, "nickname": nickname, "gearId": gear_id, "price": price_i, "gear": gear}
    out.update(econ2)
    return out


def main() -> int:
    parser = argparse.ArgumentParser(description="异常回收局结算持久化旁路")
    parser.add_argument("--db", required=True, help="sqlite 文件路径")
    group = parser.add_mutually_exclusive_group()
    group.add_argument("--json", dest="payload", help="JSON 请求字符串")
    group.add_argument("--json-file", dest="payload_file", help="JSON 请求文件")
    args = parser.parse_args()

    if args.payload is not None:
        raw = args.payload
    elif args.payload_file is not None:
        raw = Path(args.payload_file).read_text(encoding="utf-8")
    else:
        raw = sys.stdin.read()
    try:
        request = json.loads(raw)
    except json.JSONDecodeError as exc:
        print(json.dumps(_fail(f"invalid json: {exc}"), ensure_ascii=False))
        return 1
    if not isinstance(request, dict):
        print(json.dumps(_fail("request must be an object"), ensure_ascii=False))
        return 1

    # S5-6（ADR-014）：多服务端进程共用同一 sqlite（10 人试玩多场并发 / 同刻入局）时的瞬时冲突：
    #   - "database is locked|busy"：建表 / 切 WAL / 写事务互相排队；
    #   - "attempt to write a readonly database"：WAL 模式下最后一个连接关闭时删除 -wal/-shm，与同时新开的连接竞争
    #     （26 个 settle 同刻并发实测 3 轮回放：每轮 1–5 个失败，全部是这条）。
    #   两类都按整体重试处理（重连 + 重跑幂等操作，≤12 次，退避 50ms 递增、单次封顶 350ms，最坏约 3.4s）；
    #   其它错误（参数不合法、JSON 错、未知 op 等）照旧立即返回。
    op = request.get("op", "settle")
    result: dict | None = None
    last_err: str = ""
    for attempt in range(12):
        conn: sqlite3.Connection | None = None
        try:
            conn = _connect(args.db)
            _ensure_schema(conn)
            if op == "init":
                result = {"ok": True}
            elif op == "settle":
                result = op_settle(conn, request.get("summary"), request.get("profile"))
            elif op == "count":
                result = op_count(conn)
            elif op == "get":
                result = op_get(conn, str(request.get("sessionId", "")), str(request.get("extractionId", "")))
            elif op == "unlock_grant":
                result = op_unlock_grant(conn, str(request.get("nickname", "")), request.get("unlocks", []))
            elif op == "unlocks":
                result = op_unlocks(conn, str(request.get("nickname", "")), request.get("starter"))
            elif op == "shop_buy":
                result = op_shop_buy(
                    conn, str(request.get("nickname", "")), str(request.get("gearId", "")),
                    request.get("price", 0), request.get("requiresHv", 0),
                )
            else:
                result = _fail(f"unknown op: {op}")
        except sqlite3.OperationalError as exc:
            last_err = str(exc)
            if not _is_transient_sqlite_error(last_err):
                raise
            result = None
        finally:
            if conn is not None:
                conn.close()
        if result is not None:
            err_l = str(result.get("error", ""))
            if not result.get("ok") and _is_transient_sqlite_error(err_l):
                last_err = err_l
                result = None
            else:
                break
        if attempt < 11:
            time.sleep(min(0.35, 0.05 * (attempt + 1)))
    if result is None:
        result = _fail(f"sqlite busy after retries: {last_err}")

    # S12 修复：stdout 一律 ASCII（\uXXXX 转义）——Windows 子进程管道默认局部编码（cp936）下中文 ensure_ascii=False
    #   会被 Godot OS.execute 按 UTF-8 解析失败（invalid json from sidecar）；JSON 语义与中文昵称解码不变。
    print(json.dumps(result, ensure_ascii=True, sort_keys=True))
    return 0 if result.get("ok") else 1


if __name__ == "__main__":
    sys.exit(main())
