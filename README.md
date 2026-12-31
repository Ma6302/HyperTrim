# HyperTrim

面向 **HyperOS（澎湃 OS）与通用 Android** 的克制型 KernelSU / SukiSU 续航与后台精简模块。

设计原则：**实证有效、事件驱动零轮询、零玄学参数、可视化可控、恢复成功后再清理备份。**

## 核心能力

1. **Doze 白名单精简与 AppOps 应用后台限制（双清单独立控制）**
   - WebUI「应用」页内建「Doze 白名单」与「后台限制」独立双视图，直接展示应用真实图标与中文名，两份清单互不干扰。后台限制总开关关闭时只保存勾选，开启时区分已生效和应用失败。
   - **Doze 白名单**：复用单进程 `busybox inotifyd` 监听 `/data/system/deviceidle.xml`（仅 `:y` 原子重命名），对抗 HyperOS `powerkeeper` 开机及事后回写，内置 3 次/10 分钟防拉锯熔断并在 WebUI 透出熔断状态。
   - **AppOps 后台限制**（`BG_RESTRICT=1`，独立清单 `bg_restrict.list` 默认为空零误杀）：可对全部已安装第三方应用及 Doze 可管组件独立施加 `RUN_ANY_IN_BACKGROUND=ignore`，不冻结、前台秒开，关闭总开关、取消勾选或卸载时按备份恢复，失败项保留。
   - 代码级硬保护 `com.dsharnessmobile.shell`（避免误移或限制导致 SSH 依赖断联）；开源默认清单为空，绝不误杀新用户应用。
2. **双卡 5G 随上网卡切换 + 闲时 4G + 智能双卡联动 + 通话防切网保护**
   - 动态读取 `dumpsys isub` 与活动数据卡，不写死卡槽、运营商或网络掩码，兼容 Android 17 二进制 `cmd phone` 掩码格式；通话中（VoNR/VoLTE）自动延后基带切换防止掉话。
   - 支持 **闲时双卡 4G 三档策略**（`IDLE_4G_MODE`）：
     - `off`（默认）：上网卡 5G，非上网卡 4G（保留 VoLTE 通话与短信）。
     - `nodata`：关闭移动数据开关时双卡均回退 4G（0 额外进程）。
     - `wifi_and_nodata`：连上 Wi-Fi 或关闭移动数据时双卡回退 4G（按需启动内核 Netlink `ip monitor address rule`，连 Wi-Fi 防抖 10s、断 Wi-Fi 3s 快切恢复 5G，覆盖路由器断网回退与连通性验证）。
   - 可选联动关闭 HyperOS 智能双卡（`smart_dual_sim` / `dual_mobile_data` / `application_dual_mobile_data` / `vice_slot_volte_data_enabled`），仅处理原值为 `1` 的键并持久化备份，关闭开关或卸载时按备份恢复。
3. **零轮询后台采集、无线静默扫描与内核 MGLRU 内存回收 + 锁核冲突预警**
   - **关闭 Perfetto 追踪**（`STOP_PERFETTO=1`，默认开）：设置 `persist.traced.enable=0`，由系统原生停止 `traced` / `traced_probes`。
   - **零轮询关闭 MiSight 采集**（`STOP_MISIGHT=1`，默认开，仅 HyperOS 自动检测生效）：通过同一 `inotifyd` 监听 `/data/miuilog/misight/misight.pid` 在复活瞬间停止，无需轮询看门狗，带防拉锯熔断；非小米机型自动跳过。
   - **关闭 Wi-Fi / 蓝牙后台静默扫描**（`DISABLE_WIFI_SCAN` / `DISABLE_BLE_SCAN`，默认关）：按需关闭 `wifi_scan_always_enabled` 与 `ble_scan_always_enabled`，备份原值，卸载还原。
   - **内核 MGLRU 内存回收**（`ENABLE_MGLRU`，默认关；`MGLRU_MIN_TTL_MS=1000`）：对已编译 `CONFIG_LRU_GEN` 但默认关闭的内核（如 Android 16/17 GKI 6.12），按需启用 `/sys/kernel/mm/lru_gen/enabled` 并配置 `min_ttl_ms=1000` 防抖窗口，降低内存回收阻塞（PSI）与 `kswapd` 单位 CPU 消耗；无节点内核自动禁用，关闭开关或卸载时按备份恢复，已备份节点不可写则保留记录。
   - **只读 `core_ctl` 锁核冲突预警**：打开 WebUI 时只读检测 CPU `core_ctl` 权限是否被其他模块锁死为只读，正常时隐藏，异常时告警。
4. **外置状态目录与按项恢复**
   - 用户配置与原始备份均保存在 `/data/adb/hyper_trim_state/`，通过 KernelSU 在线更新或重刷 Zip 不会冲掉原始掩码与配置。
   - `uninstall.sh` 适配 KernelSU `post-fs-data` 早启卸载：在模块目录删除前载入恢复脚本，等待开机后分别恢复各项。SIM 仅处理有备份的订阅，写入后若未确认，间隔 1 秒再读一次，回读一致才清除对应记录。卸载时有未完成项则等待 8 秒再试一次，仍失败则保留记录，不驻留后台。
   - **升级提示**：v2.3.2 起新记录保存接管时的真实掩码。旧记录可能已把 5G 位设为开启，无法反推出原开关。建议在卸载前让两张卡都在线，在 WebUI 关闭自动跟随并恢复，核对各卡网络偏好；如有必要手动调整后再开启跟随，以建立新备份。
   - 如果 WebUI 提示部分恢复失败，配置可能已关闭。待卡片或系统服务就绪后再次点击对应恢复按钮；MiSight 会在下次应用关闭策略时重试剩余属性，不重复请求已成功的服务启动。

## 安装与在线更新

1. 在 [Releases](https://github.com/Ma6302/HyperTrim/releases) 下载最新 `HyperTrim-v*.zip`；
2. 在 KernelSU / SukiSU Manager 中选择「从本地安装」并重启；
3. 打开模块 WebUI 按需勾选 Doze 应用与网络策略（WebUI 内所有开关均即时生效；首次刷入、在线更新或卸载模块后需重启一次）；
4. 后续版本支持在 KernelSU / SukiSU 模块页直接点击在线更新（`updateJson`）。

## 边界声明

- 不修改系统分区、不注入 Zygisk、不锁死 `core_ctl` / `migt`、不定时 `drop_caches`、不无差别杀后台。
- 实机开发与验证环境：Xiaomi 17（`pudding` / SM8850 / Android 17 / HyperOS OS4 / SukiSU Ultra）。
