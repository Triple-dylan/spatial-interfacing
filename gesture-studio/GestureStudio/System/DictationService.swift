import AppKit
import AVFoundation
import Speech
import SwiftUI

/// Your own dictation: hold Right Option anywhere, speak, let go, and clean text
/// is typed into whatever app you're in. Speech is turned into text on the Mac
/// itself. Saying a command ("control mode", "clear the board") runs it instead.
@MainActor
public final class DictationService: ObservableObject {
    public enum State: Equatable { case idle, listening, finishing }

    @Published public private(set) var state: State = .idle
    @Published public private(set) var partial = ""
    @Published public var enabled: Bool = UserDefaults.standard.object(forKey: "dictationEnabled") as? Bool ?? true {
        didSet { UserDefaults.standard.set(enabled, forKey: "dictationEnabled") }
    }
    /// Short note for the window, like a missing permission.
    @Published public private(set) var note = ""

    public var onCommand: ((VoiceCommand) -> Void)?

    private var monitors: [Any] = []
    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var recognizer: SFSpeechRecognizer?
    private var keyDownAt: CFTimeInterval = 0
    private var cancelled = false
    private var finishTimer: Timer?
    private var lastTyped: (length: Int, at: CFTimeInterval, endedLine: Bool)?
    private lazy var hud = ListeningHUD()

    /// Right Option's key code.
    private static let triggerKey: UInt16 = 61

    public init() {}

    public func install() {
        guard monitors.isEmpty, !RuntimeContext.isRunningTests else { return }
        let flags: (NSEvent) -> Void = { [weak self] e in
            MainActor.assumeIsolated { self?.flagsChanged(e) }
        }
        let keys: (NSEvent) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.otherKeyPressed() }
        }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged, handler: flags) { monitors.append(m) }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: keys) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged, handler: { e in flags(e); return e }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { e in keys(e); return e }) { monitors.append(m) }
    }

    private func flagsChanged(_ e: NSEvent) {
        guard enabled, e.keyCode == Self.triggerKey else { return }
        if e.modifierFlags.contains(.option) {
            begin()
        } else {
            end()
        }
    }

    /// Typing with Right Option held (for special characters) isn't dictation.
    private func otherKeyPressed() {
        guard state == .listening else { return }
        cancelled = true
        stopAudio()
        finish(with: "")
    }

    // MARK: listening

    private func begin() {
        guard state == .idle else { return }
        guard WindowMover.hasPermission(prompt: true) else {
            show("Allow Spatial Interface under Privacy & Security › Accessibility so dictation can type for you")
            return
        }
        switch SFSpeechRecognizer.authorizationStatus() {
        case .notDetermined:
            SFSpeechRecognizer.requestAuthorization { _ in }
            show("Allow speech recognition, then hold Right Option again")
            return
        case .denied, .restricted:
            show("Turn on Speech Recognition for Spatial Interface in System Settings › Privacy & Security")
            return
        default: break
        }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { _ in }
            show("Allow the microphone, then hold Right Option again")
            return
        case .denied, .restricted:
            show("Turn on the Microphone for Spatial Interface in System Settings › Privacy & Security")
            return
        default: break
        }
        let rec = recognizer ?? SFSpeechRecognizer(locale: Locale.current) ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
        recognizer = rec
        guard let rec, rec.isAvailable else {
            show("Speech recognition isn't available right now")
            return
        }
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.addsPunctuation = true
        if rec.supportsOnDeviceRecognition { req.requiresOnDeviceRecognition = true }
        request = req
        cancelled = false
        partial = ""

        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format, block: Self.tap(feeding: req))
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            show("The microphone couldn't start")
            return
        }
        keyDownAt = CACurrentMediaTime()
        state = .listening
        hud.show(text: "Listening…")

        task = rec.recognitionTask(with: req, resultHandler: Self.handler { [weak self] text, isFinal, failed in
            Task { @MainActor in
                self?.heard(text, isFinal: isFinal, failed: failed)
            }
        })
    }

    private func heard(_ text: String?, isFinal: Bool, failed: Bool) {
        if let text, !text.isEmpty {
            partial = text
            if state == .listening { hud.show(text: text) }
        }
        if state == .finishing, isFinal || failed {
            finish(with: partial)
        }
    }

    // These run on the audio and speech threads, so they're built outside the
    // main actor (a main-actor closure called from another thread stops the app).
    private nonisolated static func tap(feeding req: SFSpeechAudioBufferRecognitionRequest) -> AVAudioNodeTapBlock {
        nonisolated(unsafe) let r = req
        return { buffer, _ in r.append(buffer) }
    }

    private nonisolated static func handler(
        _ deliver: @escaping @Sendable (String?, Bool, Bool) -> Void
    ) -> (SFSpeechRecognitionResult?, Error?) -> Void {
        { result, error in
            deliver(result?.bestTranscription.formattedString, result?.isFinal ?? false, error != nil)
        }
    }

    private func end() {
        guard state == .listening else { return }
        let held = CACurrentMediaTime() - keyDownAt
        stopAudio()
        if held < 0.3 {
            // A tap, not a hold.
            cancelled = true
            finish(with: "")
            return
        }
        state = .finishing
        hud.show(text: partial.isEmpty ? "…" : partial)
        request?.endAudio()
        // Don't wait forever for the final words.
        finishTimer?.invalidate()
        finishTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.state == .finishing else { return }
                self.finish(with: self.partial)
            }
        }
    }

    private func stopAudio() {
        if engine.isRunning { engine.stop() }
        engine.inputNode.removeTap(onBus: 0)
    }

    private func finish(with text: String) {
        guard state != .idle else { return }
        finishTimer?.invalidate()
        finishTimer = nil
        task?.cancel()
        task = nil
        request = nil
        state = .idle
        hud.hide()
        guard !cancelled else { return }
        deliver(text)
    }

    // MARK: output

    private func deliver(_ text: String) {
        if let cmd = VoiceCommand.parse(text) {
            onCommand?(cmd)
            hud.flash("✓ " + cmd.title)
            return
        }
        let now = CACurrentMediaTime()
        let continuing = lastTyped.map { now - $0.at < 60 && !$0.endedLine } ?? false
        let pieces = TranscriptCleaner.clean(text, continuing: continuing)
        guard !pieces.isEmpty else { return }
        if pieces == [.deleteLast] {
            if let last = lastTyped { TextTyper.backspace(last.length) }
            lastTyped = nil
            return
        }
        for p in pieces {
            switch p {
            case let .text(t): TextTyper.type(t)
            case .newLine: TextTyper.newLine()
            case .newParagraph: TextTyper.newLine(); TextTyper.newLine()
            case .deleteLast: break
            }
        }
        let endedLine: Bool
        switch pieces.last {
        case .newLine?, .newParagraph?: endedLine = true
        default: endedLine = false
        }
        lastTyped = (TranscriptCleaner.typedLength(pieces), now, endedLine)
    }

    private func show(_ message: String) {
        note = message
        hud.flash(message)
    }
}

/// Types into whatever app has focus, as if from the keyboard.
enum TextTyper {
    static func type(_ text: String) {
        let src = CGEventSource(stateID: .combinedSessionState)
        var units = Array(text.utf16)
        while !units.isEmpty {
            let n = min(16, units.count)
            var chunk = Array(units.prefix(n))
            units.removeFirst(n)
            for down in [true, false] {
                guard let e = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: down) else { continue }
                e.flags = []
                e.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: &chunk)
                e.post(tap: .cghidEventTap)
            }
        }
    }

    /// Shift-Return: a new line that doesn't send the message in chat apps.
    static func newLine() {
        key(36, flags: .maskShift)
    }

    static func backspace(_ count: Int) {
        for _ in 0..<max(0, count) { key(51, flags: []) }
    }

    private static func key(_ code: CGKeyCode, flags: CGEventFlags) {
        let src = CGEventSource(stateID: .combinedSessionState)
        for down in [true, false] {
            guard let e = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: down) else { continue }
            e.flags = flags
            e.post(tap: .cghidEventTap)
        }
    }
}

/// A small bubble at the bottom of the screen while you talk.
@MainActor
final class ListeningHUD {
    private var panel: NSPanel?
    private let model = Model()
    private var hideWork: DispatchWorkItem?

    final class Model: ObservableObject {
        @Published var text = ""
        @Published var listening = true
    }

    struct Bubble: View {
        @ObservedObject var model: Model
        @State private var pulse = false

        var body: some View {
            HStack(spacing: 10) {
                Circle()
                    .fill(model.listening ? Color.red : Color.orange)
                    .frame(width: 10, height: 10)
                    .scaleEffect(pulse ? 1.25 : 0.85)
                    .animation(.easeInOut(duration: 0.6).repeatForever(autoreverses: true), value: pulse)
                    .onAppear { pulse = true }
                Text(model.text)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Color(red: 0.08, green: 0.09, blue: 0.12).opacity(0.92), in: Capsule())
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
            .frame(maxWidth: 560)
        }
    }

    func show(text: String) {
        hideWork?.cancel()
        model.listening = true
        model.text = text
        present()
    }

    func flash(_ message: String) {
        model.listening = false
        model.text = message
        present()
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.hide() }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5, execute: work)
    }

    func hide() {
        panel?.orderOut(nil)
    }

    private func present() {
        let p = panel ?? makePanel()
        panel = p
        if let screen = NSScreen.main {
            let size = NSSize(width: 600, height: 60)
            let f = screen.visibleFrame
            p.setFrame(NSRect(x: f.midX - size.width / 2, y: f.minY + 40, width: size.width, height: size.height), display: true)
        }
        p.orderFrontRegardless()
    }

    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 600, height: 60),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = .statusBar
        p.ignoresMouseEvents = true
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        p.contentView = NSHostingView(rootView: Bubble(model: model))
        return p
    }
}
