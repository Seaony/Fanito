import Foundation

/// 内置的三个冷却预设。
enum BuiltInCoolingPreset: String, CaseIterable, Identifiable, Sendable {
    case quiet
    case balanced
    case strong

    var id: String { rawValue }

    var title: String {
        switch self {
        case .quiet: FanitoLocalization.string("Quiet")
        case .balanced: FanitoLocalization.string("Balanced")
        case .strong: FanitoLocalization.string("Strong Cooling")
        }
    }

    /// SF Symbol 名称。
    var systemImage: String {
        switch self {
        case .quiet: "moon"
        case .balanced: "scalemass"
        case .strong: "snowflake"
        }
    }

    /// 出厂曲线（可编辑，改动按预设单独保存）。
    /// 控制点的 ID 按「预设 + 序号」确定，每次读到的都一样，
    /// 图表选中的点和提交编辑时的点才对得上。
    var factoryCurve: FanCurveProfile {
        let table: [(celsius: Double, percent: Double)] = switch self {
        case .quiet: [(40, 0), (60, 15), (75, 35), (90, 60)]
        case .balanced: [(40, 0), (55, 18), (70, 45), (85, 85), (95, 85)]
        case .strong: [(35, 10), (50, 35), (65, 70), (78, 100)]
        }
        let ordinal = Self.allCases.firstIndex(of: self) ?? 0
        return FanCurveProfile(
            sensor: .maxChip,
            points: table.enumerated().map { index, point in
                FanCurvePoint(
                    id: Self.stablePointID(presetOrdinal: ordinal, index: index),
                    celsius: point.celsius,
                    percent: point.percent
                )
            }
        )
    }

    static func stablePointID(presetOrdinal: Int, index: Int) -> UUID {
        UUID(uuidString: String(format: "F4A00000-%04X-4000-8000-%012X", presetOrdinal, index)) ?? UUID()
    }
}

/// 任意预设的稳定标识：内置或自定义。
enum CoolingPresetID: Hashable, Identifiable, Sendable {
    case builtIn(BuiltInCoolingPreset)
    case custom(UUID)

    static let fallback = CoolingPresetID.builtIn(.balanced)

    var id: String { token }

    /// 持久化形式：`builtin:balanced` 或 `custom:<uuid>`。
    var token: String {
        switch self {
        case .builtIn(let preset): "builtin:\(preset.rawValue)"
        case .custom(let id): "custom:\(id.uuidString)"
        }
    }

    init?(token: String) {
        let parts = token.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return nil }
        switch parts[0] {
        case "builtin":
            guard let preset = BuiltInCoolingPreset(rawValue: parts[1]) else { return nil }
            self = .builtIn(preset)
        case "custom":
            guard let id = UUID(uuidString: parts[1]) else { return nil }
            self = .custom(id)
        default:
            return nil
        }
    }

    var builtInPreset: BuiltInCoolingPreset? {
        if case .builtIn(let preset) = self { return preset }
        return nil
    }

    var isBuiltIn: Bool { builtInPreset != nil }
}

/// 自定义预设可选的图标，限定在 macOS 15 上都存在的 SF Symbol。
enum CustomPresetSymbol: String, Codable, CaseIterable, Identifiable, Sendable {
    case star
    case moon
    case leaf
    case headphones
    case gamecontroller
    case film
    case hammer
    case cpu
    case flame
    case snow
    case desktopcomputer
    case briefcase

    static let defaultSymbol = CustomPresetSymbol.star

    var id: String { rawValue }

    var systemImage: String {
        switch self {
        case .star: "star.fill"
        case .moon: "moon.fill"
        case .leaf: "leaf.fill"
        case .headphones: "headphones"
        case .gamecontroller: "gamecontroller.fill"
        case .film: "film.fill"
        case .hammer: "hammer.fill"
        case .cpu: "cpu"
        case .flame: "flame.fill"
        case .snow: "snow"
        case .desktopcomputer: "desktopcomputer"
        case .briefcase: "briefcase.fill"
        }
    }
}

/// 用户自己建的预设：名字、图标和独立的曲线。
struct CustomCoolingPreset: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var name: String
    var symbol: CustomPresetSymbol
    var curve: FanCurveProfile
    var createdAt: Date

    init(
        id: UUID = UUID(),
        name: String,
        symbol: CustomPresetSymbol,
        curve: FanCurveProfile,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.symbol = symbol
        self.curve = curve.sanitized()
        self.createdAt = createdAt
    }
}

/// 给界面用的预设条目，内置和自定义统一。
struct FanPreset: Identifiable, Equatable {
    let id: CoolingPresetID
    let title: String
    /// SF Symbol 名称。
    let systemImage: String
    let curve: FanCurveProfile
    var isBuiltIn: Bool { id.isBuiltIn }
    /// 是否放在面板里。
    let isPinned: Bool
    /// 是否正在运行（当前模式就是它）。
    let isRunning: Bool
}

/// 自定义预设的数量与命名规则。
enum CustomPresetRules {
    static let maximumCount = 6
    static let maximumNameLength = 16

    enum NameProblem: Equatable {
        case empty
        case tooLong
        case duplicate(String)

        var message: String {
            switch self {
            case .empty:
                FanitoLocalization.string("Enter a name")
            case .tooLong:
                FanitoLocalization.format("Names can be up to %d characters", CustomPresetRules.maximumNameLength)
            case .duplicate(let name):
                FanitoLocalization.format("A preset named “%@” already exists", name)
            }
        }
    }

    static func normalized(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// `takenNames` 是其他所有预设（含内置）的显示名。
    static func problem(with name: String, takenNames: [String]) -> NameProblem? {
        let trimmed = normalized(name)
        if trimmed.isEmpty { return .empty }
        if trimmed.count > maximumNameLength { return .tooLong }
        let lowered = trimmed.lowercased()
        if takenNames.contains(where: { $0.lowercased() == lowered }) {
            return .duplicate(trimmed)
        }
        return nil
    }

    /// 第一个没被占用的「自定义 N」。
    static func defaultName(takenNames: [String]) -> String {
        let taken = Set(takenNames.map { $0.lowercased() })
        var number = 1
        while true {
            let candidate = FanitoLocalization.format("Custom %d", number)
            if !taken.contains(candidate.lowercased()) { return candidate }
            number += 1
        }
    }
}

/// 用户预设整体存成一份带版本号的 JSON。
enum CustomCoolingPresetStore {
    private struct Payload: Codable {
        var version: Int
        var presets: [CustomCoolingPreset]
    }

    private struct LossyPreset: Decodable {
        let value: CustomCoolingPreset?

        init(from decoder: Decoder) throws {
            value = try? CustomCoolingPreset(from: decoder)
        }
    }

    private struct LossyPayload: Decodable {
        var presets: [LossyPreset]
    }

    /// 损坏的条目逐个丢弃，不影响其他预设。
    static func load(defaults: UserDefaults = .standard) -> [CustomCoolingPreset] {
        guard let data = defaults.data(forKey: FanPreferenceKey.customPresets),
              let payload = try? JSONDecoder().decode(LossyPayload.self, from: data) else {
            return []
        }
        var seen = Set<UUID>()
        var result: [CustomCoolingPreset] = []
        for preset in payload.presets.compactMap(\.value) where !seen.contains(preset.id) {
            let name = String(CustomPresetRules.normalized(preset.name).prefix(CustomPresetRules.maximumNameLength))
            guard !name.isEmpty else { continue }
            seen.insert(preset.id)
            var cleaned = preset
            cleaned.name = name
            cleaned.curve = preset.curve.sanitized()
            result.append(cleaned)
        }
        return Array(result.prefix(CustomPresetRules.maximumCount))
    }

    static func save(_ presets: [CustomCoolingPreset], defaults: UserDefaults = .standard) {
        do {
            let data = try JSONEncoder().encode(Payload(version: 1, presets: presets))
            defaults.set(data, forKey: FanPreferenceKey.customPresets)
        } catch {
            NSLog("Fanito: failed to save custom presets: %@", error.localizedDescription)
        }
    }
}
