# Fanito 数据源审计清单

2026-12-11 按仓库实现核对。面板、菜单栏和提醒共用 [SystemSampler](../Fanito/Services/SystemSampler.swift) 的采样结果，由 [SystemMonitor](../Fanito/Services/SystemMonitor.swift) 管理刷新和历史。快照里的各项可能采自不同时间，刷新界面时会复用尚未到期的读数。

评级沿用原清单。A 表示公开 API，B 表示系统接口或系统头文件，C 表示私有接口或未公开的属性，D 表示根据读数计算。C 类数据可能因机型或系统版本而缺失。

## 1. 系统区块

[面板](../Fanito/Views/Panel/SystemSection.swift) 提供六个可排序、可隐藏的系统区块。CPU 显示各核心当前负载，内存显示各类用量，GPU、网络和存储显示近期变化，电源区块显示电量和功率流向。

| 数据 | 来源 | 评级 | 口径与限制 |
| --- | --- | --- | --- |
| CPU 总占用率、每核心占用率 | [host_processor_info](https://developer.apple.com/documentation/kernel/1502854-host_processor_info) 的 `PROCESSOR_CPU_LOAD_INFO` | A/D | 相邻两次采样的非空闲 tick 增量占总增量的比例。首次没有差值，显示 0。 |
| 核心分组 | `IODeviceTree:/cpus` 的 `cluster-type`、`logical-cpu-id` | C | 用能效核 ID 划分性能核和能效核，读不到时按核心编号显示。 |
| 内存总量、已用量 | [ProcessInfo](https://developer.apple.com/documentation/foundation/processinfo) 的 `physicalMemory` 和 [host_statistics64](https://developer.apple.com/documentation/kernel/1502863-host_statistics64) 的 `HOST_VM_INFO64` | A/D | 已用量取总量减去 `(free_count + external_page_count) × 页大小`，最低为 0。提醒使用已用量占总量的比例。 |
| 联动内存、压缩内存、App 内存 | `wire_count`、`compressor_page_count` 和已用量 | A/D | 前两项分别乘以页大小。App 内存由已用量扣除前两项估算，最低为 0。 |
| 内存压力 | `sysctl kern.memorystatus_vm_pressure_level` | C | 独立于内存使用率。警告或严重时，面板将内存数字标红。 |
| GPU 利用率 | `IOAccelerator → PerformanceStatistics → Device Utilization %` | C | 多个设备取最高读数。没有可用的统计字典时显示空缺。 |
| 主网络接口 | [System Configuration](https://developer.apple.com/documentation/systemconfiguration) 的 `SCDynamicStore`、`if_nametoindex` | A/B | 优先选择 IPv4 的 `PrimaryInterface`，缺失时查 IPv6。仅统计该接口，忽略回环和未运行的接口。 |
| 下载、上传速率 | `sysctl NET_RT_IFLIST2` 返回的 `ifi_ibytes`、`ifi_obytes` | B/D | 字节增量除以经过时间。接口名或索引变化时重建基线。单次读取失败时显示 0，保留最后一次有效计数与时间。 |
| 启动卷容量 | `statfs("/")` 的 `f_blocks`、`f_bavail`、`f_bsize` | B/D | 块数乘以块大小得到总量和可用量，二者之差为已用量。磁盘空间提醒只看启动卷。 |
| 磁盘读写速率 | `IOBlockStorageDriver → Statistics` 的 `Bytes (Read)`、`Bytes (Write)` | C/D | 按设备的注册表 ID 分别计算读写速率，再合计。新设备先建立基线，读取中断后从该设备上次有效读数计算。外接盘也可能计入。 |

## 2. 电源、温度与风扇

| 数据 | 来源 | 评级 | 口径与限制 |
| --- | --- | --- | --- |
| 电量、充电状态、剩余时间 | [IOKit Power Sources](https://developer.apple.com/documentation/iokit/kiopscurrentcapacitykey) | A/D | 使用首个电源的当前容量和最大容量计算百分比。剩余时间为负时按未知处理。 |
| 外接电源、循环次数 | `AppleSmartBattery` 的 `ExternalConnected`、`CycleCount` | C | 取决于硬件提供的属性。 |
| 整机功耗、适配器输入功率 | `PowerTelemetryData` 的 `SystemLoad`、`SystemPowerIn` | C/D | 分别从毫瓦换算为瓦，菜单栏的功耗取整机负载。 |
| 电池功率 | `Voltage`、`InstantAmperage` | C/D | 电压和电流分别换算为伏和安后相乘，正数表示电池充电，负数表示电池供电。 |
| 电池温度 | `AppleSmartBattery.Temperature` 或电池包、电池的 `BatteryData.Temperature` | C/D | 原始值除以 100 得摄氏度。 |
| CPU、GPU 温度 | [SensorBridge](../Fanito/Services/SensorBridge.m) 的 IOHID 温度服务和 [SMC 读取器](../Fanito/Services/SMCSensorReader.swift) | C/D | 按 CPU、GPU 分组，对 10–110°C 的有效读数分别求平均。缺失时，M3 和 Intel 机型会尝试对应的 SMC 键。 |
| SSD 温度 | NVMe SMART 的 `TEMPERATURE` | C/D | 采用首个成功读取的 NVMe 设备，按开尔文换算。失败时历史图可能沿用旧值，调速曲线会排除标为过期的读数。 |
| 风扇转速和范围 | SMC 的 `FNum`、`FxAc`、`FxMn`、`FxMx` | C | 逐台读取实际转速，缓存硬件范围。无风扇或读不到时可能没有读数。 |
| 目标转速 | `FxTg` 或 [FanController](../Fanito/Services/FanController.swift) 计算的目标 | C/D | 自动模式读取系统目标，Fanito 接管时优先显示计算目标。实际转速单独显示。 |

[温度曲线](../Fanito/Models/FanControl/FanCurve.swift) 可选 CPU、GPU、二者中较高的有效温度、SSD 或电池。控制点按摄氏度和百分比设置，每台风扇的 0% 到 100% 对应各自的最低到最高转速。预设日常调速有降速滞后和步长限制，实际下发的目标可能与当前温度直接查曲线所得的值不同。

读取数据无需安装控制服务。预设和手动调速由 [后台服务](../FanitoHelper/FanitoHelperService.swift) 写入硬件。预设持续约 30 秒缺少所需温度时，Fanito 会请求交还 macOS。睡眠前服务也会尝试交还，完整唤醒后预设要等新读数才能重新接管。手动模式的定时交还从接管成功后开始，睡眠期间暂停。

## 3. 菜单栏、历史与提醒

- [菜单栏](../Fanito/Views/Components/MenuBarStatusLabel.swift) 每次显示一项。转速可选最快、平均或最慢，功耗取整机负载，温度取 CPU 和 GPU 中较高的有效值。小图表最多显示最近 18 个有效点。
- [温度和风扇历史](../Fanito/Views/Panel/TemperatureSection.swift) 按 5 秒合并一次，同一时段保留每项最近的有效值和各传感器的最高温度。图表可看最近 10 分钟、30 分钟或 1 小时。悬停读数按图上的时间段取平均，峰值取所选范围内的最高记录。风扇柱高按各风扇在自身转速范围内的百分比取平均。
- GPU、网络、磁盘读写和整机功耗的近期记录只在内存保留约 1 分钟。网络和磁盘图各显示最多 30 个样本。
- [提醒](../Fanito/Services/AlertMonitor.swift) 默认关闭。开启后，CPU 占用率、内存使用率、启动卷使用率和 **CPU 温度** 的默认阈值依次为 85%、90%、90% 和 80°C。连续达到或超过阈值至少 30 秒才发通知，慢速指标越线后会复查，重复使用缓存不能单独确认持续超限。修改某项阈值后仅该项重新计时。可选每 5 分钟重复提醒。

## 4. 刷新节奏

下表列出常规目标间隔。传感器读取耗时、手动刷新和窗口切换都会影响实际时间。打开面板或需要实时读数的设置页会加快刷新，单独打开「通用」或「关于」不会提高常规采样频率。温控额外触发的采样会跳过 CPU 负载、内存、网络、磁盘读写和 GPU 利用率。

| 工作 | 常规间隔 | 按需调整 |
| --- | --- | --- |
| CPU、内存、网络和磁盘计数、GPU 利用率、风扇转速 | 实时界面可选 0.3、0.5、1、2、5 秒，默认 0.5 秒 | 后台常规采样间隔至少 2 秒。 |
| 主网卡、磁盘与 GPU 设备列表、启动卷容量 | 实时界面约 5 秒，后台约 60 秒 | 打开界面或强制刷新时可提前更新。 |
| 电源、CPU 和 GPU 温度 | 实时界面约 5 秒，后台约 60 秒 | 运行预设或菜单栏显示温度、功耗时会加快读取。 |
| 预设曲线评估 | 约 2 秒 | 选择 5 秒界面刷新也保留温控节奏。评估时仅在需要改变目标或重新接管时下发。 |
| SSD SMART | 约 5 分钟 | 使用 SSD 温度调速时约 15 秒。 |

## 5. 本机保存和导出

偏好设置和预设存入 macOS 的 `UserDefaults`。温度与风扇历史约每分钟保存一次，正常退出时有变动会再保存。文件位于 `~/Library/Application Support/com.seaony.Fanito/thermal-history.json`。启动时只载入最近一小时的数据，未运行期间不补采。

面板底部的运行时间取自 `ProcessInfo.systemUptime`。[关于页](../Fanito/Views/Settings/AboutSettings.swift) 仅在用户导出诊断报告时查询电脑名称和已挂载卷数。名称优先取 `SCDynamicStoreCopyComputerName`，读不到时使用主机名。报告还包含应用版本和构建号、macOS 版本和构建号、处理器架构、CPU 与内存使用率及导出时间，保存在用户选择的位置。
