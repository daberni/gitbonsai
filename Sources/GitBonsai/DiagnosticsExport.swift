import AppKit
import GitBonsaiCore
import GitEngine

/// Help → "Export diagnostics…": asks, picks a place and writes the zip there.
@MainActor
struct DiagnosticsExport {
    /// The names the placeholders replace: every path and ref of the open tabs, and the recent repositories.
    struct Names {
        var repositoryPaths: [String] = []
        var refNames: [String] = []
    }

    let settings: AppSettings

    func run(on window: NSWindow, names: Names) async {
        guard let replaceNames = await DiagnosticsSheet().run(on: window) else { return }
        let title = String(localized: "diagnostics.export.title", defaultValue: "Export diagnostics", bundle: .module)
        guard let url = await SheetSupport.chooseFile(title: title, name: Self.fileName(at: Date()), on: window) else { return }
        Log.command.info("exportDiagnostics, placeholders \(replaceNames, privacy: .public)")
        let info = await info()
        let redactor = replaceNames ? DiagnosticsRedactor(repositoryPaths: names.repositoryPaths, refNames: names.refNames) : nil
        do {
            try await Task.detached {
                let log = try DiagnosticsArchive.logLines(since: Date().addingTimeInterval(-3600)).joined(separator: "\n")
                let files = [
                    DiagnosticsArchive.logFileName: log,
                    DiagnosticsArchive.infoFileName: info,
                ]
                try DiagnosticsArchive.write(files.mapValues { redactor?.redact($0) ?? $0 }, to: url)
            }.value
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            Log.failure.error("diagnostics export failed: \(Log.kind(of: error), privacy: .public) \(String(describing: error), privacy: .private)")
            let alert = NSAlert(error: error)
            _ = await alert.beginSheetModal(for: window)
        }
    }

    private static func fileName(at date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return "GitBonsai-Diagnostics-\(formatter.string(from: date)).zip"
    }

    private func info() async -> String {
        let bundle = Bundle.main
        let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "development build"
        let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "-"
        let gitPath = settings.gitExecutable
        let gitVersion = (try? await GitRunner.version(ofGitAt: gitPath)).map(\.description) ?? "unknown"
        var lines = [
            "GitBonsai \(version) (\(build))",
            "macOS \(ProcessInfo.processInfo.operatingSystemVersionString)",
            "git \(gitVersion) at \(gitPath.string)",
            "Language \(Locale.preferredLanguages.first ?? "-")",
            "",
            "Settings:",
        ]
        lines += settings.diagnosticSummary.map { "  \($0.key) = \($0.value)" }
        return lines.joined(separator: "\n") + "\n"
    }
}
