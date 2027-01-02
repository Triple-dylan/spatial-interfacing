import SwiftUI

extension InputSourceMode {
    /// Plain-words name for the settings menu.
    var title: String {
        switch self {
        case .huskyLensVision: return "HuskyLens (Mac tracks hands)"
        case .huskyLens: return "HuskyLens (camera tracks hands)"
        case .faceTimeVision: return "Mac's built-in camera"
        case .replay: return "Recorded session (testing)"
        case .devFile: return "Video file (testing)"
        }
    }
}

/// Everything drawn over the camera in Studio mode apart from the bar's own
/// buttons: the mode badge, help and settings, one short hint, notes and status.
struct StudioChromeView: View {
    @EnvironmentObject private var controller: StudioController
    @State private var hintShown = true
    @State private var showSettings = false

    var body: some View {
        GeometryReader { geo in
            let width = Double(geo.size.width)
            ZStack(alignment: .topLeading) {
                modeBadge(wide: width >= 1100)
                    .frame(width: geo.size.width, height: BoardLayout.barHeight)

                iconButton("questionmark", rect: BoardLayout.helpButton(viewWidth: width), on: controller.showHelp) {
                    controller.showHelp.toggle()
                }
                .help("How to play (?)")
                iconButton("gearshape", rect: BoardLayout.gearButton(viewWidth: width), on: showSettings) {
                    showSettings.toggle()
                }
                .help("Camera and settings")
                .popover(isPresented: $showSettings, arrowEdge: .bottom) {
                    SettingsPanel().environmentObject(controller)
                }

                VStack(spacing: 8) {
                    if hintShown, controller.hintVisible || controller.xrayOpen {
                        pill(hintText, tint: .black.opacity(0.55))
                            .transition(.opacity)
                    }
                    if !controller.wallNote.isEmpty {
                        pill(controller.wallNote, tint: Color(red: 0.2, green: 0.45, blue: 0.9).opacity(0.75))
                    }
                    if let fatal = controller.fatalInputError {
                        pill(fatal, tint: Color.red.opacity(0.55))
                    } else if let status = connectionNote {
                        pill(status, tint: Color.orange.opacity(0.45))
                    }
                }
                .frame(width: geo.size.width)
                .padding(.top, BoardLayout.barHeight + 12)

                bottomRow
                    .frame(width: geo.size.width, height: geo.size.height, alignment: .bottom)

                if controller.showHelp {
                    HelpOverlay()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .transition(.opacity)
                }
            }
        }
        .task(id: hintText) {
            hintShown = true
            try? await Task.sleep(for: .seconds(6))
            withAnimation(.easeOut(duration: 0.8)) { hintShown = false }
        }
        .animation(.easeOut(duration: 0.2), value: controller.showHelp)
    }

    private var hintText: String {
        controller.xrayOpen
            ? "Pinch inside the X-ray to move it, or pinch a corner to resize it"
            : "Pinch, stretch and let go to make a string, then strum with open fingers"
    }

    private var connectionNote: String? {
        let husky = controller.inputMode == .huskyLens || controller.inputMode == .huskyLensVision || controller.inputMode == .devFile
        let s = controller.connectionStatus
        guard husky, !s.isEmpty, s != "connack", s != "connected", s != "idle" else { return nil }
        return s
    }

    private func modeBadge(wide: Bool) -> some View {
        HStack(spacing: 7) {
            Circle().fill(Theme.studio).frame(width: 7, height: 7)
                .shadow(color: Theme.studio, radius: 4)
            Text("Studio").font(.system(size: 12.5, weight: .semibold))
            if wide {
                Text("✌︎ hold for Control").font(.system(size: 11.5)).opacity(0.6)
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 11)
        .padding(.vertical, 6)
        .background(Theme.studio.opacity(0.14), in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.studio.opacity(0.45), lineWidth: 1))
        .help("Studio mode: your hand plays inside this window. Hold a peace sign still, or press ⌃⌥M, for Control mode.")
    }

    private func iconButton(_ symbol: String, rect: CGRectLike, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white.opacity(on ? 1 : 0.8))
                .frame(width: rect.w, height: rect.h)
                .background(on ? Color.white.opacity(0.18) : Theme.fill, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line, lineWidth: 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .position(x: rect.center.x, y: rect.center.y)
    }

    private func pill(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.white.opacity(0.95))
            .multilineTextAlignment(.center)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(tint, in: Capsule())
            .padding(.horizontal, 24)
    }

    private var bottomRow: some View {
        HStack(alignment: .bottom) {
            if !controller.trackingSource.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text(controller.trackingSource).font(.system(size: 11, weight: .medium))
                    if controller.showDebugJoints, !controller.huskyHandStatus.isEmpty {
                        Text(controller.huskyHandStatus).font(.system(size: 10, design: .monospaced)).opacity(0.75)
                    }
                }
                .foregroundStyle(.white.opacity(0.85))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 7))
            }
            Spacer()
            if controller.showPerf {
                Text(controller.perfText)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 7))
            }
        }
        .padding(14)
    }
}

/// Camera and other settings, behind the gear.
struct SettingsPanel: View {
    @EnvironmentObject private var controller: StudioController

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Camera").font(.headline)
            Picker("Source", selection: Binding(get: { controller.inputMode }, set: { controller.setInputMode($0) })) {
                ForEach(InputSourceMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            if controller.inputMode == .faceTimeVision, !controller.devices.isEmpty {
                Picker("Camera", selection: Binding(get: { controller.selectedDeviceID }, set: { controller.selectDevice(id: $0) })) {
                    ForEach(controller.devices, id: \.uniqueID) { device in
                        Text(device.localizedName).tag(device.uniqueID)
                    }
                }
            }
            HStack {
                Toggle("Mirror picture", isOn: Binding(get: { controller.mirrored }, set: { _ in controller.toggleMirror() }))
                Spacer()
                if controller.showsPixelPreview {
                    Button("Rotate \(controller.rotation.degrees)°") { controller.rotateVideo() }
                }
            }

            Divider()
            Text("Strings").font(.headline)
            Picker("Notes", selection: Binding(get: { controller.scaleName }, set: { target in
                for _ in 0..<ScaleName.allCases.count where controller.scaleName != target { controller.cycleScale() }
            })) {
                ForEach(ScaleName.allCases, id: \.self) { s in
                    Text(s.rawValue.capitalized).tag(s)
                }
            }
            .pickerStyle(.segmented)

            Divider()
            Text("Control mode").font(.headline)
            HStack {
                Button("Calibrate to my reach…") { controller.startCalibration() }
                if controller.hasCalibration {
                    Button("Reset") { controller.resetCalibration() }
                }
                Spacer()
                Text(controller.hasCalibration ? "Calibrated" : "Standard reach")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Divider()
            Text("Voice").font(.headline)
            Toggle("Hold Right Option to dictate or give a command", isOn: Binding(get: { controller.dictation.enabled }, set: { controller.dictation.enabled = $0 }))
            Toggle("Open at login", isOn: Binding(get: { LoginItem.isOn }, set: { LoginItem.set($0) }))

            Divider()
            Toggle("Show hand points", isOn: $controller.showDebugJoints)
            Toggle("Show performance", isOn: $controller.showPerf)

            Divider()
            HStack {
                Text("Version \(controller.appVersion)").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Check for Updates…") { controller.onCheckForUpdates?() }
                    .disabled(controller.onCheckForUpdates == nil)
            }
        }
        .padding(16)
        .frame(width: 340)
    }
}

/// Gestures and keys, behind the ? button.
struct HelpOverlay: View {
    @EnvironmentObject private var controller: StudioController

    private let studio = [
        ("hand.pinch", "Pinch, stretch, let go", "make a string"),
        ("hand.raised", "Sweep open fingers", "strum"),
        ("xmark.circle", "Hold a fingertip on ✕", "delete a string"),
        ("figure.stand", "X-ray button", "see your skeleton"),
    ]
    private let control = [
        ("cursorarrow.rays", "Point", "move the Mac's cursor"),
        ("hand.pinch", "Quick pinch / hold pinch", "click / drag"),
        ("hand.raised.fingers.spread", "Fist on a window, flick", "throw it to the wall"),
        ("hand.raised", "Push an open palm", "bring it back"),
    ]
    private let keys = [
        ("C", "clear"), ("X", "X-ray"), ("K", "Control mode"), ("W", "window to wall"),
        ("B", "bring back"), ("M", "mirror"), ("S", "notes"), ("R", "rotate"),
        ("D", "hand points"), ("P", "performance"), ("?", "this help"), ("⌃⌥M", "switch mode anywhere"),
    ]

    var body: some View {
        ZStack {
            Color.black.opacity(0.55)
                .onTapGesture { controller.showHelp = false }
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("How to play").font(.system(size: 18, weight: .bold))
                    Spacer()
                    Button { controller.showHelp = false } label: {
                        Image(systemName: "xmark").font(.system(size: 12, weight: .bold))
                            .frame(width: 26, height: 26)
                            .background(Theme.fill, in: Circle())
                    }
                    .buttonStyle(.plain)
                }
                HStack(alignment: .top, spacing: 24) {
                    section("Studio", color: Theme.studio, rows: studio)
                    section("Control", color: Theme.control, rows: control)
                }
                HStack(spacing: 8) {
                    Image(systemName: "mic.fill").font(.system(size: 13)).foregroundStyle(.red)
                    Text("Hold Right Option anywhere and speak; let go to type it. Say \"new line\", \"delete that\", or a command like \"control mode\" or \"switch to electric\".")
                        .font(.system(size: 12.5))
                        .opacity(0.85)
                }
                HStack(spacing: 8) {
                    Text("✌︎").font(.system(size: 16))
                    Text("Hold a peace sign still for a second to switch modes, or press ⌃⌥M, or use the menu bar icon.")
                        .font(.system(size: 12.5))
                        .opacity(0.85)
                }
                Divider().overlay(Theme.line)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: 3), alignment: .leading, spacing: 8) {
                    ForEach(keys, id: \.0) { item in
                        HStack(spacing: 8) {
                            Text(item.0)
                                .font(.system(size: 11, weight: .semibold, design: .rounded))
                                .padding(.horizontal, 6)
                                .frame(minWidth: 24, minHeight: 20)
                                .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 5))
                            Text(item.1).font(.system(size: 12)).opacity(0.85)
                        }
                    }
                }
            }
            .foregroundStyle(.white)
            .padding(22)
            .frame(width: 600)
            .background(Theme.panel.opacity(0.96), in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.line, lineWidth: 1))
        }
    }

    private func section(_ title: String, color: Color, rows: [(String, String, String)]) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 7, height: 7)
                Text(title.uppercased()).font(.system(size: 11, weight: .heavy)).tracking(1).foregroundStyle(color)
            }
            ForEach(rows, id: \.1) { row in
                HStack(spacing: 9) {
                    Image(systemName: row.0).font(.system(size: 13)).frame(width: 20).foregroundStyle(color)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(row.1).font(.system(size: 12.5, weight: .semibold))
                        Text(row.2).font(.system(size: 11.5)).opacity(0.7)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The small always-on-top window in Control mode.
struct ControlMiniView: View {
    @EnvironmentObject private var controller: StudioController

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Circle().fill(Theme.control).frame(width: 7, height: 7).shadow(color: Theme.control, radius: 4)
                    Text("Control").font(.system(size: 12.5, weight: .semibold))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Theme.control.opacity(0.22), in: Capsule())
                .overlay(Capsule().strokeBorder(Theme.control.opacity(0.6), lineWidth: 1))
                Spacer()
                Button { controller.calibrating ? controller.cancelCalibration() : controller.startCalibration() } label: {
                    Image(systemName: controller.calibrating ? "xmark" : "scope")
                        .font(.system(size: 11, weight: .bold))
                        .frame(width: 26, height: 24)
                        .background(Color.white.opacity(0.16), in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help(controller.calibrating ? "Stop calibrating" : "Calibrate: point at four targets so the cursor matches your reach")
                Button { controller.setMode(.studio) } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.uturn.backward").font(.system(size: 10, weight: .bold))
                        Text("Studio").font(.system(size: 12, weight: .semibold))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.white.opacity(0.16), in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("Back to Studio mode (⌃⌥M)")
            }
            .padding(8)
            .background(LinearGradient(colors: [.black.opacity(0.6), .clear], startPoint: .top, endPoint: .bottom))

            if controller.modeSwitchProgress > 0 {
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.2))
                        Capsule().fill(Theme.control).frame(width: g.size.width * controller.modeSwitchProgress)
                    }
                }
                .frame(height: 3)
                .padding(.horizontal, 10)
            }

            Spacer(minLength: 0)

            Text(miniLine)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.9))
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 8)
                .padding(.vertical, 7)
                .background(LinearGradient(colors: [.clear, .black.opacity(0.65)], startPoint: .top, endPoint: .bottom))
        }
        .foregroundStyle(.white)
        .overlay(Rectangle().strokeBorder(Theme.control, lineWidth: 2))
    }

    private var miniLine: String {
        if controller.calibrating {
            return "Point at target \(min(controller.calibrationStep + 1, 4)) of 4 and hold still"
        }
        return controller.wallNote.isEmpty ? "Pinch to click · fist on a window to grab it" : controller.wallNote
    }
}
