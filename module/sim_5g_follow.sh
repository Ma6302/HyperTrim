#!/system/bin/sh
# 上网卡 5G 跟随 + 智能双卡无损联动 + 闲时/Wi-Fi 双卡 4G (零轮询事件驱动)
MODDIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
. "$MODDIR/common.sh"
. "$MODDIR/sim_restore.sh" || exit 1

STATE="$STATEDIR/sim_masks.state"
SMART_STATE="$STATEDIR/smart_dual_sim.state"
LOG="$LOGDIR/sim_5g.log"
LOCK="$RUNDIR/sim.lock"
DIRTY="$RUNDIR/sim.dirty"
LAST_STATE="$RUNDIR/sim.state"
NR_BIT=524288
SMART_KEYS="smart_dual_sim dual_mobile_data application_dual_mobile_data vice_slot_volte_data_enabled"

log_msg() {
    log_line "$LOG" "$@"
}

set_sim_desc_label() {
    _label="$1"
    [ -n "$_label" ] || return 0
    if [ -n "${SIM_DESC_FILE:-}" ] && [ -d "${RUNDIR:-}" ]; then
        _prev_label=""
        [ -f "$SIM_DESC_FILE" ] && _prev_label="$(cat "$SIM_DESC_FILE" 2>/dev/null | tr -d '\r\n')"
        if [ "$_prev_label" != "$_label" ]; then
            printf '%s\n' "$_label" > "$SIM_DESC_FILE.tmp" 2>/dev/null && mv -f "$SIM_DESC_FILE.tmp" "$SIM_DESC_FILE"
        fi
    fi
    type update_module_desc >/dev/null 2>&1 && update_module_desc || true
}

set_nr() {
    awk -v n="$1" -v bit="$NR_BIT" -v want="$2" 'BEGIN{
        cur = int(n / bit) % 2
        if (want == 1 && cur == 0) print n + bit
        else if (want == 0 && cur == 1) print n - bit
        else print n
    }'
}

get_saved_val() {
    _file="$1"
    _key="$2"
    [ -f "$_file" ] || return 1
    grep -E "^${_key}=" "$_file" 2>/dev/null | tail -n 1 | cut -d= -f2- | tr -d ' \t\r\n'
}

save_orig_mask() {
    _sid="$1"
    _mask="$2"
    valid_sim_mask "$_mask" || return 1
    ensure_dirs
    _existing=""
    if [ -f "$STATE" ]; then
        _existing="$(cat "$STATE")" || return 1
        while IFS= read -r _entry; do
            case "$_entry" in
                "$_sid="*) valid_sim_mask "${_entry#*=}"; return $? ;;
            esac
        done <<EOF
$_existing
EOF
    fi
    # 原子追加；旧文件即使缺少末尾换行，也不能与新订阅拼成同一行。
    {
        if [ -n "$_existing" ]; then printf '%s\n' "$_existing" || return 1; fi
        printf '%s=%s\n' "$_sid" "$_mask"
    } > "$STATE.tmp" && mv -f "$STATE.tmp" "$STATE"
}

apply_smart_dual_sim() {
    [ "$(get_conf DISABLE_SMART_DUAL_SIM 1)" = "1" ] || return 0
    _reason="$1"
    ensure_dirs
    for _k in $SMART_KEYS; do
        _cur="$(cmd settings get global "$_k" 2>/dev/null | tr -d ' \t\r\n')"
        if [ "$_cur" = "1" ]; then
            touch "$SMART_STATE"
            if ! grep -qE "^${_k}=" "$SMART_STATE" 2>/dev/null; then
                echo "${_k}=${_cur}" >> "$SMART_STATE"
            fi
            if cmd settings put global "$_k" 0 >/dev/null 2>&1; then
                log_msg "[$_reason] smart_dual_sim: global.$_k 1 -> 0"
            fi
        fi
    done
}

restore_smart_dual_sim() {
    [ -f "$SMART_STATE" ] || return 0
    _keep=""
    _rc=0
    while IFS='=' read -r _k _v || [ -n "$_k" ]; do
        _k="$(printf '%s' "$_k" | tr -d ' \t\r\n')"
        _v="$(printf '%s' "$_v" | tr -d ' \t\r\n')"
        [ -z "$_k" ] || [ -z "$_v" ] && continue
        if cmd settings put global "$_k" "$_v" </dev/null >/dev/null 2>&1; then
            log_msg "[restore] smart_dual_sim: global.$_k -> $_v"
        else
            log_msg "[restore-fail] smart_dual_sim: global.$_k -> $_v failed; backup kept"
            _keep="${_keep}${_k}=${_v}
"
            _rc=1
        fi
    done < "$SMART_STATE"
    if [ -n "$_keep" ]; then
        printf '%s' "$_keep" > "$SMART_STATE.tmp" 2>/dev/null && mv -f "$SMART_STATE.tmp" "$SMART_STATE"
    else
        rm -f "$SMART_STATE"
    fi
    return "$_rc"
}

is_wifi_connected() {
    dumpsys connectivity 2>/dev/null | awk '
        BEGIN { defnet=""; found=0 }
        /Active default network:/ {
            if (match($0, /[0-9]+/)) defnet=substr($0, RSTART, RLENGTH)
        }
        defnet != "" && index($0, "NetworkAgentInfo{network{" defnet "}") > 0 {
            found=1
            if ($0 ~ /Transports: WIFI/ || $0 ~ /ni\{WIFI CONNECTED/) print 1
            else print 0
            exit
        }
        END { if (!found) print 0 }
    '
}

# 原始状态快照: sub:airplane:mobile_data:wifi
get_raw_state() {
    _mode="$(get_conf IDLE_4G_MODE off)"
    _rsub="$(cmd settings get global multi_sim_data_call 2>/dev/null | tr -d ' \t\r\n')"
    _rap="$(cmd settings get global airplane_mode_on 2>/dev/null | tr -d ' \t\r\n')"
    _rmd="x"
    _rwifi="x"
    case "$_mode" in
        nodata)
            _rmd="$(get_mobile_data_enabled)"
            ;;
        wifi_and_nodata)
            _rmd="$(get_mobile_data_enabled)"
            _rwifi="$(is_wifi_connected)"
            ;;
    esac
    echo "${_rsub}:${_rap}:${_rmd}:${_rwifi}"
}

should_idle_both_4g() {
    _mode="$1"
    _md="$2"
    _wf="$3"
    case "$_mode" in
        nodata)
            [ "$_md" = "0" ] && return 0
            ;;
        wifi_and_nodata)
            [ "$_md" = "0" ] || [ "$_wf" = "1" ] && return 0
            ;;
    esac
    return 1
}

is_in_call() {
    dumpsys telephony.registry 2>/dev/null | grep -qE 'mCallState=[12]'
}

# 读取真实生效的上网卡；通话期间优先信任用户首选数据卡，避免临时借网把 5G/4G 写反
get_active_data_sub() {
    _pref="$(cmd settings get global multi_sim_data_call 2>/dev/null | tr -d ' \t\r\n')"
    if is_in_call && is_uint "$_pref" && [ "$_pref" -gt 0 ]; then
        echo "$_pref"
        return 0
    fi
    _sub="$(dumpsys telephony.registry 2>/dev/null | grep -m1 'mActiveDataSubId=' | sed 's/.*mActiveDataSubId=//; s/[^0-9-].*//')"
    if [ -z "$_sub" ] || [ "$_sub" = "-1" ]; then
        _sub="$_pref"
    fi
    echo "$_sub"
}

apply_sync() {
    reason="$1"
    allow_retry="${2:-1}"
    [ -f "$MODDIR/disable" ] && return 0
    [ "$(get_conf AUTO_5G_FOLLOW_DATA 1)" = "1" ] || return 0

    ensure_dirs
    idle_mode="$(get_conf IDLE_4G_MODE off)"
    raw_now="$(get_raw_state)"
    IFS=':' read -r _s_sub ap_now md_now wifi_now <<EOF
$raw_now
EOF

    # 飞行模式下跳过 modem 调用，仅更新状态缓存以便退出飞行模式时检测 1->0
    if [ "$ap_now" = "1" ]; then
        echo "$raw_now" > "$LAST_STATE"
        set_sim_desc_label "飞行模式"
        return 0
    fi

    # 通话中跳过自动切网，防止 VoNR/VoLTE 期间修改基带掩码引发掉话或断音
    if [ "$reason" != "manual" ] && [ "$reason" != "manual:retry" ] && is_in_call; then
        log_msg "[$reason] active call detected, deferring modem mask change"
        return 0
    fi

    active_sub="$(get_active_data_sub)"
    if [ -z "$active_sub" ] || [ "$active_sub" = "-1" ] || [ "$active_sub" = "null" ]; then
        return 1
    fi

    sims="$(read_active_sims)"
    [ -z "$sims" ] && return 1
    cnt="$(printf '%s\n' "$sims" | wc -l | tr -d ' \t\r\n')"
    [ "$cnt" -lt 1 ] && return 1

    # 双卡场景下同步处理智能双卡开关（单卡不动）
    if [ "$cnt" -ge 2 ]; then
        apply_smart_dual_sim "$reason"
    fi

    both_4g=0
    if should_idle_both_4g "$idle_mode" "$md_now" "$wifi_now"; then
        both_4g=1
    fi

    failed=0
    active_slot=""
    while IFS='|' read -r sid slot cur_mask name; do
        [ -z "$sid" ] && continue
        [ "$sid" = "$active_sub" ] && active_slot="$slot"
        orig="$(get_saved_val "$STATE" "$sid")"
        if [ -z "$orig" ]; then
            if ! save_orig_mask "$sid" "$cur_mask"; then
                log_msg "[$reason] backup failed sub=$sid; skipping modem change"
                failed=1
                continue
            fi
            orig="$cur_mask"
        fi
        valid_sim_mask "$orig" || { failed=1; continue; }

        if [ "$both_4g" -eq 1 ]; then
            want_nr=0
            role="IDLE->4G"
        elif [ "$cnt" -eq 1 ] || [ "$sid" = "$active_sub" ]; then
            want_nr=1
            role="DATA->5G"
        else
            want_nr=0
            role="STANDBY->4G"
        fi

        target="$(set_nr "$orig" "$want_nr")"
        if [ "$cur_mask" != "$target" ]; then
            bin="$(dec_to_bin "$target")"
            _err="$(cmd phone set-allowed-network-types-for-users -s "$slot" "$bin" 2>&1)"
            if [ $? -eq 0 ]; then
                log_msg "[$reason] slot=$slot sub=$sid ($name) $role mask $cur_mask -> $target (bin=$bin)"
            else
                _err_one="$(printf '%s' "$_err" | tr '\r\n' ' ' | cut -c1-160)"
                log_msg "[$reason] FAILED slot=$slot sub=$sid ($name) $role target=$target err=${_err_one:-unknown}"
                failed=1
            fi
        fi
    done <<EOF
$sims
EOF

    if [ "$failed" -ne 0 ]; then
        if [ "$allow_retry" = "1" ]; then
            log_msg "[$reason] modem busy, retrying in 5s"
            sleep 5
            apply_sync "${reason}:retry" 0
            return $?
        fi
        return 1
    fi

    echo "$raw_now" > "$LAST_STATE"
    _sim_label=""
    if [ "$both_4g" -eq 1 ]; then
        if [ "$md_now" = "0" ]; then
            _idle_why="无数据"
        else
            _idle_why="Wi-Fi"
        fi
        if [ "$cnt" -ge 2 ]; then
            _sim_label="闲时双4G(${_idle_why})"
        else
            _sim_label="闲时4G(${_idle_why})"
        fi
    elif [ "$cnt" -eq 1 ]; then
        _sim_label="单卡 5G"
    elif [ "$cnt" -eq 2 ] && [ -n "$active_slot" ]; then
        if [ "$active_slot" = "0" ]; then
            _sim_label="卡1 5G·卡2 4G"
        else
            _sim_label="卡2 5G·卡1 4G"
        fi
    elif [ -n "$active_slot" ]; then
        _sim_label="卡$((active_slot + 1)) 5G"
    fi
    set_sim_desc_label "$_sim_label"
    return 0
}

restore_all() {
    _restore_rc=0
    restore_sims_once || _restore_rc=1
    restore_smart_dual_sim || _restore_rc=1
    rm -f "$LAST_STATE" "$DIRTY" ${SIM_DESC_FILE:+"$SIM_DESC_FILE"}
    type update_module_desc >/dev/null 2>&1 && update_module_desc || true
    return "$_restore_rc"
}

run_with_lock() {
    ensure_dirs
    BB="$(find_busybox)"
    if [ -n "$BB" ]; then
        "$BB" flock "$LOCK" /system/bin/sh "$MODDIR/sim_5g_follow.sh" "$@"
    else
        /system/bin/sh "$MODDIR/sim_5g_follow.sh" "$@"
    fi
}

run_worker_locked() {
    deb="$(get_conf SIM_DEBOUNCE_SEC 3)"
    is_uint_range "$deb" 1 30 || deb=3
    wifi_deb="$(get_conf WIFI_4G_DEBOUNCE_SEC 10)"
    is_uint_range "$wifi_deb" 3 60 || wifi_deb=10
    idle_mode="$(get_conf IDLE_4G_MODE off)"

    while [ -f "$DIRTY" ]; do
        rm -f "$DIRTY"
        prev="$(cat "$LAST_STATE" 2>/dev/null | tr -d ' \t\r\n')"
        IFS=':' read -r prev_sub prev_ap prev_md prev_wifi <<EOF
$prev
EOF

        now_raw="$(get_raw_state)"
        IFS=':' read -r now_sub now_ap now_md now_wifi <<EOF
$now_raw
EOF

        # 不对称防抖：退飞行模式多等 2s；连上 Wi-Fi 准备降 4G 等 wifi_deb(默认10s)防闪断；其余快切 deb(默认3s)
        waited_wifi=0
        if [ "$prev_ap" = "1" ] && [ "$now_ap" = "0" ]; then
            sleep "$((deb + 2))"
            apply_sync "airplane_off" 1 || true
            continue
        elif [ "$idle_mode" = "wifi_and_nodata" ] && [ "$prev_wifi" != "1" ] && [ "$now_wifi" = "1" ] && [ "$now_md" != "0" ]; then
            sleep "$wifi_deb"
            waited_wifi=1
        else
            sleep "$deb"
        fi

        latest="$(get_raw_state)"
        IFS=':' read -r latest_sub latest_ap latest_md latest_wifi <<EOF
$latest
EOF
        # 补齐 Wi-Fi 连通性验证竞态：初始事件时 Wi-Fi 尚未完成验证(now_wifi=0)，deb 后才变 1 时补足剩余 wifi_deb
        if [ "$waited_wifi" -eq 0 ] && [ "$idle_mode" = "wifi_and_nodata" ] && [ "$prev_wifi" != "1" ] && [ "$latest_wifi" = "1" ] && [ "$latest_md" != "0" ]; then
            rem=$((wifi_deb - deb))
            if [ "$rem" -gt 0 ]; then
                sleep "$rem"
                latest="$(get_raw_state)"
                IFS=':' read -r latest_sub latest_ap latest_md latest_wifi <<EOF
$latest
EOF
            fi
        fi
        if [ "$latest" != "$prev" ]; then
            if [ "$latest_ap" = "1" ]; then
                echo "$latest" > "$LAST_STATE"
                set_sim_desc_label "飞行模式"
            elif [ "$prev_ap" = "1" ] && [ "$latest_ap" = "0" ]; then
                sleep 2
                apply_sync "airplane_off" 1 || true
            elif [ "$latest_sub" != "$prev_sub" ]; then
                apply_sync "switch:${prev_sub}->${latest_sub}" 1 || true
            elif [ "$latest_wifi" != "$prev_wifi" ]; then
                apply_sync "wifi:${prev_wifi}->${latest_wifi}" 1 || true
            else
                apply_sync "data:${prev_md}->${latest_md}" 1 || true
            fi
        fi
    done
    return 0
}

run_worker() {
    ensure_dirs
    BB="$(find_busybox)" || exit 0
    echo "1" > "$DIRTY"

    while true; do
        "$BB" flock -n "$LOCK" /system/bin/sh "$MODDIR/sim_5g_follow.sh" --worker-locked
        _rc=$?
        [ "$_rc" -ne 0 ] && exit 0
        # 闭合解锁瞬间的 TOCTOU 窗口：若期间又有新事件写 DIRTY，重新抢锁兜底
        [ -f "$DIRTY" ] || break
    done
}

show_sim_status() {
    raw="$(get_raw_state)"
    active="$(get_active_data_sub)"
    net="$(getprop gsm.network.type 2>/dev/null)"
    echo "SIM: active_sub=$active raw_state=$raw idle_4g=$(get_conf IDLE_4G_MODE off) gsm.network.type=$net"
    sims="$(read_active_sims)"
    if [ -n "$sims" ]; then
        while IFS='|' read -r sid slot cur_mask name; do
            [ -z "$sid" ] && continue
            orig="$(get_saved_val "$STATE" "$sid")"
            has_nr="$(awk -v n="$cur_mask" -v bit="$NR_BIT" 'BEGIN{print int(n/bit)%2}')"
            mode="4G"
            [ "$has_nr" = "1" ] && mode="5G"
            echo "  slot=$slot sub=$sid ($name) mode=$mode mask=$cur_mask orig=${orig:-unsaved}"
        done <<EOF
$sims
EOF
    else
        echo "  (no active SIMs)"
    fi
    sline=""
    for _k in $SMART_KEYS; do
        _v="$(cmd settings get global "$_k" 2>/dev/null | tr -d ' \t\r\n')"
        [ -n "$_v" ] && [ "$_v" != "null" ] && sline="$sline ${_k}=${_v}"
    done
    [ -n "$sline" ] && echo "SmartDualSIM:$sline"
}

case "$1" in
    --now)
        run_with_lock --_apply manual
        ;;
    --boot)
        run_with_lock --_apply boot
        ;;
    --restore)
        run_with_lock --_restore
        ;;
    --apply-smart)
        run_with_lock --_apply-smart "${2:-manual}"
        ;;
    --restore-smart)
        run_with_lock --_restore-smart
        ;;
    --_apply)
        apply_sync "${2:-run}" 1
        ;;
    --_apply-smart)
        apply_smart_dual_sim "${2:-manual}"
        ;;
    --_restore)
        restore_all
        ;;
    --_restore-smart)
        restore_smart_dual_sim
        ;;
    --worker)
        run_worker
        ;;
    --worker-locked)
        run_worker_locked
        exit 0
        ;;
    --status)
        show_sim_status
        ;;
    --event)
        [ -f "$MODDIR/disable" ] && exit 0
        fname="$4"
        [ "$fname" = "settings_global.xml" ] || exit 0
        [ "$(get_conf AUTO_5G_FOLLOW_DATA 1)" = "1" ] || exit 0

        cur="$(get_raw_state)"
        last="$(cat "$LAST_STATE" 2>/dev/null | tr -d ' \t\r\n')"
        [ "$cur" = "$last" ] && exit 0

        nohup /system/bin/sh "$MODDIR/sim_5g_follow.sh" --worker </dev/null >/dev/null 2>&1 &
        ;;
    --wifi-event)
        [ -f "$MODDIR/disable" ] && exit 0
        [ "$(get_conf AUTO_5G_FOLLOW_DATA 1)" = "1" ] || exit 0
        [ "$(get_conf IDLE_4G_MODE off)" = "wifi_and_nodata" ] || exit 0
        nohup /system/bin/sh "$MODDIR/sim_5g_follow.sh" --worker </dev/null >/dev/null 2>&1 &
        ;;
    *)
        run_with_lock --_apply run
        ;;
esac
