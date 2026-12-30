#!/system/bin/sh
# 只定义函数。卸载时整段预读到后台脚本，不能依赖模块目录或 common.sh。
dec_to_bin() {
    awk -v n="$1" 'BEGIN{
        if (n <= 0) { print "0"; exit }
        b=""
        while (n > 0) { b = (n % 2) b; n = int(n / 2) }
        print b
    }'
}

read_active_sims() {
    dumpsys isub 2>/dev/null | awk '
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
    '
}

# Android 网络类型掩码为十进制整数，非法或超出精确转换范围的记录不下发。
valid_sim_mask() {
    case "$1" in ''|*[!0-9]*|0?*) return 1 ;; esac
    [ "${#1}" -le 15 ]
}

restore_sim_record() {
    _sid=${1%%=*}
    _target=${1#*=}
    _matched_slot='-'
    case "$_sid" in ''|*[!0-9]*) return 1 ;; esac
    [ "$_sid" != "$1" ] && valid_sim_mask "$_target" || return 1
    while IFS='|' read -r _id _slot _mask _name; do
        [ "$_id" = "$_sid" ] || continue
        _matched_slot=$_slot
        [ "$_mask" = "$_target" ] && return 0
        _bin="$(dec_to_bin "$_target")" || return 1
        [ -n "$_bin" ] || return 1
        cmd phone set-allowed-network-types-for-users -s "$_slot" "$_bin" >/dev/null 2>&1 || return 1
        # 只在尚未确认时多读一次，不重复下发切网命令。
        for _delay in 0 1; do
            [ "$_delay" = 0 ] || sleep 1
            _observed="$(read_active_sims)"
            printf '%s\n' "$_observed" | grep -q "^${_sid}|${_slot}|${_target}|" && return 0
        done
        return 1
    done <<EOF
$_active
EOF
    return 1
}

restore_sims_once() {
    _file="$STATEDIR/sim_masks.state"
    [ -f "$_file" ] || return 0
    _records="$(cat "$_file")" || return 1
    _cr="$(printf '\r')"
    _pending=""
    while IFS= read -r _record; do
        _record=${_record%"$_cr"}
        [ -n "$_record" ] || continue
        # 每张卡单独确认当前卡槽，避免上一张卡的空回读或旧映射影响下一张卡。
        _active="$(read_active_sims)"
        if ! restore_sim_record "$_record"; then
            if command -v log_msg >/dev/null 2>&1; then
                log_msg "[restore-fail] SIM sub=$_sid slot=$_matched_slot target=$_target; backup kept"
            fi
            _pending="${_pending}${_record}
"
        fi
    done <<EOF
$_records
EOF
    if [ -n "$_pending" ]; then
        printf '%s' "$_pending" > "$_file.tmp" && mv -f "$_file.tmp" "$_file"
        return 1
    fi
    rm -f "$_file"
}
