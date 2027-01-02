import AppKit
import AVFoundation
import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var controller: StudioController
    @State private var keyMonitor: Any?

    var body: some View {
        ZStack {
            if controller.singletonBlocked {
                blockedBody
            } else {
                switch controller.inputMode {
                case .huskyLensVision, .huskyLens, .replay, .devFile:
                    studioBody
                case .faceTimeVision:
                    switch controller.cameraAccess {
                    case .authorized:
                        studioBody
                    case .notDetermined:
                        ProgressView("Requesting camera…")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Color.black)
                    case .denied, .restricted, .unavailable:
                        CameraDeniedView(
                            access: controller.cameraAccess,
                            onOpenSettings: { controller.openCameraSettings() },
                            onRetry: {
                                Task { await controller.retryCameraAccess() }
                            }
                        )
                    }
                }
            }
        }
        .background(Color.black)
        .task {
            guard !RuntimeContext.isRunningTests else {
                controller.cameraAccess = .authorized
                return
            }
            await controller.bootstrap()
        }
        .onAppear {
            guard keyMonitor == nil else { return }
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                handleKey(event)
                return event
            }
        }
        .onDisappear {
            if let keyMonitor {
                NSEvent.removeMonitor(keyMonitor)
                self.keyMonitor = nil
            }
        }
    }

    private var blockedBody: some View {
        VStack(spacing: 12) {
            Text(controller.fatalInputError ?? "Another Spatial Interface instance is already running.")
                .font(.system(size: 14, design: .monospaced))
                .foregroundStyle(.red.opacity(0.95))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black)
    }

    private var studioBody: some View {
        GeometryReader { geo in
            ZStack {
                if controller.showsPixelPreview {
                    PixelBufferPreviewView(store: controller.pixelStore)
                        .allowsHitTesting(false)
                } else {
                    CameraPreviewView(previewLayer: controller.previewLayer)
                        .allowsHitTesting(false)
                }


                if controller.cursorMode {
                    ControlMiniView()
                } else {
                    XRayWindowView()
                    GestureOverlayView()
                        .allowsHitTesting(false)
                    BoardControlsView()
                    ModeSwitchRing()
                        .allowsHitTesting(false)
                    StudioChromeView()
                }
            }
            .onAppear { controller.updateViewSize(geo.size) }
            .onChange(of: geo.size) { _, newSize in
                controller.updateViewSize(newSize)
            }
        }
    }

    private func handleKey(_ event: NSEvent) {
        guard !controller.singletonBlocked else { return }
        if event.keyCode == 53 { controller.showHelp = false; return }
        guard let chars = event.charactersIgnoringModifiers?.lowercased() else { return }
        switch chars {
        case "?", "/", "h": controller.showHelp.toggle()
        case "m": controller.toggleMirror()
        case "s": controller.cycleScale()
        case "d": controller.showDebugJoints.toggle()
        case "p": controller.showPerf.toggle()
        case "c": controller.clearBoard()
        case "x": controller.perform(.toggleXRay)
        case "w": controller.performWall(.throwToWall)
        case "b": controller.performWall(.bringBack)
        case "k": controller.toggleMode()
        case "r": controller.rotateVideo()
        default: break
        }
    }
}
