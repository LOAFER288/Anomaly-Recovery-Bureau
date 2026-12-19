#!/usr/bin/env python3
"""S7-2 旁路进程级硬超时守卫（ADR-015）。

背景：服务端用 WorkerThreadPool + `OS.execute("python", …)` 调 settle.py；Godot 4.8 的 OS.execute 无超时/取消，
看门狗（ADR-011）只能在主线程「不再等它」——挂起的 python 进程与占用 `_sidecar_mutex` 的工作线程仍在。
本守卫由服务端包在真实 sidecar 外侧（`python sidecar_guard.py --timeout-s T -- <settle.py> --db … --json-file …`）：
  - 正常/失败：原样把子进程输出（stdout 后 stderr，等价 OS.execute read_stderr=true 的合并输出）写到 stdout，
    并以子进程退出码退出 → 上层解析语义与直调完全一致；
  - 子进程超过 T 秒：kill 子进程，向 stdout 打一行 JSON `{"ok": false, "error": "guard_timeout after Ts (sidecar killed)", "code": -9, "killed": true}` 并以 0 退出
    → 服务端工作线程随即返回、释放互斥锁，任务按普通失败结果走降级结算（SETTLE_ERROR），不再遗留孤儿线程。

用法：python tools/persistence/sidecar_guard.py --timeout-s 3 -- tools/persistence/settle.py --db X --json-file Y
      python tools/persistence/sidecar_guard.py --timeout-s 3 -- tests/integration/sidecar_hang_proxy.py --db X --json-file Y
处理系统：Windows / Linux 均只用标准库（subprocess.Popen.kill = TerminateProcess / SIGKILL）。
未验证：孙进程（sidecar 自己再 fork 的进程）不会被连带终止（当前 settle.py / 夹具都不 fork）。
"""
from __future__ import annotations

import argparse
import json
import subprocess
import sys


def main() -> int:
    ap = argparse.ArgumentParser(add_help=True)
    ap.add_argument("--timeout-s", type=float, required=True)
    ap.add_argument("child", nargs=argparse.REMAINDER)
    args = ap.parse_args()
    child = list(args.child)
    if child and child[0] == "--":
        child = child[1:]
    if not child:
        sys.stdout.write(json.dumps({"ok": False, "error": "guard_no_child", "code": -2}) + "\n")
        return 0
    timeout_s: float = float(args.timeout_s)
    cmd: list[str] = [sys.executable, *child]
    try:
        proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    except OSError as exc:
        sys.stdout.write(json.dumps({"ok": False, "error": "guard_spawn_failed: %s" % exc, "code": -2}) + "\n")
        return 0
    try:
        out, err = proc.communicate(timeout=timeout_s if timeout_s > 0 else None)
    except subprocess.TimeoutExpired:
        try:
            proc.kill()
        except OSError:
            pass
        try:
            proc.communicate(timeout=2)
        except Exception:
            pass
        msg: str = "guard_timeout after %gs (sidecar killed)" % timeout_s
        sys.stdout.write(json.dumps({"ok": False, "error": msg, "code": -9, "killed": True}) + "\n")
        sys.stdout.flush()
        return 0
    # 正常/业务失败：保持与直调一致（stdout 在前、stderr 在后，同 OS.execute read_stderr=true 的合并输出）。
    buf = sys.stdout.buffer
    if out:
        buf.write(out)
    if err:
        buf.write(err)
    buf.flush()
    rc: int = int(proc.returncode if proc.returncode is not None else -1)
    return rc


if __name__ == "__main__":
    sys.exit(main())
