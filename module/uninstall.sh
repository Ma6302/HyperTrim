#!/system/bin/sh
# HyperTrim 彻底无损卸载脚本（适配 KernelSU post-fs-data 早启卸载阶段）
MODDIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
STATEDIR="/data/adb/hyper_trim_state"
RUNDIR="/dev/.hyper_trim"

find_busybox() {
    for _bb in /data/adb/ksu/bin/busybox /data/adb/ap/bin/busybox /data/adb/magisk/busybox; do
        [ -x "$_bb" ] && { echo "$_bb"; return 0; }
    done
    command -v busybox 2>/dev/null || return 1
}

# 1. 停止所有由本模块拉起的常驻与后台进程（精确按 PID 结束，不误杀外部 ip monitor）
for _pf in "$RUNDIR/inotify.pid" "$RUNDIR/wifi_ip.pid" "$RUNDIR/wifi_watch.pid"; do
    if [ -f "$_pf" ]; then
        _pid="$(cat "$_pf" 2>/dev/null | tr -d ' \t\r\n')"
        [ -n "$_pid" ] && kill "$_pid" 2>/dev/null || true
    fi
done
pkill -f "inotifyd .*/hyper_trim/on_event.sh" 2>/dev/null || true
pkill -f "hyper_trim/wifi_watch.sh" 2>/dev/null || true
pkill -f "hyper_trim/sim_5g_follow.sh --worker" 2>/dev/null || true
pkill -f "hyper_trim/service.sh --doze-worker" 2>/dev/null || true
pkill -f "hyper_trim/telemetry.sh --misight-worker" 2>/dev/null || true

# 2. 在目录删除前，将所有原始备份与精简包名读入内存变量
SAVED_MASKS=""
[ -f "$STATEDIR/sim_masks.state" ] && SAVED_MASKS="$(cat "$STATEDIR/sim_masks.state" 2>/dev/null | tr -d '\r')"
SAVED_SMART=""
[ -f "$STATEDIR/smart_dual_sim.state" ] && SAVED_SMART="$(cat "$STATEDIR/smart_dual_sim.state" 2>/dev/null | tr -d '\r')"
SAVED_TELE=""
[ -f "$STATEDIR/telemetry.state" ] && SAVED_TELE="$(cat "$STATEDIR/telemetry.state" 2>/dev/null | tr -d '\r')"
SAVED_SCAN=""
[ -f "$STATEDIR/radio_scan.state" ] && SAVED_SCAN="$(cat "$STATEDIR/radio_scan.state" 2>/dev/null | tr -d '\r')"
SAVED_MGLRU=""
[ -f "$STATEDIR/mglru.state" ] && SAVED_MGLRU="$(cat "$STATEDIR/mglru.state" 2>/dev/null | tr -d '\r')"
SAVED_APPOPS=""
[ -f "$STATEDIR/appops_bg.state" ] && SAVED_APPOPS="$(cat "$STATEDIR/appops_bg.state" 2>/dev/null | tr -d '\r')"
SAVED_DOZE_PKGS=""
if [ -f "$STATEDIR/config.conf" ]; then
    SAVED_DOZE_PKGS="$(awk '
        {
            sub(/#.*/, "")
            gsub(/[ \t\r\n]/, "")
            if ($0 == "" || index($0, "=") > 0) next
            if (!seen[$0]++) print $0
        }
    ' "$STATEDIR/config.conf" 2>/dev/null)"
fi

# 3. 彻底清空运行态目录与外置持久化状态目录（零残留）
rm -rf "$RUNDIR" "$STATEDIR" /dev/.pudding_doze_trim /dev/.pudding_sim_lock /dev/.pudding_sim_dirty /dev/.pudding_sim_state

# 4. 自包含无损恢复逻辑（不依赖已删除的 $MODDIR 与 $STATEDIR，事后不留任何临时文件）
RESTORE_BODY="$(cat <<'__HYPER_TRIM_RESTORE_EOF__'
SAVED_MASKS="$1"
SAVED_SMART="$2"
SAVED_TELE="$3"
SAVED_SCAN="$4"
SAVED_APPOPS="$5"
SAVED_DOZE_PKGS="$6"
SAVED_MGLRU="$7"
NR_BIT=524288

wait_boot() {
    i=0
    while [ "$(getprop sys.boot_completed 2>/dev/null)" != "1" ] && [ "$i" -lt 120 ]; do
        sleep 2
        i=$((i + 1))
    done
    [ "$(getprop sys.boot_completed 2>/dev/null)" = "1" ]
}

wait_isub() {
    j=0
    while [ "$j" -lt 30 ]; do
        sims="$(dumpsys isub 2>/dev/null | grep 'SubscriptionInfoInternal:')"
        [ -n "$sims" ] && return 0
        sleep 2
        j=$((j + 1))
    done
    return 1
}

restore_telemetry() {
    [ -n "$SAVED_TELE" ] || return 0
    restart_misight=0
    while IFS='=' read -r k v; do
        k="$(printf '%s' "$k" | tr -d ' \t\r\n')"
        v="$(printf '%s' "$v" | tr -d '\r')"
        [ -z "$k" ] && continue
        if [ "$k" = "MISIGHT_STOPPED" ]; then
            [ "$v" = "1" ] && restart_misight=1
            continue
        fi
        if [ "$v" = "__UNSET__" ]; then
            if command -v resetprop >/dev/null 2>&1; then
                resetprop -d "$k" >/dev/null 2>&1 || setprop "$k" "" >/dev/null 2>&1 || true
            else
                setprop "$k" "" >/dev/null 2>&1 || true
            fi
        elif [ -n "$v" ]; then
            setprop "$k" "$v" >/dev/null 2>&1 || true
        fi
    done <<EOF
$SAVED_TELE
EOF
    if [ "$restart_misight" = "1" ] && [ -x /system_ext/bin/misight ]; then
        setprop ctl.start misight >/dev/null 2>&1 || true
    fi
}

restore_radio_scan() {
    [ -n "$SAVED_SCAN" ] || return 0
    while IFS='=' read -r k v; do
        k="$(printf '%s' "$k" | tr -d ' \t\r\n')"
        v="$(printf '%s' "$v" | tr -d ' \t\r\n')"
        [ -z "$k" ] && continue
        if [ "$v" = "__UNSET__" ]; then
            cmd settings delete global "$k" >/dev/null 2>&1 || true
        elif [ -n "$v" ]; then
            cmd settings put global "$k" "$v" >/dev/null 2>&1 || true
        fi
    done <<EOF
$SAVED_SCAN
EOF
}

restore_mglru() {
    [ -n "$SAVED_MGLRU" ] || return 0
    [ -w /sys/kernel/mm/lru_gen/enabled ] || return 0
    orig_en="$(printf '%s\n' "$SAVED_MGLRU" | grep -E '^orig_enabled=' | tail -n 1 | cut -d= -f2- | tr -d ' \t\r\n')"
    orig_ttl="$(printf '%s\n' "$SAVED_MGLRU" | grep -E '^orig_min_ttl_ms=' | tail -n 1 | cut -d= -f2- | tr -d ' \t\r\n')"
    if [ -n "$orig_en" ]; then
        case "$orig_en" in
            0|0x0|0x00|0x0000|n|N) printf 'n\n' > /sys/kernel/mm/lru_gen/enabled 2>/dev/null || true ;;
            *) printf '%s\n' "$orig_en" > /sys/kernel/mm/lru_gen/enabled 2>/dev/null || true ;;
        esac
    fi
    if [ -n "$orig_ttl" ] && [ -w /sys/kernel/mm/lru_gen/min_ttl_ms ]; then
        printf '%s\n' "$orig_ttl" > /sys/kernel/mm/lru_gen/min_ttl_ms 2>/dev/null || true
    fi
}

restore_appops_bg() {
    [ -n "$SAVED_APPOPS" ] || return 0
    while IFS='=' read -r p m; do
        p="$(printf '%s' "$p" | tr -d ' \t\r\n')"
        m="$(printf '%s' "$m" | tr -d ' \t\r\n')"
        [ -z "$p" ] || [ -z "$m" ] && continue
        cmd appops set "$p" RUN_ANY_IN_BACKGROUND "$m" >/dev/null 2>&1 || true
    done <<EOF
$SAVED_APPOPS
EOF
}

restore_doze_pkgs() {
    [ -n "$SAVED_DOZE_PKGS" ] || return 0
    while IFS= read -r p; do
        p="$(printf '%s' "$p" | tr -d ' \t\r\n')"
        [ -z "$p" ] && continue
        dumpsys deviceidle whitelist "+$p" >/dev/null 2>&1 || true
    done <<EOF
$SAVED_DOZE_PKGS
EOF
}

restore_smart() {
    [ -n "$SAVED_SMART" ] || return 0
    while IFS='=' read -r k v; do
        k="$(printf '%s' "$k" | tr -d ' \t\r\n')"
        v="$(printf '%s' "$v" | tr -d ' \t\r\n')"
        [ -z "$k" ] || [ -z "$v" ] && continue
        cmd settings put global "$k" "$v" >/dev/null 2>&1 || true
    done <<EOF
$SAVED_SMART
EOF
}

restore_sims_once() {
    sims="$(dumpsys isub 2>/dev/null | awk '
        /SubscriptionInfoInternal:/ {
            id=""; slot=""; enabled=""; mask=""
            if (match($0, /id=[0-9]+/)) id=substr($0, RSTART+3, RLENGTH-3)
            if (match($0, /simSlotIndex=[0-9]+/)) slot=substr($0, RSTART+13, RLENGTH-13)
            if (match($0, /areUiccApplicationsEnabled=[0-9]+/)) enabled=substr($0, RSTART+27, RLENGTH-27)
            if (match($0, /allowedNetworkTypesForReasons=[^ ]+/)) {
                reasons=substr($0, RSTART+30, RLENGTH-30)
                if (match(reasons, /(^|,)user=[0-9]+/)) {
                    um=substr(reasons, RSTART, RLENGTH)
                    sub(/^,?user=/, "", um)
                    mask=um
                }
            }
            if (id != "" && slot != "" && enabled != "0" && mask != "" && !(id in seen)) {
                seen[id]=1
                print id "|" slot "|" mask
            }
        }
    ')"
    [ -z "$sims" ] && return 1

    failed=0
    while IFS='|' read -r sid slot cur_mask; do
        [ -z "$sid" ] && continue
        orig="$(printf '%s\n' "$SAVED_MASKS" | grep -E "^${sid}=" | tail -n 1 | cut -d= -f2- | tr -d ' \t\r\n')"
        [ -z "$orig" ] && orig="$cur_mask"
        target="$(awk -v n="$orig" -v bit="$NR_BIT" 'BEGIN{
            cur = int(n / bit) % 2
            if (cur == 0) print n + bit
            else print n
        }')"
        if [ "$cur_mask" != "$target" ]; then
            bin="$(awk -v n="$target" 'BEGIN{
                if (n <= 0) { print "0"; exit }
                b=""
                while (n > 0) { b = (n % 2) b; n = int(n / 2) }
                print b
            }')"
            cmd phone set-allowed-network-types-for-users -s "$slot" "$bin" >/dev/null 2>&1 || failed=1
        fi
    done <<EOF
$sims
EOF
    return "$failed"
}

if [ "$(getprop sys.boot_completed 2>/dev/null)" != "1" ]; then
    wait_boot || { restore_telemetry; restore_mglru; exit 0; }
    sleep 5
fi
restore_telemetry
restore_radio_scan
restore_mglru
restore_appops_bg
restore_doze_pkgs
restore_smart
if wait_isub; then
    restore_sims_once || { sleep 8; restore_sims_once || true; }
fi
__HYPER_TRIM_RESTORE_EOF__
)"

if [ "$(getprop sys.boot_completed 2>/dev/null)" = "1" ]; then
    /system/bin/sh -c "$RESTORE_BODY" _ "$SAVED_MASKS" "$SAVED_SMART" "$SAVED_TELE" "$SAVED_SCAN" "$SAVED_APPOPS" "$SAVED_DOZE_PKGS" "$SAVED_MGLRU" >/dev/null 2>&1 || true
else
    BB="$(find_busybox)"
    if [ -n "$BB" ]; then
        nohup "$BB" setsid /system/bin/sh -c "$RESTORE_BODY" _ "$SAVED_MASKS" "$SAVED_SMART" "$SAVED_TELE" "$SAVED_SCAN" "$SAVED_APPOPS" "$SAVED_DOZE_PKGS" "$SAVED_MGLRU" </dev/null >/dev/null 2>&1 &
    else
        nohup /system/bin/sh -c "$RESTORE_BODY" _ "$SAVED_MASKS" "$SAVED_SMART" "$SAVED_TELE" "$SAVED_SCAN" "$SAVED_APPOPS" "$SAVED_DOZE_PKGS" "$SAVED_MGLRU" </dev/null >/dev/null 2>&1 &
    fi
fi
exit 0
