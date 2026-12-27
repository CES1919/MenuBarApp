<div align="center">

<img src="./Resources/AppIcon.svg" width="96" height="96" alt="MenuBarApp Icon" />

# MenuBarApp

**轻量、超低功耗、零第三方依赖的原生 macOS 顶部菜单栏系统资源与电池监控应用。**

<p>
  <a href="./README.md">English</a> · <strong>简体中文</strong>
</p>

<p>
  <img src="https://img.shields.io/badge/macOS-14.0%2B-000000?logo=apple&logoColor=white" alt="macOS 14.0+" />
  <img src="https://img.shields.io/badge/Swift-5.9%2B-F05138?logo=swift&logoColor=white" alt="Swift 5.9+" />
  <img src="https://img.shields.io/badge/Arch-Apple%20Silicon%20%7C%20Intel-blue" alt="Apple Silicon & Intel" />
  <img src="https://img.shields.io/badge/Dependencies-Zero-brightgreen" alt="零第三方依赖" />
  <img src="https://img.shields.io/badge/Built%20with-Vibe%20Coding-8A2BE2" alt="Vibe Coding" />
  <a href="./LICENSE"><img src="https://img.shields.io/badge/License-MIT-yellow.svg" alt="MIT License" /></a>
</p>

</div>

---

## 项目简介

**MenuBarApp** 是一款完全独立、无需特权的原生 macOS 菜单栏常驻代理（`LSUIElement = true`，无 Dock 图标），纯 Swift 编写，仅依赖苹果系统框架（`AppKit`、`SwiftUI`、`Observation`、`IOKit`、`Darwin`）。

它在提供实时多指标监控、原生比例电池小图标及可交互进程排行榜的同时，将后台常驻物理内存控制在 **~15 MB**、空闲唤醒低于 **1 次/秒**，适合长期无感常驻运行。

> **说明**：本项目是一款 **vibe coding** 产品，由 AI 辅助编程与人工审查、实机测试迭代构建而成。

---

## 核心特性

### 菜单栏实时监控
- **8 项可配置指标**：支持 `CPU`、`Physical Memory`、`GPU`、`Disk`、`Network`、`Swap`、`I/O` 与 `Battery`，可自由勾选并拖拽排序。
- **3 种展示样式**：`Value Only`（紧凑双行数值）、`Graph & Value`（数值 + 迷你柱图）与 `Graph Only`（纯迷你柱图）。
- **防闪烁迟滞着色**：按负载档位动态着色（电池采用反向极性），内置防抖回差区间，实时适配浅色/深色菜单栏（含多显示器混合亮暗壁纸场景）。
- **原生比例电池小图标**：内嵌电量比例填充条、充电/电源插头符号与双层分区裁切高反差百分比数字，并通过系统电源通知实现插拔电源即时切换。

### 可交互 Popover 与实时进程排行榜
- **实时历史曲线**：支持直接在 Popover 内拖拽卡片互换图表位置；悬停任意曲线即可查看同步时间轴十字准星与该时刻消耗最高的进程。
- **点击卡片展开 Top 10 进程**：点击任意图表卡片（或顶部电池状态胶囊）即可展开对应指标排行榜：
  - **CPU**：单进程瞬时 CPU 占用（`100% = 1 核`）。
  - **Memory / Swap**：单进程物理内存足迹与缺页换入计数。
  - **Disk / I/O**：单进程实时吞吐速率（`B/s`），空闲时回退按累积字节排序。
  - **Battery / Energy**：单进程实时 SoC 功耗（`W` / `mW`），并附带电池健康度、充放电功率、适配器功率、循环次数、电压及预计剩余时间。
  - **Network**：按需扫描并排行活跃 IPv4/IPv6 TCP/UDP Socket 连接数。
- **进程右键快捷操作**：复制进程名与 PID、复制 PID、在 Finder 中显示可执行文件，或一键打开 macOS 原生 `Activity Monitor.app`。

### 低功耗架构设计
- **息屏 / 锁屏 / 休眠自动挂起**：显示器休眠、锁屏或系统睡眠期间自动停止后台采样，唤醒/解锁后立即恢复。
- **Apple Silicon 能效核调度**：后台采样脱离主线程运行于低优先级 QoS，结合定时器合并与低电量模式自动降频，显著减少空闲唤醒。
- **按需进程扫描与分层采集**：Popover 关闭期间完全跳过全量进程枚举；仅在面板展示的指标与电池遥测自动降频同步，既保留打开即看的 2 分钟历史曲线，又避免无效内核查询。
- **零冗余重绘与按需 Tooltip**：展示内容未变时跳过菜单栏图像重建与合成，静态缓存字体与 SF Symbol，悬停提示仅在鼠标真实悬停时按需生成。
- **符合直觉的自启退出语义**：开启开机自启后，异常崩溃自动拉起，点击 `Quit MenuBarApp`（`⌘Q`）可正常退出而不被系统强行重启。

---

## 系统与硬件要求

### 操作系统
| 项目 | 要求与说明 |
| :--- | :--- |
| **macOS** | **macOS 14.0 (Sonoma)** 及以上 |
| **权限要求** | 普通用户权限即可——**无需 `root`、`sudo`、完全磁盘访问权限或特权守护进程** |

### 硬件支持
| 硬件类型 | 支持级别与说明 |
| :--- | :--- |
| **Apple Silicon（`arm64`，M 系列芯片）** | **完整原生支持**：能效核后台调度、系统 GPU 利用率、`AppleSmartBattery` 电源遥测及单进程 SoC 功耗（`W` / `mW`）。 |
| **Intel Mac（`x86_64`）** | **支持编译与运行**；若硬件未暴露 Apple Silicon 专属功耗字段，自动优雅降级。 |
| **MacBook 笔记本（内置电池）** | 自动启用电池图标、插拔电源即时通知与电池健康/功耗遥测面板。 |
| **台式 Mac**<br>（Mac mini / Mac Studio / iMac / Mac Pro） | 自动识别无内置电池环境，默认菜单栏组合自动隐藏电池项。 |
| **显示器** | 完整适配 Retina（`@2x` / `@3x`）与多显示器扩展屏，各屏幕独立动态适配深浅色菜单栏。 |

### 构建环境要求
- **Xcode Command Line Tools**（`xcode-select --install`，Swift 5.9+）——**无需安装完整版 Xcode**。
- **零第三方依赖**。

---

## 快速开始

```sh
# 1. 编译生成 Release 优化版应用包（build/MenuBarApp.app）
bash Scripts/build_menubar_app.sh

# 2. 编译、安装至 /Applications/MenuBarApp.app 并启用开机自启
bash Scripts/install_menubar_app.sh

# 3. 运行回归测试与系统采样冒烟检查
bash Scripts/test_monitor_app.sh
swift run MonitorSmoke

# 4. 卸载自启服务与 /Applications/MenuBarApp.app
bash Scripts/uninstall_menubar_app.sh
```

> 如需未优化的调试版构建，可执行：`BUILD_CONFIG=debug bash Scripts/build_menubar_app.sh`。

---

## 项目结构

| 路径 | 说明 |
| :--- | :--- |
| `App/` | 菜单栏应用主体：状态栏绘制、Popover 仪表盘、进程排行榜抽屉、设置窗口与 LaunchAgent 管理。 |
| `Sources/ProcexpModel/` | 纯 Foundation 数据契约、定长环形缓冲区、格式化工具与进程排行引擎。 |
| `Sources/ProcexpSampling/` | 基于 macOS `libproc` 与 `proc_pid_rusage` 的无特权进程采样引擎。 |
| `Sources/ProcexpGraphs/` | 系统 CPU/内存/交换/磁盘/网络采集、电池遥测与电源通知监听，以及 AppKit 历史曲线视图。 |
| `Sources/ProcexpNetwork/` | 单进程 IPv4/IPv6 Socket 枚举与 IOKit 系统 GPU 利用率采集。 |
| `Sources/MonitorSmoke/` | 命令行实时系统采样冒烟验证工具。 |
| `Tests/MonitorAppRegression/` | 独立回归测试套件。 |
| `Resources/AppIcon.svg` | 矢量应用图标源文件（构建时自动渲染并打包为 `AppIcon.icns`）。 |
| `Scripts/` | 构建、测试、安装与卸载脚本。 |

---

## 隐私与 macOS 公开 API 边界

- **100% 本地离线**：无任何网络请求与数据上报，仅写入本地偏好设置（`com.menubarapp.monitor`）及可选的用户级自启配置（`~/Library/LaunchAgents/com.menubarapp.monitor.plist`）。
- **仅使用 macOS 公开 API**：
  - **单进程 GPU 占用**：macOS 未向第三方无特权应用开放单进程 GPU 利用率接口；系统总 GPU 占用通过 `IOAccelerator` 采集，GPU 进程面板会如实说明该系统限制。
  - **单进程实时网速**：macOS 未提供公开的按 PID 统计网络字节数接口；为保持极低功耗且不依赖私有框架，Network 排行榜改为按活跃 IPv4/IPv6 Socket 数量排序。
  - **回环流量剔除**：系统网络速率自动排除回环接口（`lo0`），避免本机 `127.0.0.1` 进程通信导致外网速率虚高。

---

## 参考开源项目与致谢

**MenuBarApp** 的全部源码均基于苹果公开 SDK 独立使用 Swift 编写，未复制或嵌入任何第三方代码。交互设计与系统指标口径参考了以下宽松协议开源项目与官方文档：

- **[exelban/stats](https://github.com/exelban/stats)**（`MIT`）—— macOS 菜单栏系统监控体验、IOKit 电池/GPU 字段约定与紧凑多指标布局参考。
- **[giampaolo/psutil](https://github.com/giampaolo/psutil)**（`BSD-3-Clause`）—— macOS `sysctl`（`VM_SWAPUSAGE`、`NET_RT_IFLIST2`）、`proc_pid_rusage` 与 `IOBlockStorageDriver` 计数器口径参考。
- **Apple Developer Documentation**（`AppKit`、`SwiftUI`、`IOKit`、`Darwin` / `libproc`）—— macOS 官方公开系统与电源 API 文档。

---

## 开源协议

本项目基于 **[MIT License](./LICENSE)** 协议开源。
