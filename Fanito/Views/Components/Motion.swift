import AppKit
import SwiftUI

enum FanitoMotion {
    static let press = Animation.easeOut(duration: 0.12)
    static let standard = Animation.spring(response: 0.32, dampingFraction: 0.86)
    static let disclosure = Animation.spring(response: 0.3, dampingFraction: 0.9)

    static func reorder(_ view: NSView, to next: NSRect, animated: Bool) {
        guard view.frame != next else { return }
        let origin = view.layer?.presentation()?.frame.origin ?? view.frame.origin
        view.frame = next
        guard animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            view.layer?.removeAnimation(forKey: "reorder")
            return
        }
        let slide = CASpringAnimation(keyPath: "position")
        slide.isAdditive = true
        slide.fromValue = NSValue(point: NSPoint(x: origin.x - next.minX, y: origin.y - next.minY))
        slide.toValue = NSValue(point: .zero)
        slide.stiffness = 158
        slide.damping = 23
        slide.duration = 0.5
        view.layer?.add(slide, forKey: "reorder")
    }

    static func applyDisclosure(_ view: NSView, shown: Bool) {
        let size = view.frame.size
        let scale: CGFloat = shown ? 1 : 0.985
        view.bounds = NSRect(x: (size.width - size.width / scale) / 2, y: 0,
                             width: size.width / scale, height: size.height / scale)
        view.alphaValue = shown ? 1 : 0
    }

    static func setManualControls(_ controls: [NSView], visible: Bool, animated: Bool) {
        guard animated else {
            for view in controls {
                view.isHidden = !visible
                applyDisclosure(view, shown: true)
            }
            return
        }
        for view in controls where view.isHidden {
            applyDisclosure(view, shown: false)
            view.isHidden = false
        }
        NSAnimationContext.animate(disclosure) {
            for view in controls { applyDisclosure(view, shown: visible) }
        } completion: {
            for view in controls where view.alphaValue == 0 { view.isHidden = true }
        }
    }
}

/// 面板和设置里单独一段的读数。左右各留 2pt，和 NSTextField 的文字边距一致；靠右的不改自己的宽度
final class NumericLabel: RollingText {
    private let font: NSFont
    private var color: NSColor
    var stringValue: String { text.string }

    init(font: NSFont, color: NSColor = FanitoPalette.foreground, trailing: Bool = false) {
        self.font = font
        self.color = color
        super.init(inset: 2, trailing: trailing)
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    override func accessibilityValue() -> Any? { stringValue }

    func setNumericText(_ value: String, color: NSColor? = nil) {
        self.color = color ?? self.color
        setText(NSAttributedString(string: value, attributes: [.font: font, .foregroundColor: self.color]))
        if !trailing { setFrameSize(intrinsicContentSize) }
    }
}
