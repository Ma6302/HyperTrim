#!/system/bin/sh
# 零轮询后台采集、无线静默扫描与内核 MGLRU 内存回收
MODDIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
. "$MODDIR/common.sh"

TELE_STATE="$STATEDIR/telemetry.state"
SCAN_STATE="$STATEDIR/radio_scan.state"
MGLRU_STATE="$STATEDIR/mglru.state"
MGLRU_ENABLED_NODE="/sys/kernel/mm/lru_gen/enabled"
MGLRU_TTL_NODE="/sys/kernel/mm/lru_gen/min_ttl_ms"
LOG="$LOGDIR/telemetry.log"
TELE_LOCK="$RUNDIR/telemetry.lock"
MISIGHT_FUSE="$RUNDIR/misight.fuse"

log_msg() {
    log_line "$LOG" "$@"
}

has_misight() {
    [ -x /system_ext/bin/misight ]
}

has_mglru() {
    [ -r "$MGLRU_ENABLED_NODE" ] && [ -w "$MGLRU_ENABLED_NODE" ]
}

get_saved() {
    _k="$1"
    [ -f "$TELE_STATE" ] || return 1
    grep -E "^${_k}=" "$TELE_STATE" 2>/dev/null | tail -n 1 | cut -d= -f2- | tr -d '\r'
}

set_saved_once() {
    _k="$1"
    _v="$2"
    ensure_dirs
    touch "$TELE_STATE"
    grep -qE "^${_k}=" "$TELE_STATE" 2>/dev/null && return 0
    printf '%s=%s\n' "$_k" "$_v" >> "$TELE_STATE"
}

del_saved() {
    _k="$1"
    [ -f "$TELE_STATE" ] || return 0
    grep -vE "^${_k}=" "$TELE_STATE" > "$TELE_STATE.tmp" 2>/dev/null || : > "$TELE_STATE.tmp"
    mv -f "$TELE_STATE.tmp" "$TELE_STATE"
    [ -s "$TELE_STATE" ] || rm -f "$TELE_STATE"
}

save_prop_orig() {
    _prop="$1"
    _fallback="$2"
    _target="$3"
    grep -qE "^${_prop}=" "$TELE_STATE" 2>/dev/null && return 0
    _cur="$(getprop "$_prop" 2>/dev/null | tr -d '\r')"
    if [ -z "$_cur" ]; then
        set_saved_once "$_prop" "__UNSET__"
    elif [ "$_cur" = "$_target" ]; then
        # 防自污染：若当前已是模块目标值，写入兜底原值
        set_saved_once "$_prop" "$_fallback"
    else
        set_saved_once "$_prop" "$_cur"
    fi
}

restore_one_prop() {
    _prop="$1"
    _orig="$(get_saved "$_prop")"
    [ -n "$_orig" ] || return 0
    if [ "$_orig" = "__UNSET__" ]; then
        if command -v resetprop >/dev/null 2>&1; then
            if resetprop -d "$_prop" >/dev/null 2>&1 || setprop "$_prop" "" >/dev/null 2>&1; then
                del_saved "$_prop"
                log_msg "[restore] prop $_prop -> (unset)"
                return 0
            fi
        elif setprop "$_prop" "" >/dev/null 2>&1; then
            del_saved "$_prop"
            log_msg "[restore] prop $_prop -> (unset)"
            return 0
        fi
        log_msg "[restore-fail] prop $_prop -> (unset) failed; backup kept"
        return 1
    else
        if setprop "$_prop" "$_orig" >/dev/null 2>&1; then
            del_saved "$_prop"
            log_msg "[restore] prop $_prop -> $_orig"
            return 0
        fi
        log_msg "[restore-fail] prop $_prop -> $_orig failed; backup kept"
        return 1
    fi
}

apply_perfetto() {
    _reason="$1"
    if [ "$(get_conf STOP_PERFETTO 1)" = "1" ]; then
        save_prop_orig "persist.traced.enable" "1" "0"
        _cur="$(getprop persist.traced.enable 2>/dev/null | tr -d ' \t\r\n')"
        if [ "$_cur" != "0" ]; then
            if setprop persist.traced.enable 0 >/dev/null 2>&1; then
                log_msg "[$_reason] perfetto: persist.traced.enable ${_cur:-unset} -> 0"
            fi
        fi
    else
        restore_one_prop "persist.traced.enable"
    fi
}

apply_misight() {
    _reason="$1"
    has_misight || return 0
    if [ "$(get_conf STOP_MISIGHT 1)" = "1" ]; then
        save_prop_orig "persist.sys.misight.detectswtich" "1" "0"
        save_prop_orig "persist.sys.perfdebug.monitor.enable" "1" "0"
        save_prop_orig "persist.log.tag.misight" "I" "W"
        set_saved_once "MISIGHT_STOPPED" "1"

        _c1="$(getprop persist.sys.misight.detectswtich 2>/dev/null | tr -d ' \t\r\n')"
        [ "$_c1" != "0" ] && setprop persist.sys.misight.detectswtich 0 >/dev/null 2>&1 && log_msg "[$_reason] misight: detectswtich $_c1 -> 0"

        _c2="$(getprop persist.sys.perfdebug.monitor.enable 2>/dev/null | tr -d ' \t\r\n')"
        [ "$_c2" != "0" ] && setprop persist.sys.perfdebug.monitor.enable 0 >/dev/null 2>&1 && log_msg "[$_reason] misight: perfdebug.monitor $_c2 -> 0"

        _c3="$(getprop persist.log.tag.misight 2>/dev/null | tr -d ' \t\r\n')"
        [ "$_c3" != "W" ] && setprop persist.log.tag.misight W >/dev/null 2>&1 && log_msg "[$_reason] misight: log.tag $_c3 -> W"

        if pidof misight >/dev/null 2>&1; then
            setprop ctl.stop misight >/dev/null 2>&1 || true
            log_msg "[$_reason] misight: ctl.stop issued"
        fi
    else
        if [ "$(get_saved MISIGHT_STOPPED)" = "1" ]; then
            _ms_rc=0
            restore_one_prop "persist.log.tag.misight" || _ms_rc=1
            restore_one_prop "persist.sys.perfdebug.monitor.enable" || _ms_rc=1
            restore_one_prop "persist.sys.misight.detectswtich" || _ms_rc=1
            if setprop ctl.start misight >/dev/null 2>&1; then
                del_saved "MISIGHT_STOPPED"
                log_msg "[restore] misight: ctl.start issued"
            else
                log_msg "[restore-fail] misight: ctl.start failed; backup kept"
                _ms_rc=1
            fi
            return "$_ms_rc"
        fi
    fi
}

get_scan_saved() {
    _k="$1"
    [ -f "$SCAN_STATE" ] || return 1
    grep -E "^${_k}=" "$SCAN_STATE" 2>/dev/null | tail -n 1 | cut -d= -f2- | tr -d ' \t\r\n'
}

set_scan_saved_once() {
    _k="$1"
    _v="$2"
    ensure_dirs
    touch "$SCAN_STATE"
    grep -qE "^${_k}=" "$SCAN_STATE" 2>/dev/null && return 0
    printf '%s=%s\n' "$_k" "$_v" >> "$SCAN_STATE"
}

del_scan_saved() {
    _k="$1"
    [ -f "$SCAN_STATE" ] || return 0
    grep -vE "^${_k}=" "$SCAN_STATE" > "$SCAN_STATE.tmp" 2>/dev/null || : > "$SCAN_STATE.tmp"
    mv -f "$SCAN_STATE.tmp" "$SCAN_STATE"
    [ -s "$SCAN_STATE" ] || rm -f "$SCAN_STATE"
}

save_setting_orig() {
    _key="$1"
    _fallback="$2"
    _target="$3"
    grep -qE "^${_key}=" "$SCAN_STATE" 2>/dev/null && return 0
    _cur="$(cmd settings get global "$_key" 2>/dev/null | tr -d ' \t\r\n')"
    if [ -z "$_cur" ] || [ "$_cur" = "null" ]; then
        set_scan_saved_once "$_key" "__UNSET__"
    elif [ "$_cur" = "$_target" ]; then
        set_scan_saved_once "$_key" "$_fallback"
    else
        set_scan_saved_once "$_key" "$_cur"
    fi
}

restore_one_setting() {
    _key="$1"
    _orig="$(get_scan_saved "$_key")"
    [ -n "$_orig" ] || return 0
    if [ "$_orig" = "__UNSET__" ]; then
        if cmd settings delete global "$_key" >/dev/null 2>&1; then
            del_scan_saved "$_key"
            log_msg "[restore] setting global.$_key -> (deleted)"
            return 0
        fi
        log_msg "[restore-fail] setting global.$_key -> (deleted) failed; backup kept"
        return 1
    else
        if cmd settings put global "$_key" "$_orig" >/dev/null 2>&1; then
            del_scan_saved "$_key"
            log_msg "[restore] setting global.$_key -> $_orig"
            return 0
        fi
        log_msg "[restore-fail] setting global.$_key -> $_orig failed; backup kept"
        return 1
    fi
}

apply_radio_scan() {
    _reason="${1:-run}"
    [ -f "$MODDIR/disable" ] && return 0
    ensure_dirs

    if [ "$(get_conf DISABLE_WIFI_SCAN 0)" = "1" ]; then
        save_setting_orig "wifi_scan_always_enabled" "1" "0"
        _cur="$(cmd settings get global wifi_scan_always_enabled 2>/dev/null | tr -d ' \t\r\n')"
        if [ "$_cur" != "0" ]; then
            if cmd settings put global wifi_scan_always_enabled 0 >/dev/null 2>&1; then
                log_msg "[$_reason] radio_scan: global.wifi_scan_always_enabled ${_cur:-null} -> 0"
            fi
        fi
    else
        restore_one_setting "wifi_scan_always_enabled"
    fi

    if [ "$(get_conf DISABLE_BLE_SCAN 0)" = "1" ]; then
        save_setting_orig "ble_scan_always_enabled" "1" "0"
        _cur="$(cmd settings get global ble_scan_always_enabled 2>/dev/null | tr -d ' \t\r\n')"
        if [ "$_cur" != "0" ]; then
            if cmd settings put global ble_scan_always_enabled 0 >/dev/null 2>&1; then
                log_msg "[$_reason] radio_scan: global.ble_scan_always_enabled ${_cur:-null} -> 0"
            fi
        fi
    else
        restore_one_setting "ble_scan_always_enabled"
    fi
}

get_mglru_saved() {
    _k="$1"
    [ -f "$MGLRU_STATE" ] || return 1
    grep -E "^${_k}=" "$MGLRU_STATE" 2>/dev/null | tail -n 1 | cut -d= -f2- | tr -d ' \t\r\n'
}

set_mglru_saved_once() {
    _k="$1"
    _v="$2"
    ensure_dirs
    touch "$MGLRU_STATE"
    grep -qE "^${_k}=" "$MGLRU_STATE" 2>/dev/null && return 0
    printf '%s=%s\n' "$_k" "$_v" >> "$MGLRU_STATE"
}

restore_mglru() {
    [ -f "$MGLRU_STATE" ] || return 0
    [ -e "$MGLRU_ENABLED_NODE" ] || { rm -f "$MGLRU_STATE"; return 0; }

    _orig_en="$(get_mglru_saved orig_enabled)"
    _orig_ttl="$(get_mglru_saved orig_min_ttl_ms)"
    _ok=1

    if [ -n "$_orig_en" ]; then
        if [ -w "$MGLRU_ENABLED_NODE" ]; then
            if is_mglru_zero_val "$_orig_en"; then
                printf 'n\n' > "$MGLRU_ENABLED_NODE" 2>/dev/null || printf '0\n' > "$MGLRU_ENABLED_NODE" 2>/dev/null || _ok=0
            else
                printf '%s\n' "$_orig_en" > "$MGLRU_ENABLED_NODE" 2>/dev/null || _ok=0
            fi
        else
            _ok=0
        fi
    fi
    if [ -n "$_orig_ttl" ] && [ -e "$MGLRU_TTL_NODE" ]; then
        if [ -w "$MGLRU_TTL_NODE" ]; then
            printf '%s\n' "$_orig_ttl" > "$MGLRU_TTL_NODE" 2>/dev/null || _ok=0
        else
            _ok=0
        fi
    fi

    _now_en="$(cat "$MGLRU_ENABLED_NODE" 2>/dev/null | tr -d ' \t\r\n')"
    _now_ttl="$(cat "$MGLRU_TTL_NODE" 2>/dev/null | tr -d ' \t\r\n')"
    if [ "$_ok" -eq 1 ]; then
        rm -f "$MGLRU_STATE"
        log_msg "[restore] mglru: enabled -> ${_now_en:-unknown}, min_ttl_ms -> ${_now_ttl:-n/a}"
        return 0
    fi
    log_msg "[restore-fail] mglru: failed to restore (target enabled=${_orig_en:-n/a} ttl=${_orig_ttl:-n/a}, now enabled=${_now_en:-unknown} ttl=${_now_ttl:-n/a}; backup kept)"
    return 1
}

apply_mglru() {
    _reason="${1:-run}"
    [ -f "$MODDIR/disable" ] && return 0
    has_mglru || return 0
    ensure_dirs

    if [ "$(get_conf ENABLE_MGLRU 0)" = "1" ]; then
        _cur_en="$(cat "$MGLRU_ENABLED_NODE" 2>/dev/null | tr -d ' \t\r\n')"
        _cur_ttl=""
        [ -r "$MGLRU_TTL_NODE" ] && _cur_ttl="$(cat "$MGLRU_TTL_NODE" 2>/dev/null | tr -d ' \t\r\n')"

        set_mglru_saved_once "orig_enabled" "${_cur_en:-0x0000}"
        [ -n "$_cur_ttl" ] && set_mglru_saved_once "orig_min_ttl_ms" "$_cur_ttl"

        _target_ttl="$(get_conf MGLRU_MIN_TTL_MS 1000)"
        is_uint_range "$_target_ttl" 0 60000 || _target_ttl=1000

        _changed=0
        if ! is_mglru_enabled_val "$_cur_en"; then
            if printf 'y\n' > "$MGLRU_ENABLED_NODE" 2>/dev/null; then
                _changed=1
            fi
        fi
        if [ -w "$MGLRU_TTL_NODE" ] && [ "$_cur_ttl" != "$_target_ttl" ]; then
            if printf '%s\n' "$_target_ttl" > "$MGLRU_TTL_NODE" 2>/dev/null; then
                _changed=1
            fi
        fi

        if [ "$_changed" -eq 1 ]; then
            _new_en="$(cat "$MGLRU_ENABLED_NODE" 2>/dev/null | tr -d ' \t\r\n')"
            _new_ttl="$(cat "$MGLRU_TTL_NODE" 2>/dev/null | tr -d ' \t\r\n')"
            log_msg "[$_reason] mglru: enabled ${_cur_en:-unknown} -> ${_new_en:-unknown}, min_ttl_ms ${_cur_ttl:-n/a} -> ${_new_ttl:-n/a}"
        fi
    else
        restore_mglru
    fi
}

apply_all() {
    _reason="${1:-run}"
    [ -f "$MODDIR/disable" ] && return 0
    ensure_dirs
    apply_perfetto "$_reason"
    apply_misight "$_reason"
    apply_radio_scan "$_reason"
    apply_mglru "$_reason"
}

restore_all() {
    _rc=0
    if [ -f "$TELE_STATE" ]; then
        restore_one_prop "persist.traced.enable" || _rc=1
        restore_one_prop "persist.log.tag.misight" || _rc=1
        restore_one_prop "persist.sys.perfdebug.monitor.enable" || _rc=1
        restore_one_prop "persist.sys.misight.detectswtich" || _rc=1
        if [ "$(get_saved MISIGHT_STOPPED)" = "1" ]; then
            if ! has_misight || setprop ctl.start misight >/dev/null 2>&1; then
                del_saved "MISIGHT_STOPPED"
                has_misight && log_msg "[restore] misight: ctl.start issued"
            else
                log_msg "[restore-fail] misight: ctl.start failed; backup kept"
                _rc=1
            fi
        fi
    fi
    if [ -f "$SCAN_STATE" ]; then
        restore_one_setting "wifi_scan_always_enabled" || _rc=1
        restore_one_setting "ble_scan_always_enabled" || _rc=1
    fi
    restore_mglru || _rc=1
    return "$_rc"
}

run_misight_worker_locked() {
    [ -f "$MODDIR/disable" ] && return 0
    [ "$(get_conf STOP_MISIGHT 1)" = "1" ] || return 0
    has_misight || return 0

    now="$(date +%s)"
    w_start=0
    w_cnt=0
    if [ -f "$MISIGHT_FUSE" ]; then
        read -r w_start w_cnt < "$MISIGHT_FUSE" 2>/dev/null || true
    fi
    is_uint "$w_start" || w_start=0
    is_uint "$w_cnt" || w_cnt=0

    # 防与系统拉起形成循环：10 分钟内触发 >=3 次则熔断冷却 30 分钟
    if [ "$w_cnt" -ge 3 ] && [ $((now - w_start)) -lt 1800 ]; then
        log_msg "[watch] misight fuse cooldown active (cnt=$w_cnt), skip"
        return 0
    fi
    if [ "$w_start" -eq 0 ] || [ $((now - w_start)) -ge 600 ]; then
        w_start="$now"
        w_cnt=0
    fi

    sleep 2
    [ -f "$MODDIR/disable" ] && return 0
    [ "$(get_conf STOP_MISIGHT 1)" = "1" ] || return 0
    if pidof misight >/dev/null 2>&1; then
        w_cnt=$((w_cnt + 1))
        printf '%s %s\n' "$w_start" "$w_cnt" > "$MISIGHT_FUSE"
        apply_misight "watch"
    fi
}

run_with_lock() {
    ensure_dirs
    BB="$(find_busybox)"
    if [ -n "$BB" ]; then
        "$BB" flock "$TELE_LOCK" /system/bin/sh "$MODDIR/telemetry.sh" "$@"
    else
        /system/bin/sh "$MODDIR/telemetry.sh" "$@"
    fi
}

case "$1" in
    --apply|--now|--boot)
        run_with_lock --_apply "${2:-${1#--}}"
        ;;
    --apply-scan)
        run_with_lock --_apply-scan "${2:-manual}"
        ;;
    --apply-mglru)
        run_with_lock --_apply-mglru "${2:-manual}"
        ;;
    --_apply)
        apply_all "${2:-run}"
        ;;
    --_apply-scan)
        apply_radio_scan "${2:-manual}"
        ;;
    --_apply-mglru)
        apply_mglru "${2:-manual}"
        ;;
    --restore)
        run_with_lock --_restore
        ;;
    --_restore)
        restore_all
        ;;
    --misight-event)
        [ -f "$MODDIR/disable" ] && exit 0
        [ "$(get_conf STOP_MISIGHT 1)" = "1" ] || exit 0
        has_misight || exit 0
        nohup /system/bin/sh "$MODDIR/telemetry.sh" --misight-worker </dev/null >/dev/null 2>&1 &
        ;;
    --misight-worker)
        ensure_dirs
        BB="$(find_busybox)" || exit 0
        exec "$BB" flock -n "$TELE_LOCK" /system/bin/sh "$MODDIR/telemetry.sh" --misight-worker-locked
        ;;
    --misight-worker-locked)
        run_misight_worker_locked
        exit 0
        ;;
    *)
        run_with_lock --_apply run
        ;;
esac
