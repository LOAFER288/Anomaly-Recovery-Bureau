#!/usr/bin/env bash
# 《异常回收局》本地一键开局（S9-2，ADR-017）：自动找空闲端口起服务端 → 打开主菜单客户端。
# 用法：bash play.sh [--players=2] [--bots=1] [--port=8920] [--seed=7]
#      （参数原样转发给 tools/launcher/play_launcher.py，见其 --help）
set -euo pipefail
cd "$(dirname "$0")"
PY="${PYTHON_BIN:-python3}"
command -v "$PY" >/dev/null 2>&1 || PY=python
exec "$PY" tools/launcher/play_launcher.py --loop "$@"
