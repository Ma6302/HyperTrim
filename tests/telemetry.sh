#!/usr/bin/env bash
# 从仓库根目录运行：bash tests/telemetry.sh。仅操作临时目录，不需要 Android 设备。
set -eu
export ROOT="$(cd -- "$(dirname -- "$0")/.." && pwd)"
tmp=$(mktemp -d)
tele="$tmp/telemetry.state"
scan="$tmp/radio_scan.state"
mem="$tmp/mglru.state"
cleanup() {
    rm -f -- "$tmp/telemetry.sh" "$tmp/common.sh" "$tmp/calls" "$tmp/telemetry.log" \
        "$tele" "$scan" "$mem" "$tmp/enabled" "$tmp/min_ttl_ms"
    rmdir -- "$tmp"
}
trap cleanup EXIT

# 仅替换设备路径；保留公开入口、二次分派、状态读写和恢复逻辑。
sed -e 's|/system/bin/sh|bash|g' -e 's|/system_ext/bin/misight|"$BASH"|g' \
    -e 's|/sys/kernel/mm/lru_gen/|$MODDIR/|g' "$ROOT/module/telemetry.sh" > "$tmp/telemetry.sh"
cat > "$tmp/common.sh" <<'EOF'
. "$ROOT/module/common.sh"
STATEDIR=$MODDIR LOGDIR=$MODDIR RUNDIR=$MODDIR CONF=$MODDIR/config.conf
find_busybox() { :; }
get_conf() { echo "${!1:-0}"; }
getprop() { if [ "$1" = "$FAIL" ]; then echo 1; elif [ "$1" = persist.log.tag.misight ]; then echo W; else echo 0; fi; }
pidof() { [ "$FAIL" = ctl.stop ]; }
setprop() { echo "$*" >> "$MODDIR/calls"; [ "$1" != "$FAIL" ]; }
cmd() {
    if [ "$2" = get ]; then echo 0; return 0; fi
    echo "$*" >> "$MODDIR/calls"
    [ "$4" != "$FAIL" ]
}
EOF

export STOP_MISIGHT=0 STOP_PERFETTO=0 DISABLE_WIFI_SCAN=0 DISABLE_BLE_SCAN=0 ENABLE_MGLRU=0 FAIL=''
errors=0
check() {
    local message=$1
    shift
    if ! "$@"; then
        echo "FAIL: $message" >&2
        errors=$((errors+1))
    fi
}
run() {
    local rc=0
    : > "$tmp/calls"
    bash "$tmp/telemetry.sh" "$1" || rc=$?
    check "$1: expected $2, got $rc (FAIL=$FAIL)" test "$rc" = "$2"
}

printf '%s\n' MISIGHT_STOPPED=1 persist.log.tag.misight=I persist.sys.misight.detectswtich=1 > "$tele"
FAIL=persist.log.tag.misight run --now 1
check 'only failed property retained' test "$(<"$tele")" = persist.log.tag.misight=I
check 'service restarted' grep -qx 'ctl.start misight' "$tmp/calls"
run --apply 0
check 'retry only the property, not ctl.start' test "$(<"$tmp/calls")" = 'persist.log.tag.misight I'
check 'property retry cleared state' test ! -e "$tele"

echo MISIGHT_STOPPED=1 > "$tele"
FAIL=ctl.start run --apply 1
check 'failed start kept marker' test "$(<"$tele")" = MISIGHT_STOPPED=1
run --now 0
check 'service retry cleared state' test ! -e "$tele"

echo persist.traced.enable=1 > "$tele"
echo wifi_scan_always_enabled=1 > "$scan"
FAIL=persist.traced.enable run --now 1
check 'Perfetto backup kept' test -s "$tele"
check 'Perfetto failure did not skip scan restore' test ! -e "$scan"
run --now 0

printf '%s\n' wifi_scan_always_enabled=1 ble_scan_always_enabled=__UNSET__ > "$scan"
FAIL=wifi_scan_always_enabled run --apply-scan 1
check 'BLE restored despite Wi-Fi failure' test "$(<"$scan")" = wifi_scan_always_enabled=1
FAIL=wifi_scan_always_enabled run --apply 1
run --apply-scan 0
check 'scan retry cleared state' test ! -e "$scan"
echo ble_scan_always_enabled=__UNSET__ > "$scan"
FAIL=ble_scan_always_enabled run --apply-scan 1
check 'failed BLE deletion kept backup' test -s "$scan"
run --apply-scan 0

run --now 0
STOP_PERFETTO=1 STOP_MISIGHT=1 DISABLE_WIFI_SCAN=1 DISABLE_BLE_SCAN=1 run --apply 0
check 'unchanged targets need no writes' test ! -s "$tmp/calls"
run --restore 0

echo orig_enabled=0x0006 > "$mem"
echo persist.log.tag.misight=I > "$tele"
run --apply-perfetto 0
check 'Perfetto does not restore MiSight' test ! -s "$tmp/calls"
echo persist.traced.enable=1 > "$tele"
run --apply-misight 0
check 'MiSight does not restore Perfetto' test ! -s "$tmp/calls"
run --apply-mglru 1
run --now 1
run --restore 1
check 'missing enabled node kept backup' test -s "$mem"
echo y > "$tmp/enabled"
run --apply-mglru 0
check 'TTL not required without TTL backup' test ! -e "$mem"
printf '%s\n' orig_enabled=0x0006 orig_min_ttl_ms=500 > "$mem"
run --apply-mglru 1
check 'missing TTL node kept backup' test -s "$mem"
echo 1000 > "$tmp/min_ttl_ms"
run --apply-mglru 0
check 'restored enabled' test "$(<"$tmp/enabled")" = 0x0006
check 'restored TTL' test "$(<"$tmp/min_ttl_ms")" = 500
check 'MGLRU retry cleared state' test ! -e "$mem"
STOP_PERFETTO=1 FAIL=persist.traced.enable run --apply-perfetto 1
for prop in persist.sys.misight.detectswtich persist.sys.perfdebug.monitor.enable persist.log.tag.misight ctl.stop; do
    STOP_MISIGHT=1 FAIL=$prop run --apply-misight 1
done
run --restore 0

if [ "$errors" -ne 0 ]; then echo "$errors telemetry checks failed" >&2; exit 1; fi
echo 'telemetry: OK'
