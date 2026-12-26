#!/system/bin/sh
# busybox inotifyd 极速事件分发器: $1=events $2=watched_dir $3=subfile
# 无关文件在纯 shell case 内直接退出，零外部进程开销
case "$2/$3" in
    /data/system/users/0/settings_global.xml)
        MODDIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
        exec /system/bin/sh "$MODDIR/sim_5g_follow.sh" --event "$1" "$2" "$3"
        ;;
    /data/system/deviceidle.xml)
        MODDIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
        exec /system/bin/sh "$MODDIR/service.sh" --doze-event
        ;;
    /data/miuilog/misight/misight.pid)
        MODDIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
        exec /system/bin/sh "$MODDIR/telemetry.sh" --misight-event
        ;;
    *)
        exit 0
        ;;
esac
