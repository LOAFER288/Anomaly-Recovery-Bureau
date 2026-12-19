#!/usr/bin/env bash
# gdUnit4 单元测试运行器（tests/unit/*.gd 三个套件；addons/gdUnit4 已 vendor，CLI 模式，不启用 EditorPlugin）。
# 前置：已执行过 `godot --headless --path . --editor --quit` 注册 class_name（GdUnitTestSuite 等）。
# 用法：bash tests/integration/run_gdunit4.sh        # 退出码 0 = 全绿；非 0 = 有失败/无法运行
# 说明：报告目录用系统临时目录（-rd），不污染工作区。
set -uo pipefail

GODOT_BIN="${GODOT_BIN:-/c/Users/12491/AppData/Local/Microsoft/WinGet/Packages/GodotEngine.GodotEngine.Microsoft.Winget.Source_8wekyb3d8bbwe/Godot_v4.8-stable_win64_console.exe}"
PROJECT_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
REPORT_DIR="${TMPDIR:-/tmp}/arb_gdunit4_reports"
LOG="${TMPDIR:-/tmp}/arb_gdunit4.log"
mkdir -p "$REPORT_DIR"

rc=127
for attempt in 1 2 3 4 5; do
  "$GODOT_BIN" --headless --path "$PROJECT_ROOT" \
    -s res://addons/gdUnit4/bin/GdUnitCmdTool.gd \
    -a res://tests/unit -c -rd "$REPORT_DIR" > "$LOG" 2>&1
  rc=$?
  if [ "$rc" -ne 127 ]; then break; fi
  echo "[GDUNIT] WARN 启动失败 attempt=$attempt（重试）"
  sleep 2
done

# 去 ANSI 颜色后打印关键行
sed -e 's/\x1b\[[0-9;]*m//g' "$LOG" | grep -E "Run tests|Overall Summary|Executed|PASSED|FAILED|ERRORED|Statistics|test suite|Test Suites|Total Tests|RESULT|error|Error" | tail -30
echo "[GDUNIT] rc=$rc log=$LOG"
if [ "$rc" -eq 0 ]; then
  echo "[GDUNIT] RESULT PASS"
  exit 0
else
  echo "[GDUNIT] RESULT FAIL"
  exit 1
fi
