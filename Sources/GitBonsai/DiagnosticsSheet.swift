import AppKit
import SwiftUI

/// Asks before "Export diagnostics…" writes anything: what the file contains, and whether names are replaced with placeholders.
@MainActor
final class DiagnosticsSheet {
    /// Whether to replace names, or nil when the user cancelled.
    private var answer: Bool?
    private let window: SheetWindow
    private let state = State()

    @Observable
    @MainActor
    final class State {
        fileprivate var replaceNames = true
    }

    init() {
        window = SheetWindow(contentRect: NSRect(origin: .zero, size: NSSize(width: Theme.Diagnostics.width, height: Theme.Diagnostics.width)), styleMask: [.titled, .docModalWindow], backing: .buffered, defer: false)
        let host = NSHostingController(rootView: DiagnosticsSheetView(state: state, cancel: { [weak self] in self?.finish(nil) }, export: { [weak self] in self?.finish(self?.state.replaceNames) }))
        host.sizingOptions = .preferredContentSize
        window.contentViewController = host
        window.onCancel = { [weak self] in self?.finish(nil) }
        window.onReturn = { [weak self] in self?.finish(self?.state.replaceNames) }
    }

    func run(on parent: NSWindow) async -> Bool? {
        window.fitSheetToContent()
        _ = await window.runSheet(on: parent)
        return answer
    }

    private func finish(_ replaceNames: Bool?) {
        answer = replaceNames
        window.endSheet(with: replaceNames == nil ? .cancel : .OK)
    }
}

private struct DiagnosticsSheetView: View {
    @Bindable var state: DiagnosticsSheet.State
    let cancel: () -> Void
    let export: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Diagnostics.spacing) {
            Text(LocalizedStringResource("diagnostics.export.title", defaultValue: "Export diagnostics", bundle: .module))
                .font(.themeTitle)
                .foregroundStyle(.ink)
            Text(LocalizedStringResource("diagnostics.export.info", defaultValue: "GitBonsai writes a zip file you can attach to a bug report. Nothing is sent anywhere. It contains:", bundle: .module))
                .font(.themeBody)
                .foregroundStyle(.ink)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: Theme.Diagnostics.listSpacing) {
                item(LocalizedStringResource("diagnostics.export.log", defaultValue: "GitBonsai's log of the last hour: commands, git calls, loads and failures. Paths, names and messages appear as <private> unless this Mac logs private data.", bundle: .module))
                item(LocalizedStringResource("diagnostics.export.versions", defaultValue: "The versions of GitBonsai, macOS and git", bundle: .module))
                item(LocalizedStringResource("diagnostics.export.settings", defaultValue: "Settings that identify no one, such as the fetch interval; no paths, accounts or license name", bundle: .module))
            }
            Toggle(isOn: $state.replaceNames) {
                Text(LocalizedStringResource("diagnostics.export.replaceNames", defaultValue: "Replace repository paths and branch names with placeholders", bundle: .module))
                    .font(.themeBody)
            }
            .toggleStyle(.checkbox)
            .accessibilityIdentifier("diagnostics.replaceNames")
            HStack {
                Spacer()
                Button(role: .cancel, action: cancel) {
                    Text(LocalizedStringResource("common.cancel", defaultValue: "Cancel", bundle: .module))
                }
                .keyboardShortcut(.cancelAction)
                Button(action: export) {
                    Text(LocalizedStringResource("diagnostics.export.confirm", defaultValue: "Export…", bundle: .module))
                }
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("diagnostics.export")
            }
        }
        .padding(Theme.Diagnostics.padding)
        .frame(width: Theme.Diagnostics.width, alignment: .leading)
    }

    private func item(_ text: LocalizedStringResource) -> some View {
        Label {
            Text(text).font(.themeBody).foregroundStyle(.ink).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "checkmark").foregroundStyle(.moss)
        }
    }
}
