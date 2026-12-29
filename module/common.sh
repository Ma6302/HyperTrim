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

find_busybox() {
    for _bb in /data/adb/ksu/bin/busybox /data/adb/ap/bin/busybox /data/adb/magisk/busybox; do
        [ -x "$_bb" ] && { echo "$_bb"; return 0; }
    done
    command -v busybox 2>/dev/null || return 1
}

ensure_dirs() {
    mkdir -p "$STATEDIR" "$LOGDIR" "$RUNDIR" 2>/dev/null
    if [ ! -f "$CONF" ] && [ -f "$MODDIR/config.conf" ]; then
        cp -f "$MODDIR/config.conf" "$CONF" 2>/dev/null || true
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
        awk -v k="$_key" -v v="$_val" '
            $0 ~ "^[[:space:]]*" k "=" {
                if (!done) { print k "=" v; done=1 }
                next
            }
            { print }
        ' "$CONF" > "$CONF.tmp" && mv -f "$CONF.tmp" "$CONF"
    else
        awk -v k="$_key" -v v="$_val" '
            BEGIN { ins=0 }
            !ins && /^[[:space:]]*#/ { print; next }
            !ins && /^[[:space:]]*[A-Z0-9_]+=/ { print; next }
            !ins { print k "=" v; ins=1 }
            { print }
            END { if (!ins) print k "=" v }
        ' "$CONF" > "$CONF.tmp" && mv -f "$CONF.tmp" "$CONF"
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
