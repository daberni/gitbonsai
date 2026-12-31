import AppKit
import GitBonsaiCore

/// What the status bar can show; the user turns each on and off in the bar's context menu.
enum StatusBarSection: String, CaseIterable {
    case gitCommand, commitsAndSize, loadTimes

    var title: LocalizedStringResource {
        switch self {
        case .gitCommand: LocalizedStringResource("history.status.section.gitCommand", defaultValue: "Git command", bundle: .module, comment: "Status bar section: the running or last git command.")
        case .commitsAndSize: LocalizedStringResource("history.status.section.commitsAndSize", defaultValue: "Commits and size", bundle: .module, comment: "Status bar section: number of commits and disk space of the repository.")
        case .loadTimes: LocalizedStringResource("history.status.section.loadTimes", defaultValue: "Load times", bundle: .module, comment: "Status bar section: how long reading the history took.")
        }
    }
}

/// The bar at the bottom of a tab: the git command with Undo beside it on the left, facts about the repository on the right.
/// Where the room does not reach, the load times go first, then commits and size; after that the command is cut short, and Undo always stays.
final class StatusBarView: NSView {
    private let command = StatusBarView.label("statusBar.command")
    private let loadTimes = StatusBarView.label("statusBar.loadTimes")
    private let commitsAndSize = StatusBarView.label("statusBar.commitsAndSize")
    private let undoButton: NSButton
    private lazy var height = heightAnchor.constraint(equalToConstant: Theme.Window.statusBar)
    /// Shows the running command and counts its seconds.
    private var clock: Task<Void, Never>?

    var line = StatusLine() { didSet { showTexts() } }
    var size: Int64? { didSet { showTexts() } }
    var sections: Set<StatusBarSection> = [] { didSet { showTexts() } }
    /// The running command as shown, once it runs long enough to be read.
    private var runningText: String? { didSet { showTexts() } }
    var makeMenu: (() -> NSMenu)?
    /// Scrolling with the pointer over the bar, for the rows that show through it.
    var onScroll: ((NSEvent) -> Void)?

    var isShown = true {
        didSet {
            isHidden = !isShown
            height.constant = coveredHeight
        }
    }

    /// What the bar takes from the views above it.
    var coveredHeight: CGFloat { isShown ? Theme.Window.statusBar : 0 }

    init(undoButton: NSButton) {
        self.undoButton = undoButton
        super.init(frame: .zero)
        command.lineBreakMode = .byTruncatingTail
        command.allowsExpansionToolTips = true

        [command, undoButton, loadTimes, commitsAndSize].forEach(addSubview)
        height.isActive = true

        showTexts()
    }

    required init?(coder: NSCoder) { nil }

    private static func label(_ identifier: String) -> NSTextField {
        let label = NSTextField(labelWithString: "")
        label.font = Theme.captionDigits
        label.textColor = Theme.inkMuted
        label.setAccessibilityIdentifier(identifier)
        return label
    }

    /// A command that is over sooner is only named by its result, so quick writes such as staging do not flash here.
    func showRunning(_ running: RunningCommand?) {
        clock?.cancel()
        guard let running else {
            runningText = nil
            return
        }
        clock = Task { [weak self] in
            try? await Task.sleep(until: running.start + Theme.Window.runningCommandDelay)
            var seconds = 0
            while !Task.isCancelled, let bar = self {
                bar.runningText = seconds == 0 ? "\(running.line) …" : "\(running.line) … \(Duration.seconds(seconds).formattedAsSeconds)"
                seconds = Int(running.start.duration(to: .now).components.seconds) + 1
                try? await Task.sleep(until: running.start + .seconds(seconds))
            }
        }
    }

    private func showTexts() {
        // A history that could not be read is told whatever the user chose to see.
        let action = sections.contains(.gitCommand) ? runningText ?? line.action : ""
        command.stringValue = [action, line.failure ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
        command.toolTip = line.rawHistoryFailure
        let size = line.failure == nil ? size?.formatted(.byteCount(style: .file).locale(AppLanguage.locale)) : nil
        commitsAndSize.stringValue = sections.contains(.commitsAndSize) ? [line.commits, size ?? ""].filter { !$0.isEmpty }.joined(separator: " · ") : ""
        loadTimes.stringValue = sections.contains(.loadTimes) ? line.loadTimes : ""
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let undoWidth = undoButton.isHidden ? 0 : undoButton.fittingSize.width
        let undoRoom = undoButton.isHidden ? 0 : undoWidth + Theme.Space.s
        let left = bounds.minX + Theme.Space.m
        var right = bounds.maxX - Theme.Space.m
        let commandWidth = command.fittingSize.width
        let taken = left + commandWidth + undoRoom

        let needed = [commitsAndSize, loadTimes].map { $0.stringValue.isEmpty ? 0 : $0.fittingSize.width + Theme.Space.l }
        for (label, room) in [(commitsAndSize, needed[0]), (loadTimes, needed[1])] {
            label.isHidden = room == 0 || right - room < taken
            guard !label.isHidden else {
                // Nothing that gives way earlier stays when this one had no room.
                if room > 0 { right = taken }
                continue
            }
            place(label, x: right - room + Theme.Space.l, width: room - Theme.Space.l)
            right -= room
        }

        let shownCommand = min(commandWidth, max(bounds.maxX - Theme.Space.m - left - undoRoom, 0))
        place(command, x: left, width: shownCommand)
        place(undoButton, x: shownCommand > 0 ? left + shownCommand + Theme.Space.s : left, width: undoWidth)
    }

    private func place(_ view: NSView, x: CGFloat, width: CGFloat) {
        let height = view.fittingSize.height
        view.frame = backingAlignedRect(NSRect(x: x, y: (bounds.height - height) / 2, width: width, height: height), options: .alignAllEdgesNearest)
    }

    override func menu(for event: NSEvent) -> NSMenu? { makeMenu?() }

    override func scrollWheel(with event: NSEvent) { onScroll?(event) }
}
