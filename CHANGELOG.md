# Changelog

## v2.0.0 (2026-12-27)

- 正式更名为 **HyperTrim**（模块 ID：`hyper_trim`），面向 HyperOS / 通用 Android 开源发布。
- **全新 4 Tab 移动端 WebUI**（精密硬件仪表风，原生自适应系统浅/深色）：
  - **概览**：双卡 5G/4G 射频实时状态仪、守护进程与内存读数、Doze/采集状态与快捷同步。
  - **Doze**：刷入/开机自动扫描 `user` 级白名单，展示真实应用图标与中文名，支持搜索筛选、勾选即时生效、系统核心保护与 `system` 只读折叠展示。
  - **策略**：支持双卡 5G 自动跟随、智能双卡无损联动关闭、闲时双卡 4G 三档策略（`off` / `nodata` / `wifi_and_nodata`）、防抖调节、Doze 防回写、Perfetto/MiSight 零轮询减负。
  - **日志**：分类查看/清空日志与 GitHub 在线更新检查。
- **零轮询事件架构**：
  - 单进程 `busybox inotifyd` 统一监听 `settings_global.xml`、`deviceidle.xml` 与（HyperOS 默认开启的）`misight.pid`，按纯 shell 过滤与 `flock` 互斥防抖，含防拉锯熔断。
  - 仅在开启 `IDLE_4G_MODE=wifi_and_nodata` 时按需拉起内核 Netlink `ip monitor` 监听 Wi-Fi 状态（连 Wi-Fi 10s 防抖降 4G，断 Wi-Fi 3s 快恢复 5G）。
- **外置状态持久化与彻底无损卸载**：
  - 配置与原始备份统一存放在 `/data/adb/hyper_trim_state/`，重刷或在线更新不丢失。
  - 适配 KernelSU `post-fs-data` 早启卸载，自动脱离后台恢复双卡 5G 掩码、智能双卡原值与 Perfetto/MiSight 属性及进程，零文件与进程残留。
- 支持从旧版 `pudding_doze_trim` 刷入自动无缝迁移配置与掩码备份。
