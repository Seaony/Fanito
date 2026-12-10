import SwiftUI
import UniformTypeIdentifiers

/// 系统区里可拖动的块
enum SystemBlockID: String, CaseIterable, Identifiable {
    case cpu, memory, gpu, network, storage, power

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .cpu: "cpu"
        case .memory: "memorychip"
        case .gpu: "display"
        case .network: "arrow.up.arrow.down"
        case .storage: "internaldrive"
        case .power: "battery.75percent"
        }
    }
}

/// 块顺序的存取：存成逗号分隔的 id，没存过的块按默认顺序补在后面
enum SystemBlockOrder {
    static func decode(_ stored: String) -> [SystemBlockID] {
        let ids = stored.split(separator: ",").map(String.init)
        var seen: Set<SystemBlockID> = []
        let known = ids.compactMap(SystemBlockID.init(rawValue:)).filter { seen.insert($0).inserted }
        return known + SystemBlockID.allCases.filter { !seen.contains($0) }
    }

    static func encode(_ order: [SystemBlockID]) -> String {
        order.map(\.rawValue).joined(separator: ",")
    }
}

/// 两列排布：两个块一行，同一行等高
private struct SystemBlockLayout: Layout {
    var spacing: CGFloat = 8

    private func rows(_ subviews: Subviews) -> [[Int]] {
        stride(from: 0, to: subviews.count, by: 2).map { Array($0..<min($0 + 2, subviews.count)) }
    }

    private func rowHeight(_ row: [Int], subviews: Subviews, width: CGFloat) -> CGFloat {
        row.map { subviews[$0].sizeThatFits(ProposedViewSize(width: width, height: nil)).height }.max() ?? 0
    }

    private func cellWidth(total: CGFloat) -> CGFloat {
        (total - spacing) / 2
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let total = proposal.width ?? 368
        let rows = rows(subviews)
        let heights = rows.map { rowHeight($0, subviews: subviews, width: cellWidth(total: total)) }
        let height = heights.reduce(0, +) + spacing * CGFloat(max(0, rows.count - 1))
        return CGSize(width: total, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        let cellWidth = cellWidth(total: bounds.width)
        for row in rows(subviews) {
            let height = rowHeight(row, subviews: subviews, width: cellWidth)
            for (column, index) in row.enumerated() {
                subviews[index].place(
                    at: CGPoint(x: bounds.minX + CGFloat(column) * (cellWidth + spacing), y: y),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(width: cellWidth, height: height)
                )
            }
            y += height + spacing
        }
    }
}

/// 拖动时：进入别的块就把被拖的块挪到那里（预览）；在块区里松手才保存
private struct SystemBlockDropDelegate: DropDelegate {
    let target: SystemBlockID?
    let dragging: SystemBlockID?
    let move: (SystemBlockID, SystemBlockID) -> Void
    let commit: () -> Void

    func dropEntered(info: DropInfo) {
        guard let dragging, let target, dragging != target else { return }
        move(dragging, target)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        commit()
        return true
    }
}

/// 系统区：直接放在面板上、可拖动排序的两列块，没有卡片
struct SystemSection: View {
    @EnvironmentObject private var monitor: SystemMonitor
    @AppStorage(PreferenceKey.panelBlockOrder) private var storedOrder = ""
    @AppStorage(PreferenceKey.showCPU) private var showCPU = true
    @AppStorage(PreferenceKey.showMemory) private var showMemory = true
    @AppStorage(PreferenceKey.showGPU) private var showGPU = true
    @AppStorage(PreferenceKey.showNetwork) private var showNetwork = true
    @AppStorage(PreferenceKey.showStorage) private var showStorage = true
    @AppStorage(PreferenceKey.showPower) private var showPower = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dragging: SystemBlockID?
    /// 拖动中的预览顺序：放下才写回，取消就丢掉
    @State private var dragOrder: [SystemBlockID]?

    private var order: [SystemBlockID] {
        dragOrder ?? SystemBlockOrder.decode(storedOrder)
    }

    private var visibleBlocks: [SystemBlockID] {
        let visible: Set<SystemBlockID> = Set(SystemBlockID.allCases.filter { id in
            switch id {
            case .cpu: showCPU
            case .memory: showMemory
            case .gpu: showGPU
            case .network: showNetwork
            case .storage: showStorage
            case .power: showPower
            }
        })
        return order.filter { visible.contains($0) }
    }

    var body: some View {
        let blocks = visibleBlocks
        if blocks.isEmpty {
            EmptyView()
        } else {
            VStack(alignment: .leading, spacing: 0) {
                SystemBlockLayout(spacing: 8) {
                    ForEach(blocks) { id in
                        SystemBlockView(id: id, monitor: monitor, isGhost: dragging == id)
                            .onDrag {
                                dragging = id
                                dragOrder = SystemBlockOrder.decode(storedOrder)
                                return NSItemProvider(object: id.rawValue as NSString)
                            } preview: {
                                SystemBlockView(id: id, monitor: monitor, isGhost: false, isLifted: true)
                                    .frame(width: Self.liftedWidth)
                            }
                            .onDrop(
                                of: [.text],
                                delegate: SystemBlockDropDelegate(target: id, dragging: dragging, move: move, commit: commitDrag)
                            )
                    }
                }
                // 块自带 12 的内边距，往外扩 12 让文字和面板其他内容左右对齐
                .padding(.horizontal, -12)
                .onDrop(
                    of: [.text],
                    delegate: SystemBlockDropDelegate(target: nil, dragging: dragging, move: move, commit: commitDrag)
                )
                .padding(.top, 8)
            }
            // 拖到外面松手或按 Esc 取消时系统不会回调，用鼠标按键状态收尾，顺序退回拖动前
            .onChange(of: monitor.snapshot.date) {
                if dragging != nil, NSEvent.pressedMouseButtons & 1 == 0 {
                    cancelDrag()
                }
            }
        }
    }

    /// 拖动预览的宽度：块区宽 392（面板 400 - 左右边距 32 + 两侧外扩 24），一块是一半减间距
    private static let liftedWidth: CGFloat = (392 - 8) / 2

    /// 拖过别的块时只改预览顺序
    private func move(_ source: SystemBlockID, _ target: SystemBlockID) {
        var blocks = order
        guard let from = blocks.firstIndex(of: source), let to = blocks.firstIndex(of: target) else { return }
        blocks.move(fromOffsets: IndexSet(integer: from), toOffset: from < to ? to + 1 : to)
        reflow { dragOrder = blocks }
    }

    /// 在块区里放下：保存预览顺序
    private func commitDrag() {
        if let dragOrder { storedOrder = SystemBlockOrder.encode(dragOrder) }
        dragOrder = nil
        dragging = nil
    }

    /// 取消拖动：丢掉预览，退回原顺序
    private func cancelDrag() {
        dragging = nil
        reflow { dragOrder = nil }
    }

    private func reflow(_ change: () -> Void) {
        if reduceMotion {
            change()
        } else {
            withAnimation(FanitoMotion.dashboardReflow, change)
        }
    }
}
