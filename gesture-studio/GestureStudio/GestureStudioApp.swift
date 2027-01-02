import AppKit
import SwiftUI

@main
struct GestureStudioApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var controller = StudioController()
    @StateObject private var updater = AppUpdater()

    var body: some Scene {
        WindowGroup("Spatial Interface") {
            ContentView()
                .environmentObject(controller)
                .frame(minWidth: controller.cursorMode ? 280 : 900, minHeight: controller.cursorMode ? 170 : 600)
                .onAppear {
                    appDelegate.controller = controller
                    controller.onCheckForUpdates = { [weak updater] in updater?.checkNow() }
                }
                .onDisappear {
                    controller.shutdown()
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
            Divider()
            Button("Switch mode") { controller.toggleMode() }
                .keyboardShortcut("m", modifiers: [.control, .option])
            Text("Or hold a peace sign still for a second")
            Button("Calibrate Control Mode…") { controller.startCalibration() }
            Divider()
            Button("Check for Updates…") { updater.checkNow() }
                .disabled(!updater.canCheck)
            Button("Quit Spatial Interface") { NSApp.terminate(nil) }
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

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}
