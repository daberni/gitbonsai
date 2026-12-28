import System
import AppKit
import Avatars
import GitBonsaiCore
import GitEngine

/// User preferences shared across the app. The settings window edits them; features read them where they need them.
/// They live in the domain of the `Persistence` the composition root passes in.
@MainActor
final class AppSettings {
    /// Posted after any preference changed, so open windows and timers can follow at once.
    static let didChange = Notification.Name("AppSettings.didChange")

    enum Appearance: String, CaseIterable {
        case system, light, dark

        var nsAppearance: NSAppearance? {
            switch self {
            case .system: nil
            case .light: NSAppearance(named: .aqua)
            case .dark: NSAppearance(named: .darkAqua)
            }
        }
    }

    /// What "Resolve…" of a conflicted file opens.
    enum ConflictResolver: String, CaseIterable {
        /// GitBonsai's own merge window.
        case gitBonsai
        /// The tool `git mergetool --gui` opens; the merge window where none is set.
        case mergeTool
    }

    /// How the file lists show their files: one path per row, or grouped in collapsible folders.
    enum FileListLayout: String, CaseIterable {
        case flat, tree
    }

    private let persistence: Persistence
    private var defaults: UserDefaults { persistence.defaults }

    init(persistence: Persistence) {
        self.persistence = persistence
    }

    /// Bundle id of the editor or terminal "Open in editor" and "Open in terminal" use; nil takes the first shown one. `ExternalApps.preferred(_:)` resolves it.
    func defaultApp(_ kind: ExternalApps.Kind) -> String? {
        defaults.string(forKey: "default\(kind.settingsKey)")
    }

    func setDefaultApp(_ id: String?, _ kind: ExternalApps.Kind) {
        store(id, forKey: "default\(kind.settingsKey)")
    }

    /// Bundle ids the command bar leaves out of "Open in editor with…" and "Open in terminal with…".
    func hiddenApps(_ kind: ExternalApps.Kind) -> [String] {
        defaults.stringArray(forKey: "hidden\(kind.settingsKey)s") ?? []
    }

    func setHiddenApps(_ ids: [String], _ kind: ExternalApps.Kind) {
        store(ids, forKey: "hidden\(kind.settingsKey)s")
    }

    /// Apps added in the settings that the app does not find on its own.
    func addedApps(_ kind: ExternalApps.Kind) -> [URL] {
        (defaults.stringArray(forKey: "added\(kind.settingsKey)s") ?? []).map { URL(fileURLWithPath: $0) }
    }

    func setAddedApps(_ urls: [URL], _ kind: ExternalApps.Kind) {
        store(urls.map(\.path), forKey: "added\(kind.settingsKey)s")
    }

    /// A git binary chosen by the user; nil finds one on its own. Repositories opened afterwards use it through `gitExecutable`.
    var gitPath: FilePath? {
        get { defaults.string(forKey: "gitPath").flatMap { $0.isEmpty ? nil : FilePath($0) } }
        set { store(newValue?.isEmpty == true ? nil : newValue?.string, forKey: "gitPath") }
    }

    /// The git binary that repositories, clones and settings checks run now: `GIT_BONSAI_GIT`, the user's choice or one found automatically.
    var gitExecutable: FilePath {
        GitRunner.defaultGitPath(preferring: gitPath)
    }

    /// Minutes between automatic fetches of the visible repository; 0 turns them off. Until the user chooses, it is `AutoFetchPolicy.defaultIntervalMinutes`.
    var autoFetchMinutes: Int {
        get { AutoFetchPolicy.intervalMinutes(stored: defaults.object(forKey: "autoFetchMinutes") as? Int) }
        set { store(newValue, forKey: "autoFetchMinutes") }
    }

    /// Whether a repository fetches when the app becomes active or its tab becomes visible, debounced by `AutoFetchPolicy.activationDebounce`; independent of `autoFetchMinutes`.
    var fetchOnActivation: Bool {
        get { defaults.object(forKey: "fetchOnActivation") as? Bool ?? true }
        set { store(newValue, forKey: "fetchOnActivation") }
    }

    /// Folders searched for repositories to suggest on the empty tab. Until the user edits the list it holds `~/Developer` when that folder exists.
    var repositoryFolders: [FilePath] {
        get {
            if let stored = defaults.stringArray(forKey: "repositoryFolders") { return stored.map { FilePath($0) } }
            let developer = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Developer").path
            return FileManager.default.fileExists(atPath: developer) ? [FilePath(developer)] : []
        }
        set { store(newValue.map(\.string), forKey: "repositoryFolders") }
    }

    /// Repositories pinned at the top of the empty tab, in the order they were pinned.
    var favoriteRepositories: [FilePath] {
        get { (defaults.stringArray(forKey: "favoriteRepositories") ?? []).map { FilePath($0) } }
        set { store(newValue.isEmpty ? nil : newValue.map(\.string), forKey: "favoriteRepositories") }
    }

    /// Whether a repository picked in the clone sheet is cloned over SSH instead of HTTPS.
    var clonesOverSSH: Bool {
        get { defaults.bool(forKey: "clonesOverSSH") }
        set { store(newValue ? true : nil, forKey: "clonesOverSSH") }
    }

    /// Pins a repository at the end of the favourites, or unpins it.
    func toggleFavorite(_ path: FilePath) {
        var favorites = favoriteRepositories
        if let index = favorites.firstIndex(of: path) { favorites.remove(at: index) } else { favorites.append(path) }
        favoriteRepositories = favorites
    }

    /// Puts a favourite at `index` of the list as it reads without it, as dragging it there in the new tab does.
    func moveFavorite(_ path: FilePath, to index: Int) {
        var favorites = favoriteRepositories
        guard let current = favorites.firstIndex(of: path) else { return }
        favorites.remove(at: current)
        favorites.insert(path, at: min(max(index, 0), favorites.count))
        favoriteRepositories = favorites
    }

    /// GitBonsai's merge window until the user chooses a merge tool in the settings, whatever git's config names.
    var conflictResolver: ConflictResolver {
        get { defaults.string(forKey: "conflictResolver").flatMap(ConflictResolver.init) ?? .gitBonsai }
        set { store(newValue == .gitBonsai ? nil : newValue.rawValue, forKey: "conflictResolver") }
    }

    /// Light or dark for every window, or whatever the system uses.
    var appearance: Appearance {
        get { defaults.string(forKey: "appearance").flatMap(Appearance.init) ?? .system }
        set {
            store(newValue.rawValue, forKey: "appearance")
            NSApp.appearance = newValue.nsAppearance
        }
    }

    /// The interface language from the next launch on. A choice other than the system's is stored as the app's own `AppleLanguages`, the way the system settings store a language per app;
    /// it goes into the same domain as every preference, so a domain other than the app's own never changes its language.
    enum Language: String, CaseIterable {
        case system, de, en
    }

    var language: Language {
        get { defaults.string(forKey: "language").flatMap(Language.init) ?? .system }
        set {
            store(newValue == .system ? nil : newValue.rawValue, forKey: "language")
            if newValue == .system { defaults.removeObject(forKey: "AppleLanguages") } else { defaults.set([newValue.rawValue], forKey: "AppleLanguages") }
        }
    }

    /// How the history sorts commits across branches; open tabs read the history again when it changes.
    var historyOrder: HistoryOrder {
        get { defaults.string(forKey: "historyOrder").flatMap(HistoryOrder.init) ?? .date }
        set { store(newValue == .date ? nil : newValue.rawValue, forKey: "historyOrder") }
    }

    /// Every file list of every window follows it at once; the list header's switch and the settings change it.
    var fileListLayout: FileListLayout {
        get { defaults.string(forKey: "fileListLayout").flatMap(FileListLayout.init) ?? .flat }
        set { store(newValue == .flat ? nil : newValue.rawValue, forKey: "fileListLayout") }
    }

    /// Whether long lines go on in a row below instead of off to the right, in the diff, the whole file and the conflict view's file. The columns of a merge never wrap: their lines and bands stand side by side.
    var wrapsLines: Bool {
        get { defaults.bool(forKey: "wrapsLines") }
        set { store(newValue ? true : nil, forKey: "wrapsLines") }
    }

    /// Whether tabs have the status bar at the bottom.
    var showsStatusBar: Bool {
        get { !defaults.bool(forKey: "hidesStatusBar") }
        set { store(newValue ? nil : true, forKey: "hidesStatusBar") }
    }

    /// What the status bar shows, chosen in its context menu.
    var statusBarSections: Set<StatusBarSection> {
        get { defaults.stringArray(forKey: "statusBarSections").map { Set($0.compactMap(StatusBarSection.init)) } ?? Self.defaultStatusBarSections }
        set { store(newValue == Self.defaultStatusBarSections ? nil : newValue.map(\.rawValue).sorted(), forKey: "statusBarSections") }
    }

    private static let defaultStatusBarSections: Set<StatusBarSection> = [.gitCommand, .commitsAndSize]

    /// Whether every diff marks invisible characters and leaves out changes in whitespace.
    var diffOptions: DiffOptions {
        get { DiffPreferences(defaults: defaults).options }
        set {
            DiffPreferences(defaults: defaults).options = newValue
            NotificationCenter.default.post(name: Self.didChange, object: self)
        }
    }

    /// Plain initials, or pictures from the remote host and optionally Gravatar; by default pictures from the remote host only.
    var avatarMode: AvatarMode {
        get {
            let stored = AvatarMode.stored(defaults.string(forKey: "avatarMode"), legacyEnabled: defaults.object(forKey: "avatarsEnabled") as? Bool, legacySources: defaults.string(forKey: "avatarSources"))
            return stored ?? .remoteHost
        }
        set {
            defaults.removeObject(forKey: "avatarsEnabled")
            defaults.removeObject(forKey: "avatarSources")
            store(newValue.rawValue, forKey: "avatarMode")
        }
    }

    /// The name the About window shows as holder of a commercial license; nothing checks it.
    var licensee: String? {
        get { defaults.string(forKey: "licensee").flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 } }
        set { store(newValue?.isEmpty == true ? nil : newValue, forKey: "licensee") }
    }

    /// The settings section shown last, so the window opens there again; view state, so changing it notifies no one.
    var lastSettingsSection: String? {
        get { defaults.string(forKey: "lastSettingsSection") }
        set { defaults.set(newValue, forKey: "lastSettingsSection") }
    }

    /// The preferences a diagnostics export may contain: choices that identify no one. Paths, the license name and accounts stay out; a chosen git or folder list shows only that it is set.
    var diagnosticSummary: [(key: String, value: String)] {
        [
            ("appearance", appearance.rawValue),
            ("language", language.rawValue),
            ("historyOrder", historyOrder.rawValue),
            ("fileListLayout", fileListLayout.rawValue),
            ("wrapsLines", String(wrapsLines)),
            ("showsStatusBar", String(showsStatusBar)),
            ("statusBarSections", statusBarSections.map(\.rawValue).sorted().joined(separator: ", ")),
            ("conflictResolver", conflictResolver.rawValue),
            ("avatarMode", avatarMode.rawValue),
            ("autoFetchMinutes", String(autoFetchMinutes)),
            ("fetchOnActivation", String(fetchOnActivation)),
            ("gitPath", gitPath == nil ? "automatic" : "chosen"),
            ("repositoryFolders", "\(repositoryFolders.count) folders"),
            ("defaultEditor", defaultApp(.editor) ?? "first shown"),
            ("defaultTerminal", defaultApp(.terminal) ?? "first shown"),
            ("addedApps", "\(addedApps(.editor).count + addedApps(.terminal).count)"),
        ]
    }

    private func store(_ value: Any?, forKey key: String) {
        Log.settings.info("\(key, privacy: .public) = \(value.map { String(describing: $0) } ?? "default", privacy: .private)")
        if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }
}

extension ExternalApps.Kind {
    /// The middle of the defaults keys: `defaultEditor`, `hiddenTerminals`, `addedEditors`.
    fileprivate var settingsKey: String {
        switch self {
        case .editor: "Editor"
        case .terminal: "Terminal"
        }
    }
}
