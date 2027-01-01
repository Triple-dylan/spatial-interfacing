import Foundation

enum RuntimeContext {
    /// True when hosted by XCTest (avoids camera/audio/display-link during unit tests).
    static var isRunningTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }
}
