#!/usr/bin/env python3
"""《异常回收局》本地一键开局启动器（S9-2，ADR-017）。

做三件事，让不熟悉命令行的人也能直接玩：
  1. 找一个空闲 UDP 端口，后台启动权威服务端（headless，日志写 build/play/server_<时间>.log）；
  2. 等服务端打印 [SERVER] READY 后，打开 N 个窗口客户端（默认 1 个，落在主菜单，地址已预填本局端口）；
     也可以追加 --bots M 加 M 个无窗口自动玩家（角色 A/B 交替）凑队友/凑数；
  3. 等所有客户端退出后收尾服务端，并打印本局摘要（JOIN 人数、DONE 行、日志位置）。
`--loop` 时每局结束（客户端日志出现 SETTLED）后询问「再来一局」，换新随机种子重开服务端与客户端。

用法：
  python tools/launcher/play_launcher.py                  # 1 人开局（主菜单）
  python tools/launcher/play_launcher.py --players 2      # 同一台电脑开 2 个窗口（各自独立昵称/设置）
  python tools/launcher/play_launcher.py --bots 1         # 1 个窗口 + 1 个自动玩家队友
  python tools/launcher/play_launcher.py --exe build/windows/AnomalyRecoveryBureau.exe  # 用导出 exe 当客户端
  python tools/launcher/play_launcher.py --bots 2 --players 0 --window-open 3 --window-close 12 --wall-timeout 120
                                                          # 无窗口自动冒烟（CI/回归用）
环境变量：GODOT_BIN 可覆盖 Godot 可执行文件路径。
解释器：需要 Python 3.8+；Windows 请经 play.bat / Git Bash 经 play.sh 启动（它们会实测候选并跳过
PATH 里可能排在前面的旧 Python 2.x 与微软商店占位符）。环境变量 ARB_PYTHON 可指定 python.exe 全路径。
退出码：0 正常收尾；1 启动失败；2 超时强停。
"""
from __future__ import annotations

import argparse
import glob
import os
import random
import re
import shutil
import socket
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
WINGET_GLOB = (
    "~/AppData/Local/Microsoft/WinGet/Packages/"
    "GodotEngine.GodotEngine_Microsoft.Winget.Source_*/Godot_v4.8-stable_win64_console.exe"
)


def log(msg: str) -> None:
    print(f"[LAUNCH] {msg}", flush=True)


def find_godot(explicit: str) -> str:
    cands = []
    if explicit:
        cands.append(explicit)
    env = os.environ.get("GODOT_BIN", "")
    if env:
        cands.append(env)
    w = shutil.which("godot")
    if w:
        cands.append(w)
    cands.extend(glob.glob(os.path.expanduser(WINGET_GLOB)))
    for c in cands:
        if c and Path(c).is_file():
            return c
    raise SystemExit(
        "[LAUNCH] 未找到 Godot 4.8 可执行文件：请用 --godot=<路径> 或设置 GODOT_BIN 环境变量。"
    )


def window_godot_for(console_bin: str, explicit: str) -> str:
    """窗口客户端优先用同目录的非 console exe（Windows 上避免多弹一个黑框）。"""
    if explicit:
        return explicit
    p = Path(console_bin)
    if p.name.endswith("_console.exe"):
        sibling = p.with_name(p.name.replace("_console.exe", ".exe"))
        if sibling.is_file():
            return str(sibling)
    return console_bin


def child_env() -> dict[str, str]:
    """给子进程（服务端/机器人/客户端）的环境：PATH 前置当前解释器目录 + 强制 UTF-8 IO。

    服务端用 OS.execute("python", settle.py …) 跑结算/读档旁路：若 PATH 里排在前面的 `python` 是旧
    Python 2.x（如本机 AutoDockTools 的 2.7.11）或商店占位符，旁路会直接 SyntaxError/失败——用启动器
    自己的解释器目录兜住。settle.py 输出 ensure_ascii=False 的 JSON，Windows 管道默认按局部编码
    （中文机 cp936）写、Godot 按 UTF-8 读 → 统一强制 UTF-8。
    """
    env = os.environ.copy()
    exe_dir = str(Path(sys.executable).resolve().parent)
    env["PATH"] = exe_dir + os.pathsep + env.get("PATH", "")
    env["PYTHONIOENCODING"] = "utf-8"
    env["PYTHONUTF8"] = "1"
    return env


def pick_port(preferred: int) -> int:
    ports = [preferred] if preferred else list(range(8920, 9000))
    for p in ports:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        try:
            s.bind(("0.0.0.0", p))
            s.close()
            return p
        except OSError:
            s.close()
    raise SystemExit("[LAUNCH] 未找到空闲 UDP 端口（8920–8999），请用 --port= 指定。")


def read_log(path: Path) -> str:
    try:
        return path.read_text(encoding="utf-8", errors="replace")
    except OSError:
        return ""


def wait_ready(proc: subprocess.Popen, log_path: Path, timeout: float = 25.0) -> bool:
    t0 = time.time()
    while time.time() - t0 < timeout:
        if "SERVER] READY" in read_log(log_path):
            return True
        if proc.poll() is not None:
            return False
        time.sleep(0.1)
    return False


def terminate(proc: subprocess.Popen, name: str) -> bool:
    """强制收尾一个子进程；返回是否真的强制了。"""
    if proc.poll() is not None:
        return False
    log(f"STOP {name} pid={proc.pid} forced=1")
    try:
        proc.terminate()
        try:
            proc.wait(timeout=3.0)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait(timeout=3.0)
    except OSError:
        pass
    return True


def new_seed(explicit: int, rnd: random.Random) -> int:
    return explicit if explicit > 0 else rnd.randint(1, 99999)


def run_round(args, round_no: int, rnd: random.Random) -> tuple[int, bool]:
    """跑一局；返回 (launcher_exit_code, completed_round)。"""
    run_dir: Path = Path(args.run_dir)
    run_dir.mkdir(parents=True, exist_ok=True)
    ts = time.strftime("%Y%m%d_%H%M%S")
    godot = find_godot(args.godot)
    win_godot = window_godot_for(godot, args.window_godot)
    port = pick_port(args.port)
    seed = new_seed(args.seed, rnd)
    db = run_dir / "settle.sqlite3"
    server_log = run_dir / f"server_{ts}.log"

    log(
        f"START round={round_no} players={args.players} bots={args.bots} port={port} seed={seed} "
        f"enemy_count={args.enemy_count} godot={godot} run_dir={run_dir}"
    )

    server_cmd = [
        godot, "--headless", "--path", str(ROOT),
        "-s", "res://game/server/raid_room_server.gd", "--",
        f"--port={port}", f"--seed={seed}", f"--enemy-count={args.enemy_count}",
        f"--db={db}", "--tick-limit=0",
    ]
    if args.window_open >= 0:
        server_cmd.append(f"--window-open={args.window_open:g}")
    if args.window_close >= 0:
        server_cmd.append(f"--window-close={args.window_close:g}")

    cenv = child_env()
    srv_fh = open(server_log, "w", encoding="utf-8", errors="replace")
    try:
        server = subprocess.Popen(server_cmd, cwd=str(ROOT), stdout=srv_fh, stderr=subprocess.STDOUT, env=cenv)
    except OSError as exc:
        log(f"FATAL 无法启动服务端: {exc}")
        return 1, False
    log(f"SERVER pid={server.pid} log={server_log}")

    if not wait_ready(server, server_log, 25.0):
        log("FATAL 服务端未就绪（未见 [SERVER] READY）")
        print(read_log(server_log)[-1200:])
        terminate(server, "server")
        return 1, False
    log(f"READY port={port} seed={seed}")

    procs: list[tuple[str, int, subprocess.Popen, Path]] = []
    settings_for: list[Path] = []
    try:
        for i in range(1, max(0, args.players) + 1):
            nick = f"玩家{i}" if args.players > 1 else "回收员"
            clog = run_dir / f"client_{i}_{ts}.log"
            settings = run_dir / ("settings.cfg" if args.players == 1 else f"settings_p{i}.cfg")
            settings_for.append(settings)
            extra = [f"--default-host=127.0.0.1", f"--default-port={port}",
                     f"--default-nick={nick}", f"--settings-path={settings}"]
            if args.exe:
                if args.no_menu:
                    cmd = [args.exe, "--", f"--host=127.0.0.1", f"--port={port}", f"--nickname={nick}"] + args.pass_arg
                else:
                    cmd = [args.exe, "--"] + extra + args.pass_arg
            elif args.no_menu:
                cmd = [win_godot, "--path", str(ROOT), "res://game/client/game_client.tscn", "--",
                       f"--host=127.0.0.1", f"--port={port}", f"--nickname={nick}"] + args.pass_arg
            else:
                cmd = [win_godot, "--path", str(ROOT), "--"] + extra + args.pass_arg
            cfh = open(clog, "w", encoding="utf-8", errors="replace")
            p = subprocess.Popen(cmd, cwd=str(ROOT), stdout=cfh, stderr=subprocess.STDOUT, env=cenv)
            cfh.close()
            procs.append(("client", i, p, clog))
            log(f"CLIENT i={i} pid={p.pid} nick={nick} log={clog}")

        for i in range(1, max(0, args.bots) + 1):
            blog = run_dir / f"bot_{i}_{ts}.log"
            role = "A" if i % 2 == 1 else "B"
            cmd = [godot, "--headless", "--path", str(ROOT), "-s", "res://game/client/game_bot.gd", "--",
                   f"--port={port}", f"--nickname=机器人{i}", f"--role={role}"]
            bfh = open(blog, "w", encoding="utf-8", errors="replace")
            p = subprocess.Popen(cmd, cwd=str(ROOT), stdout=bfh, stderr=subprocess.STDOUT, env=cenv)
            bfh.close()
            procs.append(("bot", i, p, blog))
            log(f"BOT i={i} pid={p.pid} role={role} nick=机器人{i} log={blog}")

        if not procs:
            log("FATAL 没有可等待的客户端（--players 与 --bots 均为 0）")
            terminate(server, "server")
            return 1, False

        t0 = time.time()
        timed_out = False
        while any(p.poll() is None for _, _, p, _ in procs):
            if args.wall_timeout > 0 and time.time() - t0 > args.wall_timeout:
                timed_out = True
                log(f"TIMEOUT wall={args.wall_timeout:g}s 仍有进程未退出，强制收尾")
                break
            time.sleep(0.1)

        for kind, i, p, clog in procs:
            if timed_out and p.poll() is None:
                terminate(p, f"{kind}{i}")
        # 服务端：若本局已到结算（日志见 PHASE_SETTLED/SETTLE），等它自然走完 settled hold 打印 DONE 退出（≤14s）；
        # 若是中途退出/超时（未结算），立即强制收尾。
        if server.poll() is None:
            mid = read_log(server_log)
            if "[SERVER] PHASE_SETTLED" in mid or "[SERVER] SETTLE " in mid:
                try:
                    server.wait(timeout=14.0)
                except subprocess.TimeoutExpired:
                    pass
            if server.poll() is None:
                terminate(server, "server")
        code = 2 if timed_out else 0
        for kind, i, p, _ in procs:
            rc = p.poll()
            log(f"CLIENT_EXIT {kind}={kind}{i} code={'running' if rc is None else rc}")
            if not timed_out and rc not in (0, None):
                code = 1

        slog = read_log(server_log)
        joined = len(re.findall(r"\[SERVER\] JOIN ", slog))
        done_lines = re.findall(r"\[SERVER\] DONE .*", slog)
        if done_lines:
            log("SERVER_DONE " + done_lines[-1].replace("[SERVER] DONE ", "").strip())
        else:
            log("SERVER_DONE none（本局未走到结算收尾）")
        log(f"BYE joined={joined} port={port} seed={seed} exit={code} log_dir={run_dir}")

        completed = bool(done_lines) and ("outcome=extracted" in done_lines[-1] or "outcome=failed" in done_lines[-1])
        if procs and procs[0][0] == "client":
            first_log = read_log(procs[0][3])
            if "CLIENT] SETTLED " not in first_log:
                completed = False
        return code, completed
    finally:
        for _, _, p, _ in procs:
            if p.poll() is None:
                terminate(p, "client")
        terminate(server, "server")
        srv_fh.close()


def main() -> int:
    ap = argparse.ArgumentParser(description="《异常回收局》本地一键开局启动器")
    ap.add_argument("--players", type=int, default=1, help="窗口客户端数量（0–4，默认 1）")
    ap.add_argument("--bots", type=int, default=0, help="额外无窗口自动玩家数量（默认 0）")
    ap.add_argument("--port", type=int, default=0, help="指定 UDP 端口（默认自动找 8920 起空闲端口）")
    ap.add_argument("--seed", type=int, default=0, help="地图/事件种子（默认每局随机；>0 固定）")
    ap.add_argument("--enemy-count", type=int, default=1, help="听伥数量（默认 1；0=关）")
    ap.add_argument("--window-open", type=float, default=-1.0, help="测试覆盖：行动后开窗秒数")
    ap.add_argument("--window-close", type=float, default=-1.0, help="测试覆盖：行动后关窗秒数")
    ap.add_argument("--godot", default="", help="Godot 可执行文件路径（默认 GODOT_BIN/PATH/winget 包）")
    ap.add_argument("--window-godot", default="", help="窗口客户端用的 Godot exe（默认同目录非 console 版）")
    ap.add_argument("--exe", default="", help="用导出的客户端 exe 代替 Godot 控制台（如 build/windows/AnomalyRecoveryBureau.exe）")
    ap.add_argument("--no-menu", action="store_true", help="跳过主菜单直接进入对局（自动化/调试）")
    ap.add_argument("--pass-arg", action="append", default=[], help="透传给窗口客户端的额外参数（可重复，如 --pass-arg=--auto-walk=1）")
    ap.add_argument("--run-dir", default=str(ROOT / "build" / "play"), help="日志/设置/sqlite 输出目录（默认 build/play）")
    ap.add_argument("--wall-timeout", type=float, default=0.0, help="整局墙钟上限秒（0=不限；超时强制收尾并退出 2）")
    ap.add_argument("--loop", action="store_true", help="每局结算后询问是否再来一局（新随机种子）")
    if sys.version_info < (3, 8):
        log(f"FATAL 需要 Python 3.8+（当前 {sys.version.split()[0]}：{sys.executable}）；Windows 请双击 play.bat（会自动挑可用的 Python 3）。")
        return 1
    args = ap.parse_args()
    if args.players < 0 or args.players > 4:
        log("FATAL --players 取 0–4")
        return 1
    rnd = random.Random()
    round_no = 1
    log(f"PY interpreter={sys.executable} version={sys.version.split()[0]}")
    while True:
        code, completed = run_round(args, round_no, rnd)
        if code != 0 or not args.loop:
            return code
        if not completed:
            log("本局未到结算即退出，不询问再来一局。")
            return 0
        try:
            input("[LAUNCH] 本局已结算。按 Enter 再来一局（新随机地图），Ctrl+C 结束：")
        except (EOFError, KeyboardInterrupt):
            return 0
        round_no += 1


if __name__ == "__main__":
    sys.exit(main())
