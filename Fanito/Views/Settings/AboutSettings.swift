import AppKit
import SwiftUI

struct AboutSettings: View {
    @EnvironmentObject private var monitor: SystemMonitor
    @EnvironmentObject private var updates: UpdateController
    @State private var exportError: String?
    @AppStorage(PreferenceKey.appLanguage) private var appLanguage = AppLanguage.english.rawValue

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
    }

    private var build: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
    }

    var body: some View {
        VStack(spacing: 0) {
            Image(nsImage: NSImage(named: "AppIcon") ?? NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: 96, height: 96)
                .clipShape(RoundedRectangle(cornerRadius: 96 * 185 / 824, style: .continuous))
                .accessibilityHidden(true)
            Text("Fanito")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(FanitoSettingsTheme.primaryText)
                .padding(.top, FanitoSettingsSpace.lg)
            Text(FanitoLocalization.string("Every spin, just right."))
                .font(.system(size: 13))
                .foregroundStyle(FanitoSettingsTheme.secondaryText)
                .padding(.top, FanitoSettingsSpace.xs)
            VStack(spacing: 2) {
                Text(FanitoLocalization.format("Version %@ · Build %@", version, build))
                    .monospacedDigit()
                Text(FanitoSystemInfo.description(language: language))
            }
            .font(.system(size: 12))
            .foregroundStyle(FanitoSettingsTheme.secondaryText)
            .padding(.top, FanitoSettingsSpace.md)
            HStack(spacing: FanitoSettingsSpace.sm) {
                Button {
                    updates.checkForUpdates()
                } label: {
                    Label(FanitoLocalization.string("Check for updates"), systemImage: "arrow.triangle.2.circlepath")
                }
                .buttonStyle(FanitoFlatButtonStyle())
                .disabled(!updates.canCheckForUpdates)
                Button {
                    exportDiagnostics()
                } label: {
                    Label(FanitoLocalization.string("Export diagnostics…"), systemImage: "square.and.arrow.up")
                }
                .buttonStyle(FanitoFlatButtonStyle())
                Button(role: .destructive) {
                    NSApp.terminate(nil)
                } label: {
                    Label(FanitoLocalization.string("Quit"), systemImage: "power")
                }
                .buttonStyle(FanitoFlatButtonStyle())
            }
            .fixedSize()
            .padding(.top, 24)
            Group {
                if let exportError {
                    Text(exportError).foregroundStyle(FanitoSettingsTheme.error)
                } else if let configurationError = updates.configurationError {
                    Text(FanitoLocalization.string(configurationError)).foregroundStyle(FanitoSettingsTheme.secondaryText)
                }
            }
            .font(.system(size: 12))
            .padding(.top, FanitoSettingsSpace.md)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, FanitoSettingsSpace.xl)
        .padding(.vertical, FanitoSettingsSpace.section)
    }

    private var language: AppLanguage {
        AppLanguage(rawValue: appLanguage) ?? .english
    }

    private func exportDiagnostics() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = FanitoLocalization.string("Fanito Diagnostics.txt")
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let snapshot = monitor.snapshot
        let report = """
        Fanito \(version) (\(build))
        \(FanitoSystemInfo.description(language: language))
        \(FanitoLocalization.string("Host")): \(SystemSampler.computerName())
        CPU: \(Int(snapshot.cpu.total.rounded()))%
        \(FanitoLocalization.string("Memory")): \(Int(snapshot.memory.usedPercent.rounded()))%
        \(FanitoLocalization.string("Volumes")): \(SystemSampler.mountedVolumeCount())
        \(FanitoLocalization.string("Generated")): \(Date.now.formatted(.dateTime.year().month().day().hour().minute().second().locale(language.locale)))
        """
        do {
            try report.write(to: url, atomically: true, encoding: .utf8)
            exportError = nil
        } catch {
            exportError = error.localizedDescription
        }
    }
}
