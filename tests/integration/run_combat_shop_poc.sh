#!/usr/bin/env bash
# Sprint12 战斗/商店端到端实测（ADR-022）：真服务端（seed=7，听伥摆在 s_01 左侧 60u）+ 真 game_client.tscn（headless）。
#   A 入局：欢迎 profile 钱包 200（sqlite 预置）+ 新兵装 5 件；state.self 初始装备/护甲 2；
#   B 按 B 开补给商店 → 按 4 买消防斧（90）→ profile 货币 110、gear 含 melee_axe、[AUDIO] CUE buy；
#   C 按 J 近战命中（铁管 40）→ 按 K 远程 4 发（22×4，合计 128≥120）击杀听伥 → state.enemies.e_01.dead=true；
#     满血按 R 治疗被服务端拒（invalidState）；
#   D 关窗失败结算（failed 不入账：无 wallet 键）→ 客户端 --quit-after=32 自行 QUIT code=0。
# 断言：combat_shop_probe 全部检查通过 + 服务端/客户端日志关键行 + sqlite 钱包/装备落库。
# 用法：bash tests/integration/run_combat_shop_poc.sh   （PASS=0 / FAIL 非 0）
set -uo pipefail
GODOT_BIN="${GODOT_BIN:-/c/Users/12491/AppData/Local/Microsoft/WinGet/Packages/GodotEngine.GodotEngine_Microsoft.Winget.Source_8wekyb3d8bbwe/Godot_v4.8-stable_win64_console.exe}"
PROJECT_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
PORT="${COMBAT_PORT:-8976}"
LOG_DIR="$(mktemp -d /tmp/arb_combatshop_XXXX)"
DB="$LOG_DIR/combat.sqlite3"
SETTLE="$PROJECT_ROOT/tools/persistence/settle.py"
FAILED=0
PASS_N=0
SERVER_PID=""
trap 'if [ -n "$SERVER_PID" ]; then kill "$SERVER_PID" 2>/dev/null || true; fi' EXIT
ok()  { PASS_N=$((PASS_N + 1)); echo "[RUNNER] PASS $1"; }
bad() { FAILED=$((FAILED + 1)); echo "[RUNNER] FAIL $1"; }
wait_grep() { local f="$1" pat="$2" tries="${3:-200}"; for _ in $(seq 1 "$tries"); do grep -q "$pat" "$f" 2>/dev/null && return 0; sleep 0.1; done; return 1; }

echo "[RUNNER] project=$PROJECT_ROOT port=$PORT log_dir=$LOG_DIR"

# ---- 预置档案：昵称「试玩员」钱包 200（正常结算入账、非高价值、无里程碑）----
SEED_JSON='{"op":"settle","summary":{"extractionId":"x_seed_wallet_1","sessionId":"s_seed","missionId":"m_recover2:echo_canister","recovered":[{"itemId":"item_echo_canister_seed","value":200}],"penalties":[],"total":200,"durabilityChanges":[],"serverTime":0,"unlocks":[]},"profile":{"nickname":"试玩员","recoveredValue":0,"highValue":false,"milestones":[]}}'
SEED_OUT=$(python "$SETTLE" --db "$DB" --json "$SEED_JSON" 2>&1)
echo "$SEED_OUT" | grep -q '"currency": 200' || { echo "[RUNNER] FATAL 预置钱包失败: $SEED_OUT"; exit 1; }
echo "[RUNNER] seed wallet=200 ok"

# ---- 服务端（听伥在 s_01 出生点 (208,144) 左侧 60u：148,144）----
"$GODOT_BIN" --headless --path "$PROJECT_ROOT" -s res://game/server/raid_room_server.gd -- \
  --port="$PORT" --seed=7 --window-open=2 --window-close=8 --rejoin-grace=2 --tick-limit=3000 \
  --enemy-count=1 --enemy-at=148,144 --db="$DB" > "$LOG_DIR/server.log" 2>&1 &
SERVER_PID=$!
wait_grep "$LOG_DIR/server.log" "SERVER] READY" 150 || { echo "[RUNNER] FATAL 服务端未就绪"; tail -20 "$LOG_DIR/server.log"; exit 1; }

# ---- 探针（真实客户端 headless，锁定瞄准向左 -1,0）----
T0=$(date +%s)
timeout 75 "$GODOT_BIN" --headless --path "$PROJECT_ROOT" -s res://tests/integration/combat_shop_probe.gd -- \
  --host=127.0.0.1 --port="$PORT" --nickname=试玩员 --aim-dir=-1,0 --quit-after=32 > "$LOG_DIR/probe.log" 2>&1
RC_P=$?
T1=$(date +%s)
echo "===== probe.log（关键行） ====="
grep -E "COMBAT_PROBE\]|CLIENT\] (START|WELCOME|PROFILE|SHOP|COMBAT|ACK|SETTLED|QUIT)|AUDIO\] CUE|SCRIPT ERROR|Parse Error" "$LOG_DIR/probe.log" | cut -c1-230 | head -60
echo "===== server.log（关键行） ====="
grep -E "SERVER\] (READY|PROFILE|LOADOUT|SHOP|COMBAT|HEAL|INTENT .*kind=(heal|buy|attack)|SETTLE |SETTLE_ERROR|PERSIST|PHASE_SETTLED|DONE|AUDIT)" "$LOG_DIR/server.log" | cut -c1-220 | head -45

[ "$RC_P" -eq 0 ] && ok "探针 exit 0（$((T1 - T0))s）" || bad "探针 exit $RC_P"
grep -q "COMBAT_PROBE\] SEND checks=[0-9]* fails=0" "$LOG_DIR/probe.log" && ok "探针全部检查通过（fails=0）" || bad "探针有失败检查"

# 客户端日志
grep -q "CLIENT\] WELCOME .*currency=200" "$LOG_DIR/probe.log" && ok "客户端 WELCOME 携带 profile currency=200" || bad "WELCOME 无 currency=200"
grep -q "CLIENT\] PROFILE currency=110 .*melee_axe" "$LOG_DIR/probe.log" && ok "客户端 PROFILE 刷新 currency=110 且 gear 含 melee_axe" || bad "PROFILE 刷新不符"
grep -q "CLIENT\] STANCE stance=1" "$LOG_DIR/probe.log" && ok "客户端 STANCE stance=1（按住 Ctrl 潜行→state stance=1）" || bad "无 STANCE stance=1"
grep -q "CLIENT\] STANCE stance=2" "$LOG_DIR/probe.log" && ok "客户端 STANCE stance=2（按住 Shift 奔跑→state stance=2）" || bad "无 STANCE stance=2"
grep -q "CLIENT\] SHOP open=true" "$LOG_DIR/probe.log" && ok "CLIENT SHOP open=true（B 键）" || bad "无 SHOP open=true"
grep -q "CLIENT\] SHOP BUY_INDEX idx=4 gear=melee_axe" "$LOG_DIR/probe.log" && ok "CLIENT SHOP BUY_INDEX idx=4 gear=melee_axe（数字键 4）" || bad "无 BUY_INDEX"
grep -q "CLIENT\] COMBAT by=s_01 weapon=melee" "$LOG_DIR/probe.log" && ok "客户端收到 COMBAT melee" || bad "无 COMBAT melee"
grep -q "CLIENT\] COMBAT by=s_01 weapon=ranged .*killed=true" "$LOG_DIR/probe.log" && ok "客户端收到 COMBAT ranged killed=true" || bad "无 COMBAT ranged killed=true"
grep -q "AUDIO\] CUE name=swing" "$LOG_DIR/probe.log" && ok "音效 CUE swing（近战）" || bad "无 CUE swing"
grep -q "AUDIO\] CUE name=shot" "$LOG_DIR/probe.log" && ok "音效 CUE shot（远程）" || bad "无 CUE shot"
grep -q "AUDIO\] CUE name=buy" "$LOG_DIR/probe.log" && ok "音效 CUE buy（购买成功）" || bad "无 CUE buy"
grep -q "CLIENT\] ACK .*ok=false reason=invalidState" "$LOG_DIR/probe.log" && ok "满血治疗被拒（ACK ok=false invalidState）" || bad "无治疗被拒 ACK"
grep -q "CLIENT\] SETTLED total=0 .*wallet=-1" "$LOG_DIR/probe.log" && ok "失败结算不入账（SETTLED 无 wallet 键）" || bad "SETTLED 行不符"
grep -q "CLIENT\] QUIT code=0" "$LOG_DIR/probe.log" && ok "客户端 QUIT code=0（--quit-after 正常退出）" || bad "客户端未 QUIT"
! grep -qE "SCRIPT ERROR|Parse Error|AUDIO\] UNKNOWN" "$LOG_DIR/probe.log" && ok "客户端无脚本错误/未知音效" || bad "客户端日志有脚本错误"

# 服务端日志
grep -q "protocolVersion=3" "$LOG_DIR/server.log" && ok "服务端协议版本 3" || bad "协议版本不是 3"
grep -q "SERVER\] PROFILE nick=试玩员 unlocks=\[\] batteryInit=100.0 currency=200 hv=0 gear=\[" "$LOG_DIR/server.log" && ok "服务端按昵称读档：钱包 200、新兵装入库" || bad "PROFILE 行不符"
grep -q "SERVER\] LOADOUT session=s_01 armor=armor_padded melee=melee_pipe ranged=ranged_nailgun throwable=throwable_bottle medkit=medkit_small" "$LOG_DIR/server.log" && ok "服务端 LOADOUT 新兵装五槽" || bad "LOADOUT 行不符"
grep -q "SERVER\] SHOP_BUY session=s_01 nick=试玩员 gear=melee_axe price=90 ok=true currency=110" "$LOG_DIR/server.log" && ok "服务端 SHOP_BUY ok currency=110" || bad "SHOP_BUY 行不符"
grep -q "SERVER\] COMBAT session=s_01 weapon=melee enemyId=e_01 killed=false" "$LOG_DIR/server.log" && ok "服务端 COMBAT melee 命中未杀" || bad "COMBAT melee 行不符"
grep -q "SERVER\] COMBAT session=s_01 weapon=ranged enemyId=e_01 killed=true" "$LOG_DIR/server.log" && ok "服务端 COMBAT ranged 第 4 发击杀" || bad "COMBAT ranged killed=true 行缺失"
KILL_CNT=$(grep -c "SERVER\] COMBAT session=s_01 weapon=ranged enemyId=e_01 killed=true" "$LOG_DIR/server.log")
[ "$KILL_CNT" = "1" ] && ok "击杀只发生 1 次（之后不再命中尸体）" || bad "击杀次数=$KILL_CNT"
grep -q "INTENT session=s_01 id=.* kind=heal ok=false reason=invalidState" "$LOG_DIR/server.log" && ok "服务端 heal 满血被拒 invalidState" || bad "heal 拒绝日志缺失"
grep -q "SERVER\] SETTLE session=s_01 .*total=0" "$LOG_DIR/server.log" && ok "关窗失败结算落账（total=0，不入账）" || bad "SETTLE 失败落账缺失"
! grep -qE "SCRIPT ERROR|Parse Error|\[SERVER\] AUDIT|SETTLE_ERROR|SETTLE_TIMEOUT|PERSIST_ERROR|PROFILE_ERROR|SHOP_ERROR" "$LOG_DIR/server.log" && ok "服务端无脚本错误/审计/落账错误" || bad "服务端日志有错误"
! grep -q "SERVER\] CREDIT " "$LOG_DIR/server.log" && ok "失败结算未触发 CREDIT（无入账）" || bad "失败结算不应 CREDIT"

# sqlite 落库
DB_CHECK=$(python - "$DB" <<'PY'
import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
econ = con.execute("SELECT currency, extractions, high_value_extractions FROM profile_economy WHERE nickname=?", ("试玩员",)).fetchone()
gear = [r[0] for r in con.execute("SELECT gear_id FROM profile_gear WHERE nickname=? ORDER BY gear_id", ("试玩员",)).fetchall()]
con.close()
print("econ=%s gear=%s" % (econ, gear))
ok = bool(econ) and econ[0] == 110 and "melee_axe" in gear and len(gear) == 6
sys.exit(0 if ok else 1)
PY
)
[ $? -eq 0 ] && ok "sqlite：钱包 110、装备 6 件含 melee_axe（$DB_CHECK）" || bad "sqlite 校验失败（$DB_CHECK）"

if kill -0 "$SERVER_PID" 2>/dev/null; then kill "$SERVER_PID" 2>/dev/null || true; fi
wait "$SERVER_PID" 2>/dev/null || true
SERVER_PID=""
echo "[RUNNER] SUMMARY pass=$PASS_N fail=$FAILED"
if [ "$FAILED" -eq 0 ]; then echo "[RUNNER] RESULT PASS"; exit 0; else echo "[RUNNER] RESULT FAIL (logs: $LOG_DIR)"; exit 1; fi
