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
            Text(controller.fatalInputError ?? "Another Gesture Studio instance is already running.")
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
                    cursorModeOverlay
                } else {
                XRayWindowView()

                GestureOverlayView()
                    .allowsHitTesting(false)

                BoardControlsView()

                ModeSwitchRing()
                    .allowsHitTesting(false)

                VStack {
                    modeBadge
                        .padding(.top, 70)
                    if controller.hintVisible {
                        hintPill
                            .padding(.top, 6)
                    }
                    if !controller.wallNote.isEmpty {
                        Text(controller.wallNote)
                            .font(.system(size: 14, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(Color(red: 0.2, green: 0.45, blue: 0.9).opacity(0.75), in: Capsule())
                            .padding(.top, 8)
                    }
                    if let fatal = controller.fatalInputError {
                        Text(fatal)
                            .font(.system(size: 13, design: .monospaced))
                            .foregroundStyle(.red.opacity(0.95))
                            .padding(.horizontal, 16)
                            .padding(.top, 12)
                            .multilineTextAlignment(.center)
                    } else if (controller.inputMode == .huskyLens || controller.inputMode == .huskyLensVision
                                || controller.inputMode == .devFile),
                              !controller.connectionStatus.isEmpty,
                              controller.connectionStatus != "connack",
                              controller.connectionStatus != "connected" {
                        Text(controller.connectionStatus)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(.yellow.opacity(0.9))
                            .padding(.top, 8)
                    }
                    Spacer()
                    if !controller.trackingSource.isEmpty || !controller.huskyHandStatus.isEmpty {
                        VStack(alignment: .leading, spacing: 3) {
                            if !controller.trackingSource.isEmpty {
                                Text(controller.trackingSource)
                                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                            }
                            if !controller.huskyHandStatus.isEmpty {
                                Text(controller.huskyHandStatus)
                                    .font(.system(size: 11, design: .monospaced))
                                    .opacity(0.8)
                            }
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 8))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.leading, 16)
                        .padding(.bottom, 6)
                    }
                    HStack(alignment: .bottom) {
                        if controller.showPerf {
                            Text(controller.perfText)
                                .font(.system(size: 11, design: .monospaced))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(.black.opacity(0.55), in: Capsule())
                                .foregroundStyle(.white)
                        }
                        Spacer()
                        if !controller.singletonBlocked {
                            footerPill
                        }
                    }
                    .padding(16)
                }
                }
            }
            .onAppear { controller.updateViewSize(geo.size) }
            .onChange(of: geo.size) { _, newSize in
                controller.updateViewSize(newSize)
            }
        }
    }

    /// Which mode you're in, always on screen.
    private var modeBadge: some View {
        HStack(spacing: 8) {
            Image(systemName: "hand.raised.fill")
            Text("STUDIO MODE").font(.system(size: 12, weight: .heavy, design: .rounded)).tracking(1)
            Text("your hand plays inside this window · hold a peace sign or press ⌃⌥M for Control mode")
                .font(.system(size: 12, weight: .medium))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(Color(red: 0.1, green: 0.55, blue: 0.75).opacity(0.85), in: Capsule())
    }

    /// The small always-on-top window in Control mode.
    private var cursorModeOverlay: some View {
        let orange = Color(red: 1.0, green: 0.55, blue: 0.15)
        return VStack(spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "cursorarrow.rays")
                Text("CONTROL MODE")
                    .font(.system(size: 12, weight: .heavy, design: .rounded))
                    .tracking(1)
                Spacer()
                Button("Back to Studio") { controller.setMode(.studio) }
                    .controlSize(.small)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(orange.opacity(0.9), in: RoundedRectangle(cornerRadius: 8))
            if controller.modeSwitchProgress > 0 {
                ProgressView(value: controller.modeSwitchProgress) { Text("Switching to Studio…").font(.system(size: 10)) }
                    .tint(orange)
            }
            Spacer()
            if !controller.wallNote.isEmpty {
                Text(controller.wallNote)
                    .font(.system(size: 11, weight: .medium))
                    .multilineTextAlignment(.center)
            }
            Text("Your hand moves the Mac's cursor (orange ring) · quick pinch clicks · hold pinch to drag · fist on a window grabs it, flick to throw it onto the wall · palm push brings it back")
                .font(.system(size: 10))
                .multilineTextAlignment(.center)
                .opacity(0.9)
        }
        .foregroundStyle(.white)
        .padding(8)
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(orange, lineWidth: 3))
        .background(LinearGradient(colors: [.black.opacity(0.5), .clear, .black.opacity(0.65)], startPoint: .top, endPoint: .bottom))
    }

    private var hintPill: some View {
        Text(controller.xrayOpen ? "X-ray: pinch inside the window to move it · pinch a corner to resize · hold a fingertip on ✕ to close" : "Pinch, stretch and let go to make a string · strum with open fingers · hold a fingertip on ✕ to delete")
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.white.opacity(0.92))
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.black.opacity(0.5), in: Capsule())
            .padding(.horizontal, 24)
            .multilineTextAlignment(.center)
    }

    private var footerPill: some View {
        HStack(spacing: 8) {
            Picker("Source", selection: Binding(
                get: { controller.inputMode },
                set: { controller.setInputMode($0) }
            )) {
                ForEach(InputSourceMode.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .labelsHidden()
            .frame(maxWidth: 260)

            if controller.inputMode == .faceTimeVision {
                Picker("", selection: Binding(
                    get: { controller.selectedDeviceID },
                    set: { controller.selectDevice(id: $0) }
                )) {
                    ForEach(controller.devices, id: \.uniqueID) { device in
                        Text(device.localizedName).tag(device.uniqueID)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 200)
            }

            if controller.showsPixelPreview {
                Button {
                    controller.rotateVideo()
                } label: {
                    Label("Rotate \(controller.rotation.degrees)°", systemImage: "rotate.right")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            Text("· K or ⌃⌥M control mode · W wall · B back · X x-ray · C clear · R rotate · M mirror · S scale (\(controller.scaleName.rawValue)) · D debug · P perf")
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.85))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(.black.opacity(0.55), in: Capsule())
    }

    private func handleKey(_ event: NSEvent) {
        guard !controller.singletonBlocked else { return }
        guard let chars = event.charactersIgnoringModifiers?.lowercased() else { return }
        switch chars {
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
