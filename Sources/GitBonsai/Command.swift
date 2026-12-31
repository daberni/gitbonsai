import AppKit
import GitBonsaiCore
import GitEngine

/// Builds a command group for the active tab when a command surface asks for it.
@MainActor
protocol CommandProvider {
    func commands(_ state: CommandRules.State) -> [Command]
}

/// A group that needs more than the command state, assembled where those parts are at hand.
struct CommandGroup: CommandProvider {
    private let make: @MainActor (CommandRules.State) -> [Command]

    init(_ make: @escaping @MainActor (CommandRules.State) -> [Command]) {
        self.make = make
    }

    func commands(_ state: CommandRules.State) -> [Command] {
        make(state)
    }
}

/// An entry assembled by the app for the command bar and the main menu.
/// A command either runs at once or continues in the bar with a second list of commands, such as the branches to check out.
@MainActor
struct Command {
    enum Scope {
        /// Offered in every tab, the empty one included.
        case app
        /// Offered only in a repository tab.
        case repository
    }

    enum Action {
        case run(@MainActor () -> Void)
        /// Opens a second list in the bar; the closure builds its entries when the step opens.
        case choose(placeholder: LocalizedStringResource, @MainActor () -> [Command])
    }

    /// Stable across launches; recently used commands are remembered by it.
    let id: String
    let title: String
    var keywords: [String] = []
    /// A template image, or an app's own icon for editors and terminals.
    var icon: NSImage
    var shortcut: CommandShortcut? = nil
    var scope: Scope = .repository
    /// Muted text after the title: the branch, remote or repository the command acts on.
    var subtitle: String? = nil
    /// Why the command cannot run now; the bar shows it greyed out with this text instead of hiding it.
    var disabledReason: String? = nil
    let action: Action
    /// Set on the entries of "Go to Ref…": the bar ranks such a list by ref name and draws the name as a pill.
    var refEntry: RefEntry? = nil
    /// The choices of a `.choose` step as entries of their own, such as "Open in editor — Zed": the bar lists them instead of this command while a search text is entered, so one search finds and runs the combination.
    var searchChoices: [Command] = []

    var isEnabled: Bool { disabledReason == nil }

    /// Ids such as `fetch.remote.<name>` carry names after their first segment, so only that segment is public.
    func logRun(from surface: StaticString) {
        let family = id.split(separator: ".").first.map(String.init) ?? id
        Log.command.info("\(family, privacy: .public) (\(self.id, privacy: .private)) from \(String(describing: surface), privacy: .public)")
    }

    init(
        id: String,
        title: LocalizedStringResource,
        keywords: [String] = [],
        icon: NSImage,
        shortcut: CommandShortcut? = nil,
        scope: Scope = .repository,
        subtitle: String? = nil,
        blocker: CommandRules.Blocker? = nil,
        disabledReason: LocalizedStringResource? = nil,
        action: Action
    ) {
        self.id = id
        self.title = title.text
        self.keywords = keywords
        self.icon = icon
        self.shortcut = shortcut
        self.scope = scope
        self.subtitle = subtitle
        self.disabledReason = (disabledReason ?? blocker?.reason)?.text
        self.action = action
    }

    /// `keywords` add search words that depend on the state, such as the name of the default editor; `title` replaces the spec's where it names the place it leads to.
    init(
        _ spec: CommandSpec,
        title: LocalizedStringResource? = nil,
        keywords: [String] = [],
        subtitle: String? = nil,
        blocker: CommandRules.Blocker? = nil,
        disabledReason: LocalizedStringResource? = nil,
        action: Action
    ) {
        self.init(id: spec.id, title: title ?? spec.title, keywords: (spec.keywords.map(Command.searchWords) ?? []) + keywords, icon: spec.icon, shortcut: spec.shortcut, scope: spec.scope, subtitle: subtitle, blocker: blocker, disabledReason: disabledReason, action: action)
    }

    /// Splits a comma-separated list of search words from the catalog. The English words always count, so git's own terms find a command in every language; a translation adds its own words.
    static func searchWords(_ list: LocalizedStringResource) -> [String] {
        let english = list.key.split(separator: ",")
        let translated = list.text.split(separator: ",")
        var words: [String] = []
        for word in english + translated {
            let trimmed = word.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty, !words.contains(trimmed) { words.append(trimmed) }
        }
        return words
    }

    /// The entries the bar searches: with a search text, a command that offers `searchChoices` choices is replaced by them; without one the two-step entry stays, which keeps the list short.
    static func searchable(_ commands: [Command], query: String) -> [Command] {
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { return commands }
        return commands.flatMap { $0.searchChoices.isEmpty || !$0.isEnabled ? [$0] : $0.searchChoices }
    }
}

/// A ref listed by "Go to Ref…": ⏎ runs the command's action, ⌥⏎ the checkout, unless `checkoutBlocked` says why it cannot.
@MainActor
struct RefEntry {
    let target: RefJump.Target
    let pill: PillModel
    let strand: NSColor
    var checkoutBlocked: String? = nil
    let checkout: @MainActor () -> Void
}

/// A key equivalent of the main menu, shown on the right of a command row.
/// The menu and the bar read the same values, so a shortcut can only change in one place.
struct CommandShortcut: Equatable {
    let key: String
    let modifiers: NSEvent.ModifierFlags

    init(_ key: String, _ modifiers: NSEvent.ModifierFlags = .command) {
        self.key = key
        self.modifiers = modifiers
    }

    /// "⌥⇧⌘S", in the order macOS menus draw the modifiers.
    var display: String {
        var text = ""
        // A key that needs shift to type, such as "}", carries it in the key itself.
        let shifted = modifiers.contains(.shift) || Self.shiftedKeys[key] != nil
        if modifiers.contains(.control) { text += "⌃" }
        if modifiers.contains(.option) { text += "⌥" }
        if shifted { text += "⇧" }
        if modifiers.contains(.command) { text += "⌘" }
        let names = ["\r": "↩", "\u{1b}": "⎋", "\t": "⇥", "\u{8}": "⌫", Self.upArrow: "↑", Self.downArrow: "↓"]
        return text + (names[key] ?? Self.shiftedKeys[key] ?? key.uppercased())
    }

    private static let shiftedKeys = ["{": "[", "}": "]"]
    private static let upArrow = String(UnicodeScalar(NSUpArrowFunctionKey)!)
    private static let downArrow = String(UnicodeScalar(NSDownArrowFunctionKey)!)

    static let commandBar = CommandShortcut("p", [.command, .shift])
    static let settings = CommandShortcut(",")
    static let newTab = CommandShortcut("t")
    static let openRepository = CommandShortcut("o")
    /// ⇧⌘O as Open Quickly in Xcode; ⌘O stays Open Repository as in every document app.
    static let goToRef = CommandShortcut("o", [.command, .shift])
    static let clone = CommandShortcut("n", [.command, .option])
    static let closeTab = CommandShortcut("w")
    /// ⇧⌘T as in browsers.
    static let reopenClosedTab = CommandShortcut("t", [.command, .shift])
    /// ⌃⇥ and ⌃⇧⇥ as in Finder and Safari; `TabSwitchingWindow` also takes ⇧⌘] and ⇧⌘[ without listing them, as Safari does.
    static let nextTab = CommandShortcut("\t", .control)
    static let previousTab = CommandShortcut("\t", [.control, .shift])
    /// ⌘1…⌘9 as in browsers: a tab by place, ⌘9 the last one.
    static func numberedTab(_ number: Int) -> CommandShortcut { CommandShortcut(String(number)) }
    static let fetch = CommandShortcut("f", [.command, .shift])
    static let pull = CommandShortcut("l", [.command, .shift])
    static let push = CommandShortcut("u", [.command, .shift])
    static let newBranch = CommandShortcut("b")
    static let stash = CommandShortcut("s", [.command, .shift])
    static let pop = CommandShortcut("s", [.command, .shift, .option])
    static let search = CommandShortcut("f")
    /// The commit form takes ⌘⏎ itself while it shows; elsewhere the menu item brings the form up.
    static let commit = CommandShortcut("\r")
    /// The commit form stages everything and commits on ⇧⌘⏎; elsewhere the menu item brings the form up.
    static let commitAll = CommandShortcut("\r", [.command, .shift])
    /// The commit form amends with the typed message on ⌥⌘⏎; elsewhere the menu item opens the form in amend mode.
    static let amend = CommandShortcut("\r", [.command, .option])
    /// Edits the selected commit's message in place in the detail panel.
    static let editMessage = CommandShortcut("e")
    /// Enabled only while the history has focus (`AppDelegate.validateMenuItem`), so other views keep ⌘↑ and ⌘↓.
    static let goToParent = CommandShortcut(downArrow)
    static let goToChild = CommandShortcut(upArrow)
    static let saveFile = CommandShortcut("s")
    /// ⌃⌘S as in Finder and Mail.
    static let toggleSidebar = CommandShortcut("s", [.command, .control])
    /// ⌥⌘I as the inspector in Finder and Pages; ⌥⌘D belongs to the Dock.
    static let toggleDetail = CommandShortcut("i", [.command, .option])
    static let openTerminal = CommandShortcut("t", [.command, .option])
    static let openEditor = CommandShortcut("e", [.command, .shift])
    static let revealInFinder = CommandShortcut("r", [.command, .shift])
    /// ⌘⌫ as Move to Trash in Finder: the file list keeps its letters for type-select.
    static let discardFiles = CommandShortcut("\u{8}")
}

extension CommandRules.Blocker: LocalizedError {
    /// A rule the use case checks again inside the write, such as an operation that started meanwhile, fails it with the same reason the disabled command shows.
    public var errorDescription: String? { String(localized: reason) }

    /// The short reason a disabled command shows, in the bar's muted text.
    var reason: LocalizedStringResource {
        switch self {
        case .detachedHead: LocalizedStringResource("common.detachedHead", defaultValue: "Detached HEAD", bundle: .module)
        case .noCommits: LocalizedStringResource("command.blocker.noCommits", defaultValue: "No commits yet", bundle: .module)
        case .noRemote: LocalizedStringResource("command.blocker.noRemote", defaultValue: "No remote", bundle: .module)
        case .noUpstream: LocalizedStringResource("command.blocker.noUpstream", defaultValue: "No upstream", bundle: .module)
        case .nothingStaged: LocalizedStringResource("command.blocker.nothingStaged", defaultValue: "Nothing staged", bundle: .module)
        case .nothingToStage: LocalizedStringResource("command.blocker.nothingToStage", defaultValue: "Nothing to stage", bundle: .module)
        case .nothingToUnstage: LocalizedStringResource("command.blocker.nothingToUnstage", defaultValue: "Nothing staged to unstage", bundle: .module)
        case .noUnstagedChanges: LocalizedStringResource("command.blocker.noUnstagedChanges", defaultValue: "No unstaged changes", bundle: .module)
        case .noChanges: LocalizedStringResource("command.blocker.noChanges", defaultValue: "No changes", bundle: .module)
        case .noStash: LocalizedStringResource("command.blocker.noStash", defaultValue: "No stash", bundle: .module)
        case .noClosedTab: LocalizedStringResource("command.blocker.noClosedTab", defaultValue: "No closed tab", bundle: .module)
        case .noSuchTab: LocalizedStringResource("command.blocker.noSuchTab", defaultValue: "No tab at this place", bundle: .module)
        case .onlyOneTab: LocalizedStringResource("window.tabs.onlyOne", defaultValue: "Only one tab is open", bundle: .module)
        case .conflicts: LocalizedStringResource("command.blocker.conflicts", defaultValue: "Conflicts not marked resolved yet", bundle: .module)
        case .operationInProgress(let kind): LocalizedStringResource("command.blocker.operationInProgress", defaultValue: "\(kind.label) in progress", bundle: .module)
        case .remoteRunning(.fetch): LocalizedStringResource("command.blocker.fetchRunning", defaultValue: "Fetch is running", bundle: .module)
        case .remoteRunning(.pull): LocalizedStringResource("command.blocker.pullRunning", defaultValue: "Pull is running", bundle: .module)
        case .remoteRunning(.push): LocalizedStringResource("command.blocker.pushRunning", defaultValue: "Push is running", bundle: .module)
        case .noOperation: LocalizedStringResource("command.blocker.noOperation", defaultValue: "Nothing in progress", bundle: .module)
        case .notFastForward: LocalizedStringResource("command.blocker.notFastForward", defaultValue: "Not a fast-forward", bundle: .module)
        case .upToDate: LocalizedStringResource("command.blocker.upToDate", defaultValue: "Already up to date", bundle: .module)
        case .checkedOut: LocalizedStringResource("checkout.command.checkedOut", defaultValue: "Checked out", bundle: .module)
        case .notCheckoutable: LocalizedStringResource("command.blocker.notCheckoutable", defaultValue: "Cannot be checked out", bundle: .module)
        case .noCommitSelected: LocalizedStringResource("command.blocker.noCommitSelected", defaultValue: "No Commit selected", bundle: .module)
        case .rootCommit: LocalizedStringResource("command.blocker.rootCommit", defaultValue: "First Commit, no parent", bundle: .module)
        case .noChildren: LocalizedStringResource("command.blocker.noChildren", defaultValue: "No newer Commit on it", bundle: .module)
        case .tooFewCommits: LocalizedStringResource("command.blocker.tooFewCommits", defaultValue: "Select several Commits", bundle: .module)
        case .notOnCurrentBranch: LocalizedStringResource("command.blocker.notOnCurrentBranch", defaultValue: "Not on the current Branch", bundle: .module)
        case .notConsecutive: LocalizedStringResource("command.blocker.notConsecutive", defaultValue: "Not consecutive", bundle: .module)
        case .containsMerge: LocalizedStringResource("command.blocker.containsMerge", defaultValue: "Contains a merge", bundle: .module)
        case .mergeAbove: LocalizedStringResource("command.blocker.mergeAbove", defaultValue: "A merge lies above", bundle: .module)
        case .diffNotFocused: LocalizedStringResource("command.blocker.diffNotFocused", defaultValue: "Only while the diff has the focus", bundle: .module)
        case .noTrackedFileSelected: LocalizedStringResource("command.blocker.noTrackedFileSelected", defaultValue: "Select one tracked file", bundle: .module)
        case .fileListNotFocused: LocalizedStringResource("command.blocker.fileListNotFocused", defaultValue: "Only while the file list has the focus", bundle: .module)
        case .noHunks: LocalizedStringResource("command.blocker.noHunks", defaultValue: "No hunks", bundle: .module)
        case .wholeFileMode: LocalizedStringResource("command.blocker.wholeFileMode", defaultValue: "Not in the Whole file mode", bundle: .module, comment: "Hunks are staged in the inline and the side-by-side diff, not in the Whole file mode")
        case .onlyContextSelected: LocalizedStringResource("diff.lines.onlyContext", defaultValue: "Select added or removed lines to stage, unstage or discard them.", bundle: .module, comment: "Tooltip of the disabled line actions while only unchanged lines are selected")
        case .notEditable: LocalizedStringResource("command.blocker.notEditable", defaultValue: "Only a single text file of the working directory can be edited", bundle: .module)
        case .notWorkingDirectory: LocalizedStringResource("command.blocker.notWorkingDirectory", defaultValue: "Not a change in the working directory", bundle: .module)
        case .notAllStageable: LocalizedStringResource("files.menu.notAllUnstaged", defaultValue: "Not every selected file has unstaged changes", bundle: .module)
        case .notAllUnstageable: LocalizedStringResource("files.menu.notAllStaged", defaultValue: "Not every selected file is staged", bundle: .module)
        case .notAllUntracked: LocalizedStringResource("files.menu.notAllUntracked", defaultValue: "Git already tracks some of the selected files; ignore rules have no effect on them", bundle: .module)
        case .stagedChanges: LocalizedStringResource("command.blocker.stagedChanges", defaultValue: "Staged changes are unstaged, not discarded", bundle: .module)
        }
    }
}

extension OperationProgress.Kind {
    var label: String {
        switch self {
        case .rebase: "Rebase"
        case .cherryPick: "Cherry-pick"
        case .revert: "Revert"
        case .merge: "Merge"
        }
    }
}
