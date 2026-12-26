#!/system/bin/sh
# HyperTrim 主服务：开机延迟精简、单 inotifyd 事件守护、按需 Wi-Fi 监听与状态体检
MODDIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
. "$MODDIR/common.sh"

LOG="$LOGDIR/run.log"
DOZE_LOCK="$RUNDIR/doze.lock"
DOZE_FUSE="$RUNDIR/doze.fuse"
DEVICEIDLE_XML="/data/system/deviceidle.xml"

ensure_dirs
[ -f "$MODDIR/disable" ] && [ "$1" != "--stop-watcher" ] && [ "$1" != "--status" ] && exit 0
[ -f "$CONF" ] || exit 0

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
                if dumpsys deviceidle whitelist "-$pkg" >/dev/null 2>&1; then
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

show_status() {
    ver="$(grep -E '^version=' "$MODDIR/module.prop" 2>/dev/null | cut -d= -f2-)"
    echo "=== HyperTrim ($ver) ==="
    echo "Config: DOZE_TRIM=$(get_conf DOZE_TRIM 1) DOZE_WATCH=$(get_conf DOZE_WATCH 1) AUTO_5G=$(get_conf AUTO_5G_FOLLOW_DATA 1) SMART_DUAL_OFF=$(get_conf DISABLE_SMART_DUAL_SIM 1) IDLE_4G=$(get_conf IDLE_4G_MODE off) PERFETTO_OFF=$(get_conf STOP_PERFETTO 1) MISIGHT_OFF=$(get_conf STOP_MISIGHT 1)"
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
}

case "$1" in
    --now)
        scan_doze_seen
        trim_once "manual"
        start_watchers
        sh "$MODDIR/sim_5g_follow.sh" --now
        sh "$MODDIR/telemetry.sh" --now
        exit 0
        ;;
    --sync-watchers)
        start_watchers
        exit 0
        ;;
    --sync-wifi-watcher)
        start_wifi_watcher
        exit 0
        ;;
    --start-watcher)
        start_watchers
        sh "$MODDIR/sim_5g_follow.sh" --boot
        exit 0
        ;;
    --stop-watcher)
        stop_watcher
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
start_watchers
sh "$MODDIR/sim_5g_follow.sh" --boot
sh "$MODDIR/telemetry.sh" --boot

sleep 75
scan_doze_seen
trim_once "boot+120s"
sh "$MODDIR/sim_5g_follow.sh" --boot
sh "$MODDIR/telemetry.sh" --boot

sleep 180
sh "$MODDIR/telemetry.sh" --boot
exit 0
