import AVFoundation
import AppKit
import Foundation

public enum CameraAccess: Equatable, Sendable {
    case authorized
    case denied
    case restricted
    case notDetermined
    case unavailable
}

public enum CameraPermission {
    public static func currentAccess() -> CameraAccess {
        let devices = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera],
            mediaType: .video,
            position: .unspecified
        ).devices
        if devices.isEmpty { return .unavailable }

        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return .authorized
        case .denied: return .denied
        case .restricted: return .restricted
        case .notDetermined: return .notDetermined
        @unknown default: return .denied
        }
    }

    public static func requestAccess() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .video)
    }

    /// Opens System Settings → Privacy & Security → Camera.
    @MainActor
    public static func openSystemSettingsCamera() {
        let urls = [
            URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera"),
            URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Camera"),
            URL(string: "x-apple.systempreferences:com.apple.preference.security"),
        ]
        for url in urls {
            if let url, NSWorkspace.shared.open(url) { return }
        }
    }
}
