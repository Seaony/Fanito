import Foundation

/// 特权服务只开放有边界的风扇操作，绝不开放任意 SMC 写入。
@objc nonisolated protocol FanitoHelperProtocol {
    /// 按风扇下发目标转速：`indexes[i]` 号风扇切到手动并写 `rpms[i]`（服务会限制在该风扇的最低 / 最高转速内）。
    /// 任一风扇失败时服务会把所有风扇交还 macOS 再回复失败。
    func setFanTargets(
        _ indexes: [Int],
        rpms: [Float],
        reply: @escaping @Sendable (Bool, String?) -> Void
    )

    /// 把所有风扇交还 macOS。
    func restoreAutomatic(
        reply: @escaping @Sendable (Bool, String?) -> Void
    )

    /// 只读：服务进程启动时所属 App 的构建号。App 更新后还在跑的旧服务会报旧值。
    func getBuildVersion(
        reply: @escaping @Sendable (String) -> Void
    )
}
