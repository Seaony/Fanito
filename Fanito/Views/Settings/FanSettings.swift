import SwiftUI

/// 设置里的「风扇」页：预设、温度曲线、交还 macOS。
struct FanSettings: View {
    @EnvironmentObject private var fanController: FanController
    @State private var editingID: CoolingPresetID = .fallback

    /// 正在编辑的预设；被删除后退回均衡。
    private var resolvedID: CoolingPresetID {
        fanController.presets.contains { $0.id == editingID } ? editingID : .fallback
    }

    var body: some View {
        FanitoSettingsForm {
            FanPresetSection(editingID: Binding(get: { resolvedID }, set: { editingID = $0 }))
            FanCurveSection(presetID: resolvedID)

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
                FanitoSideRow(FanitoLocalization.string("When Fanito quits, the Mac sleeps or a write fails")) {
                    Text(FanitoLocalization.string("Hand back to macOS immediately"))
                        .font(.system(size: 13))
                        .foregroundStyle(FanitoSettingsTheme.secondaryText)
                }
                FanitoSideRow(FanitoLocalization.string("When Fanito launches")) {
                    FanitoMenuPicker(
                        title: FanitoLocalization.string("When Fanito launches"),
                        selection: $fanController.launchBehavior,
                        options: FanLaunchBehavior.allCases.map { ($0, $0.title) }
                    )
                }
            }
        }
        .onAppear {
            // 默认编辑正在运行的预设
            if let running = fanController.presets.first(where: \.isRunning) { editingID = running.id }
        }
    }
}
