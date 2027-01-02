import Combine
import Foundation
import Sparkle

/// Looks for a newer Spatial Interface on GitHub at every launch (and hourly while
/// it runs) and installs it in place with one click, so the app never has to be
/// downloaded by hand again.
@MainActor
final class AppUpdater: ObservableObject {
    @Published private(set) var canCheck = false
    private let controller: SPUStandardUpdaterController?
    private var watch: AnyCancellable?

    init() {
        guard !RuntimeContext.isRunningTests,
              Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") != nil else {
            controller = nil
            return
        }
        let c = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
        controller = c
        watch = c.updater.publisher(for: \.canCheckForUpdates)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] v in self?.canCheck = v }
        c.updater.checkForUpdatesInBackground()
    }

    func checkNow() {
        controller?.checkForUpdates(nil)
    }
}
