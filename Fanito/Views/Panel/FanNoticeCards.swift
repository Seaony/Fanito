import SwiftUI

/// 控制服务提示：未安装、待批准、不可用三种。一行：带状态徽标的小风扇、标题和一行副标题、右边一个按钮；出错时多一个重试。不能关
struct FanServiceCard: View {
    let state: FanController.ServiceState
    var onInstall: () -> Void
    var onOpenSettings: () -> Void
    var onRetry: () -> Void
    var onReinstall: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            FanServiceMark(badge: badge, isError: isError)
            VStack(alignment: .leading, spacing: 1) {
                Text(FanitoLocalization.string(title))
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)
                // 副标题只占一行；出错原因放不下时省略中间，开头的原因和末尾的错误码都留着，悬停看全文
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(FanitoPalette.foregroundTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(isError ? subtitle : "")
                    .fanitoCopyMenu(subtitle, isEnabled: isError)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            switch state {
            case .requiresApproval:
                FanNoticeButton(title: "Open", action: onOpenSettings)
            case .unavailable:
                FanNoticeButton(title: "Reinstall", action: onReinstall)
                FanNoticeIconButton(symbol: "arrow.clockwise", title: "Try again", action: onRetry)
            default:
                FanNoticeButton(title: "Install", action: onInstall)
            }
        }
        // 右边是按钮时边距和上下一样；出错时最右是重试图标，它自带留白
        .padding(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: isError ? 8 : 10))
        .frame(maxWidth: .infinity, alignment: .leading)
        // 不用卡片边框，只靠一层底色和周围区分开
        .background(FanitoPalette.foreground.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var isError: Bool {
        if case .unavailable = state { return true }
        return false
    }

    private var badge: String {
        switch state {
        case .requiresApproval: "gearshape.fill"
        case .unavailable: "xmark"
        default: "lock.fill"
        }
    }

    private var title: String {
        switch state {
        case .requiresApproval: "Allow Fanito in System Settings"
        case .unavailable: "Control service unavailable"
        default: "Install the fan control service"
        }
    }

    private var subtitle: String {
        switch state {
        case .requiresApproval: FanitoLocalization.string("General › Login Items & Extensions")
        case .unavailable(let reason): reason
        default: FanitoLocalization.string("Fanito needs it to set fan speeds")
        }
    }
}

/// 面板读数卡里的同一个风扇，右下角挖一个圆孔放状态徽标
private struct FanServiceMark: View {
    let badge: String
    let isError: Bool

    var body: some View {
        FanBladesGraphic(rpm: 0, size: 24)
            .mask {
                Rectangle()
                    .overlay(alignment: .bottomTrailing) {
                        Circle()
                            .frame(width: 16, height: 16)
                            .offset(x: 3, y: 3)
                            .blendMode(.destinationOut)
                    }
                    .compositingGroup()
            }
            .overlay(alignment: .bottomTrailing) {
                Image(systemName: badge)
                    .font(.system(size: 6.5, weight: .bold))
                    .foregroundStyle(isError ? Color.white : FanitoPalette.foreground)
                    .frame(width: 12, height: 12)
                    .background(Circle().fill(isError ? FanitoPalette.red : FanitoPalette.chipSelected))
                    .offset(x: 1, y: 1)
            }
            .accessibilityHidden(true)
    }
}

/// 提示里的主按钮：磨砂实心小圆角矩形
private struct FanNoticeButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        Button(action: action) {
            Text(FanitoLocalization.string(title))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(FanitoPalette.foreground)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 10)
                .frame(height: 24)
                .contentShape(shape)
        }
        .buttonStyle(FanitoPressButtonStyle(scale: 0.96))
        .fanitoFrostedButton(in: shape, prominent: true)
    }
}

/// 提示里的图标按钮：出错时的重试
private struct FanNoticeIconButton: View {
    let symbol: String
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(FanitoPalette.foregroundSecondary)
                .frame(width: 22, height: 22)
                .fanitoHoverHighlight(in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(FanitoPressButtonStyle(scale: 0.92))
        .help(FanitoLocalization.string(title))
        .accessibilityLabel(FanitoLocalization.string(title))
    }
}

/// 出错提示：显示具体原因和错误码，可关闭
struct FanErrorCard: View {
    let message: String
    var onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.circle")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(FanitoPalette.red)
                .frame(width: 20, height: 20)
            Text(message)
                .font(.system(size: 12))
                .foregroundStyle(FanitoPalette.foreground)
                .fixedSize(horizontal: false, vertical: true)
                .fanitoCopyMenu(message)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(FanitoPalette.foregroundSecondary)
                    .frame(width: 20, height: 20)
                    .fanitoHoverHighlight(in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(FanitoPressButtonStyle(scale: 0.92))
            .help(FanitoLocalization.string("Dismiss"))
            .accessibilityLabel(FanitoLocalization.string("Dismiss"))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        // 出错用淡红底，和普通提示区分
        .background(FanitoPalette.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}
