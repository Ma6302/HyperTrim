#!/system/bin/sh
# HyperTrim WebUI 后端 JSON CLI 桥接（由 SukiSU/KSU WebUI 通过 ksu.exec 调用）
MODDIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
. "$MODDIR/common.sh"

ensure_dirs
NR_BIT=524288
SMART_KEYS="smart_dual_sim dual_mobile_data application_dual_mobile_data vice_slot_volte_data_enabled"

emit_json_array_from_lines() {
    awk '
        BEGIN { printf "["; first=1 }
        {
            gsub(/\r/, "")
            if ($0 == "") next
            gsub(/\\/, "\\\\")
            gsub(/"/, "\\\"")
            if (!first) printf ","
            printf "\"%s\"", $0
            first=0
        }
        END { printf "]" }
    '
}

get_prop_field() {
    grep -E "^${1}=" "$MODDIR/module.prop" 2>/dev/null | head -n 1 | cut -d= -f2- | tr -d '\r'
}

is_wifi_connected_now() {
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

list_trimmed_pkgs() {
    [ -f "$CONF" ] || return 0
    while IFS= read -r line || [ -n "$line" ]; do
        pkg="$(printf '%s' "$line" | sed 's/#.*//' | tr -d ' \t\r\n')"
        [ -z "$pkg" ] && continue
        case "$pkg" in *=*) continue ;; esac
        printf '%s\n' "$pkg"
    done < "$CONF" | sort -u
}

cmd_status() {
    ver="$(get_prop_field version)"
    vcode="$(get_prop_field versionCode)"
    is_uint "$vcode" || vcode=0
    upd_url="$(get_prop_field updateJson)"
    mod_enabled="true"
    [ -f "$MODDIR/disable" ] && mod_enabled="false"

    c_doze_trim="$(get_conf DOZE_TRIM 1)"
    c_doze_watch="$(get_conf DOZE_WATCH 1)"
    c_auto_5g="$(get_conf AUTO_5G_FOLLOW_DATA 1)"
    c_smart_off="$(get_conf DISABLE_SMART_DUAL_SIM 1)"
    c_idle_mode="$(get_conf IDLE_4G_MODE off)"
    c_sim_deb="$(get_conf SIM_DEBOUNCE_SEC 3)"
    c_wifi_deb="$(get_conf WIFI_4G_DEBOUNCE_SEC 10)"
    c_perfetto="$(get_conf STOP_PERFETTO 1)"
    c_misight="$(get_conf STOP_MISIGHT 0)"
    is_uint "$c_sim_deb" || c_sim_deb=3
    is_uint "$c_wifi_deb" || c_wifi_deb=10

    # Watcher status
    w_running="false"
    w_pid=0
    w_rss=0
    if [ -f "$PIDFILE" ]; then
        cand="$(cat "$PIDFILE" 2>/dev/null | tr -d ' \t\r\n')"
        if is_uint "$cand" && [ -r "/proc/$cand/cmdline" ]; then
            cmd="$(tr '\0' ' ' < "/proc/$cand/cmdline" 2>/dev/null)"
            case "$cmd" in
                *inotifyd*on_event.sh*)
                    w_running="true"
                    w_pid="$cand"
                    w_rss="$(awk '/^VmRSS:/{print $2}' "/proc/$cand/status" 2>/dev/null || echo 0)"
                    is_uint "$w_rss" || w_rss=0
                    ;;
            esac
        fi
    fi

    ww_running="false"
    ww_pid=0
    if [ -f "$WIFI_PIDFILE" ]; then
        wcand="$(cat "$WIFI_PIDFILE" 2>/dev/null | tr -d ' \t\r\n')"
        if is_uint "$wcand" && [ -r "/proc/$wcand/cmdline" ]; then
            wcmd="$(tr '\0' ' ' < "/proc/$wcand/cmdline" 2>/dev/null)"
            case "$wcmd" in
                *wifi_watch.sh*)
                    ww_running="true"
                    ww_pid="$wcand"
                    ;;
            esac
        fi
    fi

    # Doze counts
    wl_all="$(dumpsys deviceidle whitelist 2>/dev/null)"
    wl_user="$(printf '%s\n' "$wl_all" | awk -F, '$1=="user" && $2!="" {print $2}')"
    wl_sys_cnt="$(printf '%s\n' "$wl_all" | awk -F, '($1=="system" || $1=="system-excidle") && $2!="" {print $2}' | sort -u | wc -l | tr -d ' \t\r\n')"
    wl_user_cnt="$(printf '%s\n' "$wl_user" | sed '/^$/d' | wc -l | tr -d ' \t\r\n')"
    trimmed_list="$(list_trimmed_pkgs)"
    trimmed_cnt="$(printf '%s\n' "$trimmed_list" | sed '/^$/d' | wc -l | tr -d ' \t\r\n')"
    pending_cnt=0
    if [ -n "$trimmed_list" ] && [ -n "$wl_user" ]; then
        wl_user_pad="$(printf '\n%s\n' "$wl_user")"
        while IFS= read -r tp; do
            [ -z "$tp" ] && continue
            case "$wl_user_pad" in
                *"
${tp}
"*) pending_cnt=$((pending_cnt + 1)) ;;
            esac
        done <<EOF
$trimmed_list
EOF
    fi

    # SIM & Network state
    pref_sub="$(cmd settings get global multi_sim_data_call 2>/dev/null | tr -d ' \t\r\n')"
    active_sub="$(dumpsys telephony.registry 2>/dev/null | grep -m1 'mActiveDataSubId=' | sed 's/.*mActiveDataSubId=//; s/[^0-9-].*//')"
    if [ -z "$active_sub" ] || [ "$active_sub" = "-1" ]; then
        active_sub="$pref_sub"
    fi
    md_val="$(cmd settings get global mobile_data 2>/dev/null | tr -d ' \t\r\n')"
    ap_val="$(cmd settings get global airplane_mode_on 2>/dev/null | tr -d ' \t\r\n')"
    wifi_conn="$(is_wifi_connected_now)"
    wifi_bool="false"
    [ "$wifi_conn" = "1" ] && wifi_bool="true"
    gsm_net="$(getprop gsm.network.type 2>/dev/null | tr -d '\r')"

    idle_both_4g="false"
    if [ "$c_idle_mode" = "nodata" ] && [ "$md_val" = "0" ]; then
        idle_both_4g="true"
    elif [ "$c_idle_mode" = "wifi_and_nodata" ] && { [ "$md_val" = "0" ] || [ "$wifi_conn" = "1" ]; }; then
        idle_both_4g="true"
    fi

    sims_raw="$(dumpsys isub 2>/dev/null | awk '
        /SubscriptionInfoInternal:/ {
            id=""; slot=""; enabled=""; mask=""; name=""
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
            if (match($0, /displayName=.* carrierName=/)) {
                name=substr($0, RSTART+12, RLENGTH-25)
            } else if (match($0, /displayName=[^ ]+/)) {
                name=substr($0, RSTART+12, RLENGTH-12)
            }
            if (id != "" && slot != "" && enabled != "0" && mask != "" && !(id in seen)) {
                seen[id]=1
                print id "|" slot "|" mask "|" name
            }
        }
    ' | sort -t'|' -k2,2n)"

    slots_json="["
    first_slot=1
    if [ -n "$sims_raw" ]; then
        while IFS='|' read -r sid slot cur_mask name; do
            [ -z "$sid" ] && continue
            orig=""
            if [ -f "$STATEDIR/sim_masks.state" ]; then
                orig="$(grep -E "^${sid}=" "$STATEDIR/sim_masks.state" 2>/dev/null | tail -n 1 | cut -d= -f2- | tr -d ' \t\r\n')"
            fi
            has_nr="$(awk -v n="$cur_mask" -v bit="$NR_BIT" 'BEGIN{print int(n/bit)%2}')"
            mode="4G"
            [ "$has_nr" = "1" ] && mode="5G"
            is_data="false"
            [ "$sid" = "$active_sub" ] && is_data="true"
            [ "$first_slot" -eq 0 ] && slots_json="${slots_json},"
            first_slot=0
            slots_json="${slots_json}{\"subId\":\"$(json_escape "$sid")\",\"slot\":${slot},\"name\":\"$(json_escape "$name")\",\"mask\":\"$(json_escape "$cur_mask")\",\"orig\":\"$(json_escape "$orig")\",\"mode\":\"${mode}\",\"isData\":${is_data}}"
        done <<EOF
$sims_raw
EOF
    fi
    slots_json="${slots_json}]"

    smart_json="{"
    first_sk=1
    for _k in $SMART_KEYS; do
        _v="$(cmd settings get global "$_k" 2>/dev/null | tr -d ' \t\r\n')"
        [ -z "$_v" ] && _v="null"
        [ "$first_sk" -eq 0 ] && smart_json="${smart_json},"
        first_sk=0
        smart_json="${smart_json}\"${_k}\":\"$(json_escape "$_v")\""
    done
    smart_json="${smart_json}}"

    # Telemetry state
    traced_run="false"
    pidof traced >/dev/null 2>&1 && traced_run="true"
    traced_prop="$(getprop persist.traced.enable 2>/dev/null | tr -d '\r')"

    misight_sup="false"
    [ -x /system_ext/bin/misight ] && misight_sup="true"
    misight_run="false"
    pidof misight >/dev/null 2>&1 && misight_run="true"
    misight_prop="$(getprop persist.sys.misight.detectswtich 2>/dev/null | tr -d '\r')"

    printf '{'
    printf '"ok":true,'
    printf '"module":{"id":"hyper_trim","name":"HyperTrim","version":"%s","versionCode":%s,"enabled":%s,"updateJson":"%s"},' \
        "$(json_escape "$ver")" "$vcode" "$mod_enabled" "$(json_escape "$upd_url")"
    printf '"config":{"DOZE_TRIM":%s,"DOZE_WATCH":%s,"AUTO_5G_FOLLOW_DATA":%s,"DISABLE_SMART_DUAL_SIM":%s,"IDLE_4G_MODE":"%s","SIM_DEBOUNCE_SEC":%s,"WIFI_4G_DEBOUNCE_SEC":%s,"STOP_PERFETTO":%s,"STOP_MISIGHT":%s},' \
        "$c_doze_trim" "$c_doze_watch" "$c_auto_5g" "$c_smart_off" "$(json_escape "$c_idle_mode")" "$c_sim_deb" "$c_wifi_deb" "$c_perfetto" "$c_misight"
    printf '"watcher":{"running":%s,"pid":%s,"rssKb":%s,"wifiWatchRunning":%s,"wifiWatchPid":%s},' \
        "$w_running" "$w_pid" "$w_rss" "$ww_running" "$ww_pid"
    printf '"doze":{"userCount":%s,"trimmedCount":%s,"pendingCount":%s,"systemCount":%s},' \
        "$wl_user_cnt" "$trimmed_cnt" "$pending_cnt" "$wl_sys_cnt"
    printf '"sim":{"activeSub":"%s","prefSub":"%s","mobileData":"%s","airplane":"%s","wifiConnected":%s,"gsmNetworkType":"%s","idleBoth4g":%s,"slots":%s,"smartDual":%s},' \
        "$(json_escape "$active_sub")" "$(json_escape "$pref_sub")" "$(json_escape "$md_val")" "$(json_escape "$ap_val")" "$wifi_bool" "$(json_escape "$gsm_net")" "$idle_both_4g" "$slots_json" "$smart_json"
    printf '"telemetry":{"tracedRunning":%s,"tracedProp":"%s","misightSupported":%s,"misightRunning":%s,"misightProp":"%s"}' \
        "$traced_run" "$(json_escape "$traced_prop")" "$misight_sup" "$misight_run" "$(json_escape "$misight_prop")"
    printf '}\n'
}

cmd_doze_list() {
    /system/bin/sh "$MODDIR/service.sh" --scan-doze >/dev/null 2>&1 || true
    wl_all="$(dumpsys deviceidle whitelist 2>/dev/null)"
    user_json="$(printf '%s\n' "$wl_all" | awk -F, '$1=="user" && $2!="" {print $2}' | sort -u | emit_json_array_from_lines)"
    sys_json="$(printf '%s\n' "$wl_all" | awk -F, '($1=="system" || $1=="system-excidle") && $2!="" {print $2}' | sort -u | emit_json_array_from_lines)"
    trim_json="$(list_trimmed_pkgs | emit_json_array_from_lines)"
    seen_json="[]"
    if [ -f "$SEEN_FILE" ]; then
        seen_json="$(tr -d '\r' < "$SEEN_FILE" | sort -u | emit_json_array_from_lines)"
    fi
    printf '{"ok":true,"user":%s,"trimmed":%s,"seen":%s,"system":%s,"protected":["com.dsharnessmobile.shell"]}\n' \
        "$user_json" "$trim_json" "$seen_json" "$sys_json"
}

cmd_doze_toggle() {
    pkg="$1"
    act="$2"
    case "$pkg" in
        ''|*[!a-zA-Z0-9._-]*)
            printf '{"ok":false,"error":"invalid package name"}\n'
            return 1
            ;;
        *.*) : ;;
        *)
            printf '{"ok":false,"error":"invalid package name"}\n'
            return 1
            ;;
    esac
    if is_protected_pkg "$pkg"; then
        printf '{"ok":false,"error":"protected package cannot be modified"}\n'
        return 1
    fi

    ensure_dirs
    if [ "$act" = "trim" ]; then
        if ! list_trimmed_pkgs | grep -Fqx "$pkg"; then
            printf '%s\n' "$pkg" >> "$CONF"
        fi
        dumpsys deviceidle whitelist "-$pkg" >/dev/null 2>&1 || true
        log_line "$LOGDIR/run.log" "[webui] removed $pkg"
        printf '{"ok":true,"pkg":"%s","action":"trim"}\n' "$(json_escape "$pkg")"
    elif [ "$act" = "restore" ]; then
        awk -v target="$pkg" '
            {
                raw=$0
                sub(/#.*/, "", raw)
                gsub(/[ \t\r\n]/, "", raw)
                if (raw == target) next
                print $0
            }
        ' "$CONF" > "$CONF.tmp" && mv -f "$CONF.tmp" "$CONF"
        dumpsys deviceidle whitelist "+$pkg" >/dev/null 2>&1 || true
        log_line "$LOGDIR/run.log" "[webui] restored $pkg"
        printf '{"ok":true,"pkg":"%s","action":"restore"}\n' "$(json_escape "$pkg")"
    else
        printf '{"ok":false,"error":"unknown action"}\n'
        return 1
    fi
}

cmd_set_config() {
    key="$1"
    val="$2"
    case "$key" in
        DOZE_TRIM|DOZE_WATCH|AUTO_5G_FOLLOW_DATA|DISABLE_SMART_DUAL_SIM|STOP_PERFETTO|STOP_MISIGHT)
            case "$val" in
                0|1) : ;;
                *) printf '{"ok":false,"error":"expected 0 or 1"}\n'; return 1 ;;
            esac
            ;;
        IDLE_4G_MODE)
            case "$val" in
                off|nodata|wifi_and_nodata) : ;;
                *) printf '{"ok":false,"error":"invalid IDLE_4G_MODE"}\n'; return 1 ;;
            esac
            ;;
        SIM_DEBOUNCE_SEC)
            if ! is_uint "$val" || [ "$val" -lt 1 ] || [ "$val" -gt 30 ]; then
                printf '{"ok":false,"error":"SIM_DEBOUNCE_SEC must be 1..30"}\n'
                return 1
            fi
            ;;
        WIFI_4G_DEBOUNCE_SEC)
            if ! is_uint "$val" || [ "$val" -lt 3 ] || [ "$val" -gt 60 ]; then
                printf '{"ok":false,"error":"WIFI_4G_DEBOUNCE_SEC must be 3..60"}\n'
                return 1
            fi
            ;;
        *)
            printf '{"ok":false,"error":"unsupported config key"}\n'
            return 1
            ;;
    esac

    set_conf "$key" "$val"

    case "$key" in
        DOZE_TRIM)
            /system/bin/sh "$MODDIR/service.sh" --sync-watchers >/dev/null 2>&1 || true
            [ "$val" = "1" ] && /system/bin/sh "$MODDIR/service.sh" --now >/dev/null 2>&1 || true
            ;;
        DOZE_WATCH)
            /system/bin/sh "$MODDIR/service.sh" --sync-watchers >/dev/null 2>&1 || true
            ;;
        AUTO_5G_FOLLOW_DATA|DISABLE_SMART_DUAL_SIM|IDLE_4G_MODE|SIM_DEBOUNCE_SEC|WIFI_4G_DEBOUNCE_SEC)
            /system/bin/sh "$MODDIR/service.sh" --sync-watchers >/dev/null 2>&1 || true
            [ "$(get_conf AUTO_5G_FOLLOW_DATA 1)" = "1" ] && /system/bin/sh "$MODDIR/sim_5g_follow.sh" --now >/dev/null 2>&1 || true
            ;;
        STOP_PERFETTO|STOP_MISIGHT)
            /system/bin/sh "$MODDIR/service.sh" --sync-watchers >/dev/null 2>&1 || true
            /system/bin/sh "$MODDIR/telemetry.sh" --now >/dev/null 2>&1 || true
            ;;
    esac

    printf '{"ok":true,"key":"%s","value":"%s"}\n' "$(json_escape "$key")" "$(json_escape "$val")"
}

resolve_log_file() {
    case "$1" in
        run) echo "$LOGDIR/run.log" ;;
        sim) echo "$LOGDIR/sim_5g.log" ;;
        telemetry) echo "$LOGDIR/telemetry.log" ;;
        *) return 1 ;;
    esac
}

cmd_logs() {
    lf="$(resolve_log_file "$1")" || { printf '{"ok":false,"error":"invalid log name"}\n'; return 1; }
    content=""
    if [ -f "$lf" ]; then
        content="$(tail -n 150 "$lf" 2>/dev/null)"
    fi
    printf '{"ok":true,"name":"%s","content":"%s"}\n' "$(json_escape "$1")" "$(json_escape "$content")"
}

cmd_clear_logs() {
    lf="$(resolve_log_file "$1")" || { printf '{"ok":false,"error":"invalid log name"}\n'; return 1; }
    : > "$lf" 2>/dev/null || true
    printf '{"ok":true,"name":"%s"}\n' "$(json_escape "$1")"
}

case "$1" in
    status) cmd_status ;;
    doze-list) cmd_doze_list ;;
    doze-toggle) cmd_doze_toggle "$2" "$3" ;;
    set-config) cmd_set_config "$2" "$3" ;;
    sync-now)
        /system/bin/sh "$MODDIR/service.sh" --now >/dev/null 2>&1 || true
        printf '{"ok":true}\n'
        ;;
    restore-sim)
        /system/bin/sh "$MODDIR/sim_5g_follow.sh" --restore >/dev/null 2>&1 || true
        printf '{"ok":true}\n'
        ;;
    restore-telemetry)
        /system/bin/sh "$MODDIR/telemetry.sh" --restore >/dev/null 2>&1 || true
        printf '{"ok":true}\n'
        ;;
    logs) cmd_logs "$2" ;;
    clear-logs) cmd_clear_logs "$2" ;;
    *)
        printf '{"ok":false,"error":"unknown command"}\n'
        exit 1
        ;;
esac
