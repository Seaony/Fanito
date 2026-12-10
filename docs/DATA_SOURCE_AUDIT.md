# Fanito 数据源审计清单

审计日期：2026-08-27

本清单记录系统数据的来源，首页和菜单栏按需展示。重复展示的数据只审计一次；菜单栏复用同一份 `SystemSnapshot`，没有另行采样。

## 评级

- **A — 官方公开接口**：有平台或提供商公开文档，当前方案适合继续使用。
- **B — 系统接口或官方工具**：来自系统头文件、系统命令或正式产品接口，但缺少高层 SDK 契约。
- **C — 私有或未文档化接口**：系统能提供数据，但键名或格式可能随系统版本变化；没有语义相同的公开替代品。
- **D — 推导值**：由 A/B/C 数据计算而来，准确性取决于输入与定义。
- **E — 本地产品日志**：来自各客户端本地日志；日志格式不是公开稳定 API。
- **F — 未公开网络接口**：可用但不属于公开开发者 API，必须允许失败并保留缓存。

## 1. 主机与系统

| 数据 | 当前来源 | 评级 | 核对结论 |
| --- | --- | --- | --- |
| 电脑名称 | `SCDynamicStoreCopyComputerName` | A | 对应系统“电脑名称”，优于 DNS host name。 |
| 机型标识 | `sysctl hw.model` | B | 返回 Apple 机型标识，如 `Mac15,8`；系统本地查询是合理方案。 |
| 芯片名称 | `sysctl machdep.cpu.brand_string` | B | 返回处理器品牌字符串；显示层再移除重复的 `Apple` 前缀。 |
| macOS 版本 | `ProcessInfo.operatingSystemVersionString` | A | 官方公开接口，继续使用。 |
| Darwin 内核版本 | `uname` | B | POSIX 系统接口，继续使用。 |
| 逻辑 CPU 数 | `ProcessInfo.processorCount` | A | 官方公开接口，继续使用。 |
| 开机时长 | `ProcessInfo.systemUptime` | A | 官方公开接口；为单调系统运行时长。 |
| 1/5/15 分钟负载 | `getloadavg` | B | 标准系统负载平均值，不是 CPU 百分比；现有 tooltip 应维持该解释。 |
| 进程总数 | 成功读取的 `proc_listallpids` 结果数 | D | 是“Fanito 当前可读取的进程数”，权限受限进程可能不完整。 |
| 内存容量 | `ProcessInfo.physicalMemory` | A | 官方公开接口。 |
| 存储容量 | 根卷 `URLResourceValues.volumeTotalCapacity` | A | 官方公开接口。 |
| 屏幕物理尺寸 | `CGDisplayScreenSize` 的毫米对角线换算 | A/D | 公开接口；显示器未提供物理尺寸时可能为空，不能用像素分辨率冒充英寸。 |
| 屏幕像素分辨率 | `CGDisplayCopyDisplayMode` 的 `pixelWidth/pixelHeight` | A | 已从 `system_profiler` 私有 JSON 字段切换到 Core Graphics 公开接口。 |
| 屏幕刷新率 | `CGDisplayMode.refreshRate` | A | 已从字符串解析切换到 Core Graphics 公开接口；系统返回 0 时显示未知。 |

官方依据：[ProcessInfo](https://developer.apple.com/documentation/foundation/processinfo)、[CGDisplayMode](https://developer.apple.com/documentation/coregraphics/cgdisplaymode)、[CGDisplayScreenSize](https://developer.apple.com/documentation/coregraphics/cgdisplayscreensize%28_%3A%29)。

## 2. CPU

| 数据 | 当前来源 | 评级 | 核对结论 |
| --- | --- | --- | --- |
| 总占用率 | 两次 `host_processor_info(PROCESSOR_CPU_LOAD_INFO)` tick 差值 | A/D | 官方 Mach 接口；首个样本没有区间差值，显示 0 是正确的未知期处理。 |
| User | user tick 差值 / 总 tick 差值 | A/D | 定义正确。 |
| System | system tick 差值 / 总 tick 差值 | A/D | 定义正确。 |
| Nice | nice tick 差值 / 总 tick 差值 | A/D | 定义正确。 |
| Idle | idle tick 差值 / 总 tick 差值 | A/D | 定义正确。 |
| 每核心占用 | 每个处理器的非 idle tick 差值 | A/D | 与总占用使用同一时窗，方案一致。 |
| CPU 历史图 | 当前 CPU 样本序列 | D | 1 分钟保留快速样本，24 小时使用分钟样本；不是系统重启前的历史。 |
| Top CPU 进程 | 进程累计 CPU 时间差 / 采样间隔 | B/D | 允许单进程超过单核 100%；UI 当前按采样值排序。 |

官方依据：[host_processor_info](https://developer.apple.com/documentation/kernel/1502854-host_processor_info)。

## 3. 内存

| 数据 | 当前来源 | 评级 | 核对结论 |
| --- | --- | --- | --- |
| Total | `ProcessInfo.physicalMemory` | A | 官方公开接口。 |
| Free | `HOST_VM_INFO64.free_count × pageSize` | A/D | 定义正确。 |
| Cached | `(inactive_count + speculative_count) × pageSize` | A/D | 是 Fanito 的“可回收缓存”口径，不等同于 Activity Monitor 的 Cached Files 精确实现。 |
| Used | `Total - Free - Cached` | D | 是应用定义的实际占用口径；不能称作 Memory Pressure。 |
| Used % | `Used / Total` | D | 计算正确。 |
| Wired | `wire_count × pageSize` | A/D | 计算正确。 |
| Compressed | `compressor_page_count × pageSize` | A/D | 计算正确。 |
| Swap used | `sysctl vm.swapusage` | B | 系统接口，继续使用。 |
| Page ins | `vm_statistics64.pageins` | A | 累计计数。 |
| Page outs | `vm_statistics64.pageouts` | A | 累计计数。 |
| Faults | `vm_statistics64.faults` | A | 累计计数。 |
| 内存历史图 | `Used %` 样本序列 | D | 语义为占用率历史。 |
| Top memory 进程 | `proc_taskinfo.pti_resident_size` | B | 是 resident size，不是完整 footprint；界面应保持“Memory”而非“App Memory”措辞。 |

官方依据：[host_statistics64](https://developer.apple.com/documentation/kernel/1502863-host_statistics64)。

## 4. 网络

| 数据 | 当前来源 | 评级 | 核对结论 |
| --- | --- | --- | --- |
| 下载/上传速率 | 所有非 loopback 接口 `if_data` 字节计数差 / 时间 | B/D | 表示本机接口合计流量；VPN/bridge 可能重复计入，不能解读为运营商 WAN 速率。 |
| Received/Sent total | 所有非 loopback 接口累计字节 | B/D | 与速率口径一致，是本次开机以来的接口计数。 |
| 接口名、IPv4/IPv6、活跃状态 | `getifaddrs` | B | 标准本地接口枚举。 |
| 接口类型 | `SCNetworkInterfaceCopyAll` | A | 公共 SystemConfiguration 接口。 |
| 主接口、网关 | `SCDynamicStore` 的当前网络状态 | A/B | 系统动态状态查询，继续使用。 |
| Wi‑Fi SSID | `CoreWLAN.CWInterface.ssid` | A | 公开接口；受系统隐私权限影响时允许为空。 |
| Wi‑Fi RSSI | `CWInterface.rssiValue` | A | 公开接口，单位 dBm。 |
| Wi‑Fi PHY/频道/频段 | `CWInterface.activePHYMode/wlanChannel` | A | 公开接口；枚举到文字的映射需要随新 macOS 检查。 |
| Wi‑Fi 传输速率 | `CWInterface.transmitRate` | A | 是当前链路速率，不是互联网吞吐。 |
| 非 Wi‑Fi 链路速率 | `if_data.ifi_baudrate` | B | 继续使用。 |
| 网络历史图 | 下载/上传样本序列 | D | 跟随当前接口合计口径。 |

官方依据：[CoreWLAN](https://developer.apple.com/documentation/corewlan)、[System Configuration](https://developer.apple.com/documentation/systemconfiguration)。

## 5. 存储与磁盘

| 数据 | 当前来源 | 评级 | 核对结论 |
| --- | --- | --- | --- |
| 卷名、格式、挂载点 | `mountedVolumeURLs` + `URLResourceValues` | A | 官方公开接口。 |
| 总容量、可用容量 | `volumeTotalCapacity/volumeAvailableCapacity` | A | 当前显示“Free/Available”，语义正确；如未来表示“可安全写入量”应改用 `volumeAvailableCapacityForImportantUsage`。 |
| 已用容量与百分比 | 总容量 - 可用容量 | D | 计算正确。 |
| 读写字节/秒 | `IOBlockStorageDriver/Statistics` 累计值差 | C/D | I/O Registry 键未公开文档化；没有同等低成本公开实时 API。 |
| 读写 IOPS | 同一 Statistics 的操作次数差 | C/D | 同上。 |
| 盘型号、S.M.A.R.T.、TRIM、温度、总写入量 | NVMe/IOKit bridge | C | Apple 没有提供等价公共 SDK；必须允许不同硬盘或 macOS 版本返回空值。 |

官方依据：[URL resource keys](https://developer.apple.com/documentation/foundation/urlresourcekey)、[volumeAvailableCapacityForImportantUsage](https://developer.apple.com/documentation/foundation/urlresourcekey/volumeavailablecapacityforimportantusagekey)。

## 6. 进程

| 数据 | 当前来源 | 评级 | 核对结论 |
| --- | --- | --- | --- |
| PID | `proc_listallpids` | B | Darwin/libproc 接口。 |
| 名称、可执行路径 | `proc_name/proc_pidpath` | B | 无权限时使用保守回退值。 |
| CPU % | `pti_total_user + pti_total_system` 的差值 | B/D | 2 秒采样；隐藏时 30 秒。 |
| Resident memory | `pti_resident_size` | B | 是驻留内存。 |
| Threads | `pti_threadnum` | B | 当前线程数。 |
| 排序和 Relative CPU 条 | 上述 CPU % 相对当前最高项 | D | 视觉比较，不是另一套采样。 |

结论：当前一次枚举复用所有进程字段，并缓存名称/路径，已经避免每个页面重复调用；没有发现额外高频进程扫描。

## 7. 电池、温度、风扇与功耗

| 数据 | 当前来源 | 评级 | 核对结论 |
| --- | --- | --- | --- |
| 电量、充电状态、剩余/充满时间 | IOKit Power Sources (`IOPS*`) | A | Apple 公开接口，继续使用。 |
| 外接电源 | `AppleSmartBattery.ExternalConnected` | C | 未公开 registry 键；公开 IOPS 没有完全等价字段。 |
| 电池温度、循环次数、电压、电流 | `AppleSmartBattery` registry 属性 | C | 未公开键，允许为空。 |
| 电池健康文字 | `PermanentFailureStatus` 推导 | C/D | 只能给出粗粒度 Normal/Service recommended，不等同系统设置的完整健康诊断。 |
| 电池健康百分比 | `AppleRawMaxCapacity / DesignCapacity` | C/D | 是容量保持率估算，不是 Apple 对外承诺的“效率”。 |
| System input 功率 | `PowerTelemetryData.SystemPowerIn` | C | 未公开键，允许为空。 |
| CPU/GPU/ANE/RAM 功率 | Apple Silicon IOReport 能量计数差 / 时间 | C/D | 私有采样；没有等价公开 API。 |
| CPU/GPU 温度及全部传感器 | IOHIDEventSystemClient，M3 回退到 SMC 键 | C | 私有传感器名称可能变化；已有 0–110°C 合理值过滤。 |
| 风扇转速 | SMC `FNum/FxAc` | C | 私有 SMC 键；无风扇设备返回空值。 |
| 温度/电池历史图 | 上述当前值样本序列 | D | 只包含 Fanito 运行期间的数据。 |

官方依据：[IOKit Power Sources](https://developer.apple.com/documentation/iokit/kiopscurrentcapacitykey)、[time to empty](https://developer.apple.com/documentation/iokit/kiopstimetoemptykey)。

## 8. GPU 与显示器

| 数据 | 当前来源 | 评级 | 核对结论 |
| --- | --- | --- | --- |
| GPU 名称、registry ID | `MTLCopyAllDevices` / `MTLDevice` | A | 官方 Metal 接口。 |
| 统一内存能力 | `MTLDevice.hasUnifiedMemory` | A | 官方接口。 |
| 统一内存总量 | 统一内存设备复用物理内存容量 | A/D | Apple Silicon 口径正确。 |
| GPU 核心数、Metal family、vendor | 一次性 `system_profiler SPDisplaysDataType -json` | B/C | 没有等价公共字段；只在首次加载运行，不进入快速采样。 |
| 显示器像素分辨率、刷新率、物理尺寸 | Core Graphics | A | 本次已替换未公开 JSON 解析。 |
| GPU/Renderer/Tiler % | `IOAccelerator/PerformanceStatistics` | C | 未公开 registry 键；无公共实时全系统利用率 API。 |
| GPU allocated memory | `IOAccelerator` 的全系统分配字段 | C | 保留现有方案；`MTLDevice.currentAllocatedSize` 只适合当前进程创建的 Metal 资源，语义不同，不能替换。 |
| GPU 客户端名称、内存、利用率 | IOAccelerator 客户端累计时间 + libproc | C/D | 私有结构；以 PID 做差并允许进程退出。 |

官方依据：[MTLDevice](https://developer.apple.com/documentation/metal/mtldevice)、[currentAllocatedSize](https://developer.apple.com/documentation/metal/mtldevice/currentallocatedsize)、[CGDisplayMode](https://developer.apple.com/documentation/coregraphics/cgdisplaymode)。

## 9. 菜单栏、告警与图表

| 数据 | 当前来源 | 评级 | 核对结论 |
| --- | --- | --- | --- |
| 菜单栏 CPU/Memory/Network/Disk/Battery/Temp | 当前 `SystemSnapshot` 与对应历史 | D | 不另起采样器；多选只改变渲染。 |
| 首页及菜单栏图表 | recent/minute history | D | 首页使用最近 1 分钟的快速历史，菜单栏电池图使用最近 12 小时的分钟历史；tooltip 是同一个样本值。 |
| CPU/Memory/Disk/Temperature 告警 | snapshot 与用户阈值比较 | D | 通知遵循用户设置的阈值。 |

## 10. 采样与性能核对

| 工作 | 面板打开 | 面板隐藏 | 结论 |
| --- | --- | --- | --- |
| CPU、内存、接口字节、磁盘计数、GPU 快照 | 用户设置的 0.3–5 秒 | 至少 2 秒 | 打开时保证曲线，隐藏时降低常驻开销。 |
| 进程列表 | 2 秒 | 30 秒 | 名称/路径按 PID 缓存；合理。 |
| 电池、温度、卷、网络元数据 | 5 秒 | 60 秒 | 私有传感器不跟随 0.3 秒主循环；合理。 |

没有发现主采样重入：`SystemMonitor.refreshTask` 在上一轮完成前会拒绝新一轮，因此慢采样不会并发堆积。

## 11. 本次已处理与仍需明确授权的项目

已处理：

1. 屏幕像素分辨率与刷新率改用 Core Graphics 公开 API。

保留但明确标注限制：

1. GPU 全系统利用率/分配内存、温度、风扇、功耗和 NVMe 健康数据没有语义相同的公开 API，不能为了“公开”而换成错误含义的数据。
2. 网络总流量是所有非 loopback 接口合计。若要改成“主接口/WAN 口径”，会改变现有数据定义，需要单独确定产品口径。
