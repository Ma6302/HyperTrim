#!/usr/bin/env bash
# 文件循环中的系统命令不可把私有清单作为 stdin 传给 Android 服务。
set -eu
cd "$(dirname "$0")/../module"
MODDIR=$PWD
source ./common.sh
STATEDIR=$(mktemp -d)
CONF=$STATEDIR/config.conf
BG_LIST=$STATEDIR/bg_restrict.list
APPOPS_STATE=$STATEDIR/appops_bg.state
SMART_STATE=$STATEDIR/smart_dual_sim.state
RADIO=$STATEDIR/radio_scan.state
LOG=$STATEDIR/run.log
trap 'rm -f "$CONF" "$BG_LIST" "$APPOPS_STATE" "$SMART_STATE" "$RADIO" "$LOG"; rmdir "$STATEDIR"' EXIT
source <(sed -n '/^trim_once() {/,/^has_target_in_xml() {/ { /^has_target_in_xml() {/!p; }' service.sh)
source <(sed -n '/^restore_smart_dual_sim() {/,/^}/p' sim_5g_follow.sh)
ensure_dirs() { :; }
is_protected_pkg() { return 1; }
get_conf() { echo 1; }
log_line() { echo "$2" >> "$LOG"; }
log_msg() { :; }
failed=0
fail() { echo "FAIL: $*" >&2; failed=1; }

# 模拟 system_server 拒绝接收普通文件描述符，允许管道和 /dev/null。
pm() { [[ ! -f /dev/stdin && $1 == path && $2 != com.gone ]]; }
cmd() {
    [[ ! -f /dev/stdin ]] || return 2
    case "$*" in
        'appops get com.kept RUN_ANY_IN_BACKGROUND') echo 'RUN_ANY_IN_BACKGROUND: allow' ;;
        'appops set com.kept RUN_ANY_IN_BACKGROUND ignore') restricted=1 ;;
        'appops set com.kept RUN_ANY_IN_BACKGROUND allow') restricted=0 ;;
        'settings put global smart_dual_sim 1') smart=1 ;;
        'settings put global wifi_scan_always_enabled 1') wifi=1 ;;
        'settings delete global ble_scan_always_enabled') ble=unset ;;
        *) return 1 ;;
    esac
}
dumpsys() {
    [[ ! -f /dev/stdin ]] || return 2
    case "$*" in
        'deviceidle whitelist') echo 'user,com.kept,12345' ;;
        'deviceidle whitelist -com.kept') return 0 ;;
        *) return 1 ;;
    esac
}
restricted=0 smart=0 wifi=0 ble=0
echo com.kept > "$CONF"
trim_once boot </dev/null
[[ $removed == 1 ]] || fail 'Doze removal inherited config'
printf 'com.gone\ncom.kept\n' > "$BG_LIST"
sync_bg_restrict boot || fail 'batch failed, including package lookup'
[[ $restricted == 1 && -f $APPOPS_STATE && $(<"$APPOPS_STATE") == com.kept=allow ]] || fail 'AppOps apply or original mode lost'
echo 'smart_dual_sim=1' > "$SMART_STATE"
restore_smart_dual_sim || fail 'manual smart restore failed'
[[ $smart == 1 && ! -e $SMART_STATE ]] || fail 'manual smart restore incomplete'

# 仅加载卸载后台脚本中的函数，不执行卸载入口。
source <(sed -n '/^RESTORE_BODY=/,/^)/p' uninstall.sh)
source <(printf '%s\n' "$RESTORE_BODY" | sed '/^if \[ "$(getprop sys.boot_completed/,$d; /^STATEDIR=/d')
restricted=1 smart=0
printf 'com.gone=default\ncom.kept=allow\ncom.retry=allow\n' > "$APPOPS_STATE"
if restore_appops_bg; then fail 'real write failure swallowed'; fi
[[ $restricted == 0 && -f $APPOPS_STATE && $(<"$APPOPS_STATE") == com.retry=allow ]] || fail 'uninstall should retain only failed app'
printf 'wifi_scan_always_enabled=1\nble_scan_always_enabled=__UNSET__\n' > "$RADIO"
restore_radio_scan || fail 'uninstall scan restore failed'
[[ $wifi == 1 && $ble == unset && ! -e $RADIO ]] || fail 'uninstall scan put/delete incomplete'
echo 'smart_dual_sim=1' > "$SMART_STATE"
restore_smart || fail 'uninstall smart restore failed'
[[ $smart == 1 && ! -e $SMART_STATE ]] || fail 'uninstall smart restore incomplete'
[[ $failed == 0 ]] || exit 1
echo 'PASS: private file stdin isolated during sync and restore'
