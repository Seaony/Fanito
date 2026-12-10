import SwiftUI

extension View {
    /// 磨砂按钮的底：淡色底加细边，悬停时亮一档；主按钮用浅一档的实心底。不用液态玻璃
    func fanitoFrostedButton<S: InsettableShape>(in shape: S, prominent: Bool = false) -> some View {
        modifier(FanitoFrostedButtonBackground(shape: shape, prominent: prominent))
    }
}

private struct FanitoFrostedButtonBackground<S: InsettableShape>: ViewModifier {
    let shape: S
    let prominent: Bool
    @State private var isHovered = false

    func body(content: Content) -> some View {
        content
            .background {
                shape.fill(prominent ? FanitoPalette.chipSelected : isHovered ? FanitoPalette.chipHover : FanitoPalette.chip)
                    // 主按钮已是最浅的底，悬停时再叠一层前景色：暗色更亮、亮色略暗
                    .overlay { if prominent { shape.fill(FanitoPalette.foreground.opacity(isHovered ? 0.07 : 0)) } }
                    .fanitoAnimation(FanitoMotion.press, value: isHovered)
            }
            .overlay(shape.strokeBorder(prominent ? FanitoPalette.chipSelectedBorder : FanitoPalette.panelLine, lineWidth: 0.5))
            .onHover { isHovered = $0 }
    }
}

extension View {
    /// 磨砂分段控件的底槽：一层淡色加细边，不用液态玻璃
    func fanitoFrostedTrack<S: InsettableShape>(in shape: S) -> some View {
        background(shape.fill(FanitoPalette.chip))
            .overlay(shape.strokeBorder(FanitoPalette.panelLine, lineWidth: 0.5))
    }
}

/// 磨砂分段控件的选中段：浅一档的实心圆角矩形加细边，切换时在各段之间滑动
struct FanitoFrostedSelection: View {
    var cornerRadius: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        shape
            .fill(FanitoPalette.chipSelected)
            .overlay(shape.strokeBorder(FanitoPalette.chipSelectedBorder, lineWidth: 0.5))
            .shadow(color: .black.opacity(0.08), radius: 2, y: 1)
    }
}
