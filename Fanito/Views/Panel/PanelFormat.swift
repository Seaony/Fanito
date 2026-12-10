import SwiftUI

/// 面板里数值与文字的统一格式
nonisolated enum PanelFormat {
    private static var locale: Locale { FanitoLocalization.currentLanguage.locale }

    static func percent(_ value: Double) -> String {
        "\(Int(value.rounded()))%"
    }

    static func bytes(_ value: UInt64) -> String {
        FanitoByteFormatting.string(Int64(clamping: value), style: .memory, locale: locale)
    }

    /// 容量取三位有效数字（257 GB、2 TB），「已用 / 总共」放进标题行不换行；内存用 .memory 按 1024 进位
    static func capacity(_ value: Int64, style: ByteCountFormatter.CountStyle = .file) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = style
        formatter.isAdaptive = false
        return formatter.string(fromByteCount: max(0, value))
    }

    static func rate(_ value: Double) -> String {
        "\(FanitoByteFormatting.string(Int64(max(0, value)), style: .decimal, locale: locale))/s"
    }

    /// 转速不加千分位，写成 2148
    static func rpm(_ value: Double) -> String {
        "\(Int(value.rounded()))"
    }

    static func degrees(_ value: Double) -> String {
        "\(Int(value.rounded()))°"
    }
}

/// 拖起来的块的近乎不透明填充
struct PanelCellFill: ShapeStyle {
    func resolve(in environment: EnvironmentValues) -> Color {
        environment.colorScheme == .dark
            ? Color(red: 0.2, green: 0.2, blue: 0.24).opacity(0.94)
            : .white.opacity(0.96)
    }
}
