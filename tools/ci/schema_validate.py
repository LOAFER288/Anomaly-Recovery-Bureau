#!/usr/bin/env python3
"""协议字段契约门（Python 3.13 标准库，无第三方依赖）。

契约来源：docs/protocol.md §3。本脚本内的 CANONICAL 是从文档抄录的硬编码镜像；
它会解析 game/shared/protocol.gd 与 world_state.gd 中的 const 数组常量并双向比对，
任何字段漂移、禁止字段混入或 SilhouetteStub 七字段缺失都会以退出码 1 失败。

用法：
    python tools/ci/schema_validate.py [--project-root <仓库根目录>]
"""

from __future__ import annotations

import argparse
import re
import sys
from pathlib import Path

# ---- 从 docs/protocol.md 抄录的协议契约镜像（改动必须同步 protocol.gd + 版本号）----
CANONICAL_PROTOCOL_VERSION = 3

CANONICAL: dict[str, tuple[str, ...]] = {
    "FIELD_INPUT": ("t", "seq", "tick", "moveX", "moveY", "aimX", "aimY", "flags"),
    "FIELD_ROOM_STATIC": (
        "t", "protocolVersion", "roomSeed", "units", "origin", "cellSize",
        "walls", "blocksSight", "silhouetteRegistryVersion", "tickRate",
        "rooms", "colliders", "extraction", "size",
    ),
    "FIELD_STATE": (
        "t", "tick", "serverNow", "phase", "players", "enemies", "items",
        "lights", "mission", "self",
    ),
    "FIELD_STUB": ("id", "x", "y", "silhouetteId", "facingBand", "identityMark", "band"),
    "FIELD_PLAYER": (
        "id", "x", "y", "angle", "healthBand", "flashlightOn", "carrying", "stance", "armorBand",
    ),
    "FIELD_ENEMY": ("id", "x", "y", "alertBand", "dead"),
    "FIELD_ITEM": ("id", "x", "y", "surface"),
    "FIELD_LIGHT": ("id", "x", "y", "angle", "coneDeg", "range", "on", "intensity", "kind"),
    "FIELD_MISSION": ("id", "progress", "extractionOpen", "countdown"),
    "FIELD_L2_OBSERVABLE": (
        "x", "y", "surface", "cue", "healthBand", "flashlightOn", "alertBand", "carrying",
        "stance", "armorBand", "dead",
    ),
    "FIELD_NOISE": ("t", "id", "tick", "directionBand", "intensity", "kind", "distortion"),
    "FIELD_INTENT": ("t", "id", "kind", "seq", "itemId", "zoneId", "gesture", "weapon"),
    "FIELD_SELF": (
        "ammo", "ammoMax", "throws", "throwsMax", "meds", "medsMax", "armor", "armorMax",
        "melee", "ranged", "throwable", "medkit", "meleeCd", "rangedCd", "throwCd", "healCd",
    ),
    "FIELD_ACK": ("t", "id", "ok", "reason", "tick", "extractionId"),
    "FIELD_SETTLEMENT": (
        "extractionId", "sessionId", "missionId", "recovered", "penalties",
        "total", "durabilityChanges", "serverTime", "unlocks",
    ),
    "FIELD_SETTLEMENT_RECOVERED": ("itemId", "value"),
    "FIELD_SETTLEMENT_PENALTY": ("reason", "value"),
    "INTENT_KINDS": (
        "recover", "extract", "transfer", "toggleLight", "gesture", "drop", "speak",
        "attack", "heal", "buy",
    ),
    "NOISE_KINDS": ("step", "replay", "burst", "resonance", "trip", "tide", "impact", "rescue", "voice"),
    "LIGHT_KINDS": ("flashlight", "fluorescent", "emergency"),
}

FORBIDDEN_FIELDS = {"anomalyType", "alertValue", "healthExact", "类型", "血量精确值"}
STUB_FIELD_COUNT = 7
# world_state.gd 允许的内部字段（不进网络包，见该文件头部注释）
WORLD_INTERNAL_FIELDS = {"colliders", "roomSeed"}
ITEM_INTERNAL_FIELDS = {"carriedBy"}

CONST_ARRAY_RE = re.compile(
    r"^\s*const\s+([A-Z][A-Z0-9_]*)\s*(?::\s*[^=]+)?=\s*\[([^\]]*)\]",
    re.MULTILINE,
)
CONST_INT_RE = re.compile(r"^\s*const\s+([A-Z][A-Z0-9_]*)\s*(?::\s*[^=]+)?=\s*(\d+)\s*$", re.MULTILINE)
QUOTED_RE = re.compile(r'"([^"]*)"')


def strip_comments(source: str) -> str:
    return "\n".join(line.split("#", 1)[0] for line in source.splitlines())


def parse_array_consts(source: str) -> dict[str, list[str]]:
    cleaned = strip_comments(source)
    return {
        name: QUOTED_RE.findall(body)
        for name, body in CONST_ARRAY_RE.findall(cleaned)
    }


def parse_int_consts(source: str) -> dict[str, int]:
    cleaned = strip_comments(source)
    return {name: int(value) for name, value in CONST_INT_RE.findall(cleaned)}


def check(results: list[tuple[bool, str]], ok: bool, message: str) -> None:
    results.append((ok, message))


def main() -> int:
    parser = argparse.ArgumentParser(description="协议字段契约校验")
    default_root = Path(__file__).resolve().parents[2]
    parser.add_argument("--project-root", type=Path, default=default_root)
    args = parser.parse_args()
    root: Path = args.project_root.resolve()

    protocol_path = root / "game" / "shared" / "protocol.gd"
    world_path = root / "game" / "shared" / "world_state.gd"
    doc_path = root / "docs" / "protocol.md"

    for path in (protocol_path, world_path, doc_path):
        if not path.is_file():
            print(f"[FAIL] 缺少文件: {path}")
            return 1

    protocol_src = protocol_path.read_text(encoding="utf-8")
    world_src = world_path.read_text(encoding="utf-8")
    doc_src = doc_path.read_text(encoding="utf-8")
    protocol_consts = parse_array_consts(protocol_src)
    world_consts = parse_array_consts(world_src)
    protocol_ints = parse_int_consts(protocol_src)

    results: list[tuple[bool, str]] = []

    # 1. 版本号一致
    check(
        results,
        protocol_ints.get("PROTOCOL_VERSION") == CANONICAL_PROTOCOL_VERSION,
        f"PROTOCOL_VERSION == {CANONICAL_PROTOCOL_VERSION} "
        f"(实际 {protocol_ints.get('PROTOCOL_VERSION')})",
    )

    # 2. protocol.gd 中每个有契约的字段常量必须与硬编码白名单逐项一致（顺序也一致）
    for name, expected in CANONICAL.items():
        actual = protocol_consts.get(name)
        check(
            results,
            actual is not None and tuple(actual) == expected,
            f"protocol.gd::{name} 与 docs/protocol.md 契约一致 (实际 {actual})",
        )

    # 3. SilhouetteStub 必须恰好七字段，且无禁止字段
    stub = protocol_consts.get("FIELD_STUB", [])
    check(
        results,
        len(stub) == STUB_FIELD_COUNT and tuple(stub) == CANONICAL["FIELD_STUB"],
        f"SilhouetteStub 七字段完整 (实际 {len(stub)} 项: {stub})",
    )

    # 4. FORBIDDEN_FIELDS 声明完整
    declared_forbidden = set(protocol_consts.get("FORBIDDEN_FIELDS", []))
    check(
        results,
        declared_forbidden == FORBIDDEN_FIELDS,
        f"FORBIDDEN_FIELDS 完整 (缺失 {sorted(FORBIDDEN_FIELDS - declared_forbidden)}，"
        f"多余 {sorted(declared_forbidden - FORBIDDEN_FIELDS)})",
    )

    # 5. 所有 schema 常量（除禁止字段声明本身）都不得含禁止字段
    for label, consts in (("protocol.gd", protocol_consts), ("world_state.gd", world_consts)):
        for name, fields in consts.items():
            if name == "FORBIDDEN_FIELDS":
                continue
            leaked = FORBIDDEN_FIELDS.intersection(fields)
            check(
                results,
                not leaked,
                f"{label}::{name} 不含禁止字段 (命中 {sorted(leaked)})",
            )

    # 6. world_state.gd 的公共 section 字段必须与协议一致；内部字段只能是白名单里的两项
    for name in ("FIELD_PLAYER", "FIELD_ENEMY", "FIELD_LIGHT", "FIELD_MISSION"):
        check(
            results,
            tuple(world_consts.get(name, [])) == CANONICAL[name],
            f"world_state.gd::{name} 与协议一致 (实际 {world_consts.get(name)})",
        )
    world_expected = set(CANONICAL["FIELD_STATE"]) | WORLD_INTERNAL_FIELDS
    check(
        results,
        set(world_consts.get("FIELD_WORLD", [])) == world_expected,
        f"world_state.gd::FIELD_WORLD = 协议字段 + 内部字段 {sorted(WORLD_INTERNAL_FIELDS)}",
    )
    item_expected = set(CANONICAL["FIELD_ITEM"]) | ITEM_INTERNAL_FIELDS
    check(
        results,
        set(world_consts.get("FIELD_ITEM", [])) == item_expected,
        f"world_state.gd::FIELD_ITEM = 协议字段 + 内部字段 {sorted(ITEM_INTERNAL_FIELDS)}",
    )

    # 7. 文档仍保留 SilhouetteStub 与七字段文本，防止文档与代码各自漂移
    check(results, "SilhouetteStub" in doc_src, "docs/protocol.md 仍定义 SilhouetteStub")
    for field in CANONICAL["FIELD_STUB"]:
        check(results, field in doc_src, f"docs/protocol.md 仍含字段 {field}")

    for ok, message in results:
        print(f"[{'PASS' if ok else 'FAIL'}] {message}")
    failed = sum(1 for ok, _ in results if not ok)
    print(f"\n结果：{len(results) - failed}/{len(results)} 项通过，失败 {failed} 项。")
    return 0 if failed == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
