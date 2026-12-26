#!/system/bin/sh
# SukiSU / KernelSU 模块卡片操作按钮：执行一次全量同步并打印实时健康报告
MODDIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
echo ">>> HyperTrim: 正在同步..."
/system/bin/sh "$MODDIR/service.sh" --now
echo ""
/system/bin/sh "$MODDIR/service.sh" --status
echo ""
echo "提示：可打开 HyperTrim WebUI 管理 Doze 白名单与全部策略开关。"
