#!/usr/bin/env python3
"""S7-1 测试夹具：慢解锁代理（仅测试用，不参与生产）。

服务端 `--settle-script=<本文件>` 且请求为 `{"op":"unlocks","nickname":<N>}`、N 在 ARB_JOIN_DELAY_NICK（逗号分隔）内时，
先 sleep ARB_JOIN_DELAY_MS 毫秒（默认 1000）再透传真实 tools/persistence/settle.py；其余请求（含其它昵称的 unlocks、
settle、unlock_grant）立即透传。用于验证入房读档异步化：读档慢的玩家在等待期间服务器 tick 照常推进、其他玩家照常入房。

用法：ARB_JOIN_DELAY_MS=1000 ARB_JOIN_DELAY_NICK="vet,vet2" python sidecar_slow_proxy.py --db X --json-file Y
"""
from __future__ import annotations

import json
import os
import subprocess
import sys
import time
from pathlib import Path


def main() -> int:
    argv = sys.argv[1:]
    db = ""
    jf = ""
    it = iter(argv)
    for a in it:
        if a == "--db":
            db = next(it, "")
        elif a == "--json-file":
            jf = next(it, "")
    real = os.environ.get("ARB_REAL_SETTLE", str(Path(__file__).resolve().parents[2] / "tools" / "persistence" / "settle.py"))
    delay_ms = float(os.environ.get("ARB_JOIN_DELAY_MS", "1000"))
    nick_list = [x for x in os.environ.get("ARB_JOIN_DELAY_NICK", "vet").split(",") if x]
    try:
        with open(jf, "r", encoding="utf-8") as fh:
            req = json.load(fh)
    except Exception:
        req = {}
    if req.get("op") == "unlocks" and str(req.get("nickname", "")) in nick_list and delay_ms > 0:
        time.sleep(delay_ms / 1000.0)
    p = subprocess.run([sys.executable, real, "--db", db, "--json-file", jf], capture_output=True)
    sys.stdout.buffer.write(p.stdout)
    sys.stdout.buffer.flush()
    sys.stderr.buffer.write(p.stderr)
    sys.stderr.buffer.flush()
    return int(p.returncode)


if __name__ == "__main__":
    sys.exit(main())
