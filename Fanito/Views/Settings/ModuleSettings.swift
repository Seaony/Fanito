import SwiftUI

struct ModuleSettings: View {
    @Environment(\.locale) private var locale
    @AppStorage(PreferenceKey.showCPU) private var showCPU = true
    @AppStorage(PreferenceKey.showMemory) private var showMemory = true
    @AppStorage(PreferenceKey.showGPU) private var showGPU = true
    @AppStorage(PreferenceKey.showNetwork) private var showNetwork = true
    @AppStorage(PreferenceKey.showStorage) private var showStorage = true
    @AppStorage(PreferenceKey.showPower) private var showPower = true

    var body: some View {
        FanitoSettingsForm {
            FanitoFormSection(title: localized("Summary cards")) {
                Toggle(localized("CPU"), isOn: $showCPU)
                Toggle(localized("Memory"), isOn: $showMemory)
                Toggle(localized("GPU"), isOn: $showGPU)
                Toggle(localized("Network"), isOn: $showNetwork)
                Toggle(localized("Storage"), isOn: $showStorage)
                Toggle(localized("Power"), isOn: $showPower)
            }
        }
    }

    private func localized(_ key: String) -> String {
        FanitoLocalization.string(key, language: AppLanguage(rawValue: locale.identifier))
    }
}
