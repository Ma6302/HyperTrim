#!/system/bin/sh
# 仅在 IDLE_4G_MODE=wifi_and_nodata 时按需运行：内核 Netlink 阻塞监听 wlan 地址与默认路由规则变化（零轮询）
MODDIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
. "$MODDIR/common.sh"

ensure_dirs
IP_BIN="$(command -v ip 2>/dev/null || echo /system/bin/ip)"
[ -x "$IP_BIN" ] || exit 1

BB="$(find_busybox)"
FIFO="$RUNDIR/wifi.fifo"
IP_PID=""

cleanup() {
    [ -n "$IP_PID" ] && kill "$IP_PID" 2>/dev/null || true
    rm -f "$FIFO" "$WIFI_IP_PIDFILE"
    exit 0
}
trap cleanup INT TERM HUP EXIT

rm -f "$FIFO"
if [ -n "$BB" ] && "$BB" mkfifo "$FIFO" 2>/dev/null; then
    "$IP_BIN" -o monitor address rule > "$FIFO" 2>/dev/null &
    IP_PID=$!
    echo "$IP_PID" > "$WIFI_IP_PIDFILE"
    while IFS= read -r line; do
        case "$line" in
            *fe80:*) continue ;;
            *wlan[0-9]*|*"lookup rmnet_data"*)
                /system/bin/sh "$MODDIR/sim_5g_follow.sh" --wifi-event >/dev/null 2>&1 || true
                ;;
        esac
    done < "$FIFO"
else
    "$IP_BIN" -o monitor address rule 2>/dev/null | while IFS= read -r line; do
        case "$line" in
            *fe80:*) continue ;;
            *wlan[0-9]*|*"lookup rmnet_data"*)
                /system/bin/sh "$MODDIR/sim_5g_follow.sh" --wifi-event >/dev/null 2>&1 || true
                ;;
        esac
    done
fi
