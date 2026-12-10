import Foundation
import os

/// 风扇控制对温度读取频率的需求。采样器每次采样时读它：
/// 面板关着时 CPU / GPU / 电池温度默认每 60 秒才读一次，SSD 每 5 分钟，
/// 预设（曲线）模式下这样调速太慢，所以只在需要时加快，空闲时不多耗电。
nonisolated enum FanThermalDemand {
    struct Demand: Equatable, Sendable {
        /// 曲线在跑：CPU / GPU / 电池温度要跟上曲线的评估节奏。
        var needsLiveChipTemperature = false
        /// 曲线的温度来源是 SSD。
        var needsLiveSSDTemperature = false
    }

    private static let storage = OSAllocatedUnfairLock(initialState: Demand())

    static var current: Demand { storage.withLock { $0 } }

    static func set(_ demand: Demand) {
        storage.withLock { $0 = demand }
    }

    /// 预设模式下芯片温度的读取间隔，和曲线评估间隔一致。
    static let liveChipInterval: TimeInterval = FanCurveControlTarget.stepInterval
    /// 预设模式下 SSD 温度的读取间隔：SSD 升温慢，不必每次都读。
    static let liveSSDInterval: TimeInterval = 15
}
