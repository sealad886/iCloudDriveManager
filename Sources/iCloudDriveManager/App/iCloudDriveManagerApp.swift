import AppKit
import DriveCore
import SwiftUI

@main
struct ICloudDriveManagerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model: DriveViewModel
    private let protectsCloudFiles: Bool

    init() {
        guard AppInstanceLock.descriptor >= 0 else {
            NSLog("iCloud Drive Manager could not secure its instance lock.")
            exit(EXIT_FAILURE)
        }
        let protected = DatalessFileProtection.enableForProcess()
        protectsCloudFiles = protected
        let environment = ProcessInfo.processInfo.environment
        _model = StateObject(
            wrappedValue: DriveViewModel(
                restoreConnection: protected && environment["ICLOUD_DRIVE_MANAGER_TESTING"] != "1"
                    && environment["XCODE_RUNNING_FOR_PREVIEWS"] != "1"
            ))
    }

    var body: some Scene {
        Window("iCloud Drive Manager", id: "main") {
            if protectsCloudFiles {
                ContentView()
                    .environmentObject(model)
                    .tint(BrandTheme.accent)
                    .frame(minWidth: 980, minHeight: 640)
                    .onAppear { appDelegate.onTerminate = { model.shutdown() } }
            } else {
                ContentUnavailableView(
                    "Cloud file protection unavailable", systemImage: "exclamationmark.shield",
                    description: Text("macOS could not activate protection against downloading cloud-only files.")
                )
                .frame(minWidth: 500, minHeight: 320)
            }
        }
        .defaultSize(width: 1180, height: 780)
        .commands {
            CommandGroup(after: .newItem) {
                Button("Choose iCloud Drive Folder…") { model.chooseFolder() }
                    .keyboardShortcut("o", modifiers: [.command])
                    .disabled(!protectsCloudFiles)
                Button("Refresh Metadata") { model.refresh() }
                    .keyboardShortcut("r", modifiers: [.command])
                    .disabled(!protectsCloudFiles)
            }
            CommandGroup(replacing: .help) {
                Button("How iCloud Drive Manager Works") { showHelp() }
            }
        }

        Settings {
            SettingsView().environmentObject(model).disabled(!protectsCloudFiles)
        }

        MenuBarExtra {
            MenuBarView(protectsCloudFiles: protectsCloudFiles).environmentObject(model)
        } label: {
            HStack(spacing: 4) {
                BrandTheme.markImage
                    .resizable()
                    .renderingMode(.template)
                    .scaledToFit()
                    .frame(width: 18, height: 18)
                Text(model.isDryRun ? "READ" : "STOP")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(model.isDryRun ? Color.blue : Color.orange)
            }
            .accessibilityLabel(
                model.isDryRun ? "iCloud Drive Manager. Read Only." : "iCloud Drive Manager. Stops allowed.")
        }
    }

    private func showHelp() {
        let alert = NSAlert()
        alert.messageText = "Your iCloud Drive, at a glance"
        alert.informativeText =
            "System downloads lists the outstanding downloads reported by macOS using File Provider metadata. The list is available in Read Only mode without choosing a folder.\n\nAllow Stops in Settings enables requests for eligible published batches and individual downloads in a selected folder."
        alert.addButton(withTitle: "Got it")
        alert.runModal()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var onTerminate: (() -> Void)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationWillTerminate(_ notification: Notification) { onTerminate?() }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

private struct MenuBarView: View {
    @EnvironmentObject var model: DriveViewModel
    @Environment(\.openWindow) var openWindow
    let protectsCloudFiles: Bool

    var body: some View {
        Text(model.isDryRun ? "Read Only" : "Stops allowed")
        Text(model.rootURL == nil ? "No folder connected" : "Monitoring selected folder")
        if model.rootURL != nil {
            Text("\(model.reportedActivityCount) active · \(model.reportedIssueCount) issues")
        }
        Divider()
        Button("Open Manager") {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
        Button("Choose Folder…") { model.chooseFolder() }.disabled(!protectsCloudFiles)
        Button("Refresh") { model.refresh() }.disabled(!protectsCloudFiles)
        SettingsLink { Text("Action Settings…") }
        Divider()
        Button("Quit") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }
}
