# MenuBarApp (`ProcExpMonitor`)

轻量、零第三方依赖的原生 macOS 顶部菜单栏系统资源与电池实时监控应用（支持 CommandLineTools 无 Xcode 环境直接构建与常驻运行）。

## 核心特性

- **菜单栏多指标实时视图**：支持 `CPU`、`Physical Memory`、`GPU`、`Disk`、`Network`、`Swap`、`I/O` 与 `Battery` 自由组合、拖拽排序及三种显示样式（`Value Only` / `Graph & Value` / `Graph Only`）。
- **1:1 macOS 原生尺寸电池小图标**：内嵌实时电量比例填充条、充电闪电 / 电源插头徽标及双层分区裁切高反差百分比数字；通过 `IOPowerSources` RunLoop 事件源实现插拔电源零延迟切换。
- **可交互 Popover 仪表盘与进程排行榜**：
  - 悬停图表查看历史时间轴十字准星与瞬时 Top 进程；
  - 直接拖拽卡片互换图表布局位置；
  - **点击任意图表卡片（或顶部电池状态胶囊）**展开对应指标的实时 Top 进程排行榜（含基于 `RUSAGE_INFO_V6` `ri_energy_nj` 的单进程实时功耗 `W/mW`、实时磁盘吞吐速率 `B/s`、活跃 IP Socket 连接数及完整电池健康遥测）。
- **完全独立运行**：零外部守护进程依赖、不再探测或调用 `Procexp-Mac`；需要打开系统级完整进程视图时直接跳转 macOS 原生 `Activity Monitor.app`。

## 目录结构

| 路径 | 说明 |
| :--- | :--- |
| `App/` | 菜单栏应用主体（`NSStatusItem` 绘制、`NSPopover` 面板、进程排行榜抽屉、设置窗口与 LaunchAgent 管理）。 |
| `Sources/ProcexpModel/` | 核心值类型模型、电池状态契约与单进程差值速率/排行榜计算引擎。 |
| `Sources/ProcexpSampling/` | 基于 `libproc`、`RUSAGE_INFO_V6` 与 `sysctl` 的无特权进程采样引擎。 |
| `Sources/ProcexpGraphs/` | 系统 CPU/内存/磁盘/网络采集、电池 `IOPowerSources` + `AppleSmartBattery` 采集与 AppKit 历史曲线视图。 |
| `Sources/ProcexpNetwork/` | 单进程 TCP/UDP Socket 枚举与 IOKit `IOAccelerator` GPU 利用率采集。 |
| `Sources/MonitorSmoke/` | 命令行真实系统采样冒烟验证工具。 |
| `Tests/MonitorAppRegression/` | 独立回归测试套件（指标元数据、电池迟滞着色、排行榜排序、配置迁移、离屏图像渲染）。 |
| `Resources/AppIcon.appiconset/` | 应用图标原始 PNG 资源。 |
| `Scripts/` | 构建、安装（含 LaunchAgent 自启）、卸载与回归测试脚本。 |

## 快速开始

```sh
# 1. 运行核心模块真实系统冒烟测试
swift run MonitorSmoke

# 2. 运行应用完整回归测试套件
bash Scripts/test_monitor_app.sh

# 3. 仅编译生成 build/ProcExpMonitor.app
bash Scripts/build_menubar_app.sh

# 4. 编译并安装至 /Applications/ProcExpMonitor.app，同时注册并启动开机自启 LaunchAgent
bash Scripts/install_menubar_app.sh

# 5. 卸载常驻服务与应用
bash Scripts/uninstall_menubar_app.sh
```
