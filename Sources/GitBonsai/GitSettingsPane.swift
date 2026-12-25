import GitBonsaiCore
import System
import GitEngine
import SwiftUI

/// Git: which git binary the app runs, with its version and a warning when it is too old.
struct GitSettingsPane: View {
    private enum Status {
        case checking
        case found(GitVersion, path: FilePath)
        case tooOld(GitVersion)
        case notGit
        case notExecutable(String)
    }

    @Environment(SettingsModel.self) private var model
    @State private var text = ""
    @State private var status = Status.checking
    /// Kept while another git is checked, so the list does not flicker.
    @State private var missingFeatures: [GitFeature] = []
    @State private var choosing = false
    @FocusState private var editing: Bool

    var body: some View {
        Section {
            LabeledContent {
                HStack(spacing: Theme.Settings.columnSpacing) {
                    TextField(text: $text, prompt: Text(verbatim: GitRunner.automaticGitPath())) { Text(Self.programLabel) }
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .multilineTextAlignment(.leading)
                        .focused($editing)
                        .onSubmit(commit)
                        .frame(width: Theme.Settings.pathFieldWidth)
                    Button {
                        choosing = true
                    } label: {
                        Text(LocalizedStringResource("settings.git.choose", defaultValue: "Select…", bundle: .module, comment: "Opens a panel to choose the git program."))
                    }
                }
            } label: {
                Text(Self.programLabel)
            }
            // One line, so the section keeps its height while the message changes; long paths are shortened in the middle.
            statusLine
                .lineLimit(1)
                .truncationMode(.middle)
                .accessibilityIdentifier("settings.git.status")
            if !missingFeatures.isEmpty { missingFeatureList }
        } footer: {
            SettingsCaption(LocalizedStringResource("settings.git.program.caption", defaultValue: "Leave empty to find git automatically. Applies to repositories opened afterwards.", bundle: .module))
        }
        .onAppear { text = model.gitPath }
        .onChange(of: editing) { _, isEditing in if !isEditing { commit() } }
        // Closing the window or switching panes takes the field away without a focus change.
        .onDisappear { if text.trimmingCharacters(in: .whitespaces) != model.gitPath { commit() } }
        // Asks the git the app would run now for its version, again whenever the setting changes.
        .task(id: model.gitPath) { await checkVersion() }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.item]) { result in
            guard case .success(let url) = result else { return }
            text = url.path
            commit()
        }
        .fileDialogDefaultDirectory(URL(fileURLWithPath: model.gitExecutable.removingLastComponent().string))
        .fileDialogConfirmationLabel(Text(LocalizedStringResource("settings.git.panelPrompt", defaultValue: "Select", bundle: .module, comment: "The open panel's confirm button for the git program.")))
    }

    private static let programLabel = LocalizedStringResource("settings.git.program.label", defaultValue: "Git program", bundle: .module, comment: "Label of the git binary path.")

    private var missingFeatureList: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            Text(LocalizedStringResource("settings.git.missingFeatures", defaultValue: "Not available with this git:", bundle: .module, comment: "Heading of the list of features the selected git program is too old for."))
            ForEach(missingFeatures, id: \.self) { feature in
                LabeledContent {
                    Text(LocalizedStringResource("settings.git.neededVersion", defaultValue: "needs git \(feature.minimumVersion.release)", bundle: .module, comment: "Beside a feature: the first git version that has it."))
                } label: {
                    Text(feature.title).foregroundStyle(.inkMuted)
                }
            }
        }
        .font(.themeCaption)
        .foregroundStyle(.inkMuted)
        .accessibilityIdentifier("settings.git.missingFeatures")
    }

    @ViewBuilder private var statusLine: some View {
        switch status {
        case .checking:
            Text(LocalizedStringResource("settings.git.checking", defaultValue: "Checking git…", bundle: .module)).font(.themeCaption).foregroundStyle(.inkMuted)
        case .found(let version, let path):
            let found = version.description
            Text(LocalizedStringResource("settings.git.found", defaultValue: "git \(found) at \(path.string)", bundle: .module, comment: "The git version and the path of the git program.")).font(.themeCaption).foregroundStyle(.inkMuted)
        case .tooOld(let version):
            let found = version.description
            let minimum = GitVersion.minimumSupported.release
            Text(LocalizedStringResource("settings.git.tooOld", defaultValue: "git \(found) is too old. GitBonsai needs git \(minimum) or later.", bundle: .module)).font(.themeCaption).foregroundStyle(.ochre)
        case .notGit:
            Text(LocalizedStringResource("settings.git.notGit", defaultValue: "This program doesn't identify itself as git.", bundle: .module)).font(.themeCaption).foregroundStyle(.persimmon)
        case .notExecutable(let path):
            Text(LocalizedStringResource("settings.git.noExecutable", defaultValue: "There is no executable at “\(path)”. Not applied.", bundle: .module)).font(.themeCaption).foregroundStyle(.persimmon)
        }
    }

    private func commit() {
        let path = text.trimmingCharacters(in: .whitespaces)
        guard path.isEmpty || FileManager.default.isExecutableFile(atPath: path) else {
            status = .notExecutable(path)
            return
        }
        if path == model.gitPath {
            Task { await checkVersion() }
        } else {
            model.gitPath = path
        }
    }

    private func checkVersion() async {
        let path = model.gitExecutable
        status = .checking
        let result: Status
        var missing: [GitFeature] = []
        do {
            let version = try await GitRunner.version(ofGitAt: path)
            result = version < .minimumSupported ? .tooOld(version) : .found(version, path: path)
            missing = version.missingFeatures
        } catch {
            result = .notGit
        }
        guard !Task.isCancelled else { return }
        status = result
        missingFeatures = missing
    }
}

extension GitFeature {
    /// What the user misses without it.
    var title: LocalizedStringResource {
        switch self {
        case .cherryPickDropsEmpty: LocalizedStringResource("settings.git.feature.cherryPickDropsEmpty", defaultValue: "Cherry-pick skips a commit whose changes are already there", bundle: .module)
        }
    }
}
