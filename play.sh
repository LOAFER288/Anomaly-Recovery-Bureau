#!/usr/bin/env bash
# 《异常回收局》本地一键开局（S9-2，ADR-017；S10 修订 ADR-019）：自动找空闲端口起服务端 → 打开主菜单客户端。
# 用法：bash play.sh [--players=2] [--bots=1] [--port=8920] [--seed=7]
#      （参数原样转发给 tools/launcher/play_launcher.py，见其 --help）
# 解释器探测：逐个实测候选能否真跑 Python 3.8+（PATH 里可能先是旧 Python 2 或微软商店占位符）。
set -euo pipefail
cd "$(dirname "$0")"

VERIFY='import sys; raise SystemExit(0 if sys.version_info >= (3, 8) else 3)'
PY_CMD=""
try_py() {
  local cand="${1:-}"
  [ -n "$cand" ] || return 1
  if [ -x "$cand" ]; then
    :
  elif command -v "$cand" >/dev/null 2>&1; then
    cand="$(command -v "$cand")"
  else
    return 1
  fi
  case "$cand" in *WindowsApps*) return 1;; esac   # 微软商店占位符：运行会打开商店而不是 Python
  "$cand" -c "$VERIFY" >/dev/null 2>&1 || return 1
  PY_CMD="$cand"
}
if [ -n "${ARB_PYTHON:-}" ]; then try_py "$ARB_PYTHON" || true; fi
if [ -z "$PY_CMD" ]; then
  IFS=: read -r -a _arb_dirs <<< "${PATH}"
  for _d in "${_arb_dirs[@]}"; do
    [ -n "$_d" ] || continue
    for _n in python3 python; do
      [ -z "$PY_CMD" ] || break
      try_py "$_d/$_n" || true
    done
    [ -z "$PY_CMD" ] || break
  done
fi
if [ -z "$PY_CMD" ]; then
  for _n in python3 python py; do
    [ -z "$PY_CMD" ] || break
    try_py "$_n" || true
  done
fi
if [ -z "$PY_CMD" ]; then
  echo "[play] 未找到可用的 Python 3.8+（PATH 里的旧 Python 2 或 WindowsApps 商店占位符会被跳过）。" >&2
  echo "[play] 请安装 Python 3.10+，或设置 ARB_PYTHON 指向 python.exe 的完整路径后重试。" >&2
  exit 1
fi
echo "[play] python: $PY_CMD"
exec "$PY_CMD" tools/launcher/play_launcher.py --loop "$@"
