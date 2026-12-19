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


def op_settle(conn: sqlite3.Connection, summary: dict) -> dict:
    error = _validate_summary(summary)
    if error:
        return _fail(error)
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
        conn.execute("COMMIT")
    except Exception as exc:  # noqa: BLE001 - 事务回滚后把错误结构化返回
        conn.execute("ROLLBACK")
        return _fail(f"sqlite error: {exc}")
    return {
        "ok": True, "duplicate": duplicate, "ledgerId": ledger_id,
        "rows": rows, "summary": stored_summary,
    }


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


def op_unlocks(conn: sqlite3.Connection, nickname: str) -> dict:
    nickname = (nickname or "").strip()
    if not nickname:
        return _fail("nickname required")
    rows = conn.execute(
        "SELECT unlock FROM profile_unlocks WHERE nickname = ? ORDER BY unlock", (nickname,)
    ).fetchall()
    return {"ok": True, "nickname": nickname, "unlocks": [str(r[0]) for r in rows]}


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
                result = op_settle(conn, request.get("summary"))
            elif op == "count":
                result = op_count(conn)
            elif op == "get":
                result = op_get(conn, str(request.get("sessionId", "")), str(request.get("extractionId", "")))
            elif op == "unlock_grant":
                result = op_unlock_grant(conn, str(request.get("nickname", "")), request.get("unlocks", []))
            elif op == "unlocks":
                result = op_unlocks(conn, str(request.get("nickname", "")))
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

    print(json.dumps(result, ensure_ascii=False, sort_keys=True))
    return 0 if result.get("ok") else 1


if __name__ == "__main__":
    sys.exit(main())
