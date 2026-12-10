import SwiftUI

struct SummaryView: View {
    let onContentSizeChange: (CGSize) -> Void

    @EnvironmentObject private var monitor: SystemMonitor
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(PreferenceKey.appLanguage) private var appLanguage = AppLanguage.english.rawValue
    @AppStorage(PreferenceKey.summaryCardLayout) private var cardLayoutData = Data()
    @AppStorage(PreferenceKey.summaryGridDensity) private var gridDensityValue = SummaryGridDensity.comfortable.rawValue
    @AppStorage(PreferenceKey.showHost) private var showHost = true
    @AppStorage(PreferenceKey.showCPU) private var showCPU = true
    @AppStorage(PreferenceKey.showMemory) private var showMemory = true
    @AppStorage(PreferenceKey.showGPU) private var showGPU = true
    @AppStorage(PreferenceKey.showNetwork) private var showNetwork = true
    @AppStorage(PreferenceKey.showStorage) private var showStorage = true
    @AppStorage(PreferenceKey.showProcesses) private var showProcesses = true
    @AppStorage(PreferenceKey.showPower) private var showPower = true
    @AppStorage(PreferenceKey.temperatureAlertThreshold) private var temperatureAlertThreshold = 80.0
    @State private var liveCardSizes: [DashboardCardID: DashboardCardSize] = [:]
    @State private var draggingCard: DashboardCardID?
    @State private var cardDragContext = DashboardCardDragContext()
    @State private var cardDragPreview: DashboardCardDragPreview?

    private var snapshot: SystemSnapshot { monitor.snapshot }

    private var language: AppLanguage {
        AppLanguage(rawValue: appLanguage) ?? .english
    }

    private var gridDensity: SummaryGridDensity {
        SummaryGridDensity(rawValue: gridDensityValue) ?? .comfortable
    }

    var body: some View {
        ScrollView([.horizontal, .vertical], showsIndicators: false) {
            VStack(spacing: gridDensity.spacing) {
                DashboardGridLayout(rowHeight: gridDensity.rowHeight, spacing: gridDensity.spacing) {
                    ForEach(orderedCards) { card in
                        ResizableDashboardCard(
                            card: card,
                            size: cardSize(card),
                            limits: card.limits,
                            onResizeChanged: { previewCardResize($0, for: card) },
                            onResizeEnded: { finishCardResize($0, for: card) },
                            onMoveStarted: beginCardMove,
                            onMoveChanged: previewCardMove,
                            onMoveEnded: finishCardMove,
                            draggingCard: $draggingCard
                        ) {
                            cardView(card)
                        }
                        .transition(reduceMotion ? .identity : FanitoMotion.itemTransition)
                    }
                }
                .fixedSize()
                .coordinateSpace(name: DashboardGridCoordinateSpace.name)
                .onPreferenceChange(DashboardCardFrameKey.self) { frames in
                    cardDragContext.frames = frames
                }
                .fanitoAnimation(FanitoMotion.dashboardReflow, value: cardLayoutData)
                .fanitoAnimation(FanitoMotion.dashboardReflow, value: orderedCards.map(\.rawValue))
                .overlay(alignment: .topLeading) {
                    if let preview = cardDragPreview {
                        cardView(preview.card)
                            .frame(width: preview.size.width, height: preview.size.height)
                            .offset(
                                x: preview.location.x - preview.pointerOffset.width,
                                y: preview.location.y - preview.pointerOffset.height
                            )
                            .allowsHitTesting(false)
                            .zIndex(2)
                    }
                }
            }
            .onGeometryChange(for: CGSize.self) { proxy in
                CGSize(width: ceil(proxy.size.width), height: ceil(proxy.size.height))
            } action: { onContentSizeChange($0) }
        }
    }

    private var temperatureCard: some View {
        let temperature = snapshot.power.cpuTemperatureCelsius
        let alertThreshold = temperatureAlertThreshold == 0 ? 80 : temperatureAlertThreshold
        let warningThreshold = alertThreshold - 10
        let temperatureColor = temperature.map {
            $0 >= alertThreshold ? FanitoPalette.red : ($0 >= warningThreshold ? FanitoPalette.yellow : FanitoPalette.green)
        } ?? FanitoPalette.foregroundTertiary
        return MetricCard(title: "CPU temperature", symbol: "thermometer.medium", color: temperatureColor) {
            HStack(spacing: 16) {
                ZStack {
                    Circle()
                        .stroke(FanitoPalette.track, lineWidth: 6)
                    Circle()
                        .trim(from: 0, to: min(1, max(0, (temperature ?? 0) / 100)))
                        .stroke(temperatureColor, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Text(temperature.map { String(format: "%.0f°", $0) } ?? "—")
                        .font(.system(size: 28, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .fanitoNumericTransition(temperature)
                }
                .frame(width: 88, height: 88)
                .fanitoAnimation(FanitoMotion.data, value: temperature)
                .fanitoAnimation(FanitoMotion.data, value: alertThreshold)
                .help(temperature.map {
                    String(format: "%.1f°C", $0) + "\n" + FanitoLocalization.format(
                        "Scale: 0–100°C. Yellow from %@°C; red from %@°C.",
                        String(format: "%.0f", warningThreshold),
                        String(format: "%.0f", alertThreshold)
                    )
                } ?? FanitoLocalization.string("Waiting for sensors"))

                Text(FanitoLocalization.string(temperature == nil ? "Waiting for sensors" : "CPU sensor average · °C"))
                    .font(.system(size: 12))
                    .foregroundStyle(FanitoPalette.foregroundSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: .infinity)

            MetricRow(label: "Memory Pressure", value: memoryPressureTitle, color: memoryPressureColor)
        }
    }

    private var memoryPressureTitle: String {
        let key = switch snapshot.memory.pressure {
        case .normal: "Normal"
        case .warning: "Warning"
        case .critical: "Critical"
        case .unavailable: "Unavailable"
        }
        return FanitoLocalization.string(key)
    }

    private var memoryPressureColor: Color {
        switch snapshot.memory.pressure {
        case .normal: FanitoPalette.green
        case .warning: FanitoPalette.orange
        case .critical: FanitoPalette.red
        case .unavailable: FanitoPalette.foregroundTertiary
        }
    }

    @ViewBuilder
    private func cardView(_ card: DashboardCardID) -> some View {
        switch card {
        case .host: hostCard
        case .cpu: cpuCard
        case .memory: memoryCard
        case .gpu: gpuCard
        case .network: networkCard
        case .storage: storageCard
        case .processes: processCard
        case .power: powerCard
        case .temperature: temperatureCard
        }
    }

    private var hostCard: some View {
        MetricCard(title: snapshot.host.name, symbol: "server.rack", color: FanitoPalette.cyan) {
            if cardSize(.host).columns >= 2 {
                HStack(alignment: .top, spacing: 32) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("\(hostOperatingSystemLabel) · \(hostChipLabel)")
                            .font(.system(size: 12))
                            .foregroundStyle(FanitoPalette.foregroundSecondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .help("Current macOS release installed on this Mac.")
                        Text(formatUptime(snapshot.host.uptime))
                            .font(.system(size: 34, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .fanitoNumericTransition(Int(snapshot.host.uptime))
                            .help("Time since this Mac last started.")
                        Text("Uptime")
                            .foregroundStyle(FanitoPalette.foregroundSecondary)
                            .help("Time since this Mac last started.")
                    }
                    VStack(spacing: 9) {
                        hostHardwareGrid
                        hostLoadRow
                        MetricRow(label: "Processes", value: snapshot.processes.count.formatted(.number.locale(language.locale)), color: FanitoPalette.purple, helpText: "Number of processes currently reported by macOS.")
                    }
                    .frame(maxWidth: .infinity)
                }
            } else {
                Text("\(hostOperatingSystemLabel) · \(hostChipLabel)")
                    .font(.system(size: 12))
                    .foregroundStyle(FanitoPalette.foregroundSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .help("Current macOS release installed on this Mac.")
                HStack(alignment: .bottom, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(formatUptime(snapshot.host.uptime))
                            .font(.system(size: 34, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .fanitoNumericTransition(Int(snapshot.host.uptime))
                            .help("Time since this Mac last started.")
                        Text("Uptime")
                            .foregroundStyle(FanitoPalette.foregroundSecondary)
                    }
                    .help("Time since this Mac last started.")
                    Spacer(minLength: 8)
                    hostHardwareGrid
                }
                hostLoadRow
                MetricRow(label: "Processes", value: snapshot.processes.count.formatted(.number.locale(language.locale)), color: FanitoPalette.purple, helpText: "Number of processes currently reported by macOS.")
            }
        }
    }

    private var hostHardwareGrid: some View {
        VStack(spacing: 7) {
            HStack(spacing: 14) {
                hostHardwareStat("Display", hostDisplaySize, help: "Physical diagonal size of the main display.")
                hostHardwareStat("Battery", hostBatteryHealth, help: "Estimated battery health based on maximum capacity compared with design capacity.")
            }
            HStack(spacing: 14) {
                hostHardwareStat("Memory", bytes(snapshot.memory.totalBytes), help: "Total physical unified memory installed in this Mac.")
                hostHardwareStat("Storage", hostStorageCapacity, help: "Total capacity of the startup volume.")
            }
        }
    }

    private func hostHardwareStat(_ label: String, _ value: String, help: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(FanitoLocalization.string(label))
                .font(.system(size: 10.5))
                .foregroundStyle(FanitoPalette.foregroundSecondary)
            Text(value)
                .font(.system(size: 13.5, weight: .bold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .help(FanitoLocalization.string(help))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var hostLoadRow: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(FanitoPalette.orange)
                .frame(width: 7, height: 7)
            Text("Load")
                .foregroundStyle(FanitoPalette.foregroundSecondary)
            Spacer(minLength: 4)
            ForEach(Array(snapshot.host.loadAverages.enumerated()), id: \.offset) { index, value in
                if index > 0 {
                    Text("·")
                }
                Text(String(format: "%.2f", value))
                    .fontWeight(.semibold)
                    .monospacedDigit()
                    .fanitoNumericTransition(value)
                    .help(hostLoadHelp(index))
            }
        }
        .font(.system(size: 12))
    }

    private func hostLoadHelp(_ index: Int) -> String {
        let period = FanitoLocalization.string(["1 minute", "5 minutes", "15 minutes"][index])
        return FanitoLocalization.format("Average number of runnable or waiting tasks over the last %@.", period)
    }

    private var hostStorageCapacity: String {
        guard let rootVolume = snapshot.volumes.first(where: { $0.mountPath == "/" }),
              rootVolume.totalBytes > 0 else { return "—" }
        return bytes(UInt64(rootVolume.totalBytes))
    }

    private var hostDisplaySize: String {
        snapshot.gpuDevices.first?.mainDisplayDiagonalInches
            .map { "\(Int($0.rounded()))″" } ?? "—"
    }

    private var hostBatteryHealth: String {
        snapshot.power.batteryHealthPercent.map { "\(Int($0.rounded()))%" } ?? "—"
    }

    private var hostOperatingSystemLabel: String {
        FanitoSystemInfo.versionDescription(language: language)
    }

    private var hostChipLabel: String {
        let chip = snapshot.host.chip
        if chip == "Apple Silicon" {
            return FanitoLocalization.string("Apple silicon")
        }
        return chip.replacingOccurrences(of: "Apple ", with: "")
    }

    private var cpuCard: some View {
        MetricCard(
            title: "CPU",
            symbol: "cpu",
            color: FanitoPalette.pink,
            trailing: FanitoLocalization.format("%@ cores", snapshot.host.processorCount.formatted(.number.locale(language.locale))),
            trailingHelp: "Number of logical CPU cores available to macOS."
        ) {
            HStack(alignment: .bottom, spacing: 12) {
                Text(percent(snapshot.cpu.total))
                    .font(.system(size: 36, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .fanitoNumericTransition(snapshot.cpu.total)
                    .help("Total CPU time currently used across all cores.")
                InteractiveSparkline(
                    series: [
                        InteractiveSparklineSeries(
                            name: "CPU",
                            values: monitor.cpuHistory,
                            color: FanitoPalette.pink,
                            showsFill: true,
                            formatValue: percent
                        )
                    ],
                    dates: monitor.recentHistoryDates
                )
                    .frame(height: chartHeight(for: cardSize(.cpu), compact: 66))
            }
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                compactCardStat("User", percent(snapshot.cpu.user), color: FanitoPalette.pink, help: "CPU time used by apps and other user-space processes.")
                compactCardStat("System", percent(snapshot.cpu.system), color: FanitoPalette.orange, help: "CPU time used by the macOS kernel and system services.")
                compactCardStat("Nice", percent(snapshot.cpu.nice), color: FanitoPalette.yellow, help: "CPU time used by lower-priority processes.")
                compactCardStat("Idle", percent(snapshot.cpu.idle), color: FanitoPalette.green, help: "CPU capacity that is currently unused.")
            }
            .frame(maxHeight: .infinity, alignment: .bottomLeading)
        }
    }

    private var memoryCard: some View {
        MetricCard(title: "Memory", symbol: "memorychip", color: FanitoPalette.blue, trailing: "Live") {
            HStack(alignment: .bottom, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(percent(snapshot.memory.usedPercent))
                        .font(.system(size: 36, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .fanitoNumericTransition(snapshot.memory.usedPercent)
                        .help("Percentage of physical memory currently in use.")
                    HStack(spacing: 3) {
                        Text(bytes(snapshot.memory.usedBytes))
                            .help("Physical memory currently in use.")
                        Text("/")
                        Text(bytes(snapshot.memory.totalBytes))
                            .help("Total physical memory installed in this Mac.")
                    }
                        .font(.system(size: 12))
                        .foregroundStyle(FanitoPalette.foregroundSecondary)
                }
                InteractiveSparkline(
                    series: [
                        InteractiveSparklineSeries(
                            name: FanitoLocalization.string("Memory"),
                            values: monitor.memoryHistory,
                            color: FanitoPalette.blue,
                            showsFill: true,
                            formatValue: percent
                        )
                    ],
                    dates: monitor.recentHistoryDates
                )
                    .frame(height: chartHeight(for: cardSize(.memory), compact: 66))
            }
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                compactCardStat("Used", bytes(snapshot.memory.usedBytes), color: FanitoPalette.blue, help: "Physical memory currently occupied by apps, the system, and caches.")
                compactCardStat("Free", bytes(snapshot.memory.freeBytes), color: FanitoPalette.green, help: "Physical memory that is immediately unused.")
                compactCardStat("Cached", bytes(snapshot.memory.cachedBytes), color: FanitoPalette.cyan, help: "Memory holding reusable file data that macOS can reclaim when needed.")
                compactCardStat("Wired", bytes(snapshot.memory.wiredBytes), color: FanitoPalette.orange, help: "Memory reserved by the kernel that cannot be compressed or paged out.")
            }
            .frame(maxHeight: .infinity, alignment: .bottomLeading)
        }
    }

    private func compactCardStat(_ label: String, _ value: String, color: Color, help: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                Circle()
                    .fill(color)
                    .frame(width: 6, height: 6)
                Text(FanitoLocalization.string(label))
                    .foregroundStyle(FanitoPalette.foregroundSecondary)
            }
            Text(value)
                .fontWeight(.bold)
                .monospacedDigit()
                .help(FanitoLocalization.string(help))
        }
        .font(.system(size: 11.5))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var gpuCard: some View {
        let size = cardSize(.gpu)
        let isWide = size.columns >= 2

        return MetricCard(
            title: "GPU",
            symbol: "display",
            color: FanitoPalette.green,
            trailing: FanitoLocalization.format("%@ %@", snapshot.gpuDevices.count.formatted(.number.locale(language.locale)), FanitoLocalization.string(snapshot.gpuDevices.count == 1 ? "device" : "devices")),
            trailingHelp: "Number of GPU devices detected by macOS."
        ) {
            HStack(alignment: .bottom, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Utilization")
                        .foregroundStyle(FanitoPalette.foregroundSecondary)
                    Text(FanitoLocalization.string(snapshot.gpu.utilizationPercent.map(percent) ?? "No Data"))
                        .font(.system(size: 30, weight: .bold, design: .rounded))
                        .help("Current overall GPU utilization reported by macOS.")
                    Text(snapshot.gpuDevices.first?.name ?? hostChipLabel)
                        .font(.system(size: 11.5))
                        .foregroundStyle(FanitoPalette.foregroundSecondary)
                        .lineLimit(1)
                }
                InteractiveSparkline(
                    series: [
                        InteractiveSparklineSeries(
                            name: "GPU",
                            values: monitor.gpuHistory,
                            color: FanitoPalette.green,
                            showsFill: true,
                            formatValue: percent
                        )
                    ],
                    dates: monitor.gpuHistoryDates
                )
                    .frame(maxWidth: .infinity)
                    .frame(height: chartHeight(for: size, compact: 66))
            }
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible()), count: isWide ? 3 : 2),
                spacing: 8
            ) {
                compactCardStat("Renderer", snapshot.gpu.rendererPercent.map(percent) ?? "—", color: FanitoPalette.green, help: "Share of GPU renderer capacity currently in use.")
                compactCardStat("Tiler", snapshot.gpu.tilerPercent.map(percent) ?? "—", color: FanitoPalette.cyan, help: "Share of GPU tiler capacity currently in use.")
                if isWide {
                    compactCardStat("Allocated", snapshot.gpu.allocatedMemoryBytes.map(bytes) ?? "—", color: FanitoPalette.blue, help: "Unified memory currently allocated to GPU workloads.")
                }
            }
            .frame(maxHeight: .infinity, alignment: .bottomLeading)
        }
    }

    private var networkCard: some View {
        let size = cardSize(.network)

        return MetricCard(title: "Network", symbol: "arrow.up.arrow.down", color: FanitoPalette.cyan, trailing: "Live") {
            HStack(alignment: .bottom, spacing: 12) {
                VStack(alignment: .leading, spacing: 1) {
                    Label("Download", systemImage: "arrow.down")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(FanitoPalette.cyan)
                        .help("Current incoming network transfer rate.")
                    Text(rate(snapshot.network.downloadBytesPerSecond))
                        .font(.system(size: 23, weight: .bold, design: .rounded))
                        .fanitoNumericTransition(snapshot.network.downloadBytesPerSecond)
                        .help("Current incoming network transfer rate.")
                    Label("Upload", systemImage: "arrow.up")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(FanitoPalette.orange)
                        .help("Current outgoing network transfer rate.")
                    Text(rate(snapshot.network.uploadBytesPerSecond))
                        .font(.system(size: 23, weight: .bold, design: .rounded))
                        .fanitoNumericTransition(snapshot.network.uploadBytesPerSecond)
                        .help("Current outgoing network transfer rate.")
                }
                InteractiveSparkline(
                    series: [
                        InteractiveSparklineSeries(
                            name: FanitoLocalization.string("Download"),
                            values: monitor.downloadHistory,
                            color: FanitoPalette.cyan,
                            showsFill: true,
                            formatValue: rate
                        ),
                        InteractiveSparklineSeries(
                            name: FanitoLocalization.string("Upload"),
                            values: monitor.uploadHistory,
                            color: FanitoPalette.orange,
                            formatValue: rate
                        ),
                    ],
                    dates: monitor.recentHistoryDates
                )
                .frame(maxWidth: .infinity)
                .frame(height: chartHeight(for: size, compact: 72))
            }
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 16) {
                    networkTotal("Received", bytes(snapshot.network.totalReceivedBytes), color: FanitoPalette.cyan, help: "Total data received across network interfaces since the counters started.")
                    networkTotal("Sent", bytes(snapshot.network.totalSentBytes), color: FanitoPalette.orange, help: "Total data sent across network interfaces since the counters started.")
                }
                HStack(spacing: 6) {
                    Circle()
                        .fill(FanitoPalette.green)
                        .frame(width: 7, height: 7)
                    Text(primaryNetworkLabel)
                        .foregroundStyle(FanitoPalette.foregroundSecondary)
                        .lineLimit(1)
                        .help("Primary network interface and physical Wi-Fi mode.")
                    Spacer(minLength: 4)
                    Text(FanitoLocalization.format("%@ active", snapshot.network.interfaces.filter(\.isActive).count.formatted(.number.locale(language.locale))))
                        .foregroundStyle(FanitoPalette.foregroundTertiary)
                        .help("Number of network interfaces currently marked active.")
                }
                .font(.system(size: 11.5))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        }
    }

    private func networkTotal(_ label: String, _ value: String, color: Color, help: String) -> some View {
        HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text(FanitoLocalization.string(label))
                .foregroundStyle(FanitoPalette.foregroundSecondary)
            Text(value)
                .fontWeight(.bold)
                .monospacedDigit()
                .help(FanitoLocalization.string(help))
        }
        .font(.system(size: 11.5))
    }

    private var primaryNetworkLabel: String {
        [snapshot.network.primaryInterfaceName, snapshot.network.wifi?.physicalMode]
            .compactMap { $0 }
            .joined(separator: " · ")
    }

    private var storageCard: some View {
        let size = cardSize(.storage)

        return MetricCard(
            title: "Storage",
            symbol: "internaldrive",
            color: FanitoPalette.orange,
            trailing: FanitoLocalization.format("%@ %@", snapshot.volumes.count.formatted(.number.locale(language.locale)), FanitoLocalization.string(snapshot.volumes.count == 1 ? "volume" : "volumes")),
            trailingHelp: "Number of currently mounted storage volumes."
        ) {
            if snapshot.volumes.isEmpty {
                Text("No mounted volumes")
                    .foregroundStyle(FanitoPalette.foregroundSecondary)
            } else {
                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible()), count: size.columns),
                    spacing: 8
                ) {
                    ForEach(snapshot.volumes.prefix(max(2, size.columns * size.rows * 2))) { volume in
                        compactVolume(volume)
                    }
                }
                HStack(spacing: 16) {
                    networkTotal("Read", rate(snapshot.diskActivity.readBytesPerSecond), color: FanitoPalette.cyan, help: "Current rate of data being read from storage devices.")
                    networkTotal("Write", rate(snapshot.diskActivity.writeBytesPerSecond), color: FanitoPalette.orange, help: "Current rate of data being written to storage devices.")
                }
                .frame(maxHeight: .infinity, alignment: .bottomLeading)
            }
        }
    }

    private func compactVolume(_ volume: VolumeUsage) -> some View {
        VStack(spacing: 4) {
            HStack {
                Text(volume.mountPath)
                    .fontWeight(.semibold)
                    .lineLimit(1)
                Spacer(minLength: 6)
                Text(percent(volume.usedPercent))
                    .fontWeight(.bold)
                    .foregroundStyle(volume.usedPercent >= 90 ? FanitoPalette.red : FanitoPalette.green)
                    .fanitoNumericTransition(volume.usedPercent)
                    .help(FanitoLocalization.format("Percentage of %@ currently used.", volume.mountPath))
            }
            ProgressView(value: volume.usedPercent, total: 100)
                .tint(volume.usedPercent >= 90 ? FanitoPalette.red : FanitoPalette.orange)
                .fanitoAnimation(FanitoMotion.data, value: volume.usedPercent)
            HStack(spacing: 3) {
                Text(bytes(UInt64(volume.usedBytes)))
                    .help(FanitoLocalization.format("Storage currently used on %@.", volume.mountPath))
                Text("/")
                Text(bytes(UInt64(volume.totalBytes)))
                    .help(FanitoLocalization.format("Total storage capacity of %@.", volume.mountPath))
                Text("used")
            }
                .font(.system(size: 10.5))
                .foregroundStyle(FanitoPalette.foregroundSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: 11.5))
    }

    private var processCard: some View {
        let size = cardSize(.processes)
        let itemsPerColumn = size.rows == 1 ? 3 : size.rows * 4

        return MetricCard(
            title: "Processes",
            symbol: "list.bullet.rectangle",
            color: FanitoPalette.purple,
            trailing: snapshot.processes.count.formatted(.number.locale(language.locale)),
            trailingHelp: "Number of processes currently reported by macOS."
        ) {
            LazyVGrid(
                columns: Array(
                    repeating: GridItem(.flexible(), spacing: 18, alignment: .leading),
                    count: size.columns
                ),
                alignment: .leading,
                spacing: size.rows == 1 ? 0 : 9
            ) {
                ForEach(snapshot.processes.prefix(size.columns * itemsPerColumn)) { process in
                    processSummaryRow(process)
                }
            }
        }
    }

    private func processSummaryRow(_ process: ProcessUsage) -> some View {
        let memoryPercent = snapshot.memory.totalBytes > 0
            ? Double(process.memoryBytes) / Double(snapshot.memory.totalBytes) * 100
            : 0

        return VStack(spacing: 3) {
            HStack(spacing: 7) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(process.name)
                        .lineLimit(1)
                        .fontWeight(.semibold)
                    Text("PID \(process.pid)")
                        .font(.caption2)
                        .foregroundStyle(FanitoPalette.foregroundTertiary)
                        .help("Process identifier assigned by macOS.")
                }
                Spacer(minLength: 4)
                Text("\(percent(process.cpuPercent)) CPU")
                    .monospacedDigit()
                    .help(FanitoLocalization.format("Current CPU share used by %@.", process.name))
                Text(FanitoLocalization.format("%@ MEM", percent(memoryPercent)))
                    .monospacedDigit()
                    .foregroundStyle(FanitoPalette.foregroundSecondary)
                    .help(FanitoLocalization.format("Share of total physical memory used by %@.", process.name))
            }
            HStack(spacing: 6) {
                ProgressView(value: min(100, process.cpuPercent), total: 100)
                    .tint(FanitoPalette.pink)
                ProgressView(value: min(100, memoryPercent), total: 100)
                    .tint(FanitoPalette.blue)
            }
        }
        .font(.system(size: 10.5))
    }

    private var powerCard: some View {
        let size = cardSize(.power)
        let isWide = size.columns >= 2

        return MetricCard(title: "Power & Sensors", symbol: "bolt.batteryblock", color: FanitoPalette.yellow, trailing: powerSourceTitle) {
            HStack(alignment: .bottom, spacing: 18) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Battery")
                        .foregroundStyle(FanitoPalette.foregroundSecondary)
                    Text(FanitoLocalization.string(snapshot.power.batteryPercent.map(percent) ?? "No Battery"))
                        .font(.system(size: 32, weight: .bold, design: .rounded))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .fanitoNumericTransition(snapshot.power.batteryPercent)
                        .help("Current battery charge level. “No Battery” is shown on desktop Macs.")
                }
                .layoutPriority(1)
                InteractiveSparkline(
                    series: [
                        InteractiveSparklineSeries(
                            name: FanitoLocalization.string("CPU die"),
                            values: monitor.cpuTemperatureHistory,
                            color: FanitoPalette.orange,
                            showsFill: true,
                            formatValue: { String(format: "%.1f°C", $0) }
                        )
                    ],
                    dates: monitor.cpuTemperatureHistoryDates
                )
                    .frame(maxWidth: .infinity)
                    .frame(height: chartHeight(for: size, compact: 54))
            }
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible()), count: isWide ? 4 : 2),
                spacing: 10
            ) {
                powerStat("Fan", snapshot.power.fans.first.map { String(format: "%.0f rpm", $0.revolutionsPerMinute) } ?? "—", help: "Rotation speed of the first detected cooling fan.")
                powerStat("Cycles", snapshot.power.cycleCount.map(String.init) ?? "—", help: "Number of completed battery charge cycles.")
                powerStat("Power draw", snapshot.power.systemPowerWatts.map { String(format: "%.1f W", $0) } ?? "—", help: "Estimated electrical power currently consumed by the system.")
                powerStat("Health", FanitoLocalization.string(snapshot.power.batteryHealth ?? "—"), color: batteryHealthColor, help: "Battery condition reported by macOS.")
            }
            .frame(maxHeight: .infinity, alignment: .bottomLeading)
        }
    }

    private func powerStat(
        _ label: String,
        _ value: String,
        color: Color = FanitoPalette.foreground,
        help: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(FanitoLocalization.string(label))
                .foregroundStyle(FanitoPalette.foregroundSecondary)
            Text(value)
                .fontWeight(.bold)
                .foregroundStyle(color)
                .monospacedDigit()
                .lineLimit(1)
                .help(FanitoLocalization.string(help))
        }
        .font(.system(size: 12))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var batteryHealthColor: Color {
        guard let health = snapshot.power.batteryHealth else { return FanitoPalette.foregroundSecondary }
        return health == "Normal" ? FanitoPalette.green : FanitoPalette.red
    }

    private var powerSourceTitle: String? {
        if snapshot.power.isCharging { return FanitoLocalization.string("Charging") }
        if snapshot.power.isExternalPowerConnected { return FanitoLocalization.string("AC Power") }
        return nil
    }

    private var orderedCards: [DashboardCardID] {
        DashboardCardLayout.decode(cardLayoutData).orderedCards(visible: visibleCards)
    }

    private var visibleCards: Set<DashboardCardID> {
        var cards: Set<DashboardCardID> = [.temperature]
        if showHost { cards.insert(.host) }
        if showCPU { cards.insert(.cpu) }
        if showMemory { cards.insert(.memory) }
        if showGPU { cards.insert(.gpu) }
        if showNetwork { cards.insert(.network) }
        if showStorage { cards.insert(.storage) }
        if showProcesses { cards.insert(.processes) }
        if showPower { cards.insert(.power) }
        return cards
    }

    private func cardSize(_ card: DashboardCardID) -> DashboardCardSize {
        liveCardSizes[card] ?? DashboardCardLayout.decode(cardLayoutData).size(for: card)
    }

    private func previewCardResize(_ size: DashboardCardSize, for card: DashboardCardID) {
        if reduceMotion {
            liveCardSizes[card] = size
        } else {
            withAnimation(FanitoMotion.dashboardReflow) {
                liveCardSizes[card] = size
            }
        }
    }

    private func finishCardResize(_ size: DashboardCardSize, for card: DashboardCardID) {
        var layout = DashboardCardLayout.decode(cardLayoutData)
        let finish = {
            if layout.size(for: card) != size {
                layout.setSize(size, for: card)
                cardLayoutData = layout.encoded()
            }
            liveCardSizes.removeValue(forKey: card)
        }
        if reduceMotion {
            finish()
        } else {
            withAnimation(FanitoMotion.dashboardSnap) {
                finish()
            }
        }
    }

    private func moveCard(
        _ source: DashboardCardID,
        _ target: DashboardCardID,
        _ placeAfter: Bool
    ) {
        var layout = DashboardCardLayout.decode(cardLayoutData)
        guard layout.move(source, relativeTo: target, placeAfter: placeAfter) else { return }
        let move = { cardLayoutData = layout.encoded() }
        if reduceMotion {
            move()
        } else {
            withAnimation(FanitoMotion.dashboardReflow) {
                move()
            }
        }
    }

    private func beginCardMove(
        _ card: DashboardCardID,
        _ frame: CGRect,
        _ startLocation: CGPoint
    ) {
        var transaction = Transaction()
        transaction.animation = nil
        withTransaction(transaction) {
            cardDragPreview = DashboardCardDragPreview(
                card: card,
                size: frame.size,
                pointerOffset: CGSize(
                    width: startLocation.x - frame.minX,
                    height: startLocation.y - frame.minY
                ),
                location: startLocation
            )
        }
    }

    private func previewCardMove(_ source: DashboardCardID, _ location: CGPoint) {
        if var preview = cardDragPreview, preview.card == source {
            var transaction = Transaction()
            transaction.animation = nil
            preview.location = location
            withTransaction(transaction) {
                cardDragPreview = preview
            }
        }
        let target = cardDragContext.frames
            .filter { card, frame in
                card != source && frame.insetBy(dx: -6, dy: -6).contains(location)
            }
            .min { lhs, rhs in
                distanceSquared(from: location, to: lhs.value)
                    < distanceSquared(from: location, to: rhs.value)
            }
        guard let (card, frame) = target else { return }
        if cardSize(source).columns == 3 {
            let firstCardInRow = cardDragContext.frames
                .filter {
                    $0.key != source && abs($0.value.minY - frame.minY) < 6
                }
                .min(by: { $0.value.minX < $1.value.minX })?.key
            if let firstCardInRow {
                moveCard(source, firstCardInRow, false)
                return
            }
        }
        moveCard(source, card, location.x >= frame.midX)
    }

    private func finishCardMove(_ card: DashboardCardID) {
        guard draggingCard == card else { return }
        var transaction = Transaction()
        transaction.animation = nil
        withTransaction(transaction) {
            cardDragPreview = nil
            draggingCard = nil
        }
    }

    private func distanceSquared(from point: CGPoint, to rect: CGRect) -> CGFloat {
        let dx = point.x - rect.midX
        let dy = point.y - rect.midY
        return dx * dx + dy * dy
    }

    private func chartHeight(for size: DashboardCardSize, compact: CGFloat) -> CGFloat {
        // The `compact` baselines are tuned for the comfortable row; only grow the
        // chart when the density actually hands the card extra height.
        let compactFill = max(0, gridDensity.rowHeight - SummaryGridDensity.comfortable.rowHeight)
        let additionalRows = CGFloat(size.rows - 1) * (gridDensity.rowHeight + gridDensity.spacing)
        return compact + compactFill + additionalRows
    }

    private func percent(_ value: Double) -> String {
        "\(Int(value.rounded()))%"
    }

    private func bytes(_ value: UInt64) -> String {
        FanitoByteFormatting.string(Int64(clamping: value), style: .memory, locale: language.locale)
    }

    private func rate(_ value: Double) -> String {
        "\(FanitoByteFormatting.string(Int64(max(0, value)), style: .decimal, locale: language.locale))/s"
    }

    private func formatUptime(_ interval: TimeInterval) -> String {
        let days = max(0, interval) / 86_400
        let value = days.formatted(
            .number
                .locale(FanitoLocalization.currentLanguage.locale)
                .precision(.fractionLength(1))
        )
        return FanitoLocalization.format("%@d", value)
    }
}
