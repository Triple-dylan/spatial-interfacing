import SwiftUI

@main
struct GestureStudioApp: App {
    @StateObject private var controller = StudioController()

    var body: some Scene {
        WindowGroup("Gesture Studio") {
            ContentView()
                .environmentObject(controller)
                .frame(minWidth: 900, minHeight: 600)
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
