import Foundation

enum FanitoByteFormatting {
    private nonisolated static let units = ["KB", "MB", "GB", "TB", "PB", "EB"]
    private nonisolated static let decimalDivisors: [Int64] = [
        1_000,
        1_000_000,
        1_000_000_000,
        1_000_000_000_000,
        1_000_000_000_000_000,
        1_000_000_000_000_000_000,
    ]

    nonisolated static func string(_ value: Int64, style: ByteCountFormatStyle.Style, locale: Locale) -> String {
        let identifier = locale.identifier
        guard (style == .memory || style == .decimal || style == .file),
              value >= 0,
              identifier == "en" || identifier == "zh-Hans" || identifier.hasPrefix("en_") || identifier.hasPrefix("zh-Hans")
        else {
            return fallback(value, style: style, locale: locale)
        }

        if style == .decimal || style == .file {
            return formatDecimal(value, style: style, locale: locale)
        }

        let base = 1024.0
        var scaled = Double(value) / base
        var unitIndex = 0
        while scaled >= base, unitIndex < units.count - 1 {
            scaled /= base
            unitIndex += 1
        }
        // 999..1024 边界区间存在 Foundation 特有的千分位和提前升档规则，直接交给 Foundation 保证逐字符一致
        if scaled >= 999.0 {
            return fallback(value, style: style, locale: locale)
        }

        let decimals = unitIndex == 0 ? 0 : (unitIndex == 1 ? 1 : 2)
        let rounded = roundHalfToEven(scaled, decimals: decimals)
        if rounded >= 999.0 {
            return fallback(value, style: style, locale: locale)
        }
        return "\(formatDecimal(rounded, maxDecimals: decimals)) \(units[unitIndex])"
    }

    /// 十进制（.decimal / .file）采用纯整数银行家舍入，彻底避免 Double 表示十进制半值时的精度偏差
    private nonisolated static func formatDecimal(
        _ value: Int64,
        style: ByteCountFormatStyle.Style,
        locale: Locale
    ) -> String {
        guard value < 999_000_000_000_000_000 else {
            return fallback(value, style: style, locale: locale)
        }
        var unitIndex = 0
        while unitIndex + 1 < decimalDivisors.count && value >= decimalDivisors[unitIndex + 1] {
            unitIndex += 1
        }
        let divisor = decimalDivisors[unitIndex]
        if value >= 999 * divisor {
            return fallback(value, style: style, locale: locale)
        }

        let decimals = unitIndex == 0 ? 0 : (unitIndex == 1 ? 1 : 2)
        let step: Int64 = decimals == 0 ? divisor : (decimals == 1 ? divisor / 10 : divisor / 100)
        var scaled = value / step
        let remainder = value % step
        let twice = remainder * 2
        if twice > step || (twice == step && (scaled & 1) == 1) {
            scaled += 1
        }

        let limit: Int64 = decimals == 0 ? 999 : (decimals == 1 ? 9_990 : 99_900)
        if scaled >= limit {
            return fallback(value, style: style, locale: locale)
        }

        return "\(formatScaledInteger(scaled, decimals: decimals)) \(units[unitIndex])"
    }

    private nonisolated static func formatScaledInteger(_ scaled: Int64, decimals: Int) -> String {
        if decimals == 0 { return String(scaled) }
        let factor: Int64 = decimals == 1 ? 10 : 100
        let whole = scaled / factor
        let frac = scaled % factor
        if frac == 0 { return String(whole) }
        if decimals == 1 { return "\(whole).\(frac)" }
        if frac % 10 == 0 { return "\(whole).\(frac / 10)" }
        if frac < 10 { return "\(whole).0\(frac)" }
        return "\(whole).\(frac)"
    }

    private nonisolated static func fallback(_ value: Int64, style: ByteCountFormatStyle.Style, locale: Locale) -> String {
        value.formatted(
            .byteCount(style: style, allowedUnits: .all.subtracting(.bytes), spellsOutZero: false)
                .locale(locale)
        )
        // Foundation 用 kB，界面沿用原来的 KB。
        .replacingOccurrences(of: "kB", with: "KB")
    }

    private nonisolated static func roundHalfToEven(_ value: Double, decimals: Int) -> Double {
        if decimals == 0 { return value.rounded(.toNearestOrEven) }
        let factor = decimals == 1 ? 10.0 : 100.0
        return (value * factor).rounded(.toNearestOrEven) / factor
    }

    nonisolated static func formatDecimal(_ value: Double, maxDecimals: Int) -> String {
        if maxDecimals == 0 {
            return String(Int64(value))
        }
        let scale = maxDecimals == 1 ? 10 : 100
        let scaled = Int64((value * Double(scale)).rounded())
        let whole = scaled / Int64(scale)
        let frac = abs(scaled % Int64(scale))
        if frac == 0 {
            return String(whole)
        }
        if maxDecimals == 1 {
            return "\(whole).\(frac)"
        }
        if frac % 10 == 0 {
            return "\(whole).\(frac / 10)"
        }
        if frac < 10 {
            return "\(whole).0\(frac)"
        }
        return "\(whole).\(frac)"
    }
}
