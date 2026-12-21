#!/bin/bash
# Builds and installs ~/Applications/Shepherd Finance Launcher.app so clicking it
# in the Dock incrementally rebuilds Shepherd Finance via xcodebuild and launches
# the freshly signed Debug app without opening Xcode.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_DIR="${HOME}/Applications/Shepherd Finance Launcher.app"
CONTENTS_DIR="${APP_DIR}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"
ICONSET_DIR="$(mktemp -d /tmp/shepherd-icon.XXXXXX)"
SRC_DIR="$(mktemp -d /tmp/shepherd-launcher-src.XXXXXX)"
ADD_TO_DOCK=0

for arg in "$@"; do
  case "$arg" in
    --add-to-dock) ADD_TO_DOCK=1 ;;
    *) echo "Unknown option: $arg" >&2; exit 1 ;;
  esac
done

cleanup() {
  rm -rf "$ICONSET_DIR" "$SRC_DIR"
}
trap cleanup EXIT

mkdir -p "${HOME}/Applications" "$MACOS_DIR" "$RESOURCES_DIR"

# Generate AppIcon.icns from the existing Shepherd app icon set.
ICON_SRC="${REPO_ROOT}/Sources/Assets.xcassets/AppIcon.appiconset"
ICONSET_PATH="${ICONSET_DIR}/AppIcon.iconset"
mkdir -p "$ICONSET_PATH"
cp "${ICON_SRC}/Shepherd-16.png"     "${ICONSET_PATH}/icon_16x16.png"
cp "${ICON_SRC}/Shepherd-16@2x.png"  "${ICONSET_PATH}/icon_16x16@2x.png"
cp "${ICON_SRC}/Shepherd-32.png"     "${ICONSET_PATH}/icon_32x32.png"
cp "${ICON_SRC}/Shepherd-32@2x.png"  "${ICONSET_PATH}/icon_32x32@2x.png"
cp "${ICON_SRC}/Shepherd-128.png"    "${ICONSET_PATH}/icon_128x128.png"
cp "${ICON_SRC}/Shepherd-128@2x.png" "${ICONSET_PATH}/icon_128x128@2x.png"
cp "${ICON_SRC}/Shepherd-256.png"    "${ICONSET_PATH}/icon_256x256.png"
cp "${ICON_SRC}/Shepherd-256@2x.png" "${ICONSET_PATH}/icon_256x256@2x.png"
cp "${ICON_SRC}/Shepherd-512.png"    "${ICONSET_PATH}/icon_512x512.png"
cp "${ICON_SRC}/Shepherd-512@2x.png" "${ICONSET_PATH}/icon_512x512@2x.png"
iconutil -c icns "$ICONSET_PATH" -o "${RESOURCES_DIR}/AppIcon.icns"

cat > "${CONTENTS_DIR}/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleExecutable</key>
  <string>ShepherdLauncher</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundleIdentifier</key>
  <string>com.localfinance.app.launcher</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>Shepherd Finance Launcher</string>
  <key>CFBundleDisplayName</key>
  <string>Shepherd Finance (Rebuild)</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>1.0</string>
  <key>CFBundleVersion</key>
  <string>1</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>NSHighResolutionCapable</key>
  <true/>
</dict>
</plist>
PLIST

printf '%s' "$REPO_ROOT" > "${RESOURCES_DIR}/repo-root.txt"

cat > "${SRC_DIR}/main.swift" <<'SWIFT'
import AppKit
import Foundation

final class LauncherDelegate: NSObject, NSApplicationDelegate {
    private let logURL = URL(fileURLWithPath: "/tmp/shepherd-launcher-build.log")
    private var panel: NSPanel?
    private var statusLabel: NSTextField?

    private lazy var repoRoot: String = {
        guard let url = Bundle.main.url(forResource: "repo-root", withExtension: "txt"),
              let raw = try? String(contentsOf: url, encoding: .utf8) else {
            return ""
        }
        return raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        showStatusPanel()
        DispatchQueue.global(qos: .userInitiated).async {
            self.rebuildAndLaunch()
        }
    }

    private func showStatusPanel() {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 340, height: 96),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        panel.title = "Shepherd Finance"
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.center()

        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = .regular
        spinner.startAnimation(nil)

        let label = NSTextField(labelWithString: "Rebuilding Shepherd Finance from source…")
        label.font = .systemFont(ofSize: 13, weight: .medium)

        stack.addArrangedSubview(spinner)
        stack.addArrangedSubview(label)
        panel.contentView?.addSubview(stack)
        if let content = panel.contentView {
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
                stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
                stack.topAnchor.constraint(equalTo: content.topAnchor),
                stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            ])
        }
        panel.makeKeyAndOrderFront(nil)
        self.panel = panel
        self.statusLabel = label
    }

    private func terminateExistingApp() {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: "com.localfinance.app")
        guard !running.isEmpty else { return }
        for app in running { app.terminate() }
        let deadline = Date().addingTimeInterval(2.5)
        while Date() < deadline && running.contains(where: { app in !app.isTerminated }) {
            Thread.sleep(forTimeInterval: 0.05)
        }
        for app in running where !app.isTerminated {
            app.forceTerminate()
        }
    }

    private func runProcess(_ executable: String, arguments: [String]) -> (Int32, String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = URL(fileURLWithPath: repoRoot)
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return (process.terminationStatus, String(decoding: data, as: UTF8.self))
        } catch {
            return (1, "Failed to run \(executable): \(error.localizedDescription)")
        }
    }

    private func rebuildAndLaunch() {
        terminateExistingApp()

        let projectPath = (repoRoot as NSString).appendingPathComponent("LocalFinanceApp.xcodeproj")
        let (buildCode, buildOutput) = runProcess(
            "/usr/bin/xcodebuild",
            arguments: [
                "-project", projectPath,
                "-scheme", "LocalFinanceApp",
                "-configuration", "Debug",
                "build"
            ]
        )
        try? Data(buildOutput.utf8).write(to: logURL)

        guard buildCode == 0 else {
            let tail = buildOutput
                .components(separatedBy: .newlines)
                .filter { line in !line.trimmingCharacters(in: .whitespaces).isEmpty }
                .suffix(12)
                .joined(separator: "\n")
            DispatchQueue.main.async {
                self.panel?.close()
                NSApp.setActivationPolicy(.regular)
                NSApp.activate(ignoringOtherApps: true)
                let alert = NSAlert()
                alert.alertStyle = .critical
                alert.messageText = "Shepherd Finance build failed"
                alert.informativeText = tail.isEmpty ? "See build log for details." : tail
                alert.addButton(withTitle: "Open Build Log")
                alert.addButton(withTitle: "Close")
                if alert.runModal() == .alertFirstButtonReturn {
                    NSWorkspace.shared.open(self.logURL)
                }
                NSApp.terminate(nil)
            }
            return
        }

        let (settingsCode, settingsOutput) = runProcess(
            "/usr/bin/xcodebuild",
            arguments: [
                "-project", projectPath,
                "-scheme", "LocalFinanceApp",
                "-configuration", "Debug",
                "-showBuildSettings"
            ]
        )
        var builtAppPath: String?
        if settingsCode == 0 {
            for line in settingsOutput.components(separatedBy: .newlines) {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("CODESIGNING_FOLDER_PATH = ") {
                    builtAppPath = String(trimmed.dropFirst("CODESIGNING_FOLDER_PATH = ".count))
                    break
                }
            }
        }

        guard let appPath = builtAppPath, FileManager.default.fileExists(atPath: appPath) else {
            DispatchQueue.main.async {
                self.panel?.close()
                NSApp.setActivationPolicy(.regular)
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = "Build succeeded, but Shepherd Finance.app could not be located."
                alert.informativeText = "Check \(self.logURL.path) for details."
                alert.runModal()
                NSApp.terminate(nil)
            }
            return
        }

        DispatchQueue.main.async {
            self.statusLabel?.stringValue = "Launching Shepherd Finance…"
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: appPath), configuration: config) { _, error in
                DispatchQueue.main.async {
                    self.panel?.close()
                    if let error {
                        NSApp.setActivationPolicy(.regular)
                        let alert = NSAlert(error: error)
                        alert.runModal()
                    }
                    NSApp.terminate(nil)
                }
            }
        }
    }
}

let app = NSApplication.shared
let delegate = LauncherDelegate()
app.delegate = delegate
app.run()
SWIFT

swiftc -O "${SRC_DIR}/main.swift" -framework AppKit -o "${MACOS_DIR}/ShepherdLauncher"
codesign --force --sign - "$APP_DIR"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP_DIR"

echo "Installed: ${APP_DIR}"

if [[ "$ADD_TO_DOCK" == "1" ]]; then
  python3 - "$APP_DIR" <<'PY'
import plistlib
import subprocess
import sys
import tempfile
from pathlib import Path
from urllib.parse import quote

launcher_path = Path(sys.argv[1]).resolve()
launcher_url = "file://" + quote(str(launcher_path)) + "/"
raw = subprocess.check_output(["defaults", "export", "com.apple.dock", "-"])
dock = plistlib.loads(raw)

apps = dock.get("persistent-apps", [])
new_entry = {
    "tile-data": {
        "file-data": {
            "_CFURLString": launcher_url,
            "_CFURLStringType": 15,
        },
        "file-label": "Shepherd Finance (Rebuild)",
        "file-type": 41,
    },
    "tile-type": "file-tile",
}

replaced = False
filtered = []
for item in apps:
    tile_data = item.get("tile-data", {})
    url = tile_data.get("file-data", {}).get("_CFURLString", "")
    if url == launcher_url:
        if not replaced:
            filtered.append(new_entry)
            replaced = True
        continue
    if "Shepherd%20Finance.app" in url and not replaced:
        filtered.append(new_entry)
        replaced = True
        continue
    filtered.append(item)

if not replaced:
    filtered.append(new_entry)

dock["persistent-apps"] = filtered
with tempfile.NamedTemporaryFile(suffix=".plist") as tmp:
    plistlib.dump(dock, tmp)
    tmp.flush()
    subprocess.run(["defaults", "import", "com.apple.dock", tmp.name], check=True)

subprocess.run(["killall", "Dock"], check=False)
print("Updated Dock with Shepherd Finance (Rebuild).")
PY
fi
