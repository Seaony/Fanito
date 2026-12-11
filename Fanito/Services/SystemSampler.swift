import Darwin
import CoreGraphics
import CoreWLAN
import Foundation
import IOKit
import IOKit.ps
import Metal
import SystemConfiguration

actor SystemSampler {
    private struct HostIdentity {
        let name: String
        let model: String
        let chip: String
        let operatingSystem: String
        let kernel: String
        let processorCount: Int
        let efficiencyCores: [Int]
    }

    private struct CPUTicks {
        let user: UInt64
        let system: UInt64
        let idle: UInt64
        let nice: UInt64

        var total: UInt64 { user + system + idle + nice }
    }

    private struct NetworkMetadata {
        let primaryInterfaceName: String?
        let gateway: String?
        let proxy: NetworkProxyUsage?
        let interfaceKinds: [String: String]
        let wifi: WiFiUsage?
    }

    private struct GPUHardwareMetadata {
        let name: String?
        let vendor: String?
        let coreCount: Int?
        let metalSupport: String?
        let mainDisplayResolution: String?
        let mainDisplayDiagonalInches: Double?
        let mainDisplayRefreshRateHertz: Double?
    }

    private var previousCPUTicks: [CPUTicks] = []
    private var previousNetworkBytes: (
        interfaceName: String?,
        received: UInt64,
        sent: UInt64,
        date: Date
    )?
    private var previousDiskCounters: (
        readBytes: UInt64,
        writtenBytes: UInt64,
        readOperations: UInt64,
        writeOperations: UInt64,
        date: Date
    )?
    private var previousEnergyCounters: (values: [String: Double], date: Date)?
    private let smcReader = SMCSensorReader()

    private var hostIdentity: HostIdentity?
    private var gpuDevices: [GPUDeviceInfo] = []
    private var didLoadGPUDevices = false
    private var cachedVolumes: [VolumeUsage] = []
    private var cachedDriveHealth = DriveHealth()
    private var cachedNetworkMetadata = NetworkMetadata(
        primaryInterfaceName: nil,
        gateway: nil,
        proxy: nil,
        interfaceKinds: [:],
        wifi: nil
    )
    private var cachedPower = PowerUsage()
    /// 最近一次读到的 FNum、Ftst。
    private var reportedFanCount = 0
    private var fanForceTestSet: Bool?
    private var lastPeripheralSample: Date?
    private var lastDriveHealthSample: Date?
    private var lastLiveThermalSample: Date?

    private let peripheralInterval: TimeInterval = 5
    private let driveHealthInterval: TimeInterval = 5 * 60
    private let idlePeripheralInterval: TimeInterval = 60

    // 面板隐藏时放慢采样，菜单栏不需要这么频繁地更新。
    private var isPanelVisible = false

    func setPanelVisible(_ isVisible: Bool) {
        isPanelVisible = isVisible
    }

    /// livePower：菜单栏显示功耗或温度，面板关着也要按预设模式的节奏读温度、功耗这一块
    func sample(forceSlowMetrics: Bool = false, livePower: Bool = false) -> SystemSnapshot {
        let now = Date()
        let demand = FanThermalDemand.current
        if hostIdentity == nil {
            hostIdentity = Self.loadHostIdentity()
        }
        if !didLoadGPUDevices {
            gpuDevices = Self.loadGPUDevices()
            didLoadGPUDevices = true
        }
        if forceSlowMetrics || shouldRefresh(
            lastPeripheralSample,
            at: now,
            interval: isPanelVisible ? peripheralInterval : idlePeripheralInterval
        ) {
            cachedVolumes = sampleVolumes()
            cachedPower = samplePower()
            cachedNetworkMetadata = Self.loadNetworkMetadata()
            lastPeripheralSample = now
            lastLiveThermalSample = now
        } else if demand.needsLiveChipTemperature || livePower,
                  shouldRefresh(lastLiveThermalSample, at: now, interval: FanThermalDemand.liveChipInterval) {
            // 预设（曲线）模式在跑，或菜单栏显示功耗、温度：只加快温度、风扇、电池这一块，卷和网络信息仍按原节奏
            cachedPower = samplePower()
            lastLiveThermalSample = now
        } else {
            // 其余时候外设仍按低频采样，但风扇转速只是几个廉价的 SMC 读取，每个周期都读，
            // 菜单栏的风扇转速和图标才不会 60 秒才动一次
            cachedPower.fans = sampleFans()
        }
        let driveInterval = demand.needsLiveSSDTemperature
            ? min(driveHealthInterval, FanThermalDemand.liveSSDInterval)
            : driveHealthInterval
        if forceSlowMetrics || shouldRefresh(lastDriveHealthSample, at: now, interval: driveInterval) {
            let driveHealth = sampleDriveHealth()
            if driveHealth.smartStatus != nil {
                cachedDriveHealth = driveHealth
            } else {
                // 读取失败：保留旧值给监控显示，但标成过期，曲线据此走「读不到温度」
                cachedDriveHealth.temperatureIsStale = true
            }
            lastDriveHealthSample = now
        }
        cachedPower.reportedFanCount = reportedFanCount
        cachedPower.fanForceTestSet = fanForceTestSet

        return SystemSnapshot(
            date: now,
            host: sampleHost(),
            cpu: sampleCPU(),
            memory: sampleMemory(),
            network: sampleNetwork(at: now),
            diskActivity: sampleDiskActivity(at: now),
            driveHealth: cachedDriveHealth,
            volumes: cachedVolumes,
            power: cachedPower,
            gpuDevices: gpuDevices,
            gpu: sampleGPU()
        )
    }

    private func shouldRefresh(_ previous: Date?, at date: Date, interval: TimeInterval) -> Bool {
        guard let previous else { return true }
        return date.timeIntervalSince(previous) >= interval
    }

    private func sampleCPU() -> CPUUsage {
        var cpuCount: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        let result = host_processor_info(
            mach_host_self(),
            PROCESSOR_CPU_LOAD_INFO,
            &cpuCount,
            &info,
            &infoCount
        )

        guard result == KERN_SUCCESS, let info else { return CPUUsage() }
        defer {
            let size = vm_size_t(infoCount) * vm_size_t(MemoryLayout<integer_t>.stride)
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), size)
        }

        let stateCount = Int(CPU_STATE_MAX)
        let current = (0 ..< Int(cpuCount)).map { index in
            let offset = index * stateCount
            return CPUTicks(
                user: UInt64(UInt32(bitPattern: info[offset + Int(CPU_STATE_USER)])),
                system: UInt64(UInt32(bitPattern: info[offset + Int(CPU_STATE_SYSTEM)])),
                idle: UInt64(UInt32(bitPattern: info[offset + Int(CPU_STATE_IDLE)])),
                nice: UInt64(UInt32(bitPattern: info[offset + Int(CPU_STATE_NICE)]))
            )
        }

        defer { previousCPUTicks = current }
        guard previousCPUTicks.count == current.count else {
            return CPUUsage(perCore: Array(repeating: 0, count: current.count))
        }

        let deltas = zip(current, previousCPUTicks).map { current, previous in
            CPUTicks(
                user: tickDelta(current.user, previous: previous.user),
                system: tickDelta(current.system, previous: previous.system),
                idle: tickDelta(current.idle, previous: previous.idle),
                nice: tickDelta(current.nice, previous: previous.nice)
            )
        }
        let aggregate = deltas.reduce(CPUTicks(user: 0, system: 0, idle: 0, nice: 0)) { partial, ticks in
            CPUTicks(
                user: partial.user + ticks.user,
                system: partial.system + ticks.system,
                idle: partial.idle + ticks.idle,
                nice: partial.nice + ticks.nice
            )
        }

        func percent(_ value: UInt64, total: UInt64) -> Double {
            guard total > 0 else { return 0 }
            return Double(value) / Double(total) * 100
        }

        let perCore = deltas.map { percent($0.user + $0.system + $0.nice, total: $0.total) }
        return CPUUsage(
            total: percent(aggregate.user + aggregate.system + aggregate.nice, total: aggregate.total),
            user: percent(aggregate.user, total: aggregate.total),
            system: percent(aggregate.system, total: aggregate.total),
            nice: percent(aggregate.nice, total: aggregate.total),
            idle: percent(aggregate.idle, total: aggregate.total),
            perCore: perCore
        )
    }

    private func tickDelta(_ current: UInt64, previous: UInt64) -> UInt64 {
        if current >= previous { return current - previous }
        return UInt64(UInt32.max) - previous + current + 1
    }

    private func sampleMemory() -> MemoryUsage {
        var statistics = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size
        )
        let result = withUnsafeMutablePointer(to: &statistics) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
                host_statistics64(mach_host_self(), HOST_VM_INFO64, rebound, &count)
            }
        }

        guard result == KERN_SUCCESS else { return MemoryUsage() }

        let pageSize = UInt64(vm_kernel_page_size)
        let total = ProcessInfo.processInfo.physicalMemory
        let free = UInt64(statistics.free_count) * pageSize
        let cached = UInt64(statistics.external_page_count) * pageSize
        let wired = UInt64(statistics.wire_count) * pageSize
        let compressed = UInt64(statistics.compressor_page_count) * pageSize
        let used = total > free + cached ? total - free - cached : 0
        var swap = xsw_usage()
        var swapSize = MemoryLayout<xsw_usage>.size
        let hasSwap = sysctlbyname("vm.swapusage", &swap, &swapSize, nil, 0) == 0

        return MemoryUsage(
            totalBytes: total,
            usedBytes: used,
            freeBytes: free,
            cachedBytes: cached,
            wiredBytes: wired,
            compressedBytes: compressed,
            swapUsedBytes: hasSwap ? swap.xsu_used : 0,
            pageIns: UInt64(statistics.pageins),
            pageOuts: UInt64(statistics.pageouts),
            faults: UInt64(statistics.faults),
            pressure: sampleMemoryPressure()
        )
    }

    private func sampleMemoryPressure() -> MemoryPressureLevel {
        var rawValue: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname(
            "kern.memorystatus_vm_pressure_level",
            &rawValue,
            &size,
            nil,
            0
        ) == 0 else {
            return .unavailable
        }
        switch rawValue {
        case 1: return .normal
        case 2: return .warning
        case 4: return .critical
        default: return .unavailable
        }
    }

    private func sampleNetwork(at date: Date) -> NetworkUsage {
        var pointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&pointer) == 0, let first = pointer else { return NetworkUsage() }
        defer { freeifaddrs(pointer) }

        var interfaces: [NetworkInterfaceUsage] = []
        var ipv4Addresses: [String: String] = [:]
        var ipv6Addresses: [String: String] = [:]
        var cursor: UnsafeMutablePointer<ifaddrs>? = first

        while let item = cursor?.pointee {
            defer { cursor = item.ifa_next }
            guard let address = item.ifa_addr else { continue }
            let family = Int32(address.pointee.sa_family)
            guard family == AF_INET || family == AF_INET6 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(
                address,
                socklen_t(address.pointee.sa_len),
                &host,
                socklen_t(host.count),
                nil,
                0,
                NI_NUMERICHOST
            ) == 0 else { continue }
            let name = String(cString: item.ifa_name)
            let value = String(cString: host)
            if family == AF_INET {
                ipv4Addresses[name] = value
            } else if !value.hasPrefix("fe80:") {
                ipv6Addresses[name] = value
            }
        }

        cursor = first

        while let item = cursor?.pointee {
            defer { cursor = item.ifa_next }
            guard let address = item.ifa_addr, address.pointee.sa_family == UInt8(AF_LINK), let data = item.ifa_data else {
                continue
            }

            let flags = Int32(item.ifa_flags)
            let isLoopback = flags & IFF_LOOPBACK != 0
            guard !isLoopback else { continue }

            let usage = data.assumingMemoryBound(to: if_data.self).pointee
            let name = String(cString: item.ifa_name)
            let isActive = flags & IFF_UP != 0 && flags & IFF_RUNNING != 0
            let wifiRate = cachedNetworkMetadata.wifi.flatMap {
                $0.interfaceName == name ? $0.transmitRateBitsPerSecond : nil
            }
            let interface = NetworkInterfaceUsage(
                name: name,
                kind: cachedNetworkMetadata.interfaceKinds[name] ?? Self.fallbackInterfaceKind(name),
                address: ipv4Addresses[name] ?? ipv6Addresses[name],
                receivedBytes: UInt64(usage.ifi_ibytes),
                sentBytes: UInt64(usage.ifi_obytes),
                isActive: isActive,
                linkSpeedBitsPerSecond: wifiRate ?? UInt64(usage.ifi_baudrate)
            )
            interfaces.append(interface)
        }

        let primaryInterfaceName = cachedNetworkMetadata.primaryInterfaceName
        let primaryInterface = interfaces.first {
            $0.name == primaryInterfaceName && $0.isActive
        }
        let received = primaryInterface?.receivedBytes ?? 0
        let sent = primaryInterface?.sentBytes ?? 0
        let elapsed = previousNetworkBytes.map { date.timeIntervalSince($0.date) } ?? 0
        let hasSameInterface = previousNetworkBytes?.interfaceName == primaryInterfaceName
        let previousReceived = hasSameInterface ? previousNetworkBytes?.received ?? received : received
        let previousSent = hasSameInterface ? previousNetworkBytes?.sent ?? sent : sent
        let receivedDelta = received >= previousReceived ? received - previousReceived : 0
        let sentDelta = sent >= previousSent ? sent - previousSent : 0
        let download = elapsed > 0 ? Double(receivedDelta) / elapsed : 0
        let upload = elapsed > 0 ? Double(sentDelta) / elapsed : 0
        previousNetworkBytes = (primaryInterfaceName, received, sent, date)
        let proxy = cachedNetworkMetadata.proxy ?? tunnelUsage(from: interfaces)

        return NetworkUsage(
            downloadBytesPerSecond: download,
            uploadBytesPerSecond: upload,
            totalReceivedBytes: received,
            totalSentBytes: sent,
            primaryInterfaceName: primaryInterfaceName,
            gateway: cachedNetworkMetadata.gateway,
            proxy: proxy,
            wifi: cachedNetworkMetadata.wifi,
            interfaces: interfaces.sorted { lhs, rhs in
                if lhs.name == cachedNetworkMetadata.primaryInterfaceName { return true }
                if rhs.name == cachedNetworkMetadata.primaryInterfaceName { return false }
                if lhs.isActive != rhs.isActive { return lhs.isActive }
                return lhs.name < rhs.name
            }
        )
    }

    private nonisolated static func loadNetworkMetadata() -> NetworkMetadata {
        let store = SCDynamicStoreCreate(nil, "Fanito" as CFString, nil, nil)
        let globalIPv4 = store.flatMap {
            SCDynamicStoreCopyValue($0, "State:/Network/Global/IPv4" as CFString) as? [String: Any]
        }
        let globalIPv6 = store.flatMap {
            SCDynamicStoreCopyValue($0, "State:/Network/Global/IPv6" as CFString) as? [String: Any]
        }
        let primaryInterfaceName = globalIPv4?["PrimaryInterface"] as? String
            ?? globalIPv6?["PrimaryInterface"] as? String
        let gateway = globalIPv4?["Router"] as? String
            ?? globalIPv6?["Router"] as? String
        let proxy = loadConfiguredProxy()

        var kinds: [String: String] = [:]
        if let allInterfaces = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] {
            for interface in allInterfaces {
                guard let name = SCNetworkInterfaceGetBSDName(interface) as String? else { continue }
                let displayName = SCNetworkInterfaceGetLocalizedDisplayName(interface) as String?
                let type = SCNetworkInterfaceGetInterfaceType(interface) as String?
                kinds[name] = displayName ?? type ?? fallbackInterfaceKind(name)
            }
        }

        let wifiInterface = primaryInterfaceName.flatMap {
            CWWiFiClient.shared().interface(withName: $0)
        } ?? CWWiFiClient.shared().interface()
        let wifi: WiFiUsage?
        if let wifiInterface,
           let interfaceName = wifiInterface.interfaceName,
           wifiInterface.powerOn() {
            let channel = wifiInterface.wlanChannel()
            let channelDescription = channel.map {
                "\($0.channelNumber) (\(channelBandName($0.channelBand.rawValue)))"
            }
            let signal = wifiInterface.rssiValue()
            wifi = WiFiUsage(
                interfaceName: interfaceName,
                physicalMode: wifiModeName(wifiInterface.activePHYMode().rawValue),
                networkName: wifiInterface.ssid(),
                signalStrengthDBm: signal < 0 ? signal : nil,
                channelDescription: channelDescription,
                transmitRateBitsPerSecond: UInt64(max(0, wifiInterface.transmitRate()) * 1_000_000)
            )
            kinds[interfaceName] = "Wi-Fi"
        } else {
            wifi = nil
        }

        return NetworkMetadata(
            primaryInterfaceName: primaryInterfaceName,
            gateway: gateway,
            proxy: proxy,
            interfaceKinds: kinds,
            wifi: wifi
        )
    }

    private nonisolated static func loadConfiguredProxy() -> NetworkProxyUsage? {
        let environment = ProcessInfo.processInfo.environment
        for key in [
            "https_proxy", "HTTPS_PROXY", "http_proxy", "HTTP_PROXY",
            "all_proxy", "ALL_PROXY"
        ] {
            guard let raw = environment[key]?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty else {
                continue
            }
            let type = raw.lowercased().hasPrefix("socks") ? "SOCKS" : "HTTP"
            return NetworkProxyUsage(
                type: type,
                host: proxyHost(from: raw) ?? raw,
                isTunnel: false
            )
        }

        guard let values = SCDynamicStoreCopyProxies(nil) as? [String: Any] else { return nil }
        let configurations = [
            ("SOCKSEnable", "SOCKSProxy", "SOCKSPort", "SOCKS"),
            ("HTTPSEnable", "HTTPSProxy", "HTTPSPort", "HTTPS"),
            ("HTTPEnable", "HTTPProxy", "HTTPPort", "HTTP")
        ]
        for configuration in configurations where integerValue(values[configuration.0]) == 1 {
            let host = values[configuration.1] as? String
            let port = integerValue(values[configuration.2])
            return NetworkProxyUsage(
                type: configuration.3,
                host: proxyAddress(host: host, port: port) ?? "System Proxy",
                isTunnel: false
            )
        }
        if integerValue(values["ProxyAutoConfigEnable"]) == 1 {
            let raw = values["ProxyAutoConfigURLString"] as? String ?? ""
            return NetworkProxyUsage(
                type: "PAC",
                host: proxyHost(from: raw) ?? "PAC",
                isTunnel: false
            )
        }
        if integerValue(values["ProxyAutoDiscoveryEnable"]) == 1 {
            return NetworkProxyUsage(type: "WPAD", host: "Auto Discovery", isTunnel: false)
        }
        return nil
    }

    private nonisolated static func integerValue(_ value: Any?) -> Int {
        if let number = value as? NSNumber { return number.intValue }
        if let string = value as? String { return Int(string) ?? 0 }
        return 0
    }

    private nonisolated static func proxyAddress(host: String?, port: Int) -> String? {
        guard let host = host?.trimmingCharacters(in: .whitespacesAndNewlines),
              !host.isEmpty else {
            return nil
        }
        return port > 0 ? "\(host):\(port)" : host
    }

    private nonisolated static func proxyHost(from raw: String) -> String? {
        let candidate = raw.contains("://") ? raw : "http://" + raw
        guard let components = URLComponents(string: candidate),
              let host = components.host,
              !host.isEmpty else {
            return nil
        }
        return components.port.map { "\(host):\($0)" } ?? host
    }

    private func tunnelUsage(from interfaces: [NetworkInterfaceUsage]) -> NetworkProxyUsage? {
        let active = interfaces.filter {
            ($0.name.lowercased().hasPrefix("utun") || $0.name.lowercased().hasPrefix("tun"))
                && $0.isActive
                && $0.receivedBytes + $0.sentBytes > 0
        }.map(\.name).sorted()
        guard let first = active.first else { return nil }
        return NetworkProxyUsage(
            type: "TUN",
            host: active.count > 1 ? first + "+" : first,
            isTunnel: true
        )
    }

    private nonisolated static func fallbackInterfaceKind(_ name: String) -> String {
        if name.hasPrefix("utun") { return "VPN" }
        if name.hasPrefix("bridge") { return "Bridge" }
        if name.hasPrefix("en") { return "Ethernet" }
        if name.hasPrefix("awdl") { return "Apple Wireless Direct Link" }
        if name.hasPrefix("llw") { return "Low-latency Wi-Fi" }
        return "Network interface"
    }

    private nonisolated static func wifiModeName(_ rawValue: Int) -> String {
        switch rawValue {
        case 7: "Wi-Fi 7"
        case 6: "Wi-Fi 6"
        case 5: "Wi-Fi 5"
        case 4: "Wi-Fi 4"
        case 3: "802.11g"
        case 2: "802.11b"
        case 1: "802.11a"
        default: "Wi-Fi"
        }
    }

    private nonisolated static func channelBandName(_ rawValue: Int) -> String {
        switch rawValue {
        case 3: "6 GHz"
        case 2: "5 GHz"
        case 1: "2.4 GHz"
        default: "Unknown band"
        }
    }

    private func sampleVolumes() -> [VolumeUsage] {
        let keys: Set<URLResourceKey> = [
            .volumeLocalizedNameKey,
            .volumeLocalizedFormatDescriptionKey,
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityKey
        ]
        let urls = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: Array(keys),
            options: [.skipHiddenVolumes]
        ) ?? [URL(fileURLWithPath: "/")]

        return urls.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: keys),
                  let total = values.volumeTotalCapacity,
                  let available = values.volumeAvailableCapacity else {
                return nil
            }
            return VolumeUsage(
                name: values.volumeLocalizedName ?? url.lastPathComponent,
                mountPath: url.path,
                format: values.volumeLocalizedFormatDescription,
                totalBytes: Int64(total),
                availableBytes: Int64(available)
            )
        }
        .sorted { lhs, rhs in
            if lhs.mountPath == "/" { return true }
            if rhs.mountPath == "/" { return false }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    private func sampleDiskActivity(at date: Date) -> DiskActivity {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(
            kIOMainPortDefault,
            IOServiceMatching("IOBlockStorageDriver"),
            &iterator
        ) == KERN_SUCCESS else { return DiskActivity() }
        defer { IOObjectRelease(iterator) }

        var totalRead: UInt64 = 0
        var totalWritten: UInt64 = 0
        var totalReadOperations: UInt64 = 0
        var totalWriteOperations: UInt64 = 0
        var service = IOIteratorNext(iterator)
        while service != 0 {
            if let statistics = IORegistryEntryCreateCFProperty(
                service,
                "Statistics" as CFString,
                kCFAllocatorDefault,
                0
            )?.takeRetainedValue() as? [String: Any] {
                totalRead += (statistics["Bytes (Read)"] as? NSNumber)?.uint64Value ?? 0
                totalWritten += (statistics["Bytes (Write)"] as? NSNumber)?.uint64Value ?? 0
                totalReadOperations += (statistics["Operations (Read)"] as? NSNumber)?.uint64Value ?? 0
                totalWriteOperations += (statistics["Operations (Write)"] as? NSNumber)?.uint64Value ?? 0
            }
            IOObjectRelease(service)
            service = IOIteratorNext(iterator)
        }

        let elapsed = previousDiskCounters.map { date.timeIntervalSince($0.date) } ?? 0
        let priorRead = previousDiskCounters?.readBytes ?? totalRead
        let priorWritten = previousDiskCounters?.writtenBytes ?? totalWritten
        let priorReadOperations = previousDiskCounters?.readOperations ?? totalReadOperations
        let priorWriteOperations = previousDiskCounters?.writeOperations ?? totalWriteOperations
        let readDelta = totalRead >= priorRead ? totalRead - priorRead : 0
        let writeDelta = totalWritten >= priorWritten ? totalWritten - priorWritten : 0
        let readOperationDelta = totalReadOperations >= priorReadOperations ? totalReadOperations - priorReadOperations : 0
        let writeOperationDelta = totalWriteOperations >= priorWriteOperations ? totalWriteOperations - priorWriteOperations : 0
        previousDiskCounters = (totalRead, totalWritten, totalReadOperations, totalWriteOperations, date)
        return DiskActivity(
            readBytesPerSecond: elapsed > 0 ? Double(readDelta) / elapsed : 0,
            writeBytesPerSecond: elapsed > 0 ? Double(writeDelta) / elapsed : 0,
            readOperationsPerSecond: elapsed > 0 ? Double(readOperationDelta) / elapsed : 0,
            writeOperationsPerSecond: elapsed > 0 ? Double(writeOperationDelta) / elapsed : 0
        )
    }

    private func sampleDriveHealth() -> DriveHealth {
        guard let data = FanitoNVMeSMARTData() else { return DriveHealth() }
        return DriveHealth(
            model: data["model"] as? String,
            smartStatus: data["smartStatus"] as? String,
            trimEnabled: (data["trimEnabled"] as? NSNumber)?.boolValue,
            temperatureCelsius: (data["temperatureCelsius"] as? NSNumber)?.doubleValue,
            totalWrittenBytes: (data["totalWrittenBytes"] as? NSNumber)?.uint64Value
        )
    }

    private func samplePower() -> PowerUsage {
        let telemetry = Self.sampleBatteryTelemetry()
        let thermals = sampleThermals()
        let energy = sampleEnergy(at: Date())
        let snapshot = IOPSCopyPowerSourcesInfo().takeRetainedValue()
        let sources = IOPSCopyPowerSourcesList(snapshot).takeRetainedValue() as Array
        guard let source = sources.first,
              let description = IOPSGetPowerSourceDescription(snapshot, source)?.takeUnretainedValue() as? [String: Any] else {
            return PowerUsage(
                isExternalPowerConnected: telemetry.isExternalPowerConnected,
                batteryTemperatureCelsius: telemetry.batteryTemperatureCelsius,
                cycleCount: telemetry.cycleCount,
                batteryHealth: telemetry.batteryHealth,
                batteryHealthPercent: telemetry.batteryHealthPercent,
                voltageVolts: telemetry.voltageVolts,
                currentAmps: telemetry.currentAmps,
                systemLoadWatts: telemetry.systemLoadWatts,
                adapterInputWatts: telemetry.adapterInputWatts,
                cpuTemperatureCelsius: thermals.cpu,
                gpuTemperatureCelsius: thermals.gpu,
                temperatureSensors: thermals.sensors,
                fans: thermals.fans,
                cpuPowerWatts: energy["CPU"],
                gpuPowerWatts: energy["GPU"],
                neuralEnginePowerWatts: energy["ANE"],
                memoryPowerWatts: energy["RAM"]
            )
        }

        let current = description[kIOPSCurrentCapacityKey] as? Double
        let maximum = description[kIOPSMaxCapacityKey] as? Double
        let percent: Double? = if let current, let maximum, maximum > 0 {
            current / maximum * 100
        } else {
            nil
        }
        let charging = description[kIOPSIsChargingKey] as? Bool ?? false
        let minutes = description[charging ? kIOPSTimeToFullChargeKey : kIOPSTimeToEmptyKey] as? Int

        return PowerUsage(
            batteryPercent: percent,
            isCharging: charging,
            isExternalPowerConnected: telemetry.isExternalPowerConnected,
            timeRemainingMinutes: minutes.flatMap { $0 >= 0 ? $0 : nil },
            batteryTemperatureCelsius: telemetry.batteryTemperatureCelsius,
            cycleCount: telemetry.cycleCount,
            batteryHealth: telemetry.batteryHealth,
            batteryHealthPercent: telemetry.batteryHealthPercent,
            voltageVolts: telemetry.voltageVolts,
            currentAmps: telemetry.currentAmps,
            systemLoadWatts: telemetry.systemLoadWatts,
            adapterInputWatts: telemetry.adapterInputWatts,
            cpuTemperatureCelsius: thermals.cpu,
            gpuTemperatureCelsius: thermals.gpu,
            temperatureSensors: thermals.sensors,
            fans: thermals.fans,
            cpuPowerWatts: energy["CPU"],
            gpuPowerWatts: energy["GPU"],
            neuralEnginePowerWatts: energy["ANE"],
            memoryPowerWatts: energy["RAM"]
        )
    }

    /// 芯片温度只取这几类传感器；其余传感器的读数没有地方用，不读
    private nonisolated static let cpuSensorPrefixes = ["pACC MTR Temp", "eACC MTR Temp"]
    private nonisolated static let gpuSensorPrefixes = ["GPU MTR Temp"]

    private func sampleThermals() -> (
        cpu: Double?,
        gpu: Double?,
        sensors: [TemperatureSensor],
        fans: [FanUsage]
    ) {
        let raw = FanitoAppleSiliconTemperatureSensors(Self.cpuSensorPrefixes + Self.gpuSensorPrefixes) ?? [:]
        var sensors = raw.compactMap { name, number -> TemperatureSensor? in
            let value = number.doubleValue
            guard value >= 0, value <= 110 else { return nil }
            return TemperatureSensor(name: name, valueCelsius: value)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

        var cpuValues = sensors
            .filter { sensor in Self.cpuSensorPrefixes.contains { sensor.name.hasPrefix($0) } }
            .map(\.valueCelsius)
            .filter { $0 >= 10 }
        var gpuValues = sensors
            .filter { sensor in Self.gpuSensorPrefixes.contains { sensor.name.hasPrefix($0) } }
            .map(\.valueCelsius)
            .filter { $0 >= 10 }

        if cpuValues.isEmpty, hostIdentity?.chip.contains("M3") == true {
            let m3CPUKeys = [
                "Te05", "Te0L", "Te0P", "Te0S",
                "Tf04", "Tf09", "Tf0A", "Tf0B", "Tf0D", "Tf0E",
                "Tf44", "Tf49", "Tf4A", "Tf4B", "Tf4D", "Tf4E",
            ]
            cpuValues = appendSMCTemperatures(keys: m3CPUKeys, prefix: "CPU", to: &sensors)
        }
        if gpuValues.isEmpty, hostIdentity?.chip.contains("M3") == true {
            let m3GPUKeys = ["Tf14", "Tf18", "Tf19", "Tf1A", "Tf24", "Tf28", "Tf29", "Tf2A"]
            gpuValues = appendSMCTemperatures(keys: m3GPUKeys, prefix: "GPU", to: &sensors)
        }

        if hostIdentity?.chip.hasPrefix("Intel") == true {
            // Intel：核心温度键、GPU 温度键都在 SMC 里
            if cpuValues.isEmpty {
                let coreKeys = (0 ..< 10).map { "TC\($0)C" }
                let packageKeys = ["TC0D", "TC0E", "TC0F", "TC0H", "TC0P", "TCAD"]
                let cores = appendSMCTemperatures(keys: coreKeys, prefix: "CPU core", to: &sensors)
                // 有核心键就只用核心键：封装和邻近键（如 TC0P）会把核心温度稀释
                cpuValues = cores.isEmpty
                    ? appendSMCTemperatures(keys: packageKeys, prefix: "CPU", to: &sensors)
                    : cores
            }
            if gpuValues.isEmpty {
                let intelGPUKeys = ["TCGC", "TG0D", "TGDD", "TG0H", "TG0P"]
                gpuValues = appendSMCTemperatures(keys: intelGPUKeys, prefix: "GPU", to: &sensors)
            }
        }

        let fans = sampleFans()

        return (
            average(cpuValues),
            average(gpuValues),
            sensors,
            fans
        )
    }

    /// 风扇转速、范围、目标和模式：只读几个 SMC 键，很便宜，所以每个采样周期都读。
    private func sampleFans() -> [FanUsage] {
        let fanCount = min(8, max(0, Int(smcReader.value(for: "FNum") ?? 0)))
        reportedFanCount = fanCount
        fanForceTestSet = smcReader.value(for: "Ftst").map { $0 != 0 }
        return (0 ..< fanCount).compactMap { index -> FanUsage? in
            guard let speed = smcReader.value(for: "F\(index)Ac"), speed >= 0 else { return nil }
            let name: String
            if fanCount == 2 {
                name = index == 0 ? "Left fan" : "Right fan"
            } else {
                name = "Fan \(index + 1)"
            }
            // 模式键新机型是 F%dmd，旧机型是 F%dMd，先试小写再试大写
            let modeValue = smcReader.value(for: "F\(index)md") ?? smcReader.value(for: "F\(index)Md")
            return FanUsage(
                index: index,
                name: name,
                revolutionsPerMinute: speed,
                minimumRPM: smcReader.value(for: "F\(index)Mn"),
                maximumRPM: smcReader.value(for: "F\(index)Mx"),
                targetRPM: smcReader.value(for: "F\(index)Tg"),
                // 和控制服务的判断一致：只有 0（自动）和 3（macOS 接管中）算在 macOS 手里，1、2 都是手动 / 强制
                isManual: modeValue.map { $0 != 0 && $0 != 3 }
            )
        }
    }

    private func appendSMCTemperatures(
        keys: [String],
        prefix: String,
        to sensors: inout [TemperatureSensor]
    ) -> [Double] {
        keys.enumerated().compactMap { index, key in
            guard let value = smcReader.value(for: key), value >= 10, value <= 110 else { return nil }
            sensors.append(TemperatureSensor(name: "\(prefix) core \(index + 1)", valueCelsius: value))
            return value
        }
    }

    private func sampleEnergy(at date: Date) -> [String: Double] {
        let counters = (FanitoAppleSiliconEnergyCounters() ?? [:]).reduce(into: [String: Double]()) {
            $0[$1.key] = $1.value.doubleValue
        }
        defer { previousEnergyCounters = (counters, date) }
        guard let previousEnergyCounters,
              date > previousEnergyCounters.date
        else { return [:] }

        let elapsed = date.timeIntervalSince(previousEnergyCounters.date)
        return counters.reduce(into: [String: Double]()) { result, item in
            guard let previous = previousEnergyCounters.values[item.key], item.value >= previous else { return }
            let watts = (item.value - previous) / elapsed
            if watts.isFinite, watts >= 0 {
                result[item.key] = watts
            }
        }
    }

    private func average(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        return values.reduce(0, +) / Double(values.count)
    }

    /// 按类名取第一个注册表节点的全部属性
    private static func registryProperties(matching className: String) -> [String: Any]? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(className))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        var properties: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &properties, kCFAllocatorDefault, 0) == KERN_SUCCESS else {
            return nil
        }
        return properties?.takeRetainedValue() as? [String: Any]
    }

    private static func sampleBatteryTelemetry() -> PowerUsage {
        let service = IOServiceGetMatchingService(
            kIOMainPortDefault,
            IOServiceMatching("AppleSmartBattery")
        )
        guard service != 0 else { return PowerUsage() }
        defer { IOObjectRelease(service) }

        var properties: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(
            service,
            &properties,
            kCFAllocatorDefault,
            0
        ) == KERN_SUCCESS,
            let values = properties?.takeRetainedValue() as? [String: Any]
        else { return PowerUsage() }

        // 新系统顶层不再放这些读数：容量在自己的 BatteryData 里，温度和故障状态在子节点 AppleSmartBatteryPack 的 BatteryData 里
        let batteryData = values["BatteryData"] as? [String: Any]
        let packData = Self.registryProperties(matching: "AppleSmartBatteryPack")?["BatteryData"] as? [String: Any]
        let number = { (key: String) in (values[key] ?? batteryData?[key] ?? packData?[key]) as? NSNumber }
        let temperature = number("Temperature").map { $0.doubleValue / 100 }
        let externalPowerConnected = (values["ExternalConnected"] as? NSNumber)?.boolValue ?? false
        let cycleCount = (values["CycleCount"] as? NSNumber)?.intValue
        let batteryHealth = number("PermanentFailureStatus").map {
            $0.intValue == 0 ? "Normal" : "Service recommended"
        }
        let rawMaximumCapacity = number("AppleRawMaxCapacity")?.doubleValue
        let designCapacity = number("DesignCapacity")?.doubleValue
        let batteryHealthPercent: Double? = if let rawMaximumCapacity,
                                               let designCapacity,
                                               designCapacity > 0 {
            min(rawMaximumCapacity / designCapacity * 100, 100)
        } else {
            nil
        }
        let voltage = (values["Voltage"] as? NSNumber).map { $0.doubleValue / 1_000 }
        // 电流带符号：放电时是负数
        let current = (values["InstantAmperage"] as? NSNumber).map { Double($0.int64Value) / 1_000 }
        let powerTelemetry = values["PowerTelemetryData"] as? [String: Any]
        let systemLoad = (powerTelemetry?["SystemLoad"] as? NSNumber).map { $0.doubleValue / 1_000 }
        let adapterInput = (powerTelemetry?["SystemPowerIn"] as? NSNumber).map { $0.doubleValue / 1_000 }

        return PowerUsage(
            isExternalPowerConnected: externalPowerConnected,
            batteryTemperatureCelsius: temperature,
            cycleCount: cycleCount,
            batteryHealth: batteryHealth,
            batteryHealthPercent: batteryHealthPercent,
            voltageVolts: voltage,
            currentAmps: current,
            systemLoadWatts: systemLoad,
            adapterInputWatts: adapterInput
        )
    }

    private static func loadGPUDevices() -> [GPUDeviceInfo] {
        let metadata = loadGPUHardwareMetadata()
        return MTLCopyAllDevices().map { device in
            GPUDeviceInfo(
                registryID: device.registryID,
                name: device.name,
                vendor: metadata?.vendor ?? (device.name.hasPrefix("Apple") ? "Apple" : "Unknown"),
                coreCount: metadata?.name == device.name ? metadata?.coreCount : nil,
                metalSupport: metadata?.name == device.name ? metadata?.metalSupport : nil,
                hasUnifiedMemory: device.hasUnifiedMemory,
                unifiedMemoryBytes: device.hasUnifiedMemory ? ProcessInfo.processInfo.physicalMemory : nil,
                mainDisplayResolution: metadata?.name == device.name ? metadata?.mainDisplayResolution : nil,
                mainDisplayDiagonalInches: metadata?.name == device.name ? metadata?.mainDisplayDiagonalInches : nil,
                mainDisplayRefreshRateHertz: metadata?.name == device.name ? metadata?.mainDisplayRefreshRateHertz : nil
            )
        }
    }

    private static func loadGPUHardwareMetadata() -> GPUHardwareMetadata? {
        let displayID = CGMainDisplayID()
        let displayMode = CGDisplayCopyDisplayMode(displayID)
        let displayResolution = displayMode.map { "\($0.pixelWidth) × \($0.pixelHeight)" }
        let displayRefreshRate = displayMode.flatMap { $0.refreshRate > 0 ? $0.refreshRate : nil }
        let displaySize = CGDisplayScreenSize(displayID)
        let displayDiagonalInches = Double(hypot(displaySize.width, displaySize.height)) / 25.4
        let displayOnlyMetadata = GPUHardwareMetadata(
            name: nil,
            vendor: nil,
            coreCount: nil,
            metalSupport: nil,
            mainDisplayResolution: displayResolution,
            mainDisplayDiagonalInches: displayDiagonalInches > 0 ? displayDiagonalInches : nil,
            mainDisplayRefreshRateHertz: displayRefreshRate
        )
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
        process.arguments = ["SPDisplaysDataType", "-json", "-detailLevel", "mini"]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0,
                  let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let adapters = root["SPDisplaysDataType"] as? [[String: Any]],
                  let adapter = adapters.first else { return displayOnlyMetadata }

            let name = adapter["sppci_model"] as? String ?? adapter["_name"] as? String
            let vendorToken = adapter["spdisplays_vendor"] as? String
            let vendor = vendorToken?.localizedCaseInsensitiveContains("apple") == true ? "Apple" : vendorToken
            let coreCount = (adapter["sppci_cores"] as? String).flatMap(Int.init)
            let metalSupport = (adapter["spdisplays_mtlgpufamilysupport"] as? String).flatMap { value in
                value.last.flatMap(\.wholeNumberValue).map { "Metal \($0)" }
            }
            return GPUHardwareMetadata(
                name: name,
                vendor: vendor,
                coreCount: coreCount,
                metalSupport: metalSupport,
                mainDisplayResolution: displayResolution,
                mainDisplayDiagonalInches: displayDiagonalInches > 0 ? displayDiagonalInches : nil,
                mainDisplayRefreshRateHertz: displayRefreshRate
            )
        } catch {
            return displayOnlyMetadata
        }
    }

    private func sampleGPU() -> GPUUsage {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(
            kIOMainPortDefault,
            IOServiceMatching("IOAccelerator"),
            &iterator
        ) == KERN_SUCCESS else {
            return GPUUsage()
        }
        defer { IOObjectRelease(iterator) }

        var utilization: Double?
        var renderer: Double?
        var tiler: Double?
        var allocatedMemory: UInt64?
        var service = IOIteratorNext(iterator)

        while service != 0 {
            defer {
                IOObjectRelease(service)
                service = IOIteratorNext(iterator)
            }
            guard let value = IORegistryEntryCreateCFProperty(
                service,
                "PerformanceStatistics" as CFString,
                kCFAllocatorDefault,
                0
            )?.takeRetainedValue() as? [String: Any] else {
                continue
            }

            utilization = max(utilization ?? 0, (value["Device Utilization %"] as? NSNumber)?.doubleValue ?? 0)
            renderer = max(renderer ?? 0, (value["Renderer Utilization %"] as? NSNumber)?.doubleValue ?? 0)
            tiler = max(tiler ?? 0, (value["Tiler Utilization %"] as? NSNumber)?.doubleValue ?? 0)
            if let bytes = value["Alloc system memory"] as? NSNumber {
                allocatedMemory = max(allocatedMemory ?? 0, bytes.uint64Value)
            }
        }

        return GPUUsage(
            utilizationPercent: utilization,
            rendererPercent: renderer,
            tilerPercent: tiler,
            allocatedMemoryBytes: allocatedMemory
        )
    }

    private func sampleHost() -> HostDetails {
        guard let hostIdentity else { return HostDetails() }
        var averages = [Double](repeating: 0, count: 3)
        _ = getloadavg(&averages, 3)

        return HostDetails(
            name: hostIdentity.name,
            model: hostIdentity.model,
            chip: hostIdentity.chip,
            operatingSystem: hostIdentity.operatingSystem,
            kernel: hostIdentity.kernel,
            uptime: ProcessInfo.processInfo.systemUptime,
            loadAverages: averages,
            processorCount: hostIdentity.processorCount,
            efficiencyCores: hostIdentity.efficiencyCores
        )
    }

    private static func loadHostIdentity() -> HostIdentity {
        var system = utsname()
        uname(&system)
        var releaseField = system.release
        let releaseCapacity = MemoryLayout.size(ofValue: releaseField)
        let release = withUnsafePointer(to: &releaseField) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: releaseCapacity) {
                String(cString: $0)
            }
        }
        return HostIdentity(
            name: SCDynamicStoreCopyComputerName(nil, nil) as String? ?? ProcessInfo.processInfo.hostName,
            model: sysctlString("hw.model") ?? "Mac",
            chip: sysctlString("machdep.cpu.brand_string") ?? "Apple Silicon",
            operatingSystem: FanitoSystemInfo.versionDescription(language: .english),
            kernel: "Darwin \(release)",
            processorCount: ProcessInfo.processInfo.processorCount,
            efficiencyCores: loadEfficiencyCores()
        )
    }

    /// 哪些逻辑核是能效核：设备树 cpus 下每个核心有 cluster-type（E 或 P）和 logical-cpu-id；
    /// Intel 没有这两项，返回空数组，界面就不分组
    private static func loadEfficiencyCores() -> [Int] {
        let cpus = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/cpus")
        guard cpus != 0 else { return [] }
        defer { IOObjectRelease(cpus) }
        var iterator: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(cpus, kIODeviceTreePlane, &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }

        var cores: [Int] = []
        var entry = IOIteratorNext(iterator)
        while entry != 0 {
            defer {
                IOObjectRelease(entry)
                entry = IOIteratorNext(iterator)
            }
            let type = IORegistryEntryCreateCFProperty(entry, "cluster-type" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? Data
            guard type?.first == UInt8(ascii: "E"),
                  let id = registryInteger(entry, "logical-cpu-id")
            else { continue }
            cores.append(id)
        }
        return cores.sorted()
    }

    /// 设备树里的整数有的是数字、有的是小端字节
    private static func registryInteger(_ entry: io_registry_entry_t, _ key: String) -> Int? {
        let value = IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
        if let number = value as? NSNumber { return number.intValue }
        guard let data = value as? Data, !data.isEmpty else { return nil }
        return data.prefix(8).enumerated().reduce(0) { $0 | Int($1.element) << (8 * $1.offset) }
    }

    private static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        return String(cString: buffer)
    }
}
