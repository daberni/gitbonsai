import AppKit
import Sparkle

/// Sparkle's updater for the release bundle. Only a bundle that carries a feed and a public EdDSA key checks for updates, which `scripts/make-app-bundle.sh --release` writes; the dev bundle and `swift run` get no updater.
@MainActor
final class Updater {
    private let controller: SPUStandardUpdaterController

    /// Nil unless the main bundle is an app with `SUFeedURL` and `SUPublicEDKey` in its Info.plist.
    init?(bundle: Bundle = .main) {
        let info = bundle.infoDictionary ?? [:]
        let feed = info["SUFeedURL"] as? String ?? ""
        let key = info["SUPublicEDKey"] as? String ?? ""
        guard bundle.bundleURL.pathExtension == "app", !feed.isEmpty, !key.isEmpty else { return nil }
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
    }

    var canCheckForUpdates: Bool {
        controller.updater.canCheckForUpdates
    }

    /// Sparkle keeps this in the app's defaults (`SUEnableAutomaticChecks`) and asks once, on the second launch, until it is set.
    var automaticallyChecksForUpdates: Bool {
        get { controller.updater.automaticallyChecksForUpdates }
        set { controller.updater.automaticallyChecksForUpdates = newValue }
    }

    func checkForUpdates() {
        controller.checkForUpdates(nil)
    }
}
