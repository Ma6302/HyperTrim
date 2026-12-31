# Changelog

## v2.3.5 (2026-12-31)

- **模块卡片动态状态展示**：零轮询事件驱动更新模块摘要（按三行分列展示网络策略、Doze/后台限制计数与已启用的减负项）；在 KernelSU / SukiSU 上优先通过 `ksud module config set -t override.description` 实现原生多行展示且不写盘 `module.prop`，在 Magisk / APatch 或旧版环境自动回退为单行原子更新，内容无变化时跳过写入。
- **WebUI 微动效优化**：为页面与子页切换、应用列表加载、操作按钮加载态、开关滑块、底部导航胶囊、对话框和 Toast 补充顺滑过渡动效，并支持 `prefers-reduced-motion`。
- 开机同步、后台限制总开关和单项勾选共用状态锁。配置项和 Doze 清单写入也走同一把锁，防止并发保存覆盖彼此的改动。
- AppOps 备份按完整文件更新。备份读取、改写或替换失败时保留原文件，并报告该项恢复失败。
- **AppOps 查询失败上报**：`list_bg_ignored_pkgs` 不再吞掉 `cmd appops query-op` 退出码；查询失败时 `status` / `bg-list` 返回 `queryOk: false`（`activeCount: null`），WebUI 明确提示「查询失败」，不再误报为 `0/N`。

## v2.3.4 (2026-12-31)

- **AppOps 状态提示**：区分仅保存勾选、确认生效和应用失败。概览按系统实际生效项计数，不把勾选或备份等同于生效。
- **AppOps 原值备份**：先读取并保存原值，成功后才写入后台限制；查询或备份失败时不修改系统状态。
- **Android 兼容性**：修复选中多个应用时，部分 Android 的 `awk` 无法读取多行参数导致状态 JSON 无效的问题。

## v2.3.3 (2026-12-30)

- **后台限制批量同步**：修复开机及手动同步时，系统服务因无权读取模块的私有清单而导致 AppOps 查询、设置及包检查失败的问题。Doze 清理也隔离清单输入。
- **恢复原设置**：手动恢复智能双卡，以及卸载时恢复后台限制、无线扫描和智能双卡，不再将备份文件传给系统服务。原有备份格式、失败保留逻辑和省电策略不变。

## v2.3.2 (2026-12-30)

- **SIM 按订阅恢复**：首次记录不再补上 5G 位，保存失败不切网。关闭自动跟随、一键恢复及卸载逐卡确认；写入后未确认时隔 1 秒再读一次，不重复写入。无备份的卡不改，缺卡、写入失败或回读不符的记录保留。忽略 CRLF 空行，卸载清理空备份文件。
- **旧版兼容**：v2.3.1 及更早版本的 SIM 备份可能已带 5G 位，升级不会重写这些记录。按旧备份恢复后，请核对每张卡的 5G 开关。
- **恢复结果提示**：WebUI 区分配置保存与实际恢复结果，SIM、遥测一键恢复和 AppOps 总开关等路径不再将恢复失败显示为成功。
- **单项开关与日志**：Perfetto、MiSight 各自执行并报告写入结果；AppOps 开启时跳过已确认卸载的应用，保留勾选。失败日志标红，SIM 手动恢复失败记录订阅、卡槽和目标掩码。
- **部分失败重试**：MiSight 的属性和服务启动分开恢复；扫描设置、遥测及 MGLRU 保留失败状态，已备份的内核节点缺失时不清除备份。

## v2.3.1 (2026-12-30)

- **加固全链路无损还原逻辑，还原失败时保留备份不误删**：
  - `telemetry.sh`（`restore_mglru` / `restore_one_prop` / `restore_one_setting` / `restore_all`）、`service.sh`（`restore_bg_restrict_pkg` / `sync_bg_restrict`）与 `sim_5g_follow.sh`（`restore_smart_dual_sim`）均改为确认写回成功后再清除对应备份记录；若写回失败则记录 `[restore-fail]` / `bg-restore-fail` 日志、保留原值备份并返回非零退出码（AppOps 还原遇到已卸载应用时，经 `pm` 确认包不存在后自动清理过期记录）。
  - `webui_api.sh bg-toggle restore` 改为先确认 AppOps 还原成功再从清单移除，失败时前端即时回滚开关并提示。
  - `uninstall.sh` 改为保留 `/data/adb/hyper_trim_state/` 至各项还原确认成功后逐项清除，全部还原成功后再通过 `rmdir` 实现零残留，避免早启卸载窗口中断或单项还原失败导致备份丢失。
- **修正 MGLRU 位掩码状态判断**：
  - 按 Linux 内核 `LRU_GEN_CORE`（bit 0 = `0x0001`）精确判断 `/sys/kernel/mm/lru_gen/enabled` 启停状态，修复部分内核默认值为 `0x0002` / `0x0004` / `0x0006` 时误判为已启用并跳过开启的问题；还原非全零掩码时原样写回原值。
- **收紧配置数值校验，防止前导零破坏 JSON 与超长整数溢出**：
  - `common.sh` 新增规范无前导零与位数防溢出校验 `is_uint_range`，覆盖 `MGLRU_MIN_TTL_MS`（`0..60000`）、`SIM_DEBOUNCE_SEC`（`1..30`）与 `WIFI_4G_DEBOUNCE_SEC`（`3..60`），拦截 `01000`、超长数字绕过上限等异常输入，并在 `webui_api.sh` 读取配置输出 JSON 前兜底清洗。

## v2.3.0 (2026-12-30)

- **新增内核 MGLRU 多代 LRU 内存回收开关**（`ENABLE_MGLRU`，默认关；`MGLRU_MIN_TTL_MS=1000`）：
  - 针对已编译 `CONFIG_LRU_GEN` 但默认关闭（`0x0000`）的内核（如 Android 16/17 GKI 6.12），支持一键写入 `y` 开启并同步配置 `min_ttl_ms=1000`（Google Android 标准工作集防抖窗口）；在同稳态 A/B/A 实机测试中显著降低内存阻塞（PSI `some` / `full`）与 `kswapd0` 单位回收 CPU 消耗，且与小米 `mi_reclaim` 完全兼容。
  - 自动检测 `/sys/kernel/mm/lru_gen/enabled` 读写能力，不支持的内核自动静默跳过并在 WebUI 置灰提示；首次开启时将原厂 `enabled` 与 `min_ttl_ms` 备份至 `/data/adb/hyper_trim_state/mglru.state`（不误伤出厂已开启 MGLRU 的机型），关闭开关、「恢复采集、扫描与 MGLRU 原值」或卸载模块均 100% 还原原值。
  - WebUI 概览页新增「内核 MGLRU 回收」实时状态读数行，策略页新增即时生效开关，无需重启即可热切换。
- **WebUI 首帧零闪烁与状态接口优化**：
  - 引入 `localStorage` 状态快照同步水合（Stale-While-Revalidate），再次打开 WebUI 在首帧绘制前即渲染完整双卡与运行状态，彻底消除先闪空占位再撑开布局的跳动；首次无缓存启动改为优雅淡入（带超时兜底）。
  - `webui_api.sh status` 将 8 次串行 `cmd settings get global` 合并为单次 `cmd settings list global` 提取，降低状态接口 Binder IPC 次数。

## v2.2.0 (2026-12-27)

- **Doze 白名单精简与应用后台限制彻底解耦、独立控制**：
  - 新增独立清单 `/data/adb/hyper_trim_state/bg_restrict.list` 与总开关 `BG_RESTRICT`（默认开，但初始清单为空、零误杀），不再与 Doze 白名单强绑定。
  - 底部「Doze」页升级为「**应用**」页，顶部内置「**Doze 白名单** / **后台限制**」独立分段切换：
    - 「Doze 白名单」仅管 Doze 省电豁免与防回写；
    - 「后台限制」自动加载全部已安装第三方用户应用 + Doze 可管组件，支持按应用独立开关 `AppOps RUN_ANY_IN_BACKGROUND=ignore`（支持搜索与全部/已限制/第三方筛选），即使应用不在 Doze 白名单中也可单独限制后台，而 GKD/输入法等也可只移出 Doze 或完全不限制后台。
  - 概览页新增「**应用后台限制**」独立状态行；策略页「应用后台限制（AppOps）」总开关支持一键临时关闭并无损还原原值（同时保留已勾选清单），再次开启自动恢复生效；卸载模块仍 100% 还原所有 `appops` 原值。
  - 从 v2.1.0 升级时自动平滑迁移原 `RESTRICT_TRIMMED_BG` 状态并清理旧配置键。

## v2.1.0 (2026-12-27)

### 新增功能
- **Doze 精简应用可选联动 AppOps 后台限制**（`RESTRICT_TRIMMED_BG`，默认关）：开启后自动对 Doze 精简清单内的应用施加 `RUN_ANY_IN_BACKGROUND=ignore`（自动备份原值、受保护应用跳过），关闭开关、恢复单个应用或卸载模块时 100% 无损还原；Doze 列表实时展示「后台受限」标签。
- **无线后台静默扫描治理**（`DISABLE_WIFI_SCAN` / `DISABLE_BLE_SCAN`，默认关）：支持一键无损关闭 `wifi_scan_always_enabled` 与 `ble_scan_always_enabled`，关闭开关或卸载自动还原原值（含 `__UNSET__` 键删除还原）。
- **只读健康与冲突预警**：打开 WebUI 自动只读检测 `core_ctl` 权限是否被其他模块锁为只读、以及 Doze / MiSight 防拉锯熔断冷却状态，健康时零占位隐藏，异常时概览页顶部提示（点「立即全量同步」可重置熔断）。
- **策略页新增「恢复采集与扫描原值」按钮**，接入后端 `restore-telemetry` 一键闭环还原。

### 稳定性与无损体验完善
- **升级 Wi-Fi Netlink 监听与防抖竞态修复**：`wifi_watch.sh` 升级为 `ip -o monitor address rule` 并匹配 `wlan[0-9]*` 与 `lookup rmnet_data`，覆盖 Wi-Fi 连通性验证慢、路由器断网但保留 IP 回退移动网以及双 Wi-Fi 场景；修正初始事件时尚未验证完成跳过 `WIFI_4G_DEBOUNCE_SEC` 的竞态。
- **通话中切网防掉话保护**：`sim_5g_follow.sh` 在 `mCallState=1/2` 通话期间自动延迟基带掩码切换，避免 VoNR/VoLTE 通话进出 Wi-Fi 时掉话或断音；切网失败时记录简短 `stderr` 便于排查。
- **开关关闭即刻对称还原**：关闭 `AUTO_5G_FOLLOW_DATA` 立即还原双卡 5G 掩码与智能双卡；关闭 `DISABLE_SMART_DUAL_SIM` 立即还原智能双卡原值；「恢复双卡 5G」同时关闭自动跟随避免下次事件重新写回 4G。
- **彻底无损卸载补全**：`uninstall.sh` 改用 PID 精确停止本模块 `ip monitor`（不误杀外部进程），并在卸载后同步无损还原 Doze 精简应用白名单、AppOps 后台限制与无线静默扫描设置；无 SIM 设备也可独立完成还原。
- **WebUI 与开机细节优化**：`doze-toggle` 合并为单次请求本地同步，减少 `ksu.exec` 往返卡顿；修正概览页遥测徽章综合判断；单卡设备自动显示「单卡射频仪」；`boot+120s` 增加守护进程存活与 `misight` 目标目录复检；`build_zip.py` 新增 `module.prop` 与 `update.json` 版本一致性校验。

## v2.0.1 (2026-12-27)

- **修复 HyperOS 双卡下关闭 Wi-Fi 后未恢复 5G 的问题**：HyperOS 双卡切换流量开关时 `global.mobile_data` 常驻为 `0`，现改为直接读取 `telephony.registry` 的 `mIsDataEnabled` 状态（跨单双卡通用，同时修正 WebUI 概览页移动数据状态显示）。
- **加固 Wi-Fi Netlink 监听**：`wifi_watch.sh` 移除 `dev wlan0` 启动参数改为全局 `ip -o monitor address` 再匹配 `wlan0`，避免开机 `wlan0` 未就绪或关闭 Wi-Fi 网卡销毁重建时监听退出。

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
