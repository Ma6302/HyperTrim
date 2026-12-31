#!/system/bin/sh
# HyperTrim 公共路径与辅助函数（由各脚本确定 MODDIR 后 source）

STATEDIR="/data/adb/hyper_trim_state"
LOGDIR="$STATEDIR/logs"
CONF="$STATEDIR/config.conf"
SEEN_FILE="$STATEDIR/doze_seen.list"
RUNDIR="/dev/.hyper_trim"
PIDFILE="$RUNDIR/inotify.pid"
WIFI_PIDFILE="$RUNDIR/wifi_watch.pid"
WIFI_IP_PIDFILE="$RUNDIR/wifi_ip.pid"
SIM_DESC_FILE="$RUNDIR/sim.desc"

find_busybox() {
    for _bb in /data/adb/ksu/bin/busybox /data/adb/ap/bin/busybox /data/adb/magisk/busybox; do
        [ -x "$_bb" ] && { echo "$_bb"; return 0; }
    done
    command -v busybox 2>/dev/null || return 1
}

find_ksud() {
    for _k in /data/adb/ksud /data/adb/ksu/bin/ksud; do
        [ -x "$_k" ] && { echo "$_k"; return 0; }
    done
    command -v ksud 2>/dev/null || return 1
}

ensure_dirs() {
    mkdir -p "$STATEDIR" "$LOGDIR" "$RUNDIR" 2>/dev/null
    if [ ! -f "$CONF" ] && [ -f "$MODDIR/config.conf" ]; then
        cp -f "$MODDIR/config.conf" "$CONF" 2>/dev/null || true
    fi
}

# 所有运行时清单和配置写入共用这把锁。返回 3 表示操作尚未取得锁。
with_state_lock() (
    ensure_dirs
    _state_lock="$RUNDIR/bg.lock"
    _lock_bb="$(find_busybox)"
    if [ -n "$_lock_bb" ] || command -v flock >/dev/null 2>&1; then
        {
            if [ -n "$_lock_bb" ]; then
                "$_lock_bb" flock 9 || return 3
            else
                flock 9 || return 3
            fi
            "$@" 9>&-
            return $?
        } 9>>"$_state_lock"
        return 3
    fi

    _lock_dir="$_state_lock.d"
    _lock_tries=0
    while ! mkdir "$_lock_dir" 2>/dev/null; do
        _lock_tries=$((_lock_tries + 1))
        [ "$_lock_tries" -lt 300 ] || return 3
        sleep 0.1 2>/dev/null || sleep 1
    done
    trap 'rmdir "$_lock_dir" 2>/dev/null || true' EXIT
    trap 'exit 3' HUP INT TERM
    "$@"
)

# 生成完整内容后原子替换。调用方持有对应状态的写锁。
replace_state_file() (
    _state_file="$1"
    shift
    [ ! -d "$_state_file" ] || return 1
    if "$@" > "$_state_file.tmp" && mv -f "$_state_file.tmp" "$_state_file"; then
        return 0
    fi
    rm -f "$_state_file.tmp" 2>/dev/null
    return 1
)

append_state_line() {
    if [ -f "$1" ]; then
        awk -v line="$2" '{ print } END { print line }' "$1"
    else
        printf '%s\n' "$2"
    fi
}

is_uint() {
    case "$1" in
        0) return 0 ;;
        [1-9]*)
            case "$1" in
                *[!0-9]*) return 1 ;;
                *) return 0 ;;
            esac
            ;;
        *) return 1 ;;
    esac
}

is_uint_range() {
    _v="$1"
    _min="$2"
    _max="$3"
    is_uint "$_v" || return 1
    [ "${#_v}" -le "${#_max}" ] || return 1
    [ "$_v" -ge "$_min" ] && [ "$_v" -le "$_max" ]
}

# Linux lru_gen/enabled 位掩码：bit 0 (0x0001 = LRU_GEN_CORE) 为 MGLRU 主开关
# 0x0002 / 0x0004 / 0x0006 等偶数值仅置位辅助选项，主开关实际关闭
is_mglru_enabled_val() {
    case "$1" in
        y|Y) return 0 ;;
        0x*[!0-9a-fA-F]*|0X*[!0-9a-fA-F]*|0x|0X) return 1 ;;
        0x*[13579bdfBDF]|0X*[13579bdfBDF]) return 0 ;;
        0x*|0X*) return 1 ;;
        ''|*[!0-9]*) return 1 ;;
        *[13579]) return 0 ;;
        *) return 1 ;;
    esac
}

is_mglru_zero_val() {
    case "$1" in
        0|0x0|0x00|0x0000|n|N) return 0 ;;
        *) return 1 ;;
    esac
}

get_conf() {
    _key="$1"
    _def="$2"
    [ -f "$CONF" ] || { echo "$_def"; return 0; }
    _val="$(grep -E "^[[:space:]]*${_key}=" "$CONF" 2>/dev/null | tail -n 1 | cut -d= -f2- | sed 's/#.*//' | tr -d ' \t\r\n')"
    [ -n "$_val" ] && echo "$_val" || echo "$_def"
}

set_conf() {
    _key="$1"
    _val="$2"
    ensure_dirs
    if grep -qE "^[[:space:]]*${_key}=" "$CONF" 2>/dev/null; then
        replace_state_file "$CONF" awk -v k="$_key" -v v="$_val" '
            $0 ~ "^[[:space:]]*" k "=" {
                if (!done) { print k "=" v; done=1 }
                next
            }
            { print }
        ' "$CONF"
    else
        replace_state_file "$CONF" awk -v k="$_key" -v v="$_val" '
            BEGIN { ins=0 }
            !ins && /^[[:space:]]*#/ { print; next }
            !ins && /^[[:space:]]*[A-Z0-9_]+=/ { print; next }
            !ins { print k "=" v; ins=1 }
            { print }
            END { if (!ins) print k "=" v }
        ' "$CONF"
    fi
}

log_line() {
    _lfile="$1"
    shift
    mkdir -p "$LOGDIR" 2>/dev/null
    if [ -f "$_lfile" ] && [ "$(wc -c < "$_lfile" 2>/dev/null || echo 0)" -gt 65536 ]; then
        tail -n 200 "$_lfile" > "$_lfile.tmp" 2>/dev/null && mv -f "$_lfile.tmp" "$_lfile"
    fi
    printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$_lfile"
}

# 红线硬保护：绝不将 sshd 强依赖应用移出 Doze 白名单
is_protected_pkg() {
    case "$1" in
        com.dsharnessmobile.shell) return 0 ;;
        *) return 1 ;;
    esac
}

# 准确读取移动数据开关状态 (1=开, 0=关)
# HyperOS 双卡下 global.mobile_data 常驻 0，真实开关在 telephony.registry 的 mIsDataEnabled
get_mobile_data_enabled() {
    _en="$(dumpsys telephony.registry 2>/dev/null | awk '
        /mIsDataEnabled=true/ { found=1; exit }
        /mIsDataEnabled=false/ { seen_false=1 }
        END {
            if (found) print 1
            else if (seen_false) print 0
        }
    ')"
    if [ -n "$_en" ]; then
        echo "$_en"
        return 0
    fi
    _fb="$(cmd settings get global mobile_data 2>/dev/null | tr -d ' \t\r\n')"
    [ "$_fb" = "1" ] && echo "1" || echo "0"
}

json_escape() {
    printf '%s' "$1" | awk '
        BEGIN { ORS="" }
        {
            gsub(/\\/, "\\\\")
            gsub(/"/, "\\\"")
            gsub(/\r/, "")
            gsub(/\t/, "\\t")
            if (NR > 1) printf "\\n"
            printf "%s", $0
        }
    '
}

# 动态更新 module.prop 的 description 行（事件驱动，内容不变不落盘，使用独立锁避免与 bg.lock 嵌套）
with_desc_lock() (
    mkdir -p "$RUNDIR" 2>/dev/null || return 1
    _desc_lock="$RUNDIR/desc.lock"
    _lock_bb="$(find_busybox)"
    if [ -n "$_lock_bb" ] || command -v flock >/dev/null 2>&1; then
        {
            if [ -n "$_lock_bb" ]; then
                "$_lock_bb" flock 9 || return 1
            else
                flock 9 || return 1
            fi
            "$@" 9>&-
            return $?
        } 9>>"$_desc_lock"
        return 1
    fi

    _lock_dir="$_desc_lock.d"
    _lock_tries=0
    while ! mkdir "$_lock_dir" 2>/dev/null; do
        _lock_tries=$((_lock_tries + 1))
        [ "$_lock_tries" -lt 100 ] || return 1
        sleep 0.05 2>/dev/null || sleep 1
    done
    trap 'rmdir "$_lock_dir" 2>/dev/null || true' EXIT
    trap 'exit 1' HUP INT TERM
    "$@"
)

set_module_desc_locked() {
    _prop="$MODDIR/module.prop"
    [ -f "$_prop" ] || return 0
    _raw_desc="$(printf '%s' "$1" | tr -d '\r')"
    [ -n "$_raw_desc" ] || return 0

    # 优先使用 KernelSU / SukiSU 原生临时覆盖（支持真实多行且不写盘 module.prop）
    _ksud="$(find_ksud 2>/dev/null || true)"
    if [ -n "$_ksud" ]; then
        _cur_ovr="$(KSU_MODULE=hyper_trim "$_ksud" module config get override.description 2>/dev/null | tr -d '\r' || true)"
        if [ "$_cur_ovr" = "$_raw_desc" ]; then
            return 0
        fi
        if printf '%s' "$_raw_desc" | KSU_MODULE=hyper_trim "$_ksud" module config set -t override.description --stdin >/dev/null 2>&1; then
            return 0
        fi
    fi

    # 回退（Magisk / APatch / 旧版 KernelSU）：合并为单行原子更新 module.prop
    _new_desc="$(printf '%s' "$_raw_desc" | tr '\n' ' ' | sed 's/[[:space:]][[:space:]]*/ /g; s/^ //; s/ $//')"
    [ -n "$_new_desc" ] || return 0

    _cur_desc=""
    while IFS= read -r _line || [ -n "$_line" ]; do
        case "$_line" in
            description=*)
                _cur_desc="${_line#description=}"
                break
                ;;
        esac
    done < "$_prop"
    [ "$_cur_desc" = "$_new_desc" ] && return 0

    _tmp="$MODDIR/.module.prop.tmp"
    _updated=0
    if {
        while IFS= read -r _line || [ -n "$_line" ]; do
            case "$_line" in
                description=*)
                    if [ "$_updated" -eq 0 ]; then
                        printf 'description=%s\n' "$_new_desc"
                        _updated=1
                    fi
                    ;;
                *)
                    printf '%s\n' "$_line"
                    ;;
            esac
        done < "$_prop"
        [ "$_updated" -eq 1 ] || printf 'description=%s\n' "$_new_desc"
    } > "$_tmp" 2>/dev/null; then
        chmod 0644 "$_tmp" 2>/dev/null || true
        if mv -f "$_tmp" "$_prop" 2>/dev/null; then
            return 0
        fi
    fi
    rm -f "$_tmp" 2>/dev/null || true
    return 1
}

set_module_desc() {
    [ -f "$MODDIR/module.prop" ] || return 0
    [ -n "$1" ] || return 0
    with_desc_lock set_module_desc_locked "$1"
}

build_module_desc() {
    _c_doze_trim=1
    _c_bg=1
    _c_auto_5g=1
    _c_perfetto=1
    _c_misight=1
    _c_wifi_scan=0
    _c_ble_scan=0
    _c_mglru=0
    _doze_cnt=0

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
                    else if (k=="BG_RESTRICT") c["BG_RESTRICT"]=v
                    else if (k=="AUTO_5G_FOLLOW_DATA") c["AUTO_5G_FOLLOW_DATA"]=v
                    else if (k=="STOP_PERFETTO") c["STOP_PERFETTO"]=v
                    else if (k=="STOP_MISIGHT") c["STOP_MISIGHT"]=v
                    else if (k=="DISABLE_WIFI_SCAN") c["DISABLE_WIFI_SCAN"]=v
                    else if (k=="DISABLE_BLE_SCAN") c["DISABLE_BLE_SCAN"]=v
                    else if (k=="ENABLE_MGLRU") c["ENABLE_MGLRU"]=v
                } else if (line != "com.dsharnessmobile.shell" && !seen[line]++) {
                    dcnt++
                }
            }
            END {
                if ("DOZE_TRIM" in c) print "_c_doze_trim=" c["DOZE_TRIM"]
                if ("BG_RESTRICT" in c) print "_c_bg=" c["BG_RESTRICT"]
                if ("AUTO_5G_FOLLOW_DATA" in c) print "_c_auto_5g=" c["AUTO_5G_FOLLOW_DATA"]
                if ("STOP_PERFETTO" in c) print "_c_perfetto=" c["STOP_PERFETTO"]
                if ("STOP_MISIGHT" in c) print "_c_misight=" c["STOP_MISIGHT"]
                if ("DISABLE_WIFI_SCAN" in c) print "_c_wifi_scan=" c["DISABLE_WIFI_SCAN"]
                if ("DISABLE_BLE_SCAN" in c) print "_c_ble_scan=" c["DISABLE_BLE_SCAN"]
                if ("ENABLE_MGLRU" in c) print "_c_mglru=" c["ENABLE_MGLRU"]
                print "_doze_cnt=" (dcnt + 0)
            }
        ' "$CONF")"
    fi

    _bg_cnt=0
    if [ -f "$STATEDIR/bg_restrict.list" ]; then
        _bg_cnt="$(awk '
            {
                sub(/#.*/, "")
                gsub(/[ \t\r\n]/, "")
                if ($0 != "" && $0 != "com.dsharnessmobile.shell" && !seen[$0]++) n++
            }
            END { print n + 0 }
        ' "$STATEDIR/bg_restrict.list" 2>/dev/null || echo 0)"
        is_uint "$_bg_cnt" || _bg_cnt=0
    fi

    _nl="
"
    _desc=""

    if [ "$_c_auto_5g" = "1" ]; then
        _sim_tag=""
        if [ -f "$SIM_DESC_FILE" ]; then
            _sim_tag="$(cat "$SIM_DESC_FILE" 2>/dev/null | tr -d '\r\n')"
        fi
        if [ -n "$_sim_tag" ]; then
            _line_net="[网络: $_sim_tag]"
        else
            _line_net="[网络: 5G跟随]"
        fi
        _desc="${_desc:+${_desc}${_nl}}${_line_net}"
    fi

    _bg_part=""
    if [ "$_c_doze_trim" = "1" ]; then
        _bg_part="Doze精简: $_doze_cnt"
    fi
    if [ "$_c_bg" = "1" ]; then
        _bg_part="${_bg_part:+${_bg_part} | }后台限制: $_bg_cnt"
    fi
    [ -n "$_bg_part" ] && _desc="${_desc:+${_desc}${_nl}}[$_bg_part]"

    _opt=""
    [ "$_c_perfetto" = "1" ] && _opt="${_opt:+${_opt}/}Perfetto"
    if [ "$_c_misight" = "1" ] && [ -x /system_ext/bin/misight ]; then
        _opt="${_opt:+${_opt}/}MiSight"
    fi
    if [ "$_c_wifi_scan" = "1" ] && [ "$_c_ble_scan" = "1" ]; then
        _opt="${_opt:+${_opt}/}Wi-Fi·BLE扫描关"
    elif [ "$_c_wifi_scan" = "1" ]; then
        _opt="${_opt:+${_opt}/}Wi-Fi扫描关"
    elif [ "$_c_ble_scan" = "1" ]; then
        _opt="${_opt:+${_opt}/}BLE扫描关"
    fi
    [ "$_c_mglru" = "1" ] && _opt="${_opt:+${_opt}/}MGLRU"
    [ -n "$_opt" ] && _desc="${_desc:+${_desc}${_nl}}[减负: $_opt]"

    [ -n "$_desc" ] || _desc="[所有优化项均已关闭]"
    printf '%s' "$_desc"
}

update_module_desc() {
    [ -f "$MODDIR/module.prop" ] || return 0
    _built_desc="$(build_module_desc)" || return 0
    set_module_desc "$_built_desc" || true
}
