#!/usr/bin/env bash
# T6-S2-HARDEN 一键非窗口回归 + S3 增量（顺序执行 + 汇总 + 总耗时）。
# 步骤（顺序）：schema → anomaly → prediction → pred_wall(S3) → net → intent_settle → silhouette → visibility
#   → raid_sim → s12_sim(S12 姿态/装备/战斗) → tide_secondary(S4-1) → unlock_persist(S3) → shop_econ(S12 经济)
#   → join_async(S7-1) → enemy_raid(S8) → menu_boot(S9-1) → audio(S11) → combat_shop(S12 战斗/商店端到端)
#   → launcher_smoke(S9-2) → play_bat_pick(S10 修订 ADR-019) → settle_async(S4-2) → settle_timeout(S5-1) → sidecar_guard(S7-2) → settle_contention(S6-2)
#   → exit_guard(S5-2) → e2e → ws_transport(S3) → fullroom(S5-3) → reconnect。
#   任一失败（每步最多重试 2 次，本机偶发 godot exe 启动 ENOENT）→ exit 1。共 29 步。
# 嵌套回归：prediction/intent_settle/silhouette/raid_sim 自带"再跑一遍别人"的嵌套回归，本脚本已单独跑过各步，
#   故对这些步骤传 SKIP_REGRESSION=1 只跑本体，避免重复计时。
# 不纳入（需桌面显示环境，窗口类）：tests/view_poc/run_view_poc.sh（diag）、run_graybox_client_smoke.sh
#   （本机实测结果见 docs/engine-reference/godot/README.md §10/§11）。
# 用法：bash tests/integration/run_all.sh [--skip-e2e]   # --skip-e2e 仅跳过慢项 e2e（≈2.5min），其余（含 reconnect）照跑
# 退出码：全绿 0 / 任一失败 1。
set -uo pipefail

PROJECT_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
LOG_DIR="${TMPDIR:-/tmp}/arb_run_all_$$"
mkdir -p "$LOG_DIR"
SKIP_E2E=0
for arg in "$@"; do
  case "$arg" in
    --skip-e2e) SKIP_E2E=1 ;;
    *) echo "[ALL] 未知参数: $arg（支持 --skip-e2e）"; exit 2 ;;
  esac
done

echo "[ALL] project=$PROJECT_ROOT log_dir=$LOG_DIR skip_e2e=$SKIP_E2E"
echo "[ALL] 不含窗口类（view_poc diag / client smoke）；见 docs/engine-reference/godot/README.md §10/§11"

FAILED=0
FAILED_LIST=""
T0=$(date +%s)

run_step() {
  local name="$1"; shift
  local out="$LOG_DIR/${name}.log"
  local s=$(date +%s)
  local rc=1
  local attempt=1
  while [ "$attempt" -le 3 ]; do
    "$@" > "$out" 2>&1
    rc=$?
    if [ "$rc" -eq 0 ]; then break; fi
    echo "[ALL] WARN $name attempt=$attempt rc=$rc（重试，日志 $out）"
    attempt=$((attempt + 1))
    sleep 3
  done
  local e=$(date +%s)
  local dt=$((e - s))
  if [ "$rc" -eq 0 ]; then
    echo "[ALL] PASS $name (${dt}s)"
  else
    echo "[ALL] FAIL $name (${dt}s, attempts=$attempt) log=$out"
    tail -6 "$out" | sed 's/^/    /'
    FAILED=1
    FAILED_LIST="$FAILED_LIST $name"
  fi
}

run_step schema         python "$PROJECT_ROOT/tools/ci/schema_validate.py" --project-root "$PROJECT_ROOT"
run_step anomaly        bash "$PROJECT_ROOT/tests/integration/run_anomaly_poc.sh"
SKIP_REGRESSION=1 run_step prediction bash "$PROJECT_ROOT/tests/integration/run_prediction_poc.sh"
run_step pred_wall      bash "$PROJECT_ROOT/tests/integration/run_prediction_wall_poc.sh"
run_step net            bash "$PROJECT_ROOT/tests/integration/run_net_poc.sh"
SKIP_REGRESSION=1 run_step intent_settle bash "$PROJECT_ROOT/tests/integration/run_intent_settle_poc.sh"
SKIP_REGRESSION=1 run_step silhouette bash "$PROJECT_ROOT/tests/integration/run_silhouette_poc.sh"
run_step visibility     bash "$PROJECT_ROOT/tests/integration/run_visibility_poc.sh"
SKIP_REGRESSION=1 run_step raid_sim bash "$PROJECT_ROOT/tests/integration/run_raid_sim_poc.sh"
run_step s12_sim        bash "$PROJECT_ROOT/tests/integration/run_s12_sim_poc.sh"
run_step tide_secondary bash "$PROJECT_ROOT/tests/integration/run_tide_secondary_poc.sh"
run_step unlock_persist bash "$PROJECT_ROOT/tests/integration/run_unlock_persist_poc.sh"
run_step shop_econ      bash "$PROJECT_ROOT/tests/integration/run_shop_econ_poc.sh"
run_step join_async   bash "$PROJECT_ROOT/tests/integration/run_join_async_poc.sh"
run_step enemy_raid   bash "$PROJECT_ROOT/tests/integration/run_enemy_raid_poc.sh"
run_step menu_boot     bash "$PROJECT_ROOT/tests/integration/run_menu_boot_poc.sh"
run_step audio         bash "$PROJECT_ROOT/tests/integration/run_audio_poc.sh"
run_step combat_shop   bash "$PROJECT_ROOT/tests/integration/run_combat_shop_poc.sh"
run_step launcher_smoke bash "$PROJECT_ROOT/tests/integration/run_launcher_smoke.sh"
run_step play_bat_pick  bash "$PROJECT_ROOT/tests/integration/run_play_bat_pick.sh"
run_step settle_async bash "$PROJECT_ROOT/tests/integration/run_settle_async_poc.sh"
run_step settle_timeout bash "$PROJECT_ROOT/tests/integration/run_settle_timeout_poc.sh"
run_step sidecar_guard bash "$PROJECT_ROOT/tests/integration/run_sidecar_guard_poc.sh"
run_step settle_contention bash "$PROJECT_ROOT/tests/integration/run_settle_contention_poc.sh"
run_step exit_guard   bash "$PROJECT_ROOT/tests/integration/run_exit_guard_poc.sh"
if [ "$SKIP_E2E" = "1" ]; then
  echo "[ALL] SKIP e2e+ws+fullroom（--skip-e2e，慢项；reconnect 仍跑）"
else
  run_step e2e        bash "$PROJECT_ROOT/tests/integration/run_graybox_e2e.sh"
  run_step ws_transport bash "$PROJECT_ROOT/tests/integration/run_ws_transport_poc.sh"
  run_step fullroom   bash "$PROJECT_ROOT/tests/integration/run_fullroom_poc.sh"
fi
run_step reconnect  bash "$PROJECT_ROOT/tests/integration/run_reconnect_poc.sh"

T1=$(date +%s)
echo "[ALL] 总耗时 $((T1 - T0))s（不含窗口类）"
if [ "$FAILED" -eq 0 ]; then
  echo "[ALL] RESULT PASS (all steps green)"
  exit 0
else
  echo "[ALL] RESULT FAIL: failed steps =$FAILED_LIST (logs: $LOG_DIR)"
  exit 1
fi
