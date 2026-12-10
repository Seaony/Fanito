import AppKit
import SwiftUI

enum FanitoMotion {
    static let press = Animation.easeOut(duration: 0.12)
    static let data = Animation.easeOut(duration: 0.24)
    static let standard = Animation.spring(response: 0.32, dampingFraction: 0.86)
    static let disclosure = Animation.spring(response: 0.3, dampingFraction: 0.9)
    static let navigation = Animation.spring(response: 0.38, dampingFraction: 0.9)
    static let dashboardReflow = Animation.interactiveSpring(
        response: 0.5,
        dampingFraction: 0.92,
        blendDuration: 0.18
    )
    static let dashboardSnap = Animation.spring(
        response: 0.42,
        dampingFraction: 0.95,
        blendDuration: 0.12
    )

    static let pageTransition = AnyTransition.opacity.combined(
        with: .scale(scale: 0.985, anchor: .top)
    )
    static let itemTransition = AnyTransition.opacity.combined(
        with: .scale(scale: 0.96, anchor: .center)
    )
    static let disclosureTransition = AnyTransition.opacity.combined(
        with: .scale(scale: 0.985, anchor: .top)
    )
}

struct FanitoPressButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var scale = 0.97

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(reduceMotion || !configuration.isPressed ? 1 : scale)
            .opacity(configuration.isPressed ? 0.78 : 1)
            .animation(reduceMotion ? nil : FanitoMotion.press, value: configuration.isPressed)
            .fanitoPointingHand()
    }
}

private struct FanitoNumericTransition<Value: Equatable>: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let value: Value

    @ViewBuilder
    func body(content: Content) -> some View {
        if reduceMotion {
            content
        } else {
            content
                .contentTransition(.numericText())
                .animation(FanitoMotion.data, value: value)
        }
    }
}

private struct FanitoValueAnimation<Value: Equatable>: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let value: Value
    let animation: Animation

    func body(content: Content) -> some View {
        content.animation(reduceMotion ? nil : animation, value: value)
    }
}

extension View {
    /// 可点的地方指针变小手
    func fanitoPointingHand(_ isActive: Bool = true) -> some View {
        fanitoCursor(isActive ? .pointingHand : nil)
    }

    /// 悬停时换光标、移开还原箭头；用 set 不用 push/pop，视图消失时也不会留下没弹出的光标。
    /// 同一窗口里不能有可选中文字：它会让 AppKit 接管整扇窗口的光标，每次移动都设回箭头，小手会闪或出不来
    func fanitoCursor(_ cursor: NSCursor?) -> some View {
        modifier(FanitoCursorModifier(cursor: cursor))
    }

    /// 报错文字右键「拷贝」整段，代替可选中文字（原因见 fanitoCursor）
    func fanitoCopyMenu(_ text: String, isEnabled: Bool = true) -> some View {
        contextMenu {
            if isEnabled {
                Button(FanitoLocalization.string("Copy")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }
            }
        }
    }

    /// 悬停时在 shape 里铺一层淡色做反馈；outset 往外扩，用在系统控件外圈；onTop 叠在上面，用在自带实底的卡片上
    func fanitoHoverHighlight<S: Shape>(
        in shape: S, isEnabled: Bool = true, outset: CGFloat = 0, onTop: Bool = false
    ) -> some View {
        modifier(FanitoHoverHighlight(shape: shape, isEnabled: isEnabled, outset: outset, onTop: onTop))
    }

    func fanitoNumericTransition<Value: Equatable>(_ value: Value) -> some View {
        modifier(FanitoNumericTransition(value: value))
    }

    func fanitoAnimation<Value: Equatable>(
        _ animation: Animation = FanitoMotion.standard,
        value: Value
    ) -> some View {
        modifier(FanitoValueAnimation(value: value, animation: animation))
    }
}

private struct FanitoCursorModifier: ViewModifier {
    let cursor: NSCursor?
    @State private var isInside = false

    func body(content: Content) -> some View {
        content
            .onContinuousHover { phase in
                guard let cursor else { return }
                switch phase {
                case .active:
                    isInside = true
                    cursor.set()
                case .ended:
                    isInside = false
                    NSCursor.arrow.set()
                }
            }
            .onDisappear {
                if isInside { NSCursor.arrow.set() }
            }
    }
}

private struct FanitoHoverHighlight<S: Shape>: ViewModifier {
    let shape: S
    let isEnabled: Bool
    let outset: CGFloat
    let onTop: Bool
    @State private var isHovered = false

    func body(content: Content) -> some View {
        content
            .background { if !onTop { highlight } }
            .overlay { if onTop { highlight.allowsHitTesting(false) } }
            .onHover { isHovered = $0 }
    }

    private var highlight: some View {
        shape
            .fill(FanitoPalette.foreground.opacity(isEnabled && isHovered ? (onTop ? 0.05 : 0.08) : 0))
            .padding(-outset)
            .fanitoAnimation(FanitoMotion.press, value: isHovered)
    }
}
