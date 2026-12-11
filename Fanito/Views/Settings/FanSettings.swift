import AppKit
import SwiftUI

/// 设置里的「风扇」页：控制服务、预设、温度曲线、交还 macOS。
struct FanSettings: View {
    @EnvironmentObject private var fanController: FanController
    @State private var editingID: CoolingPresetID = .fallback
    @State private var renaming: FanPreset?
    @State private var renameText = ""
    @State private var renameProblem: String?
    @State private var deleting: FanPreset?

    /// 正在编辑的预设；被删除后退回均衡。
    private var resolvedID: CoolingPresetID {
        fanController.presets.contains { $0.id == editingID } ? editingID : .fallback
    }

    var body: some View {
        let actions = FanPresetActions(rename: beginRename, delete: { deleting = $0 })
        FanitoSettingsForm {
            // 控制服务没装好时固定在页首；装好后不占位，只在下发出错时显示报错
            if fanController.serviceState != .ready {
                FanServiceNotice()
            } else if let error = fanController.lastError {
                FanitoFormSection(title: FanitoLocalization.string("Control service")) {
                    FanControlErrorRow(message: error)
                }
            }
            FanPresetSection(editingID: Binding(get: { resolvedID }, set: { editingID = $0 }), actions: actions)
            FanCurveSection(presetID: resolvedID, actions: actions)

            FanitoFormSection(title: FanitoLocalization.string("Hand back to macOS")) {
                FanitoSideRow(control: {
                    FanitoMenuPicker(
                        title: FanitoLocalization.string("Keep manual mode for"),
                        selection: $fanController.automaticRestoreDuration,
                        options: AutomaticRestoreDuration.allCases.map { ($0, $0.title) }
                    )
                }, label: {
                    FanitoSettingsRowLabel(
                        title: FanitoLocalization.string("Keep manual mode for"),
                        detail: FanitoLocalization.string("When time is up, fans go back to macOS control")
                    )
                })
                FanitoSideRow(FanitoLocalization.string("When Fanito launches")) {
                    FanitoMenuPicker(
                        title: FanitoLocalization.string("When Fanito launches"),
                        selection: $fanController.launchBehavior,
                        options: FanLaunchBehavior.allCases.map { ($0, $0.title) }
                    )
                }
            } footer: {
                Text(FanitoLocalization.string(
                    "When Fanito quits, the Mac sleeps or a write fails, fans go back to macOS immediately."
                ))
            }
        }
        .task { fanController.refreshServiceStatus() }
        // 从系统设置回来时重新检查
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            fanController.refreshServiceStatus()
        }
        .onAppear {
            // 默认编辑正在运行的预设
            if let running = fanController.presets.first(where: \.isRunning) { editingID = running.id }
        }
        .alert(
            FanitoLocalization.string("Rename preset"),
            isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }),
            presenting: renaming
        ) { preset in
            TextField(FanitoLocalization.string("Name"), text: $renameText)
            Button(FanitoLocalization.string("Rename")) { commitRename(preset) }
            Button(FanitoLocalization.string("Cancel"), role: .cancel) {}
        } message: { _ in
            if let renameProblem { Text(renameProblem) }
        }
        .confirmationDialog(
            FanitoLocalization.format("Delete “%@”?", deleting?.title ?? ""),
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            titleVisibility: .visible,
            presenting: deleting
        ) { preset in
            Button(FanitoLocalization.string("Delete"), role: .destructive) { fanController.deletePreset(preset.id) }
            Button(FanitoLocalization.string("Cancel"), role: .cancel) {}
        } message: { _ in
            Text(FanitoLocalization.string("The preset and its curve will be removed."))
        }
    }

    private func beginRename(_ preset: FanPreset) {
        renameText = preset.title
        renameProblem = nil
        renaming = preset
    }

    private func commitRename(_ preset: FanPreset) {
        guard let problem = fanController.renamePreset(preset.id, to: renameText) else { return }
        // 名字不合规：带着原因重新弹出
        renameProblem = problem.message
        DispatchQueue.main.async { renaming = preset }
    }
}

/// 自定义预设的重命名、删除：小卡右键菜单和编辑卡的「…」菜单共用。
struct FanPresetActions {
    let rename: (FanPreset) -> Void
    let delete: (FanPreset) -> Void
}
