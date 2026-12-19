#!/usr/bin/env python3
"""T6-S2-RACE 断线宽限/重连断言器（读 game_bot.gd --mode=reconnect 的报告 + 服务端日志）。

断言：
  R1 第一段：取 1 件 → 宽限内（--rejoin-grace=2，0.8s 后）带 token 重连：
     rejoined=true、同 sessionId、同 identityMark、消息顺序 welcome→roomStatic→state、
     重连后第一个 state 的 players[self].carrying 仍含该物品（实体/携带物保留）。
  R2 第二段：再断线等待 3.0s（> 2s 宽限）→ 带同 token 重连：
     rejoined=false、新 sessionId（≠ 旧）、携带为空（宽限过期 → 携带物掉落原地）。
  服务端日志：REJOIN_GRACE_OPEN / REJOIN_OK / REJOIN_EXPIRED 各出现，且无 AUDIT malformed。
用法：python tests/integration/graybox_reconnect_check.py --report rep.json --server-log server.log
"""
from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

RESULTS: list[tuple[bool, str]] = []


def check(ok: bool, name: str, detail: str = "") -> None:
    RESULTS.append((bool(ok), name))
    print(f"[CHECK] {'PASS' if ok else 'FAIL'} {name}{(' — ' + detail) if detail else ''}")


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--report", required=True)
    ap.add_argument("--server-log", required=True)
    args = ap.parse_args()
    try:
        rep = json.loads(Path(args.report).read_text(encoding="utf-8"))
    except Exception as exc:  # noqa: BLE001
        print(f"[CHECK] FAIL 无法读取报告: {exc}")
        return 1
    slog = Path(args.server_log).read_text(encoding="utf-8", errors="replace") if Path(args.server_log).is_file() else ""

    rc = rep.get("reconnect", {})
    b1 = rc.get("before1", {})
    r1 = rc.get("rejoin1", {})
    b2 = rc.get("before2", {})
    r2 = rc.get("rejoin2", {})
    w1 = r1.get("welcome", {})
    w2 = r2.get("welcome", {})

    check(rep.get("exitCode") == 0 and rc.get("rcPhase") == "rejoined2",
          "R0. bot 完整走完重连演练并正常退出", f"exit={rep.get('exitCode')} rcPhase={rc.get('rcPhase')}")
    item = (b1.get("carrying") or [""])[0]
    check(len(b1.get("carrying", [])) == 1 and item != "", "R1a. 断线前已 recover 1 件并携带", f"before1.carrying={b1.get('carrying')}")

    check(w1.get("rejoined") is True, "R1b. 宽限内带 token 重连 → welcome.rejoined=true", f"={w1.get('rejoined')}")
    check(w1.get("sessionId") == b1.get("sessionId"),
          "R1c. 重连恢复同 sessionId", f"before={b1.get('sessionId')} after={w1.get('sessionId')}")
    check(w1.get("identityMark") == b1.get("identityMark"),
          "R1d. 重连保持 identityMark", f"before={b1.get('identityMark')} after={w1.get('identityMark')}")
    mo1 = r1.get("msgOrder", [])
    check(mo1[:3] == ["welcome", "roomStatic", "state"],
          "R1e. 重连消息顺序 welcome→roomStatic→state（先 roomStatic 再 state）", f"={mo1[:4]}")
    check(item in (r1.get("firstStateCarrying") or []),
          "R1f. 重连后第一个 state 的 payload 仍携带该物品",
          f"item={item} firstStateCarrying={r1.get('firstStateCarrying')}")
    check(bool(r1.get("firstStateHasSelf")), "R1g. 重连后第一个 state 的 players[self] 存在（实体恢复）")

    check(w2.get("rejoined") is False, "R2a. 宽限过期后带同 token 重连 → rejoined=false（按新玩家处理）", f"={w2.get('rejoined')}")
    check(w2.get("sessionId") != b1.get("sessionId"),
          "R2b. 新 sessionId（单调不复用，证明是新会话）", f"old={b1.get('sessionId')} new={w2.get('sessionId')}")
    check(len(r2.get("firstStateCarrying") or []) == 0, "R2c. 新会话携带为空（旧携带物已掉落原地）",
          f"={r2.get('firstStateCarrying')}")
    mo2 = r2.get("msgOrder", [])
    check(mo2[:2] == ["welcome", "roomStatic"], "R2d. 新会话消息顺序 welcome→roomStatic", f"={mo2[:3]}")
    check(len(b2.get("carrying", [])) == 1, "R2e. 第二次断线前仍携带该物品", f"before2.carrying={b2.get('carrying')}")

    check("REJOIN_GRACE_OPEN" in slog, "R3a. 服务端日志出现 REJOIN_GRACE_OPEN（断线进入宽限，广播 notice）")
    check("REJOIN_OK" in slog, "R3b. 服务端日志出现 REJOIN_OK（宽限内恢复同会话）")
    check("REJOIN_EXPIRED" in slog, "R3c. 服务端日志出现 REJOIN_EXPIRED（宽限过期，携带物落地）")
    check("AUDIT malformed" not in slog and "SCRIPT ERROR" not in slog, "R3d. 服务端日志无 malformed/SCRIPT ERROR")

    n_fail = sum(1 for ok, _ in RESULTS if not ok)
    print(f"[CHECK] SUMMARY pass={len(RESULTS) - n_fail} fail={n_fail}")
    return 0 if n_fail == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
