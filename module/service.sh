#!/system/bin/sh
# HyperTrim 主服务：开机延迟精简、单 inotifyd 事件守护、按需 Wi-Fi 监听与状态体检
MODDIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
. "$MODDIR/common.sh"

LOG="$LOGDIR/run.log"
BG_LIST="$STATEDIR/bg_restrict.list"
APPOPS_STATE="$STATEDIR/appops_bg.state"
DOZE_LOCK="$RUNDIR/doze.lock"
DOZE_FUSE="$RUNDIR/doze.fuse"
DEVICEIDLE_XML="/data/system/deviceidle.xml"

ensure_dirs
case "$1" in
    --bg-apply|--bg-restore|--sync-bg-restrict)
        [ -f "$CONF" ] || exit 3
        ;;
    --stop-watcher|--status)
        [ -f "$CONF" ] || exit 0
        ;;
    *)
        [ -f "$CONF" ] && [ ! -f "$MODDIR/disable" ] || exit 0
        ;;
esac

scan_doze_seen() {
    wl_pkgs="$(dumpsys deviceidle whitelist 2>/dev/null | awk -F, '$1=="user" && $2!="" {print $2}')"
    [ -n "$wl_pkgs" ] || return 0
    {
        [ -f "$SEEN_FILE" ] && cat "$SEEN_FILE"
        printf '%s\n' "$wl_pkgs"
    } | tr -d '\r' | sed '/^[[:space:]]*$/d' | sort -u > "$SEEN_FILE.tmp" && mv -f "$SEEN_FILE.tmp" "$SEEN_FILE"
}

trim_once() {
    [ "$(get_conf DOZE_TRIM 1)" = "1" ] || return 0
    tag="$1"
    removed=0
    wl="$(dumpsys deviceidle whitelist 2>/dev/null)"
    wl_padded="$(printf '\n%s\n' "$wl")"
    while IFS= read -r line || [ -n "$line" ]; do
        pkg="$(printf '%s' "$line" | sed 's/#.*//' | tr -d ' \t\r\n')"
        [ -z "$pkg" ] && continue
        case "$pkg" in *=*) continue ;; esac
        if is_protected_pkg "$pkg"; then
            log_line "$LOG" "[$tag] skipped protected $pkg"
            continue
        fi
        case "$wl_padded" in
            *"
user,${pkg},"*)
                if dumpsys deviceidle whitelist "-$pkg" </dev/null >/dev/null 2>&1; then
                    log_line "$LOG" "[$tag] removed $pkg"
                    removed=$((removed + 1))
                else
                    log_line "$LOG" "[$tag] failed $pkg"
                fi
                ;;
        esac
    done < "$CONF"
    log_line "$LOG" "[$tag] done (removed=$removed)"
}

get_appops_bg_mode() {
    _bg_raw="$(cmd appops get "$1" RUN_ANY_IN_BACKGROUND </dev/null 2>/dev/null)" || return 1
    printf '%s\n' "$_bg_raw" | awk '
        /No operations/ { print "default"; found=1; exit }
        /RUN_ANY_IN_BACKGROUND:/ {
            s=$0
            sub(/.*RUN_ANY_IN_BACKGROUND:[[:space:]]*/, "", s)
            sub(/[;[:space:]].*/, "", s)
            if (s != "") { print s; found=1; exit }
        }
        END { if (!found) exit 1 }
    '
}

get_saved_appops() {
    [ -e "$APPOPS_STATE" ] || return 0
    [ -f "$APPOPS_STATE" ] || return 1
    awk -F= -v p="$1" '$1 == p { v=$2; sub(/\r$/, "", v) } END { if (v != "") print v }' "$APPOPS_STATE" 2>/dev/null
}

save_appops_once() {
    _saved="$(get_saved_appops "$1")" || return 1
    [ -n "$_saved" ] && return 0
    replace_state_file "$APPOPS_STATE" append_state_line "$APPOPS_STATE" "$1=$2"
}

del_saved_appops() {
    [ -e "$APPOPS_STATE" ] || return 0
    replace_state_file "$APPOPS_STATE" awk -F= -v p="$1" '$1 != p { print }' "$APPOPS_STATE" || return 1
    [ -s "$APPOPS_STATE" ] || rm -f "$APPOPS_STATE"
}

# 退出码 2 表示已卸载：保留勾选，但不算已生效或系统写入失败。
apply_bg_restrict_pkg() {
    _pkg="$1"
    _tag="${2:-bg}"
    [ -n "$_pkg" ] || return 1
    is_protected_pkg "$_pkg" && return 1
    if ! _cur="$(get_appops_bg_mode "$_pkg")"; then
        is_pkg_confirmed_uninstalled "$_pkg" && return 2
        log_line "$LOG" "[$_tag] bg-restrict-fail $_pkg (cannot read original mode)"
        return 1
    fi
    [ "$_cur" = "ignore" ] && return 0
    if ! save_appops_once "$_pkg" "$_cur"; then
        log_line "$LOG" "[$_tag] bg-restrict-fail $_pkg (backup failed; no change)"
        return 1
    fi
    if cmd appops set "$_pkg" RUN_ANY_IN_BACKGROUND ignore </dev/null >/dev/null 2>&1; then
        if [ "$_tag" = "webui" ] && [ "$(get_appops_bg_mode "$_pkg")" != "ignore" ]; then
            log_line "$LOG" "[$_tag] bg-restrict-fail $_pkg (ignore not confirmed; backup kept)"
            return 1
        fi
        log_line "$LOG" "[$_tag] bg-restrict $_pkg ($_cur -> ignore)"
        return 0
    fi
    is_pkg_confirmed_uninstalled "$_pkg" && return 2
    log_line "$LOG" "[$_tag] bg-restrict-fail $_pkg (target=ignore; backup kept)"
    return 1
}

is_pkg_confirmed_uninstalled() {
    _p="$1"
    [ -n "$_p" ] || return 1
    pm path android </dev/null >/dev/null 2>&1 || return 1
    ! pm path "$_p" </dev/null >/dev/null 2>&1
}

restore_bg_restrict_pkg() {
    _pkg="$1"
    _tag="${2:-bg}"
    [ -n "$_pkg" ] || return 0
    if ! _orig="$(get_saved_appops "$_pkg")"; then
        log_line "$LOG" "[$_tag] bg-restore-fail $_pkg (cannot read backup)"
        return 1
    fi
    [ -n "$_orig" ] || return 0
    if cmd appops set "$_pkg" RUN_ANY_IN_BACKGROUND "$_orig" </dev/null >/dev/null 2>&1; then
        _result="(-> $_orig)"
    elif is_pkg_confirmed_uninstalled "$_pkg"; then
        _result="skipped (uninstalled, backup pruned)"
    else
        log_line "$LOG" "[$_tag] bg-restore-fail $_pkg (target=$_orig; backup kept)"
        return 1
    fi
    if ! del_saved_appops "$_pkg"; then
        log_line "$LOG" "[$_tag] bg-restore-fail $_pkg (cannot update backup)"
        return 1
    fi
    log_line "$LOG" "[$_tag] bg-restore $_pkg $_result"
    return 0
}

can_edit_bg_selection() {
    case "$1" in
        ''|*[!a-zA-Z0-9._-]*) return 1 ;;
        *.*) : ;;
        *) return 1 ;;
    esac
    ! is_protected_pkg "$1"
}

update_bg_selection() {
    _bg_input="$BG_LIST"
    if [ ! -e "$BG_LIST" ]; then
        [ "$2" = add ] || return 0
        _bg_input=/dev/null
    fi
    replace_state_file "$BG_LIST" awk -v target="$1" -v action="$2" '
        {
            raw=$0
            sub(/#.*/, "", raw)
            gsub(/[ \t\r\n]/, "", raw)
            if (raw == target) {
                found=1
                if (action == "remove") next
            }
            print
        }
        END { if (action == "add" && !found) print target }
    ' "$_bg_input" || return 3
    [ -s "$BG_LIST" ] || rm -f "$BG_LIST" || return 3
}

select_bg_restriction() {
    can_edit_bg_selection "$1" || return 3
    update_bg_selection "$1" add || return 3
    [ ! -f "$MODDIR/disable" ] && [ "$(get_conf BG_RESTRICT 1)" = "1" ] || return 2
    apply_bg_restrict_pkg "$1" webui </dev/null
}

unselect_bg_restriction() {
    can_edit_bg_selection "$1" || return 3
    restore_bg_restrict_pkg "$1" webui </dev/null || return 1
    update_bg_selection "$1" remove
}

sync_bg_restrict() {
    _tag="${1:-bg}"
    case "${2:-}" in
        '') : ;;
        0|1) set_conf BG_RESTRICT "$2" || return 3 ;;
        *) return 3 ;;
    esac
    _bg_enabled="$(get_conf BG_RESTRICT 1)"
    _rc=0
    if [ "$_bg_enabled" = "1" ]; then
        [ ! -f "$MODDIR/disable" ] || return 0
        if [ -f "$BG_LIST" ]; then
            while IFS= read -r line || [ -n "$line" ]; do
                pkg="$(printf '%s' "$line" | sed 's/#.*//' | tr -d ' \t\r\n')"
                [ -z "$pkg" ] && continue
                is_protected_pkg "$pkg" && continue
                # 不让 cmd / pm 把私有清单作为 stdin 交给 system_server（SELinux 拒读）。
                apply_bg_restrict_pkg "$pkg" "$_tag" </dev/null || { [ "$?" -eq 2 ] || _rc=1; }
            done < "$BG_LIST"
        fi
    fi

    if [ -e "$APPOPS_STATE" ]; then
        [ -f "$APPOPS_STATE" ] || return 1
        _saved_pkgs="$(awk -F= '{print $1}' "$APPOPS_STATE" 2>/dev/null)" || return 1
        for _sp in $_saved_pkgs; do
            if [ "$_bg_enabled" = "1" ] && [ -f "$BG_LIST" ] &&
                awk '{ sub(/#.*/, ""); gsub(/[ \t\r\n]/, ""); if ($0 != "") print }' "$BG_LIST" 2>/dev/null | grep -Fqx "$_sp"; then
                continue
            fi
            restore_bg_restrict_pkg "$_sp" "$_tag" || _rc=1
        done
    fi
    return "$_rc"
}

has_target_in_xml() {
    [ -r "$DEVICEIDLE_XML" ] || return 1
    xml="$(cat "$DEVICEIDLE_XML" 2>/dev/null)"
    [ -n "$xml" ] || return 1
    while IFS= read -r line || [ -n "$line" ]; do
        pkg="$(printf '%s' "$line" | sed 's/#.*//' | tr -d ' \t\r\n')"
        [ -z "$pkg" ] && continue
        case "$pkg" in *=*) continue ;; esac
        is_protected_pkg "$pkg" && continue
        case "$xml" in
            *"n=\"${pkg}\""*) return 0 ;;
        esac
    done < "$CONF"
    return 1
}

run_doze_worker_locked() {
    now="$(date +%s)"
    w_start=0
    w_cnt=0
    if [ -f "$DOZE_FUSE" ]; then
        read -r w_start w_cnt < "$DOZE_FUSE" 2>/dev/null || true
    fi
    is_uint "$w_start" || w_start=0
    is_uint "$w_cnt" || w_cnt=0

    # 防与 powerkeeper 死循环拉锯：10 分钟内触发 >=3 次则熔断冷却 30 分钟
    if [ "$w_cnt" -ge 3 ] && [ $((now - w_start)) -lt 1800 ]; then
        log_line "$LOG" "[watch] fuse cooldown active (cnt=$w_cnt), skip"
        return 0
    fi
    if [ "$w_start" -eq 0 ] || [ $((now - w_start)) -ge 600 ]; then
        w_start="$now"
        w_cnt=0
    fi

    # 系统 DeviceIdleController 已有约 5s 落盘合批，此处再防抖 6s
    sleep 6
    [ -f "$MODDIR/disable" ] && return 0
    if has_target_in_xml; then
        w_cnt=$((w_cnt + 1))
        printf '%s %s\n' "$w_start" "$w_cnt" > "$DOZE_FUSE"
        trim_once "watch"
    fi
}

kill_by_pidfile() {
    _pf="$1"
    _pat="$2"
    if [ -f "$_pf" ]; then
        _pid="$(cat "$_pf" 2>/dev/null | tr -d ' \t\r\n')"
        if is_uint "$_pid" && [ -r "/proc/$_pid/cmdline" ]; then
            _cmd="$(tr '\0' ' ' < "/proc/$_pid/cmdline" 2>/dev/null)"
            case "$_cmd" in
                *$_pat*) kill "$_pid" 2>/dev/null || true ;;
            esac
        fi
        rm -f "$_pf"
    fi
}

stop_wifi_watcher() {
    kill_by_pidfile "$WIFI_IP_PIDFILE" "monitor"
    kill_by_pidfile "$WIFI_PIDFILE" "wifi_watch.sh"
    pkill -f "$MODDIR/wifi_watch.sh" 2>/dev/null || true
    rm -f "$RUNDIR/wifi.fifo"
}

stop_watcher() {
    kill_by_pidfile "$PIDFILE" "inotifyd"
    pkill -f "inotifyd $MODDIR/on_event.sh" 2>/dev/null || true
    stop_wifi_watcher
}

start_wifi_watcher() {
    ensure_dirs
    stop_wifi_watcher
    [ -f "$MODDIR/disable" ] && return 0
    # 仅在显式选择 wifi_and_nodata 时按需拉起零轮询 Netlink Wi-Fi 监听
    if [ "$(get_conf AUTO_5G_FOLLOW_DATA 1)" = "1" ] && [ "$(get_conf IDLE_4G_MODE off)" = "wifi_and_nodata" ]; then
        nohup /system/bin/sh "$MODDIR/wifi_watch.sh" </dev/null >/dev/null 2>&1 &
        echo "$!" > "$WIFI_PIDFILE"
        log_line "$LOG" "[wifi_watch] started pid=$!"
    fi
}

start_watchers() {
    ensure_dirs
    stop_watcher
    [ -f "$MODDIR/disable" ] && return 0

    targets=""
    if [ "$(get_conf AUTO_5G_FOLLOW_DATA 1)" = "1" ]; then
        targets="/data/system/users/0:y"
    fi
    if [ "$(get_conf DOZE_TRIM 1)" = "1" ] && [ "$(get_conf DOZE_WATCH 1)" = "1" ]; then
        targets="$targets /data/system:y"
    fi
    if [ "$(get_conf STOP_MISIGHT 1)" = "1" ] && [ -x /system_ext/bin/misight ] && [ -d /data/miuilog/misight ]; then
        targets="$targets /data/miuilog/misight:wy"
    fi
    targets="$(printf '%s' "$targets" | sed 's/^ *//')"

    if [ -n "$targets" ]; then
        BB="$(find_busybox)"
        if [ -z "$BB" ]; then
            log_line "$LOG" "[watcher] ERROR: busybox not found"
        else
            # shellcheck disable=SC2086
            nohup "$BB" inotifyd "$MODDIR/on_event.sh" $targets </dev/null >/dev/null 2>&1 &
            wpid=$!
            echo "$wpid" > "$PIDFILE"
            log_line "$LOG" "[watcher] started pid=$wpid targets=$targets"
        fi
    fi

    start_wifi_watcher
}

ensure_watchers_alive() {
    [ -f "$MODDIR/disable" ] && return 0
    need_inotify=0
    [ "$(get_conf AUTO_5G_FOLLOW_DATA 1)" = "1" ] && need_inotify=1
    [ "$(get_conf DOZE_TRIM 1)" = "1" ] && [ "$(get_conf DOZE_WATCH 1)" = "1" ] && need_inotify=1
    need_misight=0
    if [ "$(get_conf STOP_MISIGHT 1)" = "1" ] && [ -x /system_ext/bin/misight ] && [ -d /data/miuilog/misight ]; then
        need_inotify=1
        need_misight=1
    fi

    if [ "$need_inotify" -eq 1 ]; then
        alive=0
        cmd=""
        if [ -f "$PIDFILE" ]; then
            cand="$(cat "$PIDFILE" 2>/dev/null | tr -d ' \t\r\n')"
            if is_uint "$cand" && [ -r "/proc/$cand/cmdline" ]; then
                cmd="$(tr '\0' ' ' < "/proc/$cand/cmdline" 2>/dev/null)"
                case "$cmd" in *inotifyd*on_event.sh*) alive=1 ;; esac
            fi
        fi
        if [ "$alive" -eq 0 ]; then
            start_watchers
            return 0
        fi
        if [ "$need_misight" -eq 1 ]; then
            case "$cmd" in
                */data/miuilog/misight*) : ;;
                *) start_watchers; return 0 ;;
            esac
        fi
    fi

    if [ "$(get_conf AUTO_5G_FOLLOW_DATA 1)" = "1" ] && [ "$(get_conf IDLE_4G_MODE off)" = "wifi_and_nodata" ]; then
        walive=0
        if [ -f "$WIFI_PIDFILE" ]; then
            wcand="$(cat "$WIFI_PIDFILE" 2>/dev/null | tr -d ' \t\r\n')"
            if is_uint "$wcand" && [ -r "/proc/$wcand/cmdline" ]; then
                wcmd="$(tr '\0' ' ' < "/proc/$wcand/cmdline" 2>/dev/null)"
                case "$wcmd" in *wifi_watch.sh*) walive=1 ;; esac
            fi
        fi
        [ "$walive" -eq 0 ] && start_wifi_watcher
    fi
}

show_status() {
    ver="$(grep -E '^version=' "$MODDIR/module.prop" 2>/dev/null | cut -d= -f2-)"
    echo "=== HyperTrim ($ver) ==="
    echo "Config: DOZE_TRIM=$(get_conf DOZE_TRIM 1) DOZE_WATCH=$(get_conf DOZE_WATCH 1) BG_RESTRICT=$(get_conf BG_RESTRICT 1) AUTO_5G=$(get_conf AUTO_5G_FOLLOW_DATA 1) SMART_DUAL_OFF=$(get_conf DISABLE_SMART_DUAL_SIM 1) IDLE_4G=$(get_conf IDLE_4G_MODE off) PERFETTO_OFF=$(get_conf STOP_PERFETTO 1) MISIGHT_OFF=$(get_conf STOP_MISIGHT 1) WIFI_SCAN_OFF=$(get_conf DISABLE_WIFI_SCAN 0) BLE_SCAN_OFF=$(get_conf DISABLE_BLE_SCAN 0) MGLRU=$(get_conf ENABLE_MGLRU 0)"
    if [ -f "$MODDIR/disable" ]; then
        echo "Module: DISABLED"
    else
        echo "Module: ENABLED"
    fi

    wpid=""
    if [ -f "$PIDFILE" ]; then
        cand="$(cat "$PIDFILE" 2>/dev/null | tr -d ' \t\r\n')"
        if is_uint "$cand" && [ -r "/proc/$cand/cmdline" ]; then
            cmd="$(tr '\0' ' ' < "/proc/$cand/cmdline" 2>/dev/null)"
            case "$cmd" in *inotifyd*on_event.sh*) wpid="$cand" ;; esac
        fi
    fi
    if [ -n "$wpid" ]; then
        rss="$(awk '/^VmRSS:/{print $2 " " $3}' "/proc/$wpid/status" 2>/dev/null)"
        echo "Watcher: RUNNING (pid=$wpid, rss=${rss:-unknown})"
    else
        echo "Watcher: STOPPED"
    fi

    wl="$(dumpsys deviceidle whitelist 2>/dev/null | grep '^user,')"
    wl_cnt="$(printf '%s\n' "$wl" | grep -c '^user,' 2>/dev/null || echo 0)"
    wl_padded="$(printf '\n%s\n' "$wl")"
    dirty_pkgs=""
    while IFS= read -r line || [ -n "$line" ]; do
        pkg="$(printf '%s' "$line" | sed 's/#.*//' | tr -d ' \t\r\n')"
        [ -z "$pkg" ] && continue
        case "$pkg" in *=*) continue ;; esac
        is_protected_pkg "$pkg" && continue
        case "$wl_padded" in
            *"
user,${pkg},"*) dirty_pkgs="$dirty_pkgs $pkg" ;;
        esac
    done < "$CONF"
    if [ -z "$dirty_pkgs" ]; then
        echo "Doze: user_whitelist=$wl_cnt (ALL TARGETS CLEAN)"
    else
        echo "Doze: user_whitelist=$wl_cnt (PENDING:$dirty_pkgs)"
    fi

    sh "$MODDIR/sim_5g_follow.sh" --status

    p_traced="$(pidof traced 2>/dev/null || true)"
    p_misight="$(pidof misight 2>/dev/null || true)"
    echo "Telemetry: traced=${p_traced:-stopped} misight=${p_misight:-stopped} persist.traced.enable=$(getprop persist.traced.enable)"
    if [ -r /sys/kernel/mm/lru_gen/enabled ]; then
        echo "MGLRU: enabled=$(cat /sys/kernel/mm/lru_gen/enabled 2>/dev/null | tr -d ' \t\r\n') min_ttl_ms=$(cat /sys/kernel/mm/lru_gen/min_ttl_ms 2>/dev/null | tr -d ' \t\r\n')"
    else
        echo "MGLRU: unsupported"
    fi
}

case "$1" in
    --now)
        rm -f "$DOZE_FUSE" "$RUNDIR/misight.fuse"
        scan_doze_seen
        trim_once "manual"
        with_state_lock sync_bg_restrict manual
        start_watchers
        sh "$MODDIR/sim_5g_follow.sh" --now
        sh "$MODDIR/telemetry.sh" --now
        update_module_desc
        exit 0
        ;;
    --sync-bg-restrict)
        with_state_lock sync_bg_restrict manual "${2:-}"
        _rc=$?
        update_module_desc
        exit "$_rc"
        ;;
    --bg-apply)
        with_state_lock select_bg_restriction "$2" </dev/null
        _rc=$?
        update_module_desc
        exit "$_rc"
        ;;
    --bg-restore)
        with_state_lock unselect_bg_restriction "$2" </dev/null
        _rc=$?
        update_module_desc
        exit "$_rc"
        ;;
    --sync-watchers)
        start_watchers
        update_module_desc
        exit 0
        ;;
    --sync-wifi-watcher)
        start_wifi_watcher
        update_module_desc
        exit 0
        ;;
    --start-watcher)
        start_watchers
        sh "$MODDIR/sim_5g_follow.sh" --boot
        update_module_desc
        exit 0
        ;;
    --stop-watcher)
        stop_watcher
        update_module_desc
        exit 0
        ;;
    --scan-doze)
        scan_doze_seen
        exit 0
        ;;
    --doze-event)
        [ -f "$MODDIR/disable" ] && exit 0
        [ "$(get_conf DOZE_TRIM 1)" = "1" ] || exit 0
        [ "$(get_conf DOZE_WATCH 1)" = "1" ] || exit 0
        has_target_in_xml || exit 0
        nohup /system/bin/sh "$MODDIR/service.sh" --doze-worker </dev/null >/dev/null 2>&1 &
        exit 0
        ;;
    --doze-worker)
        ensure_dirs
        BB="$(find_busybox)" || exit 0
        exec "$BB" flock -n "$DOZE_LOCK" /system/bin/sh "$MODDIR/service.sh" --doze-worker-locked
        ;;
    --doze-worker-locked)
        run_doze_worker_locked
        exit 0
        ;;
    --status)
        show_status
        exit 0
        ;;
esac

# 开机主流程：等待系统启动完成后分三轮收口（45s / 120s / 300s），不常驻轮询
i=0
while [ "$(getprop sys.boot_completed)" != "1" ] && [ "$i" -lt 120 ]; do
    sleep 2
    i=$((i + 1))
done

sleep 45
scan_doze_seen
trim_once "boot+45s"
with_state_lock sync_bg_restrict boot+45s
start_watchers
sh "$MODDIR/sim_5g_follow.sh" --boot
sh "$MODDIR/telemetry.sh" --boot
update_module_desc

sleep 75
scan_doze_seen
trim_once "boot+120s"
with_state_lock sync_bg_restrict boot+120s
ensure_watchers_alive
sh "$MODDIR/sim_5g_follow.sh" --boot
sh "$MODDIR/telemetry.sh" --boot
update_module_desc

sleep 180
sh "$MODDIR/telemetry.sh" --boot
update_module_desc
exit 0
