import GitBonsaiCore
import AppKit
import GitEngine
import Hosting
import System

/// The "Clone Repository" sheet: edits the source and destination, searches the signed-in GitHub account's repositories for the source, and shows progress and failures for its own attempt.
@MainActor
final class CloneSheet: NSObject {
    private let window: SheetWindow
    private let urlInput = TextInput(placeholder: String(localized: "clone.sheet.urlPlaceholder", defaultValue: "https://… or git@host:path.git", bundle: .module))
    private lazy var destinationInput = TextInput(accessory: FieldIconButton(symbol: "folder", label: String(localized: "common.chooseEllipsis", defaultValue: "Choose …", bundle: .module), target: self, action: #selector(chooseDestination)))
    private var urlField: PlainTextField { urlInput.field }
    private var destinationField: PlainTextField { destinationInput.field }
    private let submodules = NSButton(checkboxWithTitle: String(localized: "clone.sheet.submodules", defaultValue: "Include submodules", bundle: .module), target: nil, action: nil)
    private let shallow = NSButton(checkboxWithTitle: String(localized: "clone.sheet.shallow", defaultValue: "Shallow clone: only the latest commit", bundle: .module), target: nil, action: nil)
    private let cloneButton = NSButton(title: String(localized: "clone.sheet.clone", defaultValue: "Clone", bundle: .module, comment: "The clone sheet's confirm button."), target: nil, action: nil)
    private let cancelButton = NSButton(title: String(localized: "common.cancel", defaultValue: "Cancel", bundle: .module), target: nil, action: nil)
    /// Under the destination: why the folder cannot take the clone.
    private let warning = NSTextField(wrappingLabelWithString: "")
    private let progressBar = ProgressBar()
    private let progressLabel = NSTextField(labelWithString: "")
    /// The failure of the last attempt, with git's output behind "Details".
    private let failure = NSStackView()

    private typealias M = Theme.Clone
    private let stack = NSStackView()
    private let optionsStack = NSStackView()
    /// Present while a GitHub account is signed in.
    let picker: RepositoryPicker?
    private let transport = NSSegmentedControl(labels: ["HTTPS", "SSH"], trackingMode: .selectOne, target: nil, action: nil)
    private let loadRepositories: (@Sendable () async throws -> [RemoteRepository])?
    private var searchTask: Task<Void, Never>?

    private let settings: AppSettings
    private let pasteboard: Pasteboard
    private let trace: TraceSink
    private var cloneTask: Task<Void, Never>?
    private var attempt = 0
    private var clonedPath: FilePath?
    /// The destination last filled in automatically; once the field differs, the user's choice stays.
    private var suggestedDestination = ""
    private var progressRow: NSView?

    /// `repositories` loads the signed-in account's repositories for the search; nil without an account, and the sheet shows the URL field alone.
    init(settings: AppSettings, pasteboard: Pasteboard, trace: TraceSink, repositories: (@Sendable () async throws -> [RemoteRepository])?) {
        self.settings = settings
        self.pasteboard = pasteboard
        self.trace = trace
        loadRepositories = repositories
        picker = repositories == nil ? nil : RepositoryPicker()
        window = SheetWindow(contentRect: NSRect(origin: .zero, size: NSSize(width: M.width, height: M.minimumHeight)), styleMask: [.titled], backing: .buffered, defer: true)
        super.init()
        build()
        cloneButton.target = self
        cloneButton.action = #selector(startClone)
        cancelButton.target = self
        cancelButton.action = #selector(cancel)
        transport.target = self
        transport.action = #selector(transportChanged)
        transport.selectedSegment = settings.clonesOverSSH ? 1 : 0
        picker?.onPick = { [weak self] _ in self?.fillPickedURL() }
        picker?.onListShown = { [weak self] shown in
            self?.cloneButton.keyEquivalent = shown ? "" : "\r"
            self?.cancelButton.keyEquivalent = shown ? "" : "\u{1b}"
        }
        window.onCancel = { [weak self] in self?.cancel() }
        window.onReturn = { [weak self] in self?.startClone() }
        if let pasted = pasteboard.string()?.trimmingCharacters(in: .whitespacesAndNewlines), CloneSource.isCloneable(pasted) {
            urlField.stringValue = pasted
        }
        update()
    }

    func run(on parent: NSWindow) async -> FilePath? {
        fitWindow()
        if let loadRepositories, let picker {
            searchTask = Task { [weak self] in
                do {
                    picker.show(try await loadRepositories())
                } catch is CancellationError {
                } catch {
                    self?.trace.note("clone", "repository list failed: \(error)")
                    picker.showFailure()
                }
            }
        }
        let response = await window.runSheet(on: parent)
        searchTask?.cancel()
        if let cloneTask {
            cloneTask.cancel()
            await cloneTask.value
        }
        return response == .OK ? clonedPath : nil
    }

    private func finishCloning(at path: FilePath) {
        clonedPath = path
        window.endSheet(with: .OK)
    }

    // MARK: - Layout

    private func build() {
        let title = NSTextField(labelWithString: String(localized: "clone.sheet.title", defaultValue: "Clone Repository", bundle: .module))
        title.font = Theme.title
        urlField.setAccessibilityIdentifier("clone.url")
        destinationField.setAccessibilityIdentifier("clone.destination")
        cloneButton.setAccessibilityIdentifier("clone.submit")
        for input in [urlInput, destinationInput] {
            input.onChange = { [weak self] _ in self?.update() }
        }
        warning.font = Theme.caption
        warning.textColor = Theme.persimmon
        warning.isHidden = true
        progressBar.heightAnchor.constraint(equalToConstant: M.barHeight).isActive = true
        progressLabel.font = Theme.captionDigits
        progressLabel.textColor = Theme.inkMuted
        let progress = NSStackView(views: [progressBar, progressLabel])
        progress.orientation = .vertical
        progress.alignment = .leading
        progress.spacing = Theme.ActionSheet.labelSpacing
        progress.isHidden = true
        progressRow = progress
        failure.orientation = .vertical
        failure.alignment = .leading
        failure.spacing = Theme.ActionSheet.labelSpacing
        failure.isHidden = true
        cloneButton.keyEquivalent = "\r"
        cloneButton.bezelColor = Theme.moss
        cancelButton.keyEquivalent = "\u{1b}"
        let buttons = NSStackView(views: [NSView(), cancelButton, cloneButton])
        buttons.spacing = Theme.Space.s
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Theme.ActionSheet.rowSpacing
        stack.edgeInsets = NSEdgeInsets(top: M.padding, left: M.padding, bottom: M.padding, right: M.padding)
        stack.addArrangedSubview(title)
        stack.setCustomSpacing(M.sectionGap, after: title)
        if let picker {
            stack.addArrangedSubview(row(LocalizedStringResource("clone.sheet.repository", defaultValue: "GitHub", bundle: .module, comment: "Label of the clone sheet's search through the signed-in account's repositories."), picker.input))
            transport.controlSize = .large
            transport.setAccessibilityIdentifier("clone.transport")
            let urlRow = NSStackView(views: [urlInput, transport])
            urlRow.spacing = Theme.ActionSheet.labelSpacing
            urlInput.setContentHuggingPriority(.defaultLow, for: .horizontal)
            stack.addArrangedSubview(row(LocalizedStringResource("clone.sheet.url", defaultValue: "URL", bundle: .module), urlRow))
        } else {
            stack.addArrangedSubview(row(LocalizedStringResource("clone.sheet.url", defaultValue: "URL", bundle: .module), urlInput))
        }
        stack.addArrangedSubview(row(LocalizedStringResource("clone.sheet.destination", defaultValue: "Destination", bundle: .module, comment: "Label of the clone sheet's folder field."), destinationInput))
        stack.addArrangedSubview(warning)
        optionsStack.orientation = .vertical
        optionsStack.alignment = .leading
        optionsStack.spacing = Theme.ActionSheet.rowSpacing
        optionsStack.addArrangedSubview(submodules)
        optionsStack.addArrangedSubview(shallow)
        let optionsTitle = NSTextField(labelWithString: String(localized: "clone.sheet.options", defaultValue: "Options", bundle: .module, comment: "Heading above the clone sheet's submodule and shallow-clone options."))
        optionsTitle.font = Theme.bodyStrong
        optionsStack.insertArrangedSubview(optionsTitle, at: 0)
        // The gap sits inside the group: spacing after the warning above would vanish while the warning is hidden.
        optionsStack.edgeInsets = NSEdgeInsets(top: M.optionsGap - Theme.ActionSheet.rowSpacing, left: 0, bottom: 0, right: 0)
        stack.addArrangedSubview(optionsStack)
        stack.setCustomSpacing(M.sectionGap, after: optionsStack)
        stack.addArrangedSubview(progress)
        stack.addArrangedSubview(failure)
        stack.addArrangedSubview(buttons)
        let fieldWidth = M.width - 2 * M.padding
        for view in [warning, progress, progressBar, failure, buttons] as [NSView] {
            view.widthAnchor.constraint(equalToConstant: fieldWidth).isActive = true
        }
        warning.preferredMaxLayoutWidth = fieldWidth
        window.contentView = stack
        window.initialFirstResponder = urlField
    }

    /// Over SSH or HTTPS: the choice is kept for the next clone and applies to the repository already picked.
    @objc private func transportChanged() {
        settings.clonesOverSSH = transport.selectedSegment == 1
        fillPickedURL()
    }

    private func fillPickedURL() {
        guard let repository = picker?.picked else { return }
        urlField.stringValue = settings.clonesOverSSH ? repository.sshURL : repository.cloneURL
        update()
    }

    private func row(_ label: LocalizedStringResource, _ control: NSView) -> NSView {
        SheetSupport.captionRow(label, control: control, width: M.width - 2 * M.padding)
    }

    // MARK: - Presentation

    /// While git runs the form is locked; only Cancel stays, and it stops git.
    private func showRunning(_ running: Bool) {
        for control in [urlField, destinationField, submodules, shallow, cloneButton, transport] as [NSControl] { control.isEnabled = !running }
        picker?.input.field.isEnabled = !running
        progressRow?.isHidden = !running
        if running {
            failure.isHidden = true
            progressBar.fraction = 0
            progressLabel.stringValue = String(localized: "clone.progress.connecting", defaultValue: "Connecting…", bundle: .module)
        }
        fitWindow()
    }

    private func show(_ progress: TransferProgress) {
        progressBar.fraction = progress.fraction
        let completed = progress.completed.formatted(.number.locale(AppLanguage.locale))
        let total = progress.total.formatted(.number.locale(AppLanguage.locale))
        progressLabel.stringValue = String(localized: "clone.progress.phase", defaultValue: "\(Self.title(of: progress.phase)): \(completed) of \(total)", bundle: .module, comment: "Clone progress: the phase, then objects done and all objects.")
    }

    private func showWarning(_ text: String?) {
        warning.stringValue = text ?? ""
        guard warning.isHidden != (text == nil) else { return }
        warning.isHidden = text == nil
        fitWindow()
    }

    private func showFailure(_ error: Error) {
        failure.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let summary = NSTextField(wrappingLabelWithString: "")
        summary.font = Theme.body
        summary.textColor = Theme.persimmon
        summary.preferredMaxLayoutWidth = M.width - 2 * M.padding
        failure.addArrangedSubview(summary)
        if let gitError = error as? GitError {
            summary.setText(gitError.summary)
            if let output = gitError.details {
                let view = FailureDetailsView(details: output, width: M.width - 2 * M.padding, pasteboard: pasteboard)
                view.onToggle = { [weak self] in self?.fitWindow() }
                failure.addArrangedSubview(view)
            }
        } else {
            summary.setText(RefString(verbatim: error.localizedDescription))
        }
        failure.isHidden = false
        fitWindow()
    }

    private func fitWindow() {
        stack.layoutSubtreeIfNeeded()
        let size = NSSize(width: M.width, height: max(stack.fittingSize.height, M.minimumHeight))
        // A sheet hangs from its top edge, so it grows and shrinks downwards instead of moving.
        var frame = window.frameRect(forContentRect: NSRect(origin: .zero, size: size))
        frame.origin = NSPoint(x: window.frame.minX, y: window.frame.maxY - frame.height)
        window.setFrame(frame, display: true)
    }

    private static func title(of phase: TransferProgress.Phase) -> String {
        switch phase {
        case .counting: String(localized: "clone.progress.counting", defaultValue: "Counting objects", bundle: .module)
        case .compressing: String(localized: "clone.progress.compressing", defaultValue: "Compressing objects", bundle: .module)
        case .receiving: String(localized: "clone.progress.receiving", defaultValue: "Receiving objects", bundle: .module)
        case .resolving: String(localized: "clone.progress.resolving", defaultValue: "Resolving deltas", bundle: .module)
        case .updatingFiles: String(localized: "clone.progress.checkingOut", defaultValue: "Checking out files", bundle: .module)
        }
    }

    // MARK: - Form

    private var destinationBase: FilePath {
        settings.repositoryFolders.first ?? FilePath(FileManager.default.homeDirectoryForCurrentUser.path)
    }

    private var sourceURL: String { urlField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var destination: FilePath { FilePath(expandingTilde: destinationField.stringValue.trimmingCharacters(in: .whitespaces)) }

    /// Follows the URL with the destination and checks the folder after every change.
    private func update() {
        let current = destinationField.stringValue
        if current.isEmpty || current == suggestedDestination {
            let name = CloneSource.repositoryName(of: sourceURL) ?? ""
            let suggestion = name.isEmpty ? "" : destinationBase.appending(name).abbreviated
            destinationField.stringValue = suggestion
            suggestedDestination = suggestion
        }
        let problem = destinationProblem
        showWarning(problem)
        cloneButton.isEnabled = !sourceURL.isEmpty && !destination.isEmpty && problem == nil
    }

    /// git clones only into a folder that is missing or empty; saying so before it runs spares a failure.
    private var destinationProblem: String? {
        guard !destination.isEmpty else { return nil }
        switch FolderDestination.at(destination) {
        case .missing, .emptyFolder: return nil
        case .unreadableFolder: return String(localized: "clone.destination.unreadable", defaultValue: "The folder can't be read.", bundle: .module)
        case .file: return String(localized: "clone.destination.fileInTheWay", defaultValue: "A file is in the way at this path.", bundle: .module)
        case .occupiedFolder: return String(localized: "clone.destination.notEmpty", defaultValue: "The folder already exists and isn't empty.", bundle: .module)
        }
    }

    private var options: CloneOptions {
        return CloneOptions(recurseSubmodules: submodules.state == .on, shallow: shallow.state == .on)
    }

    @objc private func chooseDestination() {
        let current = URL(fileURLWithPath: (destination.isEmpty ? destinationBase : destination).string)
        let title = String(localized: "clone.destination.panelTitle", defaultValue: "Clone Destination", bundle: .module)
        SheetSupport.chooseFolder(title: title, directory: current.deletingLastPathComponent(), name: current.lastPathComponent, on: window) { [weak self] url in
            self?.destinationField.stringValue = (url.path as NSString).abbreviatingWithTildeInPath
            self?.update()
        }
    }

    // MARK: - Clone

    @objc private func startClone() {
        guard cloneTask == nil, cloneButton.isEnabled else { return }
        let url = sourceURL
        let destination = destination
        let options = options
        let clone = CloneUseCase(gitPath: settings.gitExecutable, trace: trace)
        attempt += 1
        let currentAttempt = attempt
        showRunning(true)
        cloneTask = Task { [weak self] in
            do {
                try await clone.run(url: url, to: destination, options: options) { progress in
                    Task { @MainActor in
                        guard let self, self.cloneTask != nil, self.attempt == currentAttempt else { return }
                        self.show(progress)
                    }
                }
                self?.cloneTask = nil
                self?.finishCloning(at: destination)
            } catch is CancellationError {
                self?.cloneTask = nil
                self?.window.endSheet(with: .cancel)
            } catch {
                guard let self else { return }
                cloneTask = nil
                showRunning(false)
                showFailure(error)
                update()
            }
        }
    }

    /// Cancel stops git and waits for its cleanup before dismissing the sheet.
    @objc private func cancel() {
        if let cloneTask {
            trace.note("clone", "cancelling")
            cloneTask.cancel()
            return
        }
        window.endSheet(with: .cancel)
    }

    /// A thin bar that shows the share of the current phase at once, without the system bar's easing.
    private final class ProgressBar: NSView {
        var fraction: Double = 0 { didSet { needsDisplay = true } }

        override func draw(_ dirtyRect: NSRect) {
            let radius = bounds.height / 2
            Theme.hairline.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
            let filled = CGRect(x: 0, y: 0, width: max(bounds.width * min(max(fraction, 0), 1), bounds.height), height: bounds.height)
            Theme.moss.setFill()
            NSBezierPath(roundedRect: filled, xRadius: radius, yRadius: radius).fill()
        }
    }
}
