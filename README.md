# SiliconPulse

轻量、低开销的 macOS Apple Silicon 原生硬核性能监控工具（纯 Swift / AppKit / IOKit 开发，无需 `sudo` 管理员权限即可直读底层硬件传感器）。

## 下载与安装

支持搭载 **Apple Silicon（M1 / M2 / M3 / M4 / M5 全系列）** 且运行 **macOS 14.0+** 的 Mac。

### 方式一：直接下载安装包（推荐）

- **[点击下载 SiliconPulse-macOS-AppleSilicon.dmg（磁盘映像安装包）](https://github.com/martin68688/SiliconPulse/releases/latest/download/SiliconPulse-macOS-AppleSilicon.dmg)**
- **[点击下载 SiliconPulse-macOS-AppleSilicon.zip（便携压缩包）](https://github.com/martin68688/SiliconPulse/releases/latest/download/SiliconPulse-macOS-AppleSilicon.zip)**
- 或前往 **[Releases 发布页](https://github.com/martin68688/SiliconPulse/releases/latest)** 查看全部版本。

> **首次打开提示**：由于应用未经过付费 Apple Developer ID 公证，首次从浏览器下载打开若遇到 macOS 提示“无法验证开发者”，可执行以下任一操作：
> 1. 在终端执行一行命令解除隔离属性：`xattr -cr /Applications/SiliconPulse.app`
> 2. 或前往 **系统设置 → 隐私与安全性**，滑到底部点击 **仍要打开**。

### 方式二：终端一行命令自动安装

自动下载最新版到 `/Applications`、移除隔离标记并立即启动：

```zsh
curl -fsSL https://raw.githubusercontent.com/martin68688/SiliconPulse/main/install.sh | zsh
```

---

## 核心特性

- **极简窄状态栏图标**：默认仅在顶部菜单栏占用约 `20pt` 宽度显示 `C / G`（CPU / GPU）双竖条，不挤占刘海屏空间；右键可切换百分比/多核细柱样式或快速查看 Top 5 高占用进程。
- **逻辑处理器独立波形网格**：自动识别不同核心簇类别（如 Super 超级核 / Performance 性能核 / Efficiency 能效核），每颗核心独立展示 60 秒实时利用率曲线、运行频率（GHz）、分摊单核功耗（W）与核心温度（°C）。
- **多引擎 GPU 监控**：展示 Device 总占用、Renderer 渲染管线、Tiler 分块器与 DVFS 硬件驻留四路曲线，以及实时频率（MHz）、功耗（W）、显存占用与温度。
- **电源与屏幕能量流向图（Sankey Flow）**：直读 `AppleSmartBattery` 与 `AppleSMC`，可视化展示「适配器/电池 → 整机 → 系统与芯片 / 内置屏幕背光 (`PDBR`) / 外接 USB-C 接口供电」实时能量分流与端口电压电流。
- **内存带宽、磁盘、网络与双风扇**：实时监控统一内存控制器读写带宽（`DRAM GB/s`）、NVMe SSD 吞吐与 IOPS、网络上下行速率、双风扇实际/目标转速 RPM 与多点热敏传感器温度。
- **应用与进程资源表**：支持按 `.app` 应用包折叠子进程、真实物理内存足迹（`phys_footprint`）、单进程磁盘速率、能耗评分热力着色及一键结束进程。
- **极低观测开销**：面板收起常驻后台时自动切换极简采样模式（单核 CPU 占用约 `0.5%–1%`，内存约 `35–45 MB`）；窗口支持自由拖拽缩放与桌面钉住常驻，字号与图表随窗口等比缩放。

---

## 从源码编译

环境要求：macOS 14.0+，Xcode Command Line Tools（Swift 6.0+）。

```zsh
git clone https://github.com/martin68688/SiliconPulse.git
cd SiliconPulse
./build_app.sh
open SiliconPulse.app
```

## License

[MIT](LICENSE)
