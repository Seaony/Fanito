<div align="center">

<a href="https://github.com/Seaony/Fanito/releases/latest"><img src="Fanito/AppIcon.icon/Assets/AppIcon-light.png" width="112" alt="Fanito"></a>

# Fanito

### Your Mac, at a glance.

**Check temperatures, fan speeds and power draw from the menu bar.**<br>
On supported Macs, use a temperature curve to adjust fan speed or leave control to macOS.

![macOS 15+](https://img.shields.io/badge/macOS-15%2B-000000?logo=apple&logoColor=white) ![Swift 5](https://img.shields.io/badge/Swift-5-F05138?logo=swift&logoColor=white) ![SwiftUI](https://img.shields.io/badge/UI-SwiftUI-0A84FF?logo=swift&logoColor=white)

**[Download](https://github.com/Seaony/Fanito/releases/latest)** &nbsp;·&nbsp; **[Releasing](docs/RELEASING.md)** &nbsp;·&nbsp; **English** · [简体中文](README.zh-CN.md)

</div>

<br>

## Is Fanito for you?

When the fans speed up, open the panel to compare temperatures and fan speeds over the last 10 minutes, 30 minutes or 1 hour. Hover over a chart to see the readings.

- **Monitor your Mac.** Drag the CPU, memory, GPU, network, storage and power blocks to rearrange them. Hide any you don't need in Settings.
- **Choose one menu bar reading.** Show fan speed, system power draw or temperature on its own, with an icon or with a graph. Temperature shows the higher of the available CPU and GPU readings.
- **Get alerts.** Fanito can notify you when CPU usage, memory usage, startup volume usage or CPU temperature stays at or above your limit for 30 seconds. You can add sound and repeat the alert every five minutes.

## Quick start

**1 · Install.** Download the DMG from the **[latest release](https://github.com/Seaony/Fanito/releases/latest)**, open it and drag `Fanito.app` into Applications.

<sub>Builds are universal (Apple silicon and Intel) and need macOS 15 or later. Fanito updates itself from GitHub Releases through Sparkle.</sub>

**2 · Open the panel.** Click Fanito in the menu bar. Hover over a chart or a number to see what it means. Press **⌘R** to refresh.

**3 · Set it up.** Click the gear at the bottom of the panel or press **⌘,**. Choose your menu bar reading and panel blocks in **Display**. Enable notifications and set limits in **Alerts**.

**4 · Optional fan control.** Monitoring works without the control service. To adjust fan speeds, install the service in **Settings → Fans**. If macOS asks for approval, allow Fanito under **Login Items** in System Settings.

## What it does

### Lives in the menu bar

No Dock icon unless you turn it on. The panel opens under the menu bar icon. Light and dark appearance, English and Simplified Chinese, launch at login and in-app updates.

### Fan control

Choose **Auto** to let macOS manage the fans. **Quiet**, **Balanced** and **Strong Cooling** adjust fan speeds based on temperature. Edit their curves or create one custom preset in **Fans** settings. In **Manual** mode, adjust fans together or individually. Each fan's 0% setting corresponds to its minimum speed. You can hand control back to macOS after 15 minutes, 30 minutes or an hour, or turn off the timer.

### Sampling

Set the panel refresh interval from 0.3 to 5 seconds. Routine sampling slows down when no live views are open. While a preset is active, Fanito evaluates the fan curve roughly every 2 seconds even if you choose a 5-second refresh interval.

### Where the numbers come from

Fanito reads system counters and hardware sensors on your Mac. Some readings, including temperatures, fan speed and power draw, depend on undocumented interfaces and may be missing on some models. The [data source audit](docs/DATA_SOURCE_AUDIT.md) (in Chinese) explains how readings are collected and calculated.

## Privacy

- Monitoring data stays on your Mac. Fanito requires no account and collects no usage analytics. Sparkle checks for and downloads updates from GitHub Releases.
- Fanito stores settings in macOS user defaults. About once a minute and on quit, it saves the last hour of temperature and fan readings to `~/Library/Application Support/com.seaony.Fanito/thermal-history.json` so charts can resume after a restart.
- If you export a diagnostics report from **Settings → About**, it includes the computer name, app and system versions, processor architecture, CPU and memory usage, mounted volume count and export time. You choose where to save it.

## Build and test

Use Xcode 26.6 or later.

```sh
git clone https://github.com/Seaony/Fanito.git
cd Fanito
xcodebuild -project Fanito.xcodeproj -scheme Fanito -configuration Debug \
  -derivedDataPath "$PWD/DerivedData" build
```

Run the tests from the repository root. Controller tests use a fake service and isolated preferences. The separate driver suite checks fan limits, rollback, disconnects, sleep and shutdown, and reports coverage for the helper. See the [critical behavior checklist (Chinese)](docs/testing/关键行为覆盖.md).

```sh
xcodebuild test -project Fanito.xcodeproj -scheme Fanito -destination 'platform=macOS' \
  -derivedDataPath "$PWD/DerivedData"
scripts/test-helper-shutdown.sh
```

To launch the Debug build, quit any running copy of Fanito and run `open DerivedData/Build/Products/Debug/Fanito.app`.

See [docs/RELEASING.md](docs/RELEASING.md) for releases.

## Acknowledgements

Updates use [Sparkle](https://sparkle-project.org/).

---

<div align="center">
  <sub>How your Mac is doing, one click away.</sub>
</div>
