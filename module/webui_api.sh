#!/system/bin/sh
# HyperTrim WebUI 后端 JSON CLI 桥接（单次 awk 读配置 + 精简 fork，低延迟）
MODDIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
. "$MODDIR/common.sh"

ensure_dirs
BG_LIST="$STATEDIR/bg_restrict.list"
APPOPS_STATE="$STATEDIR/appops_bg.state"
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
    awk '
        {
            sub(/#.*/, "")
            gsub(/[ \t\r\n]/, "")
            if ($0 == "" || index($0, "=") > 0) next
            if (!seen[$0]++) print $0
        }
    ' "$CONF" | sort
}

list_bg_pkgs() {
    [ -f "$BG_LIST" ] || return 0
    awk '
        {
            sub(/#.*/, "")
            gsub(/[ \t\r\n]/, "")
            if ($0 == "") next
            if (!seen[$0]++) print $0
        }
    ' "$BG_LIST" | sort
}

list_bg_ignored_pkgs() {
    _raw="$(cmd appops query-op --user 0 RUN_ANY_IN_BACKGROUND ignore </dev/null 2>/dev/null)" || return 1
    printf '%s\n' "$_raw" | tr -d '\r' | sed '/^[[:space:]]*$/d' | sort -u
}

# 单次 awk 读取 module.prop 与 config.conf 全部键值（避免 40+ 次子进程 fork）
load_fast_meta_and_conf() {
    ver="v2.3.5"
    vcode="235"
    upd_url=""
    if [ -f "$MODDIR/module.prop" ]; then
        while IFS='=' read -r _pk _pv; do
            _pv="$(printf '%s' "$_pv" | tr -d '\r')"
            case "$_pk" in
                version) ver="$_pv" ;;
                versionCode) vcode="$_pv" ;;
                updateJson) upd_url="$_pv" ;;
            esac
        done < "$MODDIR/module.prop"
    fi
    is_uint "$vcode" || vcode=0

    c_doze_trim=1
    c_doze_watch=1
    c_bg_restrict=1
    c_auto_5g=1
    c_smart_off=1
    c_idle_mode="off"
    c_sim_deb=3
    c_wifi_deb=10
    c_perfetto=1
    c_misight=1
    c_wifi_scan_off=0
    c_ble_scan_off=0
    c_mglru=0
    c_mglru_ttl=1000
    trimmed_list=""

    if [ -f "$CONF" ]; then
        eval "$(awk '
            {
                line=$0
                sub(/#.*/, "", line)
                gsub(/[ \t\r\n]/, "", line)
                if (line == "") next
                eq=index(line, "=")
                if (eq > 0) {
                    k=substr(line, 1, eq-1)
                    v=substr(line, eq+1)
                    gsub(/[^a-zA-Z0-9_]/, "", v)
                    if (k=="DOZE_TRIM") c["DOZE_TRIM"]=v
                    else if (k=="DOZE_WATCH") c["DOZE_WATCH"]=v
                    else if (k=="BG_RESTRICT") c["BG_RESTRICT"]=v
                    else if (k=="AUTO_5G_FOLLOW_DATA") c["AUTO_5G_FOLLOW_DATA"]=v
                    else if (k=="DISABLE_SMART_DUAL_SIM") c["DISABLE_SMART_DUAL_SIM"]=v
                    else if (k=="IDLE_4G_MODE") c["IDLE_4G_MODE"]=v
                    else if (k=="SIM_DEBOUNCE_SEC") c["SIM_DEBOUNCE_SEC"]=v
                    else if (k=="WIFI_4G_DEBOUNCE_SEC") c["WIFI_4G_DEBOUNCE_SEC"]=v
                    else if (k=="STOP_PERFETTO") c["STOP_PERFETTO"]=v
                    else if (k=="STOP_MISIGHT") c["STOP_MISIGHT"]=v
                    else if (k=="DISABLE_WIFI_SCAN") c["DISABLE_WIFI_SCAN"]=v
                    else if (k=="DISABLE_BLE_SCAN") c["DISABLE_BLE_SCAN"]=v
                    else if (k=="ENABLE_MGLRU") c["ENABLE_MGLRU"]=v
                    else if (k=="MGLRU_MIN_TTL_MS") c["MGLRU_MIN_TTL_MS"]=v
                } else {
                    if (!seen[line]++) pkgs = (pkgs == "" ? line : pkgs "\n" line)
                }
            }
            END {
                if ("DOZE_TRIM" in c) print "c_doze_trim=" c["DOZE_TRIM"]
                if ("DOZE_WATCH" in c) print "c_doze_watch=" c["DOZE_WATCH"]
                if ("BG_RESTRICT" in c) print "c_bg_restrict=" c["BG_RESTRICT"]
                if ("AUTO_5G_FOLLOW_DATA" in c) print "c_auto_5g=" c["AUTO_5G_FOLLOW_DATA"]
                if ("DISABLE_SMART_DUAL_SIM" in c) print "c_smart_off=" c["DISABLE_SMART_DUAL_SIM"]
                if ("IDLE_4G_MODE" in c) print "c_idle_mode=" c["IDLE_4G_MODE"]
                if ("SIM_DEBOUNCE_SEC" in c) print "c_sim_deb=" c["SIM_DEBOUNCE_SEC"]
                if ("WIFI_4G_DEBOUNCE_SEC" in c) print "c_wifi_deb=" c["WIFI_4G_DEBOUNCE_SEC"]
                if ("STOP_PERFETTO" in c) print "c_perfetto=" c["STOP_PERFETTO"]
                if ("STOP_MISIGHT" in c) print "c_misight=" c["STOP_MISIGHT"]
                if ("DISABLE_WIFI_SCAN" in c) print "c_wifi_scan_off=" c["DISABLE_WIFI_SCAN"]
                if ("DISABLE_BLE_SCAN" in c) print "c_ble_scan_off=" c["DISABLE_BLE_SCAN"]
                if ("ENABLE_MGLRU" in c) print "c_mglru=" c["ENABLE_MGLRU"]
                if ("MGLRU_MIN_TTL_MS" in c) print "c_mglru_ttl=" c["MGLRU_MIN_TTL_MS"]
            }
        ' "$CONF")"
        trimmed_list="$(list_trimmed_pkgs)"
    fi
    case "$c_doze_trim" in 0|1) : ;; *) c_doze_trim=1 ;; esac
    case "$c_doze_watch" in 0|1) : ;; *) c_doze_watch=1 ;; esac
    case "$c_bg_restrict" in 0|1) : ;; *) c_bg_restrict=1 ;; esac
    case "$c_auto_5g" in 0|1) : ;; *) c_auto_5g=1 ;; esac
    case "$c_smart_off" in 0|1) : ;; *) c_smart_off=1 ;; esac
    case "$c_idle_mode" in off|nodata|wifi_and_nodata) : ;; *) c_idle_mode="off" ;; esac
    case "$c_perfetto" in 0|1) : ;; *) c_perfetto=1 ;; esac
    case "$c_misight" in 0|1) : ;; *) c_misight=1 ;; esac
    case "$c_wifi_scan_off" in 0|1) : ;; *) c_wifi_scan_off=0 ;; esac
    case "$c_ble_scan_off" in 0|1) : ;; *) c_ble_scan_off=0 ;; esac
    case "$c_mglru" in 0|1) : ;; *) c_mglru=0 ;; esac
    is_uint_range "$c_sim_deb" 1 30 || c_sim_deb=3
    is_uint_range "$c_wifi_deb" 3 60 || c_wifi_deb=10
    is_uint_range "$c_mglru_ttl" 0 60000 || c_mglru_ttl=1000
}

cmd_status() {
    load_fast_meta_and_conf
    mod_enabled="true"
    [ -f "$MODDIR/disable" ] && mod_enabled="false"

    # Watcher status
    w_running="false"
    w_pid=0
    w_rss=0
    if [ -f "$PIDFILE" ]; then
        read -r cand < "$PIDFILE" 2>/dev/null || cand=""
        if is_uint "$cand" && [ -r "/proc/$cand/cmdline" ]; then
            cmd="$(tr '\0' ' ' < "/proc/$cand/cmdline" 2>/dev/null)"
            case "$cmd" in
                *inotifyd*on_event.sh*)
                    w_running="true"
                    w_pid="$cand"
                    w_rss="$(awk '/^VmRSS:/{print $2; exit}' "/proc/$cand/status" 2>/dev/null || echo 0)"
                    is_uint "$w_rss" || w_rss=0
                    ;;
            esac
        fi
    fi

    ww_running="false"
    ww_pid=0
    if [ -f "$WIFI_PIDFILE" ]; then
        read -r wcand < "$WIFI_PIDFILE" 2>/dev/null || wcand=""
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

    # Doze counts (single awk over dumpsys deviceidle whitelist; comma-joined to avoid newline in awk -v)
    trimmed_csv="$(printf '%s' "$trimmed_list" | tr '\n' ',')"
    eval "$(dumpsys deviceidle whitelist 2>/dev/null | awk -F, -v tlist="$trimmed_csv" '
        BEGIN {
            n=split(tlist, arr, ",")
            for (i=1; i<=n; i++) if (arr[i] != "") { tset[arr[i]]=1; tcnt++ }
        }
        $1=="user" && $2!="" {
            if (!u[$2]++) {
                ucnt++
                if ($2 in tset) pcnt++
            }
        }
        ($1=="system" || $1=="system-excidle") && $2!="" {
            if (!s[$2]++) scnt++
        }
        END {
            printf "wl_user_cnt=%d trimmed_cnt=%d pending_cnt=%d wl_sys_cnt=%d\n", ucnt+0, tcnt+0, pcnt+0, scnt+0
        }
    ')"

    # 单次 cmd settings list global 提取全部 9 个 global 键（替代 8 次串行 Binder IPC）
    pref_sub=""
    fb_md=""
    ap_val=""
    sk1=""
    sk2=""
    sk3=""
    sk4=""
    wifi_scan_val=""
    ble_scan_val=""
    eval "$(cmd settings list global 2>/dev/null | awk -F= '
        {
            k=$1
            v=$0
            sub(/^[^=]*=/, "", v)
            gsub(/[ \t\r\n]/, "", v)
            gsub(/[^a-zA-Z0-9._-]/, "", v)
            if (k=="multi_sim_data_call") print "pref_sub=\"" v "\""
            else if (k=="mobile_data") print "fb_md=\"" v "\""
            else if (k=="airplane_mode_on") print "ap_val=\"" v "\""
            else if (k=="smart_dual_sim") print "sk1=\"" v "\""
            else if (k=="dual_mobile_data") print "sk2=\"" v "\""
            else if (k=="application_dual_mobile_data") print "sk3=\"" v "\""
            else if (k=="vice_slot_volte_data_enabled") print "sk4=\"" v "\""
            else if (k=="wifi_scan_always_enabled") print "wifi_scan_val=\"" v "\""
            else if (k=="ble_scan_always_enabled") print "ble_scan_val=\"" v "\""
        }
    ')"

    # SIM & Network state (单次读取 telephony.registry 同时获取 activeSub 与真实移动数据开关)
    active_sub=""
    md_val=""
    eval "$(dumpsys telephony.registry 2>/dev/null | awk '
        /mActiveDataSubId=/ && active == "" {
            s=$0; sub(/.*mActiveDataSubId=/,"",s); sub(/[^0-9-].*/,"",s); active=s
        }
        /mIsDataEnabled=true/ { md_true=1 }
        /mIsDataEnabled=false/ { md_false=1 }
        END {
            if (active != "") print "active_sub=" active
            if (md_true) print "md_val=1"
            else if (md_false) print "md_val=0"
        }
    ')"
    if [ -z "$active_sub" ] || [ "$active_sub" = "-1" ]; then
        active_sub="$pref_sub"
    fi
    if [ -z "$md_val" ]; then
        [ "$fb_md" = "1" ] && md_val=1 || md_val=0
    fi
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

    # Build slots JSON in a single awk pass (comma-joined masks for one-true-awk compatibility)
    masks_csv=""
    [ -f "$STATEDIR/sim_masks.state" ] && masks_csv="$(tr -d '\r' < "$STATEDIR/sim_masks.state" 2>/dev/null | tr '\n' ',')"
    slots_json="$(dumpsys isub 2>/dev/null | awk -v active="$active_sub" -v nrbit="$NR_BIT" -v masks="$masks_csv" '
        BEGIN {
            n=split(masks, ml, ",")
            for (i=1; i<=n; i++) {
                eq=index(ml[i], "=")
                if (eq > 0) orig_map[substr(ml[i],1,eq-1)] = substr(ml[i],eq+1)
            }
        }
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
                gsub(/\\/, "\\\\", name)
                gsub(/"/, "\\\"", name)
                orig = (id in orig_map ? orig_map[id] : "")
                has_nr = int(mask / nrbit) % 2
                mode = (has_nr == 1 ? "5G" : "4G")
                is_data = (id == active ? "true" : "false")
                key = slot + 0
                entries[key] = sprintf("{\"subId\":\"%s\",\"slot\":%d,\"name\":\"%s\",\"mask\":\"%s\",\"orig\":\"%s\",\"mode\":\"%s\",\"isData\":%s}", id, key, name, mask, orig, mode, is_data)
                if (key > maxslot) maxslot = key
            }
        }
        END {
            printf "["
            first=1
            for (s=0; s<=maxslot; s++) {
                if (s in entries) {
                    if (!first) printf ","
                    printf "%s", entries[s]
                    first=0
                }
            }
            printf "]"
        }
    ')"

    smart_json="{\"smart_dual_sim\":\"${sk1:-null}\",\"dual_mobile_data\":\"${sk2:-null}\",\"application_dual_mobile_data\":\"${sk3:-null}\",\"vice_slot_volte_data_enabled\":\"${sk4:-null}\"}"

    # Telemetry & radio scan state
    traced_run="false"
    pidof traced >/dev/null 2>&1 && traced_run="true"
    traced_prop="$(getprop persist.traced.enable 2>/dev/null | tr -d '\r')"

    misight_sup="false"
    [ -x /system_ext/bin/misight ] && misight_sup="true"
    misight_run="false"
    pidof misight >/dev/null 2>&1 && misight_run="true"
    misight_prop="$(getprop persist.sys.misight.detectswtich 2>/dev/null | tr -d '\r')"

    mglru_sup="false"
    mglru_en=""
    mglru_act="false"
    mglru_ttl=""
    if [ -r /sys/kernel/mm/lru_gen/enabled ] && [ -w /sys/kernel/mm/lru_gen/enabled ]; then
        mglru_sup="true"
        mglru_en="$(cat /sys/kernel/mm/lru_gen/enabled 2>/dev/null | tr -d ' \t\r\n')"
        if is_mglru_enabled_val "$mglru_en"; then
            mglru_act="true"
        else
            mglru_act="false"
        fi
        [ -r /sys/kernel/mm/lru_gen/min_ttl_ms ] && mglru_ttl="$(cat /sys/kernel/mm/lru_gen/min_ttl_ms 2>/dev/null | tr -d ' \t\r\n')"
    fi

    bg_managed="$(list_bg_pkgs)"
    bg_list_cnt=0
    bg_restrict_cnt=0
    bg_query_ok="true"
    if [ -n "$bg_managed" ]; then
        bg_list_cnt="$(printf '%s\n' "$bg_managed" | wc -l | tr -d ' \t\r\n')"
    fi
    if [ "$c_bg_restrict" = "1" ]; then
        if [ -n "$bg_managed" ]; then
            if _bg_ignored="$(list_bg_ignored_pkgs)"; then
                # Android awk 不接受含真实换行的 -v 参数；空行分隔两份清单。
                bg_restrict_cnt="$({ printf '%s\n\n' "$bg_managed"; printf '%s\n' "$_bg_ignored"; } | awk '
                    !NF { reading_ignored=1; next }
                    !reading_ignored { wanted[$0]=1; next }
                    $0 in wanted { count++ }
                    END { print count+0 }
                ')"
            else
                bg_query_ok="false"
                bg_restrict_cnt="null"
            fi
        fi
    elif [ -f "$APPOPS_STATE" ]; then
        bg_restrict_cnt="$(grep -c '=' "$APPOPS_STATE" 2>/dev/null || true)"
    fi
    is_uint "$bg_list_cnt" || bg_list_cnt=0
    if [ "$bg_query_ok" = "true" ]; then
        is_uint "$bg_restrict_cnt" || bg_restrict_cnt=0
    fi

    # Health checks (read-only): fuse cooldown & core_ctl chmod a-w conflict detection
    now_ts="$(date +%s)"
    doze_fuse_active="false"
    doze_fuse_rem=0
    if [ -f "$RUNDIR/doze.fuse" ]; then
        read -r _ds _dc < "$RUNDIR/doze.fuse" 2>/dev/null || true
        if is_uint "$_ds" && is_uint "$_dc" && [ "$_dc" -ge 3 ] && [ $((now_ts - _ds)) -lt 1800 ]; then
            doze_fuse_active="true"
            doze_fuse_rem=$((1800 - (now_ts - _ds)))
        fi
    fi

    misight_fuse_active="false"
    misight_fuse_rem=0
    if [ -f "$RUNDIR/misight.fuse" ]; then
        read -r _ms _mc < "$RUNDIR/misight.fuse" 2>/dev/null || true
        if is_uint "$_ms" && is_uint "$_mc" && [ "$_mc" -ge 3 ] && [ $((now_ts - _ms)) -lt 1800 ]; then
            misight_fuse_active="true"
            misight_fuse_rem=$((1800 - (now_ts - _ms)))
        fi
    fi

    core_ctl_locked=""
    for _cf in /sys/devices/system/cpu/cpu*/core_ctl/min_cpus /sys/devices/system/cpu/cpu*/core_ctl/max_cpus; do
        [ -e "$_cf" ] || continue
        _cmode="$(ls -ld "$_cf" 2>/dev/null | cut -c1-3)"
        case "$_cmode" in
            -rw) : ;;
            -*)
                _cshort="${_cf#/sys/devices/system/cpu/}"
                core_ctl_locked="${core_ctl_locked}${core_ctl_locked:+,}${_cshort}"
                ;;
        esac
    done

    printf '{'
    printf '"ok":true,'
    printf '"module":{"id":"hyper_trim","name":"HyperTrim","version":"%s","versionCode":%s,"enabled":%s,"updateJson":"%s"},' \
        "$ver" "$vcode" "$mod_enabled" "$upd_url"
    printf '"config":{"DOZE_TRIM":%s,"DOZE_WATCH":%s,"BG_RESTRICT":%s,"AUTO_5G_FOLLOW_DATA":%s,"DISABLE_SMART_DUAL_SIM":%s,"IDLE_4G_MODE":"%s","SIM_DEBOUNCE_SEC":%s,"WIFI_4G_DEBOUNCE_SEC":%s,"STOP_PERFETTO":%s,"STOP_MISIGHT":%s,"DISABLE_WIFI_SCAN":%s,"DISABLE_BLE_SCAN":%s,"ENABLE_MGLRU":%s,"MGLRU_MIN_TTL_MS":%s},' \
        "$c_doze_trim" "$c_doze_watch" "$c_bg_restrict" "$c_auto_5g" "$c_smart_off" "$c_idle_mode" "$c_sim_deb" "$c_wifi_deb" "$c_perfetto" "$c_misight" "$c_wifi_scan_off" "$c_ble_scan_off" "$c_mglru" "$c_mglru_ttl"
    printf '"watcher":{"running":%s,"pid":%s,"rssKb":%s,"wifiWatchRunning":%s,"wifiWatchPid":%s},' \
        "$w_running" "$w_pid" "$w_rss" "$ww_running" "$ww_pid"
    printf '"doze":{"userCount":%s,"trimmedCount":%s,"pendingCount":%s,"systemCount":%s},' \
        "$wl_user_cnt" "$trimmed_cnt" "$pending_cnt" "$wl_sys_cnt"
    printf '"bg":{"enabled":%s,"listCount":%s,"activeCount":%s,"queryOk":%s},' \
        "$([ "$c_bg_restrict" = "1" ] && echo true || echo false)" "$bg_list_cnt" "$bg_restrict_cnt" "$bg_query_ok"
    printf '"sim":{"activeSub":"%s","prefSub":"%s","mobileData":"%s","airplane":"%s","wifiConnected":%s,"gsmNetworkType":"%s","idleBoth4g":%s,"slots":%s,"smartDual":%s},' \
        "$active_sub" "$pref_sub" "$md_val" "$ap_val" "$wifi_bool" "$(json_escape "$gsm_net")" "$idle_both_4g" "$slots_json" "$smart_json"
    printf '"telemetry":{"tracedRunning":%s,"tracedProp":"%s","misightSupported":%s,"misightRunning":%s,"misightProp":"%s","wifiScanAlways":"%s","bleScanAlways":"%s"},' \
        "$traced_run" "$traced_prop" "$misight_sup" "$misight_run" "$misight_prop" "${wifi_scan_val:-null}" "${ble_scan_val:-null}"
    printf '"mglru":{"supported":%s,"enabled":"%s","active":%s,"minTtlMs":"%s"},' \
        "$mglru_sup" "$(json_escape "$mglru_en")" "$mglru_act" "$(json_escape "$mglru_ttl")"
    printf '"health":{"dozeFuseActive":%s,"dozeFuseRemainSec":%s,"misightFuseActive":%s,"misightFuseRemainSec":%s,"coreCtlLocked":"%s"}' \
        "$doze_fuse_active" "$doze_fuse_rem" "$misight_fuse_active" "$misight_fuse_rem" "$(json_escape "$core_ctl_locked")"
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

    if [ "$act" = "trim" ]; then
        if ! list_trimmed_pkgs | grep -Fqx "$pkg"; then
            replace_state_file "$CONF" append_state_line "$CONF" "$pkg" || return 3
        fi
        dumpsys deviceidle whitelist "-$pkg" >/dev/null 2>&1 || true
        log_line "$LOGDIR/run.log" "[webui] removed $pkg"
        printf '{"ok":true,"pkg":"%s","action":"trim"}\n' "$pkg"
    elif [ "$act" = "restore" ]; then
        replace_state_file "$CONF" awk -v target="$pkg" '
            {
                raw=$0
                sub(/#.*/, "", raw)
                gsub(/[ \t\r\n]/, "", raw)
                if (raw == target) next
                print $0
            }
        ' "$CONF" || return 3
        dumpsys deviceidle whitelist "+$pkg" >/dev/null 2>&1 || true
        log_line "$LOGDIR/run.log" "[webui] restored $pkg"
        printf '{"ok":true,"pkg":"%s","action":"restore"}\n' "$pkg"
    else
        printf '{"ok":false,"error":"unknown action"}\n'
        return 1
    fi
}

cmd_bg_list() {
    all_installed="$(pm list packages 2>/dev/null | sed 's/^package://' | tr -d '\r')"
    third_party="$(pm list packages -3 2>/dev/null | sed 's/^package://' | tr -d '\r' | sort -u)"
    bg_managed="$(list_bg_pkgs)"
    bg_query_ok="true"
    sys_ignored=""
    if ! sys_ignored="$(list_bg_ignored_pkgs)"; then
        bg_query_ok="false"
        sys_ignored=""
    fi

    # 候选应用：全部已安装第三方应用 + 已安装的 Doze 可管应用 + 已勾选的后台限制清单
    seen_installed=""
    if [ -f "$SEEN_FILE" ]; then
        seen_installed="$(printf '%s\n' "$all_installed" | awk '
            NR==FNR { inst[$0]=1; next }
            { gsub(/\r/, ""); if ($0 != "" && ($0 in inst)) print $0 }
        ' - "$SEEN_FILE" 2>/dev/null)"
    fi

    apps_json="$({
        printf '%s\n' "$third_party"
        printf '%s\n' "$seen_installed"
        printf '%s\n' "$bg_managed"
    } | sed '/^[[:space:]]*$/d' | sort -u | emit_json_array_from_lines)"
    third_json="$(printf '%s\n' "$third_party" | sed '/^[[:space:]]*$/d' | emit_json_array_from_lines)"
    restricted_json="$(printf '%s\n' "$bg_managed" | sed '/^[[:space:]]*$/d' | emit_json_array_from_lines)"
    ignored_json="$(printf '%s\n' "$sys_ignored" | sed '/^[[:space:]]*$/d' | emit_json_array_from_lines)"

    printf '{"ok":true,"apps":%s,"thirdParty":%s,"restricted":%s,"activeIgnored":%s,"queryOk":%s,"protected":["com.dsharnessmobile.shell"]}\n' \
        "$apps_json" "$third_json" "$restricted_json" "$ignored_json" "$bg_query_ok"
}

cmd_bg_toggle() {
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

    if [ "$act" = "restrict" ]; then
        rc=0
        /system/bin/sh "$MODDIR/service.sh" --bg-apply "$pkg" >/dev/null 2>&1 || rc=$?
        applied="false"
        case "$rc" in
            0) applied="true" ;;
            2) : ;;
            3)
                printf '{"ok":false,"error":"无法保存后台限制勾选"}\n'
                return 1
                ;;
            *)
                printf '{"ok":false,"configSaved":true,"error":"未能应用后台限制"}\n'
                return 1
                ;;
        esac
        printf '{"ok":true,"pkg":"%s","action":"restrict","applied":%s}\n' "$pkg" "$applied"
    elif [ "$act" = "restore" ]; then
        rc=0
        /system/bin/sh "$MODDIR/service.sh" --bg-restore "$pkg" >/dev/null 2>&1 || rc=$?
        case "$rc" in
            0) : ;;
            3)
                printf '{"ok":false,"pkg":"%s","action":"restore","error":"无法更新后台限制勾选"}\n' "$pkg"
                return 1
                ;;
            *)
                printf '{"ok":false,"pkg":"%s","action":"restore","error":"恢复后台权限失败，请查看日志后重试"}\n' "$pkg"
                return 1
                ;;
        esac
        printf '{"ok":true,"pkg":"%s","action":"restore","applied":false}\n' "$pkg"
    else
        printf '{"ok":false,"error":"unknown action"}\n'
        return 1
    fi
}

save_config() {
    with_state_lock set_conf "$1" "$2" && return 0
    config_write_failed "$1"
}

config_write_failed() {
    printf '{"ok":false,"error":"无法写入配置：%s"}\n' "$1"
    return 1
}

# 写入已成功，后续恢复失败不能冒充保存失败，也不能继续输出成功的 status。
run_config_action() {
    _value="$1"
    shift
    /system/bin/sh "$@" >/dev/null 2>&1 && return 0
    config_action_failed "$_value"
}

config_action_failed() {
    if [ "$1" = 0 ]; then
        printf '{"ok":false,"configSaved":true,"error":"部分恢复失败，请查看日志后重试"}\n'
    else
        printf '{"ok":false,"configSaved":true,"error":"部分设置未生效，请查看日志"}\n'
    fi
    return 1
}

cmd_restore() {
    _script="$1"
    shift
    for _setting in "$@"; do
        save_config "$_setting" 0 || return 1
    done
    /system/bin/sh "$MODDIR/service.sh" --sync-watchers >/dev/null 2>&1 || true
    run_config_action 0 "$MODDIR/$_script" --restore || { update_module_desc; return 1; }
    update_module_desc
    cmd_status
}

cmd_set_config() {
    key="$1"
    val="$2"
    case "$key" in
        DOZE_TRIM|DOZE_WATCH|BG_RESTRICT|AUTO_5G_FOLLOW_DATA|DISABLE_SMART_DUAL_SIM|STOP_PERFETTO|STOP_MISIGHT|DISABLE_WIFI_SCAN|DISABLE_BLE_SCAN|ENABLE_MGLRU)
            case "$val" in
                0|1) : ;;
                *) printf '{"ok":false,"error":"expected 0 or 1"}\n'; return 1 ;;
            esac
            ;;
        MGLRU_MIN_TTL_MS)
            if ! is_uint_range "$val" 0 60000; then
                printf '{"ok":false,"error":"MGLRU_MIN_TTL_MS must be 0..60000"}\n'
                return 1
            fi
            ;;
        IDLE_4G_MODE)
            case "$val" in
                off|nodata|wifi_and_nodata) : ;;
                *) printf '{"ok":false,"error":"invalid IDLE_4G_MODE"}\n'; return 1 ;;
            esac
            ;;
        SIM_DEBOUNCE_SEC)
            if ! is_uint_range "$val" 1 30; then
                printf '{"ok":false,"error":"SIM_DEBOUNCE_SEC must be 1..30"}\n'
                return 1
            fi
            ;;
        WIFI_4G_DEBOUNCE_SEC)
            if ! is_uint_range "$val" 3 60; then
                printf '{"ok":false,"error":"WIFI_4G_DEBOUNCE_SEC must be 3..60"}\n'
                return 1
            fi
            ;;
        *)
            printf '{"ok":false,"error":"unsupported config key"}\n'
            return 1
            ;;
    esac

    if [ "$key" = BG_RESTRICT ]; then
        rc=0
        /system/bin/sh "$MODDIR/service.sh" --sync-bg-restrict "$val" >/dev/null 2>&1 || rc=$?
        case "$rc" in
            0) cmd_status ;;
            3) config_write_failed "$key" ;;
            *) config_action_failed "$val" ;;
        esac
        return $?
    fi

    save_config "$key" "$val" || return 1

    # 精准增量同步：仅重启真正受影响的守护与子系统，关闭时按备份恢复
    case "$key" in
        DOZE_TRIM)
            /system/bin/sh "$MODDIR/service.sh" --sync-watchers >/dev/null 2>&1 || true
            [ "$val" = "1" ] && /system/bin/sh "$MODDIR/service.sh" --now >/dev/null 2>&1 || true
            ;;
        DOZE_WATCH)
            /system/bin/sh "$MODDIR/service.sh" --sync-watchers >/dev/null 2>&1 || true
            ;;
        AUTO_5G_FOLLOW_DATA)
            /system/bin/sh "$MODDIR/service.sh" --sync-watchers >/dev/null 2>&1 || true
            if [ "$val" = "1" ]; then
                /system/bin/sh "$MODDIR/sim_5g_follow.sh" --now >/dev/null 2>&1 || true
            else
                run_config_action 0 "$MODDIR/sim_5g_follow.sh" --restore || return 1
            fi
            ;;
        IDLE_4G_MODE)
            /system/bin/sh "$MODDIR/service.sh" --sync-wifi-watcher >/dev/null 2>&1 || true
            [ "$(get_conf AUTO_5G_FOLLOW_DATA 1)" = "1" ] && /system/bin/sh "$MODDIR/sim_5g_follow.sh" --now >/dev/null 2>&1 || true
            ;;
        DISABLE_SMART_DUAL_SIM)
            if [ "$val" = "1" ]; then
                /system/bin/sh "$MODDIR/sim_5g_follow.sh" --apply-smart manual >/dev/null 2>&1 || true
            else
                run_config_action 0 "$MODDIR/sim_5g_follow.sh" --restore-smart || return 1
            fi
            ;;
        SIM_DEBOUNCE_SEC|WIFI_4G_DEBOUNCE_SEC)
            # 纯参数调整，下次事件自动读取，无需重启守护或调用 modem
            :
            ;;
        STOP_PERFETTO)
            run_config_action "$val" "$MODDIR/telemetry.sh" --apply-perfetto || return 1
            ;;
        STOP_MISIGHT)
            /system/bin/sh "$MODDIR/service.sh" --sync-watchers >/dev/null 2>&1 || true
            run_config_action "$val" "$MODDIR/telemetry.sh" --apply-misight || return 1
            ;;
        DISABLE_WIFI_SCAN|DISABLE_BLE_SCAN)
            run_config_action "$val" "$MODDIR/telemetry.sh" --apply-scan manual || return 1
            ;;
        ENABLE_MGLRU)
            run_config_action "$val" "$MODDIR/telemetry.sh" --apply-mglru manual || return 1
            ;;
        MGLRU_MIN_TTL_MS)
            /system/bin/sh "$MODDIR/telemetry.sh" --apply-mglru manual >/dev/null 2>&1 || true
            ;;
    esac

    # 直接内联返回最新 status，省去前端二次 ksu.exec 往返
    update_module_desc
    cmd_status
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
    printf '{"ok":true,"name":"%s","content":"%s"}\n' "$1" "$(json_escape "$content")"
}

cmd_clear_logs() {
    lf="$(resolve_log_file "$1")" || { printf '{"ok":false,"error":"invalid log name"}\n'; return 1; }
    : > "$lf" 2>/dev/null || true
    printf '{"ok":true,"name":"%s"}\n' "$1"
}

case "$1" in
    status) cmd_status ;;
    doze-list) cmd_doze_list ;;
    doze-toggle)
        rc=0
        with_state_lock cmd_doze_toggle "$2" "$3" || rc=$?
        if [ "$rc" -eq 3 ]; then
            printf '{"ok":false,"error":"无法更新 Doze 清单"}\n'
        elif [ "$rc" -eq 0 ]; then
            update_module_desc
        fi
        exit "$rc"
        ;;
    bg-list) cmd_bg_list ;;
    bg-toggle) cmd_bg_toggle "$2" "$3" ;;
    set-config) cmd_set_config "$2" "$3" ;;
    sync-now)
        /system/bin/sh "$MODDIR/service.sh" --now >/dev/null 2>&1 || true
        cmd_status
        ;;
    restore-sim)
        cmd_restore sim_5g_follow.sh AUTO_5G_FOLLOW_DATA DISABLE_SMART_DUAL_SIM
        ;;
    restore-telemetry)
        cmd_restore telemetry.sh STOP_PERFETTO STOP_MISIGHT DISABLE_WIFI_SCAN DISABLE_BLE_SCAN ENABLE_MGLRU
        ;;
    logs) cmd_logs "$2" ;;
    clear-logs) cmd_clear_logs "$2" ;;
    *)
        printf '{"ok":false,"error":"unknown command"}\n'
        exit 1
        ;;
esac
