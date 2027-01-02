import AppKit
import SwiftUI

@main
struct GestureStudioApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var controller = StudioController()

    var body: some Scene {
        WindowGroup("Gesture Studio") {
            ContentView()
                .environmentObject(controller)
                .frame(minWidth: controller.cursorMode ? 280 : 900, minHeight: controller.cursorMode ? 170 : 600)
                .onAppear {
                    appDelegate.controller = controller
                }
                .onDisappear {
                    controller.shutdown()
                }
        }
        .defaultSize(width: 1280, height: 800)
        .windowResizability(.contentSize)
        .commands {
            CommandGroup(replacing: .newItem) {}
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
