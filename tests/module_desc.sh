#!/usr/bin/env bash
# 本地回归：验证事件驱动动态状态描述（ksud 多行 override.description 与 module.prop 单行回退）。
set -eu
cd "$(dirname "$0")/.."

tmp=$(mktemp -d)
cleanup() {
    rm -rf "$tmp"
}
trap cleanup EXIT

mkdir -p "$tmp/state" "$tmp/run"
cp module/module.prop "$tmp/module.prop"
sed -e 's|^STATEDIR=.*|STATEDIR="$MODDIR/state"|' -e 's|^RUNDIR=.*|RUNDIR="$MODDIR/run"|' \
    module/common.sh > "$tmp/common.sh"

MODDIR="$tmp"
. "$tmp/common.sh"
find_ksud() { return 1; }

failed=0
check() {
    local label=$1 got=$2 want=$3
    if [ "$got" = "$want" ]; then
        echo "ok: $label"
    else
        echo "FAIL: $label" >&2
        echo "  got : $got" >&2
        echo "  want: $want" >&2
        failed=1
    fi
}

get_desc() {
    grep -E '^description=' "$tmp/module.prop" | head -n 1 | cut -d= -f2-
}

# 1. 多行构造检查（②③④ 各占一行，无 ①）
cat > "$tmp/state/config.conf" <<'EOF'
DOZE_TRIM=1
DOZE_WATCH=1
BG_RESTRICT=1
AUTO_5G_FOLLOW_DATA=1
IDLE_4G_MODE=wifi_and_nodata
STOP_PERFETTO=1
STOP_MISIGHT=0
DISABLE_WIFI_SCAN=1
DISABLE_BLE_SCAN=0
ENABLE_MGLRU=1
# comment
com.example.a
com.example.a
com.example.b
com.dsharnessmobile.shell
EOF
cat > "$tmp/state/bg_restrict.list" <<'EOF'
com.bg.one
com.bg.two
com.bg.three
com.dsharnessmobile.shell
EOF
printf '%s\n' '闲时双4G(Wi-Fi)' > "$tmp/run/sim.desc"

expected_multiline="$(printf '%s\n%s\n%s' \
    '[网络: 闲时双4G(Wi-Fi)]' \
    '[Doze精简: 2 | 后台限制: 3]' \
    '[减负: Perfetto/Wi-Fi扫描关/MGLRU]')"
check "build_module_desc formats 3 lines without status prefix" "$(build_module_desc)" "$expected_multiline"

# 2. 无 ksud 时回退到 module.prop 单行写入且保留其余字段
update_module_desc
check "fallback single-line module.prop" \
    "$(get_desc)" \
    "[网络: 闲时双4G(Wi-Fi)] [Doze精简: 2 | 后台限制: 3] [减负: Perfetto/Wi-Fi扫描关/MGLRU]"
check "id preserved" "$(grep -E '^id=' "$tmp/module.prop")" "id=hyper_trim"
check "updateJson preserved" "$(grep -cE '^updateJson=' "$tmp/module.prop")" "1"

# 3. 回退模式内容无变化时不重写
inode_before="$(stat -c '%i' "$tmp/module.prop" 2>/dev/null || ls -i "$tmp/module.prop" | awk '{print $1}')"
update_module_desc
inode_after="$(stat -c '%i' "$tmp/module.prop" 2>/dev/null || ls -i "$tmp/module.prop" | awk '{print $1}')"
check "fallback unchanged desc skips rewrite" "$inode_after" "$inode_before"

# 4. 有 ksud 时优先写 -t override.description（真实多行）且内容不变不重复调用 set
cat > "$tmp/mock_ksud.sh" <<'SH'
#!/usr/bin/env sh
state="$MOCK_KSUD_STATE"
calls="$MOCK_KSUD_CALLS"
if [ "$1" = module ] && [ "$2" = config ]; then
    case "$3" in
        get)
            [ "$4" = override.description ] && [ -f "$state" ] && cat "$state"
            exit 0
            ;;
        set)
            echo "$KSU_MODULE:$*" >> "$calls"
            cat > "$state"
            exit 0
            ;;
    esac
fi
exit 1
SH
chmod +x "$tmp/mock_ksud.sh"
export MOCK_KSUD_STATE="$tmp/ksud.ovr"
export MOCK_KSUD_CALLS="$tmp/ksud.calls"
: > "$MOCK_KSUD_CALLS"
find_ksud() { echo "$tmp/mock_ksud.sh"; }

update_module_desc
check "ksud override preserves 3 lines" "$(cat "$MOCK_KSUD_STATE")" "$expected_multiline"
check "ksud set called with -t and KSU_MODULE" "$(cat "$MOCK_KSUD_CALLS")" "hyper_trim:module config set -t override.description --stdin"

update_module_desc
check "ksud unchanged desc skips second set" "$(wc -l < "$MOCK_KSUD_CALLS" | tr -d ' \t\r\n')" "1"

# 5. 全部关闭时的兜底文案
cat > "$tmp/state/config.conf" <<'EOF'
DOZE_TRIM=0
BG_RESTRICT=0
AUTO_5G_FOLLOW_DATA=0
STOP_PERFETTO=0
STOP_MISIGHT=0
DISABLE_WIFI_SCAN=0
DISABLE_BLE_SCAN=0
ENABLE_MGLRU=0
EOF
update_module_desc
check "all features disabled fallback" "$(cat "$MOCK_KSUD_STATE")" "[所有优化项均已关闭]"

# 6. 验证 sim_5g_follow.sh 写入 sim.desc 并联动刷新（使用 fallback 路径）
find_ksud() { return 1; }
cat > "$tmp/state/config.conf" <<'EOF'
DOZE_TRIM=0
DOZE_WATCH=0
BG_RESTRICT=0
AUTO_5G_FOLLOW_DATA=1
IDLE_4G_MODE=off
STOP_PERFETTO=1
STOP_MISIGHT=0
DISABLE_WIFI_SCAN=0
DISABLE_BLE_SCAN=0
ENABLE_MGLRU=0
EOF
cp module/sim_restore.sh "$tmp/sim_restore.sh"
sed -e 's|/system/bin/sh|sh|g' module/sim_5g_follow.sh > "$tmp/sim_5g_follow.sh"
cat >> "$tmp/common.sh" <<'SH'
find_busybox() { return 1; }
find_ksud() { return 1; }
cmd() {
    case "$1:$2" in
        settings:get)
            case "$4" in
                multi_sim_data_call) echo 2 ;;
                airplane_mode_on) echo 0 ;;
                *) echo 0 ;;
            esac
            ;;
        phone:set-allowed-network-types-for-users) return 0 ;;
    esac
}
dumpsys() {
    case "$1" in
        telephony.registry)
            echo 'mActiveDataSubId=2'
            echo 'mIsDataEnabled=true'
            ;;
        isub)
            echo 'SubscriptionInfoInternal: id=1 simSlotIndex=0 areUiccApplicationsEnabled=1 allowedNetworkTypesForReasons=user=528384 displayName=SIM1 carrierName=C1'
            echo 'SubscriptionInfoInternal: id=2 simSlotIndex=1 areUiccApplicationsEnabled=1 allowedNetworkTypesForReasons=user=4096 displayName=SIM2 carrierName=C2'
            ;;
    esac
}
SH
sh "$tmp/sim_5g_follow.sh" --now
check "sim sync writes dual-sim label" "$(cat "$tmp/run/sim.desc")" "卡2 5G·卡1 4G"
check "sim sync refreshes module.prop" "$(get_desc)" "[网络: 卡2 5G·卡1 4G] [减负: Perfetto]"

sh "$tmp/sim_5g_follow.sh" --restore
check "sim restore clears sim.desc" "$([ -f "$tmp/run/sim.desc" ] && echo present || echo absent)" "absent"

# 7. 验证 webui_api.sh doze-toggle 与 set-config 联动刷新
cat > "$tmp/service.sh" <<'SH'
exit 0
SH
cat > "$tmp/telemetry.sh" <<'SH'
exit 0
SH
sed -e 's|/system/bin/sh|sh|g' -e 's|/sys/|/nonexistent/|g' module/webui_api.sh > "$tmp/webui_api.sh"
cat >> "$tmp/common.sh" <<'SH'
getprop() { :; }
pidof() { return 1; }
SH
sh "$tmp/webui_api.sh" set-config DOZE_TRIM 1 >/dev/null
sh "$tmp/webui_api.sh" doze-toggle com.demo.app trim >/dev/null
check "webui doze-toggle refreshes desc" "$(get_desc)" "[网络: 5G跟随] [Doze精简: 1] [减负: Perfetto]"

[[ $failed == 0 ]] || exit 1
echo "PASS: dynamic module.prop description checks"
