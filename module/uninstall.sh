#!/system/bin/sh
# HyperTrim 彻底无损卸载脚本（适配 KernelSU post-fs-data 早启卸载阶段；确认还原成功后再清理备份）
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

# 2. 仅清理运行态临时目录，持久化备份目录 $STATEDIR 保留至各项还原确认成功后逐项清除
rm -rf "$RUNDIR" /dev/.pudding_doze_trim /dev/.pudding_sim_lock /dev/.pudding_sim_dirty /dev/.pudding_sim_state

# 3. 自包含无损恢复逻辑（不依赖已删除的 $MODDIR；每项确认还原成功后删除对应备份，全部成功后移除 $STATEDIR）
RESTORE_BODY="$(cat <<'__HYPER_TRIM_RESTORE_EOF__'
STATEDIR="$1"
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

is_pkg_confirmed_uninstalled() {
    _p="$1"
    [ -n "$_p" ] || return 1
    pm path android >/dev/null 2>&1 || return 1
    ! pm path "$_p" >/dev/null 2>&1
}

write_or_remove_state() {
    _f="$1"
    _keep="$2"
    if [ -n "$_keep" ]; then
        printf '%s' "$_keep" > "$_f.tmp" 2>/dev/null && mv -f "$_f.tmp" "$_f"
        return 1
    fi
    rm -f "$_f"
    return 0
}

restore_telemetry() {
    _f="$STATEDIR/telemetry.state"
    [ -f "$_f" ] || return 0
    _keep=""
    restart_misight=0
    while IFS='=' read -r k v || [ -n "$k" ]; do
        k="$(printf '%s' "$k" | tr -d ' \t\r\n')"
        v="$(printf '%s' "$v" | tr -d '\r')"
        [ -z "$k" ] && continue
        if [ "$k" = "MISIGHT_STOPPED" ]; then
            [ "$v" = "1" ] && restart_misight=1
            continue
        fi
        if [ "$v" = "__UNSET__" ]; then
            if command -v resetprop >/dev/null 2>&1; then
                if ! resetprop -d "$k" >/dev/null 2>&1 && ! setprop "$k" "" >/dev/null 2>&1; then
                    _keep="${_keep}${k}=${v}
"
                fi
            elif ! setprop "$k" "" >/dev/null 2>&1; then
                _keep="${_keep}${k}=${v}
"
            fi
        elif [ -n "$v" ]; then
            if ! setprop "$k" "$v" >/dev/null 2>&1; then
                _keep="${_keep}${k}=${v}
"
            fi
        fi
    done < "$_f"
    if [ "$restart_misight" = "1" ] && [ -x /system_ext/bin/misight ]; then
        if ! setprop ctl.start misight >/dev/null 2>&1; then
            _keep="${_keep}MISIGHT_STOPPED=1
"
        fi
    fi
    write_or_remove_state "$_f" "$_keep"
}

restore_radio_scan() {
    _f="$STATEDIR/radio_scan.state"
    [ -f "$_f" ] || return 0
    _keep=""
    while IFS='=' read -r k v || [ -n "$k" ]; do
        k="$(printf '%s' "$k" | tr -d ' \t\r\n')"
        v="$(printf '%s' "$v" | tr -d ' \t\r\n')"
        [ -z "$k" ] && continue
        if [ "$v" = "__UNSET__" ]; then
            if ! cmd settings delete global "$k" >/dev/null 2>&1; then
                _keep="${_keep}${k}=${v}
"
            fi
        elif [ -n "$v" ]; then
            if ! cmd settings put global "$k" "$v" >/dev/null 2>&1; then
                _keep="${_keep}${k}=${v}
"
            fi
        fi
    done < "$_f"
    write_or_remove_state "$_f" "$_keep"
}

restore_mglru() {
    _f="$STATEDIR/mglru.state"
    [ -f "$_f" ] || return 0
    [ -e /sys/kernel/mm/lru_gen/enabled ] || { rm -f "$_f"; return 0; }
    orig_en="$(grep -E '^orig_enabled=' "$_f" 2>/dev/null | tail -n 1 | cut -d= -f2- | tr -d ' \t\r\n')"
    orig_ttl="$(grep -E '^orig_min_ttl_ms=' "$_f" 2>/dev/null | tail -n 1 | cut -d= -f2- | tr -d ' \t\r\n')"
    _ok=1
    if [ -n "$orig_en" ]; then
        if [ -w /sys/kernel/mm/lru_gen/enabled ]; then
            case "$orig_en" in
                0|0x0|0x00|0x0000|n|N)
                    printf 'n\n' > /sys/kernel/mm/lru_gen/enabled 2>/dev/null || printf '0\n' > /sys/kernel/mm/lru_gen/enabled 2>/dev/null || _ok=0
                    ;;
                *)
                    printf '%s\n' "$orig_en" > /sys/kernel/mm/lru_gen/enabled 2>/dev/null || _ok=0
                    ;;
            esac
        else
            _ok=0
        fi
    fi
    if [ -n "$orig_ttl" ] && [ -e /sys/kernel/mm/lru_gen/min_ttl_ms ]; then
        if [ -w /sys/kernel/mm/lru_gen/min_ttl_ms ]; then
            printf '%s\n' "$orig_ttl" > /sys/kernel/mm/lru_gen/min_ttl_ms 2>/dev/null || _ok=0
        else
            _ok=0
        fi
    fi
    [ "$_ok" -eq 1 ] && rm -f "$_f"
    [ "$_ok" -eq 1 ]
}

restore_appops_bg() {
    _f="$STATEDIR/appops_bg.state"
    [ -f "$_f" ] || return 0
    _keep=""
    while IFS='=' read -r p m || [ -n "$p" ]; do
        p="$(printf '%s' "$p" | tr -d ' \t\r\n')"
        m="$(printf '%s' "$m" | tr -d ' \t\r\n')"
        [ -z "$p" ] || [ -z "$m" ] && continue
        if ! cmd appops set "$p" RUN_ANY_IN_BACKGROUND "$m" >/dev/null 2>&1; then
            if ! is_pkg_confirmed_uninstalled "$p"; then
                _keep="${_keep}${p}=${m}
"
            fi
        fi
    done < "$_f"
    write_or_remove_state "$_f" "$_keep"
}

restore_doze_pkgs() {
    _f="$STATEDIR/config.conf"
    [ -f "$_f" ] || return 0
    _pkgs="$(awk '
        {
            sub(/#.*/, "")
            gsub(/[ \t\r\n]/, "")
            if ($0 == "" || index($0, "=") > 0) next
            if (!seen[$0]++) print $0
        }
    ' "$_f" 2>/dev/null)"
    _fail=0
    if [ -n "$_pkgs" ]; then
        while IFS= read -r p; do
            p="$(printf '%s' "$p" | tr -d ' \t\r\n')"
            [ -z "$p" ] && continue
            if ! dumpsys deviceidle whitelist "+$p" >/dev/null 2>&1; then
                if ! is_pkg_confirmed_uninstalled "$p"; then
                    _fail=1
                fi
            fi
        done <<EOF
$_pkgs
EOF
    fi
    if [ "$_fail" -eq 0 ]; then
        rm -f "$_f"
        return 0
    fi
    return 1
}

restore_smart() {
    _f="$STATEDIR/smart_dual_sim.state"
    [ -f "$_f" ] || return 0
    _keep=""
    while IFS='=' read -r k v || [ -n "$k" ]; do
        k="$(printf '%s' "$k" | tr -d ' \t\r\n')"
        v="$(printf '%s' "$v" | tr -d ' \t\r\n')"
        [ -z "$k" ] || [ -z "$v" ] && continue
        if ! cmd settings put global "$k" "$v" >/dev/null 2>&1; then
            _keep="${_keep}${k}=${v}
"
        fi
    done < "$_f"
    write_or_remove_state "$_f" "$_keep"
}

restore_sims_once() {
    _f="$STATEDIR/sim_masks.state"
    _saved_masks=""
    [ -f "$_f" ] && _saved_masks="$(cat "$_f" 2>/dev/null | tr -d '\r')"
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
        orig="$(printf '%s\n' "$_saved_masks" | grep -E "^${sid}=" | tail -n 1 | cut -d= -f2- | tr -d ' \t\r\n')"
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
    [ "$failed" -eq 0 ] && rm -f "$_f"
    return "$failed"
}

cleanup_state_dir() {
    [ -d "$STATEDIR" ] || return 0
    rm -rf "$STATEDIR/logs" "$STATEDIR/doze_seen.list" "$STATEDIR/bg_restrict.list"
    rmdir "$STATEDIR" 2>/dev/null || true
}

if [ "$(getprop sys.boot_completed 2>/dev/null)" != "1" ]; then
    wait_boot || { restore_telemetry; restore_mglru; cleanup_state_dir; exit 0; }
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
cleanup_state_dir
__HYPER_TRIM_RESTORE_EOF__
)"

if [ "$(getprop sys.boot_completed 2>/dev/null)" = "1" ]; then
    /system/bin/sh -c "$RESTORE_BODY" _ "$STATEDIR" >/dev/null 2>&1 || true
else
    BB="$(find_busybox)"
    if [ -n "$BB" ]; then
        nohup "$BB" setsid /system/bin/sh -c "$RESTORE_BODY" _ "$STATEDIR" </dev/null >/dev/null 2>&1 &
    else
        nohup /system/bin/sh -c "$RESTORE_BODY" _ "$STATEDIR" </dev/null >/dev/null 2>&1 &
    fi
fi
exit 0
