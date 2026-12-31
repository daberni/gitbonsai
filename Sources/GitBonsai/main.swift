import GitBonsaiCore
import AppKit
import Avatars
import Hosting

// The composition root of the release app: its context is built here once and passed down by initializer.
let app = NSApplication.shared
app.setActivationPolicy(.regular)
// An isolated launch (`scripts/launch-dev.sh`) names a defaults domain of its own, so several launches with one bundle identifier keep their preferences apart.
let isolatedDefaults = ProcessInfo.processInfo.environment["GITBONSAI_DEFAULTS_DOMAIN"].flatMap { UserDefaults(suiteName: $0) }
let persistence = Persistence(defaults: isolatedDefaults ?? .standard)
let settings = AppSettings(persistence: persistence)
let supportDirectory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
let avatarCacheDirectory = supportDirectory.appendingPathComponent("GitBonsai/Avatars", isDirectory: true)
let context = AppContext(persistence: persistence, settings: settings, pasteboard: Pasteboard(pasteboard: .general), trash: .user, avatarCacheDirectory: avatarCacheDirectory, avatarTransport: URLSessionAvatarFetcher(), accounts: HostingAccounts(tokens: KeychainTokenStore(), providers: [GitHubProvider(transport: URLSessionTransport())]), trace: TraceSink(subsystem: "app.gitbonsai"), updater: Updater())
let delegate = AppDelegate(context: context)
app.delegate = delegate
app.run()
