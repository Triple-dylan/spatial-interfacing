import SwiftUI

struct CameraDeniedView: View {
    let access: CameraAccess
    let onOpenSettings: () -> Void
    let onRetry: () -> Void

    var body: some View {
        VStack(spacing: 18) {
            Text(title)
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(.white)
            Text(message)
                .font(.system(size: 15))
                .foregroundStyle(.white.opacity(0.85))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            HStack(spacing: 12) {
                Button("Open System Settings") { onOpenSettings() }
                    .keyboardShortcut(.defaultAction)
                Button("Try Again") { onRetry() }
            }
            .padding(.top, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            LinearGradient(
                colors: [Color(red: 0.08, green: 0.10, blue: 0.14), Color(red: 0.04, green: 0.05, blue: 0.07)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
    }

    private var title: String {
        switch access {
        case .unavailable: return "No Camera Available"
        case .restricted: return "Camera Restricted"
        default: return "Camera Access Needed"
        }
    }

    private var message: String {
        switch access {
        case .unavailable:
            return "Spatial Interface couldn’t find a camera. Connect Continuity Camera or enable the FaceTime HD Camera, then try again."
        case .restricted:
            return "Camera use is restricted on this Mac. Check Screen Time / Parental Controls, or open System Settings → Privacy & Security → Camera."
        default:
            return "Allow camera access so hand tracking can run. Open System Settings → Privacy & Security → Camera, enable Spatial Interface, then click Try Again."
        }
    }
}
