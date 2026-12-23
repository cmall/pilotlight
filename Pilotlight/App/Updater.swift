import Foundation
import Observation
#if !APPSTORE
import Sparkle
#endif

/// Self-updating for the direct-download edition (Sparkle). The App Store
/// edition is updated by the App Store, so this is inert there.
///
/// Servers usually run unattended, so by default an update is downloaded in the
/// background and installed straight away: Pilotlight quits, updates and
/// relaunches in a few seconds, well inside the alert delay of other monitors.
@Observable
final class Updater: NSObject {
    nonisolated deinit {} // An isolated deinit crashes on systems before iOS/macOS 26.1.

    /// Install without asking. Stored by Sparkle as SUAutomaticallyUpdate.
    var installAutomatically: Bool {
        get {
            access(keyPath: \.installAutomatically)
            #if !APPSTORE
            return controller?.updater.automaticallyDownloadsUpdates ?? false
            #else
            return false
            #endif
        }
        set {
            withMutation(keyPath: \.installAutomatically) {
                #if !APPSTORE
                controller?.updater.automaticallyDownloadsUpdates = newValue
                #endif
            }
        }
    }

    var isAvailable: Bool { isConfigured }

    @ObservationIgnored private let isConfigured: Bool
    #if !APPSTORE
    @ObservationIgnored private var controller: SPUStandardUpdaterController?
    #endif

    override init() {
        let feed = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String ?? ""
        let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String ?? ""
        #if APPSTORE
        isConfigured = false
        super.init()
        #else
        isConfigured = URL(string: feed)?.scheme == "https" && !key.isEmpty
        super.init()
        guard isConfigured else { return }
        if UserDefaults.standard.object(forKey: "SUAutomaticallyUpdate") == nil {
            UserDefaults.standard.set(true, forKey: "SUAutomaticallyUpdate")
        }
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: nil)
        #endif
    }

    func checkForUpdates() {
        #if !APPSTORE
        controller?.checkForUpdates(nil)
        #endif
    }
}

#if !APPSTORE
extension Updater: SPUUpdaterDelegate {
    /// Sparkle normally waits for the app to quit before installing a
    /// downloaded update; Pilotlight never quits on a server, so install now.
    nonisolated func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                             immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool {
        let automatic = MainActor.assumeIsolated { installAutomatically }
        guard automatic else { return false }
        immediateInstallHandler()
        return true
    }
}
#endif
