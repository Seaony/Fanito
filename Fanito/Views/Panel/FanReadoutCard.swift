import SwiftUI

/// 一台风扇的读数：旋转图标、转速、进度条（白线标在当前转速处）、最低 / 目标 / 最高
struct FanReadoutCard: View {
    let name: String
    let rpm: Double
    let minimumRPM: Double?
    let maximumRPM: Double?
    let targetRPM: Double?
    /// 右列的风扇：图标放最右、文字右对齐，和左列对称；进度条和下面一行不变
    var mirrored = false
    /// 面板开着才转
    var isActive = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                if mirrored {
                    Spacer(minLength: 0)
                } else {
                    FanBladesGraphic(rpm: rpm, isActive: isActive)
                }
                VStack(alignment: mirrored ? .trailing : .leading, spacing: 1) {
                    Text(name)
                        .font(.system(size: 12))
                        .foregroundStyle(FanitoPalette.foregroundSecondary)
                        .lineLimit(1)
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text(PanelFormat.rpm(rpm))
                            .font(.system(size: 24, weight: .semibold))
                            .monospacedDigit()
                            .fanitoNumericTransition(Int(rpm.rounded()))
                        Text("rpm")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(FanitoPalette.foregroundTertiary)
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                }
                if mirrored {
                    FanBladesGraphic(rpm: rpm, isActive: isActive)
                } else {
                    Spacer(minLength: 0)
                }
            }

            bar
                .padding(.top, 12)
                .padding(.bottom, 6)

            HStack {
                Text(minimumRPM.map { FanitoLocalization.format("Min %@", PanelFormat.rpm($0)) } ?? "")
                Spacer(minLength: 4)
                // 停转时中间写「停转」，否则写目标
                if rpm <= 0 {
                    Text(FanitoLocalization.string("Stopped"))
                } else if let target = visibleTarget {
                    Text(FanitoLocalization.format("Target %@", PanelFormat.rpm(target)))
                }
                Spacer(minLength: 4)
                Text(maximumRPM.map { FanitoLocalization.format("Max %@", PanelFormat.rpm($0)) } ?? "")
            }
            .font(.system(size: 10))
            .monospacedDigit()
            .foregroundStyle(FanitoPalette.foregroundTertiary)
            .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var visibleTarget: Double? {
        guard let targetRPM, targetRPM > 0 else { return nil }
        return targetRPM
    }

    /// 0…1 的位置；读不到范围时为 nil
    private func fraction(_ value: Double) -> Double? {
        guard let minimumRPM, let maximumRPM, maximumRPM > minimumRPM else { return nil }
        return FanController.percent(forRPM: value, minimumRPM: minimumRPM, maximumRPM: maximumRPM) / 100
    }

    private var bar: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let filled = rpm <= 0 ? 0 : max(0.02, min(1, fraction(rpm) ?? 0))
            // 整根条按胶囊裁切，左端是圆的；绿色右端是平头，白线就压在绿色末端，两者重合
            ZStack(alignment: .leading) {
                FanitoPalette.track
                Rectangle()
                    .fill(FanitoPalette.green)
                    .frame(width: width * filled)
            }
            .clipShape(Capsule())
            .overlay(alignment: .leading) {
                if filled > 0 {
                    RoundedRectangle(cornerRadius: 1, style: .continuous)
                        .fill(FanitoPalette.foreground)
                        .frame(width: 2, height: 12)
                        .offset(x: min(max(width * filled - 1, 0), width - 2))
                }
            }
            .frame(height: 6)
            .frame(maxHeight: .infinity)
            .fanitoAnimation(FanitoMotion.data, value: filled)
        }
        .frame(height: 12)
    }
}
