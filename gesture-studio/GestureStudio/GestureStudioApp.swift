import AppKit
import ServiceManagement
import SwiftUI

@main
struct GestureStudioApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var controller = StudioController()
    @StateObject private var updater = AppUpdater()

    var body: some Scene {
        WindowGroup("Spatial Interface", id: "main") {
            ContentView()
                .environmentObject(controller)
                .frame(minWidth: controller.cursorMode ? 280 : 900, minHeight: controller.cursorMode ? 170 : 600)
                .onAppear {
                    appDelegate.controller = controller
                    controller.onCheckForUpdates = { [weak updater] in updater?.checkNow() }
                    controller.resumeForShownWindow()
                }
                .onDisappear {
                    // Closing the window keeps the app in the menu bar with the camera off.
                    controller.pauseForHiddenWindow()
                }
        }
        .defaultSize(width: 1280, height: 800)
        .windowResizability(.contentSize)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { updater.checkNow() }
                    .disabled(!updater.canCheck)
            }
            CommandGroup(replacing: .help) {
                Button("How to Play") { controller.showHelp = true }
            }
        }

        // Menu bar icon: shows the mode and switches it.
        MenuBarExtra {
            MenuBarMenu(controller: controller, updater: updater, dictation: controller.dictation)
        } label: {
            Image(systemName: controller.mode == .control ? "cursorarrow.rays" : "hand.raised.fill")
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var controller: StudioController?

    func applicationWillTerminate(_ notification: Notification) {
        // onDisappear is not enough — wait for ffmpeg before the process exits.
        controller?.shutdown()
    }

    /// Keep running in the menu bar (for dictation and voice commands) when the window closes.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}

/// The menu bar icon's menu.
struct MenuBarMenu: View {
    @ObservedObject var controller: StudioController
    @ObservedObject var updater: AppUpdater
    @ObservedObject var dictation: DictationService
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Show Spatial Interface") { showWindow() }
        Divider()
        Button {
            controller.setMode(.studio)
        } label: {
            Text(controller.mode == .studio ? "✓ Studio mode: hand plays in the camera window" : "Studio mode: hand plays in the camera window")
        }
        Button {
            controller.setMode(.control)
        } label: {
            Text(controller.mode == .control ? "✓ Control mode: hand drives your Mac" : "Control mode: hand drives your Mac")
        }
        Button("Switch mode") { controller.toggleMode() }
            .keyboardShortcut("m", modifiers: [.control, .option])
        Text("Or hold a peace sign still for a second")
        Button("Calibrate Control Mode…") { controller.startCalibration() }
        Divider()
        Toggle("Dictation: hold Right Option and speak", isOn: $dictation.enabled)
        Toggle("Open at login", isOn: Binding(get: { LoginItem.isOn }, set: { LoginItem.set($0) }))
        Divider()
        Button("Check for Updates…") { updater.checkNow() }
            .disabled(!updater.canCheck)
        Button("Quit Spatial Interface") { NSApp.terminate(nil) }
    }

    private func showWindow() {
        NSApp.activate(ignoringOtherApps: true)
        if let w = NSApp.windows.first(where: { $0.canBecomeMain && $0.identifier?.rawValue.hasPrefix("main") == true }) {
            w.makeKeyAndOrderFront(nil)
        } else {
            openWindow(id: "main")
        }
    }
}

/// Start Spatial Interface when you log in, so voice and gestures are always there.
enum LoginItem {
    static var isOn: Bool { SMAppService.mainApp.status == .enabled }

    static func set(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            StudioLogger.shared.logEvent("login_item_failed \(error.localizedDescription)")
        }
    }
}
