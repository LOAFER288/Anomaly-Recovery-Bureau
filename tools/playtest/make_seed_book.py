#!/usr/bin/env python3
"""10 人灰盒试玩排期种子册生成器（Python 3 标准库）。

做什么：调用 `tools/playtest/seed_dump.gd` 导出候选 roomSeed 的地图摘要，按
`docs/gdd/graybox-mvp-spec.md` §8.1 的 10 人排期（A 单人 2 人×3 局；B 双人 4 对×2 局；C 四人加测 1 局 = 15 场）
挑选 15 个互不重复的 seed，并保证：
  - 同一对搭档第 1/2 局、同一单人受试者相邻两局的「§8.4 #6 六项派生」至少 4 项不同（规格要求 ≥3，留余量）；
  - 同一搭档两局的目标类别不同；单人 3 局至少覆盖 2 种目标类别；
  - 15 场的目标类别分布均衡（每类 ≥2 场且 ≤5 场）。
输出：`playtest/seed_book.json`（机器可读，含彩排分波）与 `playtest/seed_book.md`（主持者执行表）。

注意：本工具只保证「种子/地图派生差异」；是否真的产生不同情境与不同决策，仍取决于真人局与观察编码。
用法：python tools/playtest/make_seed_book.py [--pool-start 9001] [--pool-size 600] [--godot <bin>] [--out-dir playtest]
"""
from __future__ import annotations

import argparse
import datetime as _dt
import json
import os
import random
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

PROJECT_ROOT = Path(__file__).resolve().parents[2]
GODOT_WINGET_SUB = ("Microsoft/WinGet/Packages/GodotEngine."
                    "GodotEngine_Microsoft.Winget.Source_8wekyb3d8bbwe/Godot_v4.8-stable_win64_console.exe")
ATTR_NAMES = ["roomCount", "topology", "anomalyRooms", "targetCategory", "blackoutOriginRoom", "enemySpawnRoom"]
ATTR_CN = {
    "roomCount": "房间数", "topology": "拓扑", "anomalyRooms": "异常房", "targetCategory": "目标类别",
    "blackoutOriginRoom": "停电起点", "enemySpawnRoom": "敌出生房",
}
CAT_CN = {"echo_canister": "回声罐", "hush_doll": "噤声偶", "mirror_moss": "镜苔", "negative_mass_stone": "浮石"}

# 排期：15 场。players 为受试者 ID；roles 仅供自动彩排映射（A=回收 2 件含目标；B=回收 1 件非目标）。
SESSIONS = [
    {"id": "A1_r1", "group": "A", "round": 1, "chain": "A1", "players": ["A1"], "roles": ["A"]},
    {"id": "A1_r2", "group": "A", "round": 2, "chain": "A1", "players": ["A1"], "roles": ["A"]},
    {"id": "A1_r3", "group": "A", "round": 3, "chain": "A1", "players": ["A1"], "roles": ["A"]},
    {"id": "A2_r1", "group": "A", "round": 1, "chain": "A2", "players": ["A2"], "roles": ["A"]},
    {"id": "A2_r2", "group": "A", "round": 2, "chain": "A2", "players": ["A2"], "roles": ["A"]},
    {"id": "A2_r3", "group": "A", "round": 3, "chain": "A2", "players": ["A2"], "roles": ["A"]},
    {"id": "P1_r1", "group": "B", "round": 1, "chain": "P1", "players": ["B1a", "B1b"], "roles": ["A", "B"]},
    {"id": "P1_r2", "group": "B", "round": 2, "chain": "P1", "players": ["B1a", "B1b"], "roles": ["A", "B"]},
    {"id": "P2_r1", "group": "B", "round": 1, "chain": "P2", "players": ["B2a", "B2b"], "roles": ["A", "B"]},
    {"id": "P2_r2", "group": "B", "round": 2, "chain": "P2", "players": ["B2a", "B2b"], "roles": ["A", "B"]},
    {"id": "P3_r1", "group": "B", "round": 1, "chain": "P3", "players": ["B3a", "B3b"], "roles": ["A", "B"]},
    {"id": "P3_r2", "group": "B", "round": 2, "chain": "P3", "players": ["B3a", "B3b"], "roles": ["A", "B"]},
    {"id": "P4_r1", "group": "B", "round": 1, "chain": "P4", "players": ["B4a", "B4b"], "roles": ["A", "B"]},
    {"id": "P4_r2", "group": "B", "round": 2, "chain": "P4", "players": ["B4a", "B4b"], "roles": ["A", "B"]},
    {"id": "C_q1", "group": "C", "round": 1, "chain": "C", "players": ["B3a", "B3b", "B4a", "B4b"],
     "roles": ["A", "B", "A", "B"]},
]
# 彩排分波（自动玩家用；也用于说明 10 人并发的上限场景）：每波 ≤10 名受试者同刻在线。
WAVES = [
    ["A1_r1", "A2_r1", "P1_r1", "P2_r1", "C_q1"],
    ["A1_r2", "A2_r2", "P1_r2", "P2_r2", "P3_r1", "P4_r1"],
    ["A1_r3", "A2_r3", "P3_r2", "P4_r2"],
]
ROSTER = {
    "A": ["A1", "A2"],
    "B": {"P1": ["B1a", "B1b"], "P2": ["B2a", "B2b"], "P3": ["B3a", "B3b"], "P4": ["B4a", "B4b"]},
    "C": ["B3a", "B3b", "B4a", "B4b"],
}


def attrs(m: dict) -> dict:
    return {
        "roomCount": m["rooms"],
        "topology": [m["layout"], m["edges"]],
        "anomalyRooms": m["anomalyRooms"],
        "targetCategory": m["targetCategory"],
        "blackoutOriginRoom": m["originRoom"],
        "enemySpawnRoom": m["enemyRoom"],
    }


def diff_fields(a: dict, b: dict) -> list[str]:
    return [k for k in ATTR_NAMES if attrs(a)[k] != attrs(b)[k]]


def dump_maps(godot: str, pool_start: int, pool_size: int, tmp_jsonl: Path) -> list[dict]:
    cmd = [godot, "--headless", "--path", str(PROJECT_ROOT), "-s", "res://tools/playtest/seed_dump.gd", "--",
           f"--from={pool_start}", f"--count={pool_size}", f"--out={tmp_jsonl.as_posix()}"]
    res = subprocess.run(cmd, capture_output=True, text=True, timeout=600)
    if res.returncode != 0 or not tmp_jsonl.exists():
        sys.stderr.write("[SEED_BOOK] FATAL seed_dump failed rc=%s\n%s\n%s\n" % (res.returncode, res.stdout[-500:], res.stderr[-500:]))
        sys.exit(1)
    maps = []
    for line in tmp_jsonl.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if line:
            maps.append(json.loads(line))
    return maps


def select_seeds(maps: list[dict], rng_seed: int = 20261219, max_attempts: int = 60000) -> tuple[dict, dict]:
    """随机重启搜索。成功条件：A 链相邻两局 diff≥4 且 3 局 ≥2 种目标；搭档两局 diff≥4 且目标不同；
    四人局与 P1_r1/P2_r1 diff≥3；15 场目标类别每类 2–5 场。返回 (seed→map, {"attempts": n, ...})。"""
    rng = random.Random(rng_seed)
    n = len(maps)
    order = SESSIONS
    by_id = {s["id"]: s for s in order}
    best = None
    for attempt in range(1, max_attempts + 1):
        pool = list(range(n))
        rng.shuffle(pool)
        used: set[int] = set()
        chosen: dict[str, dict] = {}

        def pick(cands_pred):
            for i in pool:
                if i in used:
                    continue
                m = maps[i]
                if cands_pred(m):
                    used.add(i)
                    return m
            return None

        ok = True
        # A 组（3 局链）：r1 任意；r2 diff≥4 且目标不同；r3 diff(r2)≥4、diff(r1)≥3 且目标≠r2。
        for chain in ("A1", "A2"):
            s1, s2, s3 = chain + "_r1", chain + "_r2", chain + "_r3"
            m1 = pick(lambda m: True)
            chosen[s1] = m1
            m2 = pick(lambda m: len(diff_fields(m, m1)) >= 4 and m["targetCategory"] != m1["targetCategory"])
            if m2 is None:
                ok = False
                break
            chosen[s2] = m2
            m3 = pick(lambda m: len(diff_fields(m, m2)) >= 4 and len(diff_fields(m, m1)) >= 3
                      and m["targetCategory"] != m2["targetCategory"])
            if m3 is None:
                ok = False
                break
            chosen[s3] = m3
        if not ok:
            continue
        # B 组（4 对 × 2 局）
        for k in range(1, 5):
            s1, s2 = f"P{k}_r1", f"P{k}_r2"
            m1 = pick(lambda m: True)
            chosen[s1] = m1
            m2 = pick(lambda m: len(diff_fields(m, m1)) >= 4 and m["targetCategory"] != m1["targetCategory"])
            if m2 is None:
                ok = False
                break
            chosen[s2] = m2
        if not ok:
            continue
        # C 四人局（复用 P3/P4 的 4 名受试者）：与其成员 4 场双人局（P3_r1/r2、P4_r1/r2）均 diff≥3；
        #   严格条件再要求目标类别与两场首局（P3_r1、P4_r1）都不同。
        cmembers = ["P3_r1", "P3_r2", "P4_r1", "P4_r2"]
        cbase = lambda m: all(len(diff_fields(m, chosen[x])) >= 3 for x in cmembers)
        cpred_strict = lambda m: (cbase(m) and m["targetCategory"] != chosen["P3_r1"]["targetCategory"]
                                  and m["targetCategory"] != chosen["P4_r1"]["targetCategory"])
        mc = pick(cpred_strict) or pick(cbase)
        if mc is None:
            continue
        chosen["C_q1"] = mc
        # 目标类别均衡
        counts = {c: 0 for c in CAT_CN}
        for m in chosen.values():
            counts[m["targetCategory"]] = counts.get(m["targetCategory"], 0) + 1
        if min(counts.values()) < 2 or max(counts.values()) > 5:
            continue
        # 评分：偏好差异更大（搭档两局、A 链相邻）与 C 严格命中
        score = 0
        for k in range(1, 5):
            score += len(diff_fields(chosen[f"P{k}_r1"], chosen[f"P{k}_r2"]))
        for chain in ("A1", "A2"):
            score += len(diff_fields(chosen[chain + "_r1"], chosen[chain + "_r2"]))
            score += len(diff_fields(chosen[chain + "_r2"], chosen[chain + "_r3"]))
        score += 2 if cpred_strict(mc) else 0
        acts = [len({chosen[c + "_r1"]["targetCategory"], chosen[c + "_r2"]["targetCategory"],
                     chosen[c + "_r3"]["targetCategory"]}) for c in ("A1", "A2")]
        score += sum(acts)  # 2..6：偏好单人 3 局目标类别更分散
        if best is None or score > best[0]:
            best = (score, attempt, chosen)
        if score >= 34:  # 4 对×5 + A 链 4 次×4 + C 严格 2 + A 三类分散 6 → 上限 44；34 已明显高于门槛
            return chosen, {"attempts": attempt, "score": score}
    if best is not None:
        return best[2], {"attempts": best[1], "score": best[0], "note": "best-effort (score < 34)"}
    sys.stderr.write("[SEED_BOOK] FATAL no feasible selection\n")
    sys.exit(1)


def fmt_target(cat: str) -> str:
    return f"{CAT_CN.get(cat, cat)}（{cat}）"


def build_markdown(doc: dict) -> str:
    lines: list[str] = []
    lines.append("# 10 人灰盒试玩 · 排期种子册（§8.1）\n")
    lines.append("> 自动生成：`python tools/playtest/make_seed_book.py`（数据源 `playtest/seed_book.json`，生成日期 %s）。" % doc["generatedDate"])
    lines.append("> **主持者内部资料**：表内「目标类别 / 停电起点 / 敌出生房」等属于局内秘密，**不要发给受试者**；受试者只拿 `solo-player-card.md`。\n")
    lines.append("## 1. 名单（10 人）\n")
    lines.append("- A 单人组（2 人 × 3 局）：`A1`、`A2`")
    lines.append("- B 双人组（4 对 × 2 局）：`P1 = B1a+B1b`、`P2 = B2a+B2b`、`P3 = B3a+B3b`、`P4 = B4a+B4b`")
    lines.append("- C 四人加测（1 局，复用 B 组 4 人）：`B3a`、`B3b`、`B4a`、`B4b`（建议排在 P3/P4 的双人局之后）\n")
    lines.append("## 2. 场次表（15 场，seed 互不重复）\n")
    lines.append("| 场次ID | 组 | 轮 | 受试者 | 人数 | seed | `--session-start` | 房间数 | 目标类别 | 布局 | 停电起点 | 敌出生房 |")
    lines.append("|---|---|---|---|---|---|---|---|---|---|---|---|")
    for s in doc["sessions"]:
        m = s["map"]
        lines.append(f"| `{s['id']}` | {s['group']} | {s['round']} | {', '.join(s['players'])} | {len(s['players'])} | "
                     f"{s['seed']} | {s['sessionStart']} | {m['rooms']} | {CAT_CN.get(s['targetCategory'], s['targetCategory'])} | {m['layout']} | "
                     f"{m['originRoom']} | {m['enemyRoom']} |")
    lines.append("")
    lines.append("## 3. 复玩种子差异（§8.4 #6 六项派生）\n")
    lines.append("| 受试者/搭档 | 对比 | 不同项数 | 不同的派生项 |")
    lines.append("|---|---|---|---|")
    for d in doc["diffs"]:
        names = "、".join(ATTR_CN[k] for k in d["fields"])
        lines.append(f"| {d['who']} | {d['a']} ↔ {d['b']} | {len(d['fields'])} / 6 | {names} |")
    lines.append("")
    lines.append("> 规格门槛：同队第 2 局 ≥3 项不同。本册按 ≥4 项挑选（A 链与 B 对均满足），实际是否形成「不同情境 + 不同决策」仍以真人局观察为准。\n")
    lines.append("## 4. 目标类别分布\n")
    lines.append("| 类别 | 场次数 | 场次ID |")
    lines.append("|---|---|---|")
    for cat, ids in doc["categoryDist"].items():
        lines.append(f"| {CAT_CN.get(cat, cat)}（{cat}） | {len(ids)} | {', '.join('`' + i + '`' for i in ids)} |")
    lines.append("")
    lines.append("## 5. 彩排分波（自动玩家用；每波 ≤10 人同刻在线、每人每波至多一场）\n")
    lines.append("| 波 | 同刻人数 | 并发房间 | 场次 |")
    lines.append("|---|---|---|---|")
    for w in doc["rehearsalWaves"]:
        ids = w["sessionIds"]
        cnt = sum(len(next(s for s in doc["sessions"] if s["id"] == i)["players"]) for i in ids)
        lines.append(f"| {w['wave']} | {cnt} | {len(ids)} | {', '.join('`' + i + '`' for i in ids)} |")
    lines.append("")
    lines.append("> 彩排把 C 四人局排在波 1 以凑满 10 人同刻在线；真人场次请按上一条建议把 C 排在 P3/P4 双人局之后。\n")
    lines.append("## 6. 开场命令（真人场次模板）\n")
    a1 = next(s for s in doc["sessions"] if s["id"] == "A1_r1")
    lines.append("```bash")
    lines.append("# 以 A1_r1 为例：seed / --session-start 取自本册；路径改为本机绝对路径")
    lines.append("RUN_DIR=\"<项目绝对路径>/playtest/out/2026-12-20_tenplayer\"   # 15 场共用一个目录与一个 sqlite")
    lines.append("mkdir -p \"$RUN_DIR\"")
    lines.append('godot --headless --path . -s res://game/server/raid_room_server.gd -- \\')
    lines.append(f'  --port=8920 --seed={a1["seed"]} --session-start={a1["sessionStart"]} \\')
    lines.append('  --db="$RUN_DIR/settle.sqlite3" > "$RUN_DIR/server_A1_r1.log" 2>&1')
    lines.append("```")
    lines.append("")
    lines.append("- 服务端默认值即规范口径（准备 10s；撤离窗 300s 开、540s 关；听伥 1 只；1–4 人）；**不要**加 `--window-open/--window-close/--enemy-count` 等测试覆盖参数。")
    lines.append("- **15 场共用同一个 `settle.sqlite3`**（跨局解锁 `battery_pack` 才能带到下一场：首登 100 → 解锁后 150），每场用表里不同的 `--session-start` 段（秒级并发多房间也安全，请求文件带 PID）。每场另存一份 `server_<场次ID>.log`。")
    lines.append("- 玩家侧：局域网 Windows 双击 `build/windows/AnomalyRecoveryBureau.exe -- --host=<主持机IP> --port=8920 --nickname=<受试者ID>`；本机默认 127.0.0.1。")
    lines.append("")
    return "\n".join(lines)


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--pool-start", type=int, default=9001)
    ap.add_argument("--pool-size", type=int, default=600)
    ap.add_argument("--godot", default=os.environ.get("GODOT_BIN", ""))
    ap.add_argument("--maps-jsonl", default="", help="已有 seed_dump 输出（跳过调用 Godot）")
    ap.add_argument("--out-dir", default=str(PROJECT_ROOT / "playtest"))
    ap.add_argument("--rng-seed", type=int, default=20261219)
    args = ap.parse_args()

    godot = args.godot
    if not args.maps_jsonl:
        if not godot:
            cands = []
            if os.environ.get("LOCALAPPDATA"):
                cands.append(str(Path(os.environ["LOCALAPPDATA"]) / GODOT_WINGET_SUB))
            cands += [shutil.which("godot") or "", shutil.which("godot4") or ""]
            godot = next((c for c in cands if c and Path(c).exists()), cands[0] if cands else "")
        if not godot:
            sys.stderr.write("[SEED_BOOK] FATAL 未找到 Godot（用 --godot 或 GODOT_BIN 指定）\n")
            return 1
        with tempfile.TemporaryDirectory(prefix="arb_seed_") as td:
            maps = dump_maps(godot, args.pool_start, args.pool_size, Path(td) / "maps.jsonl")
    else:
        maps = [json.loads(l) for l in Path(args.maps_jsonl).read_text(encoding="utf-8").splitlines() if l.strip()]
    if len(maps) < 100:
        sys.stderr.write(f"[SEED_BOOK] FATAL 候选地图过少：{len(maps)}\n")
        return 1
    chosen, info = select_seeds(maps, rng_seed=args.rng_seed)

    sessions_out = []
    for idx, s in enumerate(SESSIONS):
        m = chosen[s["id"]]
        sessions_out.append({
            "id": s["id"], "group": s["group"], "round": s["round"], "chain": s["chain"],
            "players": s["players"], "roles": s["roles"], "seed": m["seed"],
            # 多场共用一个 sqlite 时的会话号段起点：第 i 场 → s_<100i+1>..s_<100i+4>，保证账本幂等键 (sessionId, extractionId) 跨场不碰。
            "sessionStart": 101 + 100 * idx,
            "targetCategory": m["targetCategory"], "map": m,
        })
    # 差异表
    diffs = []
    for chain in ("A1", "A2"):
        rounds = [chain + "_r1", chain + "_r2", chain + "_r3"]
        for i in range(3):
            for j in range(i + 1, 3):
                a, b = rounds[i], rounds[j]
                fs = diff_fields(chosen[a], chosen[b])
                diffs.append({"who": chain, "a": a, "b": b, "fields": fs, "diff": len(fs)})
    for k in range(1, 5):
        a, b = f"P{k}_r1", f"P{k}_r2"
        fs = diff_fields(chosen[a], chosen[b])
        diffs.append({"who": f"P{k}", "a": a, "b": b, "fields": fs, "diff": len(fs)})
    for a in ("P3_r1", "P3_r2", "P4_r1", "P4_r2"):
        fs = diff_fields(chosen[a], chosen["C_q1"])
        diffs.append({"who": "C（四人局）", "a": a, "b": "C_q1", "fields": fs, "diff": len(fs)})
    category_dist: dict[str, list[str]] = {c: [] for c in CAT_CN}
    for s in sessions_out:
        category_dist.setdefault(s["targetCategory"], []).append(s["id"])
    waves_out = []
    for i, ids in enumerate(WAVES, start=1):
        waves_out.append({"wave": i, "sessionIds": ids,
                          "playerCount": sum(len(next(s for s in sessions_out if s["id"] == x)["players"]) for x in ids)})
    doc = {
        "schema": "arb.seed_book.v1",
        "generatedDate": _dt.date.today().isoformat(),
        "generatedBy": "tools/playtest/make_seed_book.py",
        "spec": "docs/gdd/graybox-mvp-spec.md §8.1 / §8.4 #6",
        "protocolVersion": 2,
        "attributes": ATTR_NAMES,
        "attributeNamesCn": ATTR_CN,
        "pool": {"start": maps[0]["seed"], "size": len(maps)},
        "selection": info,
        "roster": ROSTER,
        "sessions": sessions_out,
        "diffs": diffs,
        "categoryDist": category_dist,
        "rehearsalWaves": waves_out,
        "note": "主持者内部资料；targetCategory 等属局内秘密，勿发给受试者。",
    }
    out_dir = Path(args.out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)
    (out_dir / "seed_book.json").write_text(json.dumps(doc, ensure_ascii=False, indent=2), encoding="utf-8")
    (out_dir / "seed_book.md").write_text(build_markdown(doc), encoding="utf-8")
    print(f"[SEED_BOOK] selected {len(sessions_out)} sessions from {len(maps)} seeds in {info['attempts']} attempts (score={info['score']})")
    for d in diffs:
        if d["b"].endswith("_r2") or d["b"] == "C_q1":
            print(f"[SEED_BOOK] diff {d['a']}~{d['b']}: {d['diff']}/6 ({','.join(d['fields'])})")
    print("[SEED_BOOK] category dist:", {k: len(v) for k, v in category_dist.items()})
    return 0


if __name__ == "__main__":
    sys.exit(main())
