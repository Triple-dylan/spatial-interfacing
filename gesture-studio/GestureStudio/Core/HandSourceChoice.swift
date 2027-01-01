import Foundation

/// Picks which tracker drives gestures when both Mac tracking and the
/// HuskyLens's own hand results are available.
public enum HandSourceChoice {
    /// Mac tracking on the camera video is preferred (less lag). The HuskyLens
    /// takes over when Mac tracking has lost the hand but the camera still sees it,
    /// and hands back as soon as Mac tracking sees the hand again.
    public static func useHusky(
        now: TimeInterval,
        visionHandsAt: TimeInterval,
        huskyHandsAt: TimeInterval,
        currentlyHusky: Bool,
        lostAfter: TimeInterval = 0.3
    ) -> Bool {
        let visionFresh = now - visionHandsAt < lostAfter
        let huskyFresh = now - huskyHandsAt < lostAfter
        if currentlyHusky {
            return !(visionFresh && now - visionHandsAt < lostAfter / 3) && huskyFresh
        }
        return !visionFresh && huskyFresh
    }
}
