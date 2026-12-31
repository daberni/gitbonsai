import GitBonsaiCore
import AppKit
import Avatars
import Hosting
import os

/// What exists once per launch: the app-wide services, built by the composition root in `main.swift` and handed down by initializer. Nothing looks them up globally.
@MainActor
final class AppContext {
    let persistence: Persistence
    let settings: AppSettings
    let pasteboard: Pasteboard
    let trash: Trash
    let avatars: AvatarStore
    let trace: TraceSink
    let sessions: SessionStore
    let discovery: RepositoryDiscoveryStore
    /// Nil in the dev bundle and under `swift run`, which never check for updates.
    let updater: Updater?
    /// The signed-in hosting accounts; tabs ask them for pull requests.
    let accounts: AccountsModel
    private let observers = NotificationObservers()

    init(persistence: Persistence, settings: AppSettings, pasteboard: Pasteboard, trash: Trash, avatarCacheDirectory: URL, avatarTransport: AvatarFetching, accounts: HostingAccounts, trace: TraceSink, updater: Updater?) {
        self.persistence = persistence
        self.settings = settings
        self.pasteboard = pasteboard
        self.trash = trash
        self.trace = trace
        self.updater = updater
        avatars = AvatarStore(cacheDirectory: avatarCacheDirectory, fetcher: avatarTransport, authorization: accounts) { settings.avatarMode }
        sessions = SessionStore(defaults: persistence.defaults)
        discovery = RepositoryDiscoveryStore(settings: settings, trace: trace)
        self.accounts = AccountsModel(source: accounts, pasteboard: pasteboard, avatars: avatars)
        observers.observe(AppSettings.didChange, object: settings) { [weak avatars] in avatars?.settingsChanged() }
        observers.observe(AccountsModel.didChange, object: self.accounts) { [weak avatars] in avatars?.accountsChanged() }
    }
}

/// Copy and paste of plain text.
@MainActor
struct Pasteboard {
    let pasteboard: NSPasteboard

    init(pasteboard: NSPasteboard) {
        self.pasteboard = pasteboard
    }

    func string() -> String? {
        pasteboard.string(forType: .string)
    }

    func copy(_ text: String) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }
}
