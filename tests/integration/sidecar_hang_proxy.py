#!/usr/bin/env python3
"""S5-1 看门狗测试夹具：sidecar 挂起代理（仅测试用，不参与生产）。

服务端 `--settle-script=<本文件>` 时：
  - 请求 op == --hang-op（默认 settle）：sleep --hang-s 秒（模拟 python/sqlite 挂起），
    之后返回 {"ok": false, "error": "late_after_hang"}（迟到响应；看门狗应已降级收尾，此结果被丢弃）；
  - 其余 op（hello 的 unlocks 等）：透传真实 tools/persistence/settle.py，输出与退出码原样返回。

用法：python sidecar_hang_proxy.py --hang-s 4 [--hang-op settle] [--real tools/persistence/settle.py] --db X --json-file Y
"""
from __future__ import annotations

import argparse
import json
import os
import subprocess
import sys
import time
from pathlib import Path


def main() -> int:
    # 服务端调 sidecar 时只传 --db/--json-file，故挂起参数经环境变量 ARB_HANG_S / ARB_HANG_OP 注入。
    ap = argparse.ArgumentParser()
    ap.add_argument("--hang-s", type=float, default=float(os.environ.get("ARB_HANG_S", "4")))
    ap.add_argument("--hang-op", default=os.environ.get("ARB_HANG_OP", "settle"))
    ap.add_argument("--real", default="")
    ap.add_argument("--db", default="")
    ap.add_argument("--json-file", default="")
    args, _unknown = ap.parse_known_args()

    req: dict = {}
    try:
        with open(args.json_file, "r", encoding="utf-8") as fh:
            parsed = json.load(fh)
        if isinstance(parsed, dict):
            req = parsed
    except Exception:  # noqa: BLE001
        pass

    if str(req.get("op", "")) == args.hang_op:
        time.sleep(max(0.0, args.hang_s))
        print(json.dumps({"ok": False, "error": "late_after_hang"}))
        return 0

    real = args.real or str(Path(__file__).resolve().parents[2] / "tools" / "persistence" / "settle.py")
    proc = subprocess.run(
        [sys.executable, real, "--db", args.db, "--json-file", args.json_file],
        capture_output=True, text=True,
    )
    sys.stdout.write(proc.stdout)
    sys.stderr.write(proc.stderr)
    return proc.returncode


if __name__ == "__main__":
    sys.exit(main())
