# Agent.md — MenuBarApp (`ProcExpMonitor`) 开发维护指南

本文档记录独立菜单栏系统监控项目 **MenuBarApp (`ProcExpMonitor`)** 的架构设计、CommandLineTools（无完整 Xcode）构建约束及关键实现细节。

---

## 1. 架构概览

- **定位**：完全独立、零第三方依赖、纯用户态运行的 macOS 顶部菜单栏系统与电池监控代理（`LSUIElement = true`，无 Dock 图标）。
- **Bundle 信息**：
  - 安装位置：`/Applications/ProcExpMonitor.app`
  - Bundle ID：`com.sysinternals.procexpmac.monitor`
  - 自启服务：`~/Library/LaunchAgents/com.sysinternals.procexpmac.monitor.plist`
- **模块划分**：
  - `Sources/ProcexpModel`：纯 Foundation 值类型契约（`ProcessID`、`ProcessRecord`、`SystemStats`、`BatteryInfo`、`HistoryRing`、`RGBA`、`ByteFormat`）及单进程速率追踪与排行引擎（`ProcessRateTracker`、`ProcessRanker`）。
  - `Sources/ProcexpSampling`：基于 `libproc`、`proc_pid_rusage(RUSAGE_INFO_V6)`（含单进程累积能耗 `ri_energy_nj`）与 `sysctl` 的无特权进程采样器。
  - `Sources/ProcexpGraphs`：Mach/sysctl/IOKit 系统资源采集（`SystemStatsProvider`）、`IOPowerSources` + `AppleSmartBattery` 电池与充电遥测及 RunLoop 零延迟电源监听（`BatteryStatsProvider`），以及 AppKit 曲线视图（`HistoryGraphView`、`HistoryGraphRepresentable`）。
  - `Sources/ProcexpNetwork`：单进程 IPv4/IPv6 Socket 枚举（`NetworkProvider`）与 IOKit `IOAccelerator` 系统 GPU 占用采集（`GPUStatsProvider`）。
  - `App/`：菜单栏状态项控制器（`MonitorAppDelegate.swift`）、观测状态与按需采样循环（`MonitorModel.swift`）、指标元数据与迟滞着色（`MonitorMetric.swift`）、SwiftUI Popover 仪表盘与排行榜抽屉及设置窗口（`MonitorGraphViews.swift`）。

---

## 2. 本机 CLT-only 构建约束

1. **SwiftUI SDK 选择**：
   - 在仅安装 CommandLineTools 的环境中，默认 `MacOSX27.2.sdk` 缺少 Xcode 专属的 `SwiftUIMacros` 插件。
   - 编译 `App/`（含 `@State` / `@Environment` / `@Bindable`）时，`Scripts/build_menubar_app.sh` 与 `Scripts/test_monitor_app.sh` 会自动检测并统一指定 `/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk`，同时复用 `build/clt-spm` 作为 SwiftPM 增量缓存目录。
   - **注意**：`App/` 下切勿使用 `#Preview` 宏（CLT 缺少 `PreviewsMacros`）。
2. **测试执行方式**：
   - CLT 下无 `XCTest`，验证统一通过 `bash Scripts/test_monitor_app.sh`（将 `App/` 编译为开启 `-enable-testing` 的动态库并链接 `Tests/MonitorAppRegression` 执行）与 `swift run MonitorSmoke`。

---

## 3. 关键设计要点与避坑清单

1. **低功耗按需进程扫描与 180ms 差值预热**：
   - Popover 关闭期间（`isPopoverOpen == false`）完全跳过全量进程扫描，仅采集轻量级系统指标、GPU 与电池状态。
   - 打开 Popover 时（`beginPopoverSession()`）立即采一次进程基线并在 `180ms` 后补采一次差值快照，使单进程瞬时 CPU%、磁盘 `B/s` 与能耗 `W/mW` 无需等待长轮询周期即可立即展示。
   - Network 排行榜仅在用户选中 `.network` 卡片时于后台线程按需扫描活跃 IP Socket。
2. **1:1 macOS 原生电池小图标与双层分区裁切文字**：
   - 电池外轮廓精确控制为 `20.5 × 10.6 pt` 主体（描边向内半宽内缩补偿）+ `1.35 × 3.8 pt` 左平右半圆 D 形正极触点（总宽 `22.5 pt`，槽宽 `24 pt`），并使用 SF Rounded Bold 比例圆体配合按电量填充边界左右双层裁切反差上色，确保任意电量与浅/深色菜单栏下清晰可读。
3. **`NSPopover` 定位与动态高度同步**：
   - `NSStatusBarButton` 默认 `isFlipped == true`，弹窗必须锚定 `.maxY`；展开/收起进程排行榜抽屉时通过 `syncPopoverSize()` 刷新 `hosting.view.fittingSize` 并更新 `popover.contentSize`。
4. **完全脱离 `Procexp-Mac` 独立运行**：
   - 运行期不探测、不依赖、不调用 `ProcExp.app` / `Procexp-Mac`；系统活动查看入口统一调用 macOS 原生 `/System/Applications/Utilities/Activity Monitor.app`。

---

## 4. 常用命令

```sh
bash Scripts/test_monitor_app.sh
bash Scripts/build_menubar_app.sh
bash Scripts/install_menubar_app.sh
bash Scripts/uninstall_menubar_app.sh
swift run MonitorSmoke
```
