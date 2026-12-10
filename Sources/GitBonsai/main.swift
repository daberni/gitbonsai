import GitBonsaiCore
import AppKit
import Avatars
import Hosting

// The composition root of the release app: its context is built here once and passed down by initializer.
let app = NSApplication.shared
app.setActivationPolicy(.regular)
let persistence = Persistence(defaults: .standard)
let settings = AppSettings(persistence: persistence)
let supportDirectory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
let avatarCacheDirectory = supportDirectory.appendingPathComponent("GitBonsai/Avatars", isDirectory: true)
let context = AppContext(persistence: persistence, settings: settings, pasteboard: Pasteboard(pasteboard: .general), avatarCacheDirectory: avatarCacheDirectory, avatarTransport: URLSessionAvatarFetcher(), accounts: HostingAccounts(tokens: KeychainTokenStore(), providers: [GitHubProvider(transport: URLSessionTransport())]), trace: TraceSink(subsystem: "app.gitbonsai"), updater: Updater())
let delegate = AppDelegate(context: context)
app.delegate = delegate
app.run()
