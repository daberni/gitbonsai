import AppKit

/// An editor or terminal the app knows how to open a folder in.
struct ExternalApp: Equatable {
    /// How the app takes a folder. Most accept it as a document; a few only through their command-line binary or a URL scheme.
    enum Opening: Equatable {
        /// `NSWorkspace.open(_:withApplicationAt:)` with the folder URL.
        case document
        /// An executable inside the bundle, as a path relative to it, with these arguments before the folder path. Falls back to `document` when the bundle has no such file.
        case binary(String, arguments: [String])
        /// A URL scheme that takes the folder's path as `path` query item.
        case urlScheme(String)
    }

    let name: String
    let bundleID: String
    var opening: Opening = .document
}

/// The editors and terminals the app knows, and how each takes a file or folder.
@MainActor
enum ExternalApps {
    private static let terminalBundleID = "com.apple.Terminal"

    /// Terminals in the order the settings list them. Terminal, iTerm2 and Ghostty open a dropped folder in a new window there; Warp takes its `warp://action/new_window?path=` URL;
    /// kitty, WezTerm and Alacritty ignore a folder handed to the app, so their own binary starts a window in it.
    private static let terminals: [ExternalApp] = [
        ExternalApp(name: "Terminal", bundleID: terminalBundleID),
        ExternalApp(name: "iTerm2", bundleID: "com.googlecode.iterm2"),
        ExternalApp(name: "Ghostty", bundleID: "com.mitchellh.ghostty"),
        ExternalApp(name: "Warp", bundleID: "dev.warp.Warp-Stable", opening: .urlScheme("warp://action/new_window")),
        ExternalApp(name: "kitty", bundleID: "net.kovidgoyal.kitty", opening: .binary("Contents/MacOS/kitty", arguments: ["--single-instance", "--directory"])),
        ExternalApp(name: "WezTerm", bundleID: "com.github.wez.wezterm", opening: .binary("Contents/MacOS/wezterm", arguments: ["start", "--cwd"])),
        ExternalApp(name: "Alacritty", bundleID: "org.alacritty", opening: .binary("Contents/MacOS/alacritty", arguments: ["--working-directory"])),
    ]

    /// Editors in the order the settings list them. All of them open a folder handed to the app as a project or workspace, except that VS Code and its forks drop a folder handed to them while they launch and only restore their last windows; their bundled command-line tool opens it in both cases.
    private static let editors: [ExternalApp] = [
        ExternalApp(name: "Visual Studio Code", bundleID: "com.microsoft.VSCode", opening: vscodeCLI("code")),
        ExternalApp(name: "Visual Studio Code Insiders", bundleID: "com.microsoft.VSCodeInsiders", opening: vscodeCLI("code-insiders")),
        ExternalApp(name: "Cursor", bundleID: "com.todesktop.230313mzl4w4u92", opening: vscodeCLI("cursor")),
        ExternalApp(name: "Windsurf", bundleID: "com.exafunction.windsurf", opening: vscodeCLI("windsurf")),
        ExternalApp(name: "Zed", bundleID: "dev.zed.Zed"),
        ExternalApp(name: "Sublime Text", bundleID: "com.sublimetext.4"),
        ExternalApp(name: "Nova", bundleID: "com.panic.Nova"),
        ExternalApp(name: "BBEdit", bundleID: "com.barebones.bbedit"),
        ExternalApp(name: "Xcode", bundleID: "com.apple.dt.Xcode"),
        ExternalApp(name: "IntelliJ IDEA", bundleID: "com.jetbrains.intellij"),
        ExternalApp(name: "IntelliJ IDEA CE", bundleID: "com.jetbrains.intellij.ce"),
        ExternalApp(name: "WebStorm", bundleID: "com.jetbrains.WebStorm"),
        ExternalApp(name: "PyCharm", bundleID: "com.jetbrains.pycharm"),
        ExternalApp(name: "PyCharm CE", bundleID: "com.jetbrains.pycharm.ce"),
        ExternalApp(name: "GoLand", bundleID: "com.jetbrains.goland"),
        ExternalApp(name: "Android Studio", bundleID: "com.google.android.studio"),
        ExternalApp(name: "Fleet", bundleID: "com.jetbrains.fleet"),
    ]

    /// Further terminals and editors that are found by bundle id when installed; they take a folder as a document.
    private static let moreTerminals: [ExternalApp] = [
        ExternalApp(name: "Warp Preview", bundleID: "dev.warp.Warp-Preview", opening: .urlScheme("warp://action/new_window")),
        ExternalApp(name: "Hyper", bundleID: "co.zeit.hyper"),
        ExternalApp(name: "Tabby", bundleID: "org.tabby"),
        ExternalApp(name: "Rio", bundleID: "com.raphaelamorim.rio"),
        ExternalApp(name: "Wave", bundleID: "dev.commandline.waveterm"),
    ]

    private static let moreEditors: [ExternalApp] = [
        ExternalApp(name: "VSCodium", bundleID: "com.vscodium", opening: vscodeCLI("codium")),
        ExternalApp(name: "Code - OSS", bundleID: "com.visualstudio.code.oss", opening: vscodeCLI("code-oss")),
        ExternalApp(name: "Zed Preview", bundleID: "dev.zed.Zed-Preview"),
        ExternalApp(name: "Sublime Text 3", bundleID: "com.sublimetext.3"),
        ExternalApp(name: "TextMate", bundleID: "com.macromates.TextMate"),
        ExternalApp(name: "CotEditor", bundleID: "com.coteditor.CotEditor"),
        ExternalApp(name: "MacVim", bundleID: "org.vim.MacVim"),
        ExternalApp(name: "Emacs", bundleID: "org.gnu.Emacs"),
        ExternalApp(name: "Rider", bundleID: "com.jetbrains.rider"),
        ExternalApp(name: "CLion", bundleID: "com.jetbrains.CLion"),
        ExternalApp(name: "PhpStorm", bundleID: "com.jetbrains.PhpStorm"),
        ExternalApp(name: "RubyMine", bundleID: "com.jetbrains.rubymine"),
        ExternalApp(name: "RustRover", bundleID: "com.jetbrains.rustrover"),
    ]

    private static func vscodeCLI(_ name: String) -> ExternalApp.Opening {
        .binary("Contents/Resources/app/bin/\(name)", arguments: [])
    }

    /// Editors and terminals are chosen the same way: detected apps, apps added in the settings, which of them the command bar offers, and a default.
    enum Kind: CaseIterable {
        case editor, terminal

        @MainActor fileprivate var catalog: [ExternalApp] {
            switch self {
            case .editor: ExternalApps.editors + ExternalApps.moreEditors
            case .terminal: ExternalApps.terminals + ExternalApps.moreTerminals
            }
        }
    }

    struct Choice {
        let app: ExternalApp
        let url: URL
        let isShown: Bool
    }

    /// The app at `url` as an entry, with the catalog's way of opening when it is a known app.
    static func app(at url: URL) -> ExternalApp? {
        guard let bundle = Bundle(url: url), let id = bundle.bundleIdentifier else { return nil }
        let known = Kind.allCases.flatMap(\.catalog).first { $0.bundleID == id }
        return known ?? ExternalApp(name: FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: ""), bundleID: id)
    }

    /// Installed apps of the catalog, then apps the system lists as able to run a shell script file (terminals only; for editors that list is mostly browsers and office apps), then the ones added in the settings, once per bundle ID.
    static func choices(_ kind: Kind, settings: AppSettings) -> [Choice] {
        let workspace = NSWorkspace.shared
        let hidden = Set(settings.hiddenApps(kind))
        var found: [(ExternalApp, URL)] = kind.catalog.compactMap { app in workspace.urlForApplication(withBundleIdentifier: app.bundleID).map { (app, $0) } }
        var ids = Set(found.map { $0.0.bundleID })
        let discovered = kind == .terminal ? workspace.urlsForApplications(toOpen: .unixExecutable) : []
        for url in discovered + settings.addedApps(kind) {
            guard let app = app(at: url), ids.insert(app.bundleID).inserted else { continue }
            found.append((app, url))
        }
        return found.map { Choice(app: $0.0, url: $0.1, isShown: !hidden.contains($0.0.bundleID)) }
    }

    /// The apps the command bar lists under "Open in editor with…" and "Open in terminal with…".
    static func shown(_ kind: Kind, settings: AppSettings) -> [Choice] {
        choices(kind, settings: settings).filter(\.isShown)
    }

    /// The default from the settings when it is installed, otherwise the first shown app.
    static func preferred(_ kind: Kind, settings: AppSettings) -> Choice? {
        let choices = choices(kind, settings: settings)
        if let id = settings.defaultApp(kind), let chosen = choices.first(where: { $0.app.bundleID == id }) { return chosen }
        return choices.first(where: \.isShown)
    }

    static func editor(settings: AppSettings) -> Choice? {
        preferred(.editor, settings: settings)
    }

    static func terminal(settings: AppSettings) -> Choice? {
        preferred(.terminal, settings: settings)
    }

    static func openInTerminal(_ folder: URL, settings: AppSettings) {
        guard let terminal = terminal(settings: settings) else { return }
        open(folder, in: terminal.app, at: terminal.url)
    }

    // MARK: Opening

    /// Shows the items selected in a Finder window.
    static func reveal(_ items: [URL]) {
        NSWorkspace.shared.activateFileViewerSelecting(items)
    }

    /// Opens the item with the app the system assigns to it.
    static func openWithDefaultApp(_ item: URL) {
        NSWorkspace.shared.open(item)
    }

    /// Hands the file or folder to the app the way it supports.
    static func open(_ item: URL, in app: ExternalApp, at appURL: URL, completion: (@MainActor @Sendable (Error?) -> Void)? = nil) {
        let finished: @Sendable (NSRunningApplication?, Error?) -> Void = { _, error in Task { @MainActor in completion?(error) } }
        switch app.opening {
        case .document:
            NSWorkspace.shared.open([item], withApplicationAt: appURL, configuration: NSWorkspace.OpenConfiguration(), completionHandler: finished)
        case .binary(let path, let arguments):
            let executable = appURL.appendingPathComponent(path)
            guard FileManager.default.isExecutableFile(atPath: executable.path) else {
                return open(item, in: ExternalApp(name: app.name, bundleID: app.bundleID), at: appURL, completion: completion)
            }
            let process = Process()
            process.executableURL = executable
            process.arguments = arguments + [item.path]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
                completion?(nil)
            } catch {
                completion?(error)
            }
        case .urlScheme(let base):
            var components = URLComponents(string: base)
            components?.queryItems = [URLQueryItem(name: "path", value: item.path)]
            let url = components?.url
            NSWorkspace.shared.open(url.map { [$0] } ?? [item], withApplicationAt: appURL, configuration: NSWorkspace.OpenConfiguration(), completionHandler: finished)
        }
    }
}
