#!/usr/bin/env python3
"""10 人灰盒试玩彩排调度器（自动玩家；仅验证流程 / 并发 / 落账 / 种子设计，**不计入 §8.4 人工验收样本**）。

按 `playtest/seed_book.json` 的 §8.1 排期（15 场 = A 单人 2 人×3 局 + B 双人 4 对×2 局 + C 四人加测 1 局）
分 3 波并发起服（每波 ≤10 名受试者同刻在线、每人每波至多一场）：
  波 1：A1_r1, A2_r1, P1_r1, P2_r1, C_q1        （10 人 / 5 房）
  波 2：A1_r2, A2_r2, P1_r2, P2_r2, P3_r1, P4_r1（10 人 / 6 房）
  波 3：A1_r3, A2_r3, P3_r2, P4_r2              （ 6 人 / 4 房）

- 15 场共用同一个 sqlite（`<out>/settle.sqlite3`），每场用自己的 `--session-start` 段（seed_book `sessionStart`）
  → 检验「多场连续/并发共用一本账」：跨局解锁电池组（100→150）与账本幂等键不碰撞。
- 每场：1 个真实 `raid_room_server.gd`（headless）+ 每名受试者 1 个 headless `game_bot.gd`（角色映射见 `roles`）。
- 时序：standard（默认）**不传**窗口参数 → 服务端默认口径（准备 10s、300s 开窗、540s 关窗、1 只听伥）；
  唯一覆盖 `--enemy-count=0`（彩排确定性：bot 不会躲敌/救援；真人局用默认 1，服务端日志会打 TEST_OVERRIDE）。
  quick：`--window-open=40 --window-close=210`（只用于调试调度器；30/150 的初版曾让 10 房地图的慢 bot 错过关窗）。
- 输出：`<out>/result.json`；断言与报告由 `tests/integration/tenplayer_check.py` 生成。
用法：python tests/integration/tenplayer_rehearsal.py --godot <bin> [--mode standard|quick] [--out <dir>]
"""
from __future__ import annotations

import argparse
import atexit
import json
import os
import socket
import subprocess
import sys
import threading
import time
from datetime import datetime
from pathlib import Path

PROJECT_ROOT = Path(__file__).resolve().parents[2]
ACTIVE: list[subprocess.Popen] = []
ACTIVE_LOCK = threading.Lock()
PRINT_LOCK = threading.Lock()


def log(msg: str) -> None:
    with PRINT_LOCK:
        print(msg, flush=True)


def kill_tree(proc: subprocess.Popen | None) -> None:
    if proc is None or proc.poll() is not None:
        return
    if os.name == "nt":
        subprocess.run(["taskkill", "/PID", str(proc.pid), "/T", "/F"], capture_output=True)
    else:
        try:
            proc.kill()
        except ProcessLookupError:
            pass


def _cleanup_all() -> None:
    with ACTIVE_LOCK:
        procs = list(ACTIVE)
    for p in procs:
        kill_tree(p)


atexit.register(_cleanup_all)


def read_text(path: Path) -> str:
    try:
        return path.read_text(encoding="utf-8", errors="replace")
    except OSError:
        return ""


def port_free(port: int) -> bool:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        try:
            s.bind(("0.0.0.0", port))
            return True
        except OSError:
            return False


class Cfg:
    def __init__(self, args: argparse.Namespace, out_dir: Path):
        self.godot: str = args.godot
        self.project: Path = PROJECT_ROOT
        self.out: Path = out_dir
        self.mode: str = args.mode
        self.db: Path = out_dir / "settle.sqlite3"
        self.max_wall: float = 640.0 if args.mode == "standard" else max(300.0, args.quick_close + 90.0)
        self.srv_extra: list[str] = []
        if args.mode == "quick":
            self.srv_extra = [f"--window-open={args.quick_open}", f"--window-close={args.quick_close}"]
        self.ready_timeout: float = 40.0


def run_session(sess: dict, wave_no: int, wave_dir: Path, port: int, cfg: Cfg) -> dict:
    t_wave = time.time()
    sdir = wave_dir / sess["id"]
    sdir.mkdir(parents=True, exist_ok=True)
    server_log = sdir / "server.log"
    res: dict = {
        "id": sess["id"], "group": sess["group"], "round": sess["round"], "wave": wave_no,
        "chain": sess.get("chain", ""), "seed": sess["seed"], "sessionStart": sess["sessionStart"],
        "targetCategory": sess.get("targetCategory", ""),
        "players": list(sess["players"]), "roles": list(sess["roles"]), "port": port,
        "dir": str(sdir.relative_to(cfg.out)).replace("\\", "/"),
        "serverAttempts": 0, "serverReadyS": None, "wallS": None, "serverRc": None, "timedOut": False,
        "bots": [], "errors": [], "enemyCountOverride": 0, "windowOverride": cfg.srv_extra or None,
    }
    ready = False
    proc: subprocess.Popen | None = None
    # ---- 1) 服务端（最多 3 次启动）----
    for attempt in range(1, 4):
        res["serverAttempts"] = attempt
        cmd = [cfg.godot, "--headless", "--path", str(cfg.project), "-s", "res://game/server/raid_room_server.gd", "--",
               f"--port={port}", f"--seed={sess['seed']}", f"--session-start={sess['sessionStart']}",
               "--enemy-count=0", f"--db={cfg.db.as_posix()}"] + cfg.srv_extra
        with open(server_log, "wb") as lf:
            proc = subprocess.Popen(cmd, stdout=lf, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL, cwd=str(cfg.project))
        with ACTIVE_LOCK:
            ACTIVE.append(proc)
        t_launch = time.time()
        while time.time() - t_launch < cfg.ready_timeout:
            if proc.poll() is not None:
                break
            if "SERVER] READY" in read_text(server_log):
                ready = True
                res["serverReadyS"] = round(time.time() - t_launch, 2)
                break
            time.sleep(0.05)
        if ready:
            break
        kill_tree(proc)
        proc.wait()
        time.sleep(0.4)
    if not ready or proc is None:
        res["errors"].append("server_not_ready")
        res["serverRc"] = -1
        log(f"[REHEARSAL] {sess['id']} SERVER_NOT_READY (attempts={res['serverAttempts']})")
        return res
    t_ready = time.time()

    # ---- 2) 机器人（每名受试者 1 个；错峰 0.25s 入局）----
    bots: list[dict] = []
    for pl, role in zip(sess["players"], sess["roles"]):
        rep = sdir / f"rep_{pl}.json"
        blog = sdir / f"bot_{pl}.log"
        bproc: subprocess.Popen | None = None
        started = False
        for attempt in range(1, 4):
            cmd = [cfg.godot, "--headless", "--path", str(cfg.project), "-s", "res://game/client/game_bot.gd", "--",
                   f"--port={port}", f"--role={role}", f"--nickname={pl}", f"--report={rep.as_posix()}",
                   f"--max-wall={cfg.max_wall}"]
            with open(blog, "wb") as blf:
                bproc = subprocess.Popen(cmd, stdout=blf, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL, cwd=str(cfg.project))
            with ACTIVE_LOCK:
                ACTIVE.append(bproc)
            t_b = time.time()
            while time.time() - t_b < 8.0:
                if bproc.poll() is not None:
                    break
                if "BOT] START" in read_text(blog):
                    started = True
                    break
                time.sleep(0.05)
            if started:
                break
            kill_tree(bproc)
            bproc.wait()
            time.sleep(0.4)
        bots.append({"player": pl, "role": role, "proc": bproc, "started": started, "rep": rep, "log": blog,
                     "rc": None, "attempts": attempt})
        time.sleep(0.25)

    # ---- 3) 等机器人退出（各自 --max-wall 兜底 + 硬上限）----
    hard_deadline = t_wave + cfg.max_wall + 60.0
    for b in bots:
        bproc = b["proc"]
        remain = max(0.5, hard_deadline - time.time())
        try:
            b["rc"] = bproc.wait(timeout=remain)
        except subprocess.TimeoutExpired:
            kill_tree(bproc)
            b["rc"] = bproc.wait()
            res["errors"].append(f"bot_timeout:{b['player']}")

    # ---- 4) 等服务端退出（DONE + 10s 保持）----
    try:
        res["serverRc"] = proc.wait(timeout=45)
    except subprocess.TimeoutExpired:
        res["timedOut"] = True
        kill_tree(proc)
        res["serverRc"] = proc.wait()
        res["errors"].append("server_timeout")
    res["wallS"] = round(time.time() - t_ready, 2)
    res["bots"] = [{"player": b["player"], "role": b["role"], "started": b["started"], "rc": b["rc"],
                    "report": str(b["rep"].relative_to(cfg.out)).replace("\\", "/"),
                    "log": str(b["log"].relative_to(cfg.out)).replace("\\", "/")} for b in bots]
    log(f"[REHEARSAL] {sess['id']} done: players={len(bots)} ready={res['serverReadyS']}s wall={res['wallS']}s "
        f"serverRc={res['serverRc']} botRc={[b['rc'] for b in bots]} errors={res['errors']}")
    return res


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--godot", default=os.environ.get("GODOT_BIN", ""))
    ap.add_argument("--seed-book", default=str(PROJECT_ROOT / "playtest" / "seed_book.json"))
    ap.add_argument("--out", required=True, help="输出目录（日志、sqlite、result.json）")
    ap.add_argument("--mode", choices=["standard", "quick"], default="standard")
    # quick 只用于调试调度器：30s 开窗会把 10 房地图上的慢 bot 逼到关窗（P4_r1 实测 155s 才取到第 2 件）→ 默认放宽到 40s 开、210s 关。
    ap.add_argument("--quick-open", type=float, default=40.0)
    ap.add_argument("--quick-close", type=float, default=210.0)
    ap.add_argument("--port-base", type=int, default=8960)
    ap.add_argument("--waves", default="1,2,3", help="只跑指定波（调试用，如 --waves=1）")
    args = ap.parse_args()
    if not args.godot:
        sys.stderr.write("[REHEARSAL] FATAL 需要 --godot 或 GODOT_BIN\n")
        return 2
    sb_path = Path(args.seed_book)
    if not sb_path.exists():
        sys.stderr.write(f"[REHEARSAL] FATAL 缺少种子册 {sb_path}（先跑 python tools/playtest/make_seed_book.py）\n")
        return 2
    book = json.loads(sb_path.read_text(encoding="utf-8"))
    sessions = {s["id"]: s for s in book["sessions"]}
    waves = book["rehearsalWaves"]
    want_waves = [int(x) for x in args.waves.split(",") if x.strip()]
    out_dir = Path(args.out).resolve()
    out_dir.mkdir(parents=True, exist_ok=True)
    cfg = Cfg(args, out_dir)
    if cfg.db.exists():
        sys.stderr.write(f"[REHEARSAL] FATAL 输出目录已有 {cfg.db.name}（账本会被追加）；请换一个空目录\n")
        return 2
    # 预先建表（等价于真人场次开跑前的一次 op=init）：降低多进程同刻冷启动时的建表/WAL 竞争（settle.py 内亦有锁重试）。
    init = subprocess.run([sys.executable, str(PROJECT_ROOT / "tools" / "persistence" / "settle.py"),
                           "--db", str(cfg.db), "--json", json.dumps({"op": "init"})],
                          capture_output=True, text=True, timeout=30)
    if init.returncode != 0:
        sys.stderr.write(f"[REHEARSAL] FATAL ledger init failed rc={init.returncode}: {init.stdout[-300:]} {init.stderr[-300:]}\n")
        return 2
    started = datetime.now().isoformat(timespec="seconds")
    t0 = time.time()
    log(f"[REHEARSAL] mode={cfg.mode} out={out_dir} godot={cfg.godot}")
    log(f"[REHEARSAL] sessions=15 waves={want_waves} shared_db={cfg.db} enemy_count=0 max_wall={cfg.max_wall} "
        f"window_override={cfg.srv_extra or 'none(default 10s/300s/540s)'}")

    results: list[dict] = []
    wave_meta: list[dict] = []
    used_ports: set[int] = set()
    for w in waves:
        wn = int(w["wave"])
        if wn not in want_waves:
            continue
        ids = list(w["sessionIds"])
        wave_dir = out_dir / f"wave{wn}"
        wave_dir.mkdir(parents=True, exist_ok=True)
        ports: dict[str, int] = {}
        cand = args.port_base + (wn - 1) * 10
        for sid in ids:
            while cand in used_ports or not port_free(cand):
                cand += 1
            ports[sid] = cand
            used_ports.add(cand)
            cand += 1
        log(f"[REHEARSAL] wave {wn} start: sessions={ids} ports={[ports[x] for x in ids]} "
            f"players={sum(len(sessions[x]['players']) for x in ids)}")
        wave_results: dict[str, dict] = {}
        threads: list[threading.Thread] = []
        t_wave = time.time()

        def _worker(sid: str) -> None:
            wave_results[sid] = run_session(sessions[sid], wn, wave_dir, ports[sid], cfg)

        for sid in ids:
            th = threading.Thread(target=_worker, args=(sid,), name=f"w{wn}_{sid}", daemon=True)
            threads.append(th)
        for th in threads:
            th.start()
        for th in threads:
            th.join()
        wall = round(time.time() - t_wave, 2)
        for sid in ids:
            results.append(wave_results[sid])
        wave_meta.append({"wave": wn, "sessionIds": ids, "wallS": wall,
                          "players": sum(len(sessions[x]["players"]) for x in ids), "rooms": len(ids)})
        log(f"[REHEARSAL] wave {wn} end: wall={wall}s")

    # 清理服务端 sidecar 留在 out 顶层的临时请求文件（settle.sqlite3.req_<pid>_<n>.json）
    removed_req = 0
    for rq in out_dir.glob(cfg.db.name + ".req_*.json"):
        try:
            rq.unlink()
            removed_req += 1
        except OSError:
            pass
    if removed_req:
        log(f"[REHEARSAL] cleaned {removed_req} sidecar request files")

    finished = datetime.now().isoformat(timespec="seconds")
    doc = {
        "schema": "arb.tenplayer_rehearsal.v1",
        "label": "彩排（自动玩家 bot）——流程/并发/落账验证，不计入 §8.4 人工验收样本",
        "mode": cfg.mode,
        "startedAt": started, "finishedAt": finished, "elapsedS": round(time.time() - t0, 1),
        "godot": cfg.godot, "projectRoot": str(cfg.project),
        "seedBook": str(sb_path), "sharedDb": cfg.db.name,
        "enemyCountOverride": 0, "windowOverride": cfg.srv_extra or None,
        "maxWallS": cfg.max_wall,
        "waves": wave_meta, "sessions": results,
    }
    (out_dir / "result.json").write_text(json.dumps(doc, ensure_ascii=False, indent=2), encoding="utf-8")
    log(f"[REHEARSAL] DONE elapsed={doc['elapsedS']}s result={out_dir / 'result.json'}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
