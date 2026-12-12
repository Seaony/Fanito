<div align="center">

<a href="https://github.com/Seaony/Fanito/releases/latest"><img src="Fanito/AppIcon.icon/Assets/AppIcon-light.png" width="112" alt="Fanito"></a>

# Fanito

### 点一下菜单栏，看清这台 Mac 的状态。

**在菜单栏查看温度、风扇转速和功耗。**<br>
在支持的 Mac 上，还能按温度曲线调速，或让 macOS 自动控制风扇。

![macOS 15+](https://img.shields.io/badge/macOS-15%2B-000000?logo=apple&logoColor=white) ![Swift 5](https://img.shields.io/badge/Swift-5-F05138?logo=swift&logoColor=white) ![SwiftUI](https://img.shields.io/badge/UI-SwiftUI-0A84FF?logo=swift&logoColor=white)

**[下载](https://github.com/Seaony/Fanito/releases/latest)** &nbsp;·&nbsp; **[发版说明](docs/RELEASING.md)** &nbsp;·&nbsp; [English](README.md) · **简体中文**

</div>

<br>

## 适合你吗？

风扇突然加速时，打开面板就能对照最近 10 分钟、30 分钟或 1 小时的温度和转速变化。把鼠标停在图表上，可以查看具体读数。

- **查看系统状态**。面板有 CPU、内存、GPU、网络、存储和电源六个区块，可以拖动排序，也可以在设置里隐藏。
- **选择菜单栏读数**。风扇转速、整机功耗和温度三选一，可搭配图标、小图表或只显示数值。温度取 CPU 和 GPU 中较高的可用读数。
- **接收超限提醒**。CPU 占用率、内存使用率、启动卷使用率或 CPU 温度连续 30 秒达到或超过设定值时，Fanito 会发出通知。可选提示音和每 5 分钟重复提醒。

## 快速开始

**1 · 安装。** 从 **[最新版本](https://github.com/Seaony/Fanito/releases/latest)** 下载 DMG，打开后把 `Fanito.app` 拖进「应用程序」。

<sub>安装包同时支持 Apple 芯片和 Intel 芯片，需要 macOS 15 或更新版本。Fanito 通过 Sparkle 从 GitHub Releases 自动更新。</sub>

**2 · 打开面板。** 点菜单栏里的 Fanito 图标。鼠标停在图表或数值上能看到它的含义，按 **⌘R** 立即刷新。

**3 · 按需设置。** 点面板底部的齿轮或按 **⌘,**。在「显示」里选择菜单栏读数和面板区块，在「提醒」里开启通知并设置阈值。

**4 · 可选调速。** 只看读数无需安装控制服务。要调速，请在「设置 → 风扇」里安装控制服务。若 macOS 要求批准，在「系统设置」的「登录项」里允许 Fanito。

## 功能

### 待在菜单栏里

默认不显示 Dock 图标，需要时可以打开。面板从菜单栏图标下弹出。支持浅色和深色外观、英文和简体中文、登录时启动和应用内更新。

### 风扇控制

「自动」把风扇交给 macOS。「安静」「均衡」「强冷」按温度调速，可以在「风扇」设置里编辑曲线或新建一个自定义预设。手动模式可单独或同步调节风扇，0% 对应各自的最低转速。可以设定 15 分钟、30 分钟、1 小时后交还 macOS，或关闭倒计时。

### 按需采样

面板刷新间隔可设为 0.3 到 5 秒。无需显示实时读数时，常规采样会放慢。运行预设时，即使把刷新间隔设为 5 秒，Fanito 仍会约每 2 秒评估一次风扇曲线。

### 数据从哪来

Fanito 在本机读取系统计数器和硬件传感器。温度、风扇转速和功耗等数据依赖未公开的接口，部分 Mac 上可能读不到。采集方式和计算口径见 [数据源审计清单](docs/DATA_SOURCE_AUDIT.md)。

## 隐私

- 监控数据留在本机。Fanito 不需要账号，不收集使用统计。Sparkle 通过 GitHub Releases 检查和下载更新。
- 设置保存在 macOS 偏好设置里。为了在重启后接续图表，Fanito 约每分钟保存一次最近一小时的温度和风扇转速记录，退出时有变动会再保存。文件位于 `~/Library/Application Support/com.seaony.Fanito/thermal-history.json`。
- 在「设置 → 关于」手动导出的诊断报告包含电脑名称、应用和系统版本、处理器架构、CPU 与内存使用率、已挂载卷数和导出时间。你可以选择保存位置。

## 构建与验证

使用 Xcode 26.6 或更新版本。

```sh
git clone https://github.com/Seaony/Fanito.git
cd Fanito
xcodebuild -project Fanito.xcodeproj -scheme Fanito -configuration Debug \
  -derivedDataPath "$PWD/DerivedData" build
```

在仓库根目录运行测试。控制器使用假服务和独立偏好域。独立脚本用假驱动验证多风扇限幅、回滚、断连、睡眠和退出，并报告控制服务的行覆盖率。见[关键行为覆盖清单](docs/testing/关键行为覆盖.md)。

```sh
xcodebuild test -project Fanito.xcodeproj -scheme Fanito -destination 'platform=macOS' \
  -derivedDataPath "$PWD/DerivedData"
scripts/test-helper-shutdown.sh
```

要运行 Debug 版，请先退出已打开的 Fanito，再执行 `open DerivedData/Build/Products/Debug/Fanito.app`。

发版流程见 [发版说明](docs/RELEASING.md)。

## 致谢

自动更新用的是 [Sparkle](https://sparkle-project.org/)。

---

<div align="center">
  <sub>Mac 现在怎么样，点一下就知道。</sub>
</div>
