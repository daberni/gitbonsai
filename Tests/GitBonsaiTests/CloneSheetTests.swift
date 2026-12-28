import GitBonsaiTestSupport
import AppKit
import Hosting
import System
import XCTest
@testable import GitBonsai
@testable import GitBonsaiCore

@MainActor
final class CloneSheetTests: XCTestCase {
    func testFailedCloneKeepsTheFormOpenForRetry() async throws {
        let source = try FixtureRepo(name: "clone-sheet")
        defer { source.remove() }
        let head = try source.commit("initial")
        let destination = FilePath(source.path).appending("cloned")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "app.gitbonsai.tests.clone.\(UUID().uuidString)"))
        let settings = AppSettings(persistence: Persistence(defaults: defaults))
        let pasteboard = Pasteboard(pasteboard: NSPasteboard.withUniqueName())
        let sheet = CloneSheet(settings: settings, pasteboard: pasteboard, trace: TraceSink(subsystem: "app.gitbonsai.tests"), repositories: nil)
        let parent = Snapshot.window(for: NSView(), size: Theme.Window.defaultSize, appearance: .aqua)
        defer { parent.close() }

        let missing = FilePath(source.path).appending("missing").string
        let result = Task { await sheet.run(on: parent) }
        defer { parent.attachedSheet?.cancelOperation(nil) }

        try await waitUntil { parent.attachedSheet != nil }
        let window = try XCTUnwrap(parent.attachedSheet)
        let content = try XCTUnwrap(window.contentView)
        let views = descendants(of: content)
        let urlField = try XCTUnwrap(views.first { $0.accessibilityIdentifier() == "clone.url" } as? NSTextField)
        let destinationField = try XCTUnwrap(views.first { $0.accessibilityIdentifier() == "clone.destination" } as? NSTextField)
        let cloneButton = try XCTUnwrap(views.first { $0.accessibilityIdentifier() == "clone.submit" } as? NSButton)
        urlField.stringValue = missing
        destinationField.stringValue = destination.string
        urlField.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: urlField))

        cloneButton.performClick(nil)
        try await waitUntil {
            self.descendants(of: content).contains { $0 is FailureDetailsView && !$0.isHiddenOrHasHiddenAncestor }
        }
        XCTAssertTrue(parent.attachedSheet === window)
        XCTAssertEqual(urlField.stringValue, missing)
        XCTAssertEqual(destinationField.stringValue, destination.string)

        urlField.stringValue = source.path
        urlField.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: urlField))
        cloneButton.performClick(nil)
        try await waitUntil { parent.attachedSheet == nil }

        let clonedPath = await result.value
        XCTAssertEqual(clonedPath, destination)
        XCTAssertEqual(try source.git("-C", destination.string, "rev-parse", "HEAD"), head.rawValue)
    }

    /// Also records the sheet with the search open, light and dark.
    func testPickingASearchedRepositoryFillsTheURLAndDestination() async throws {
        let listed = [
            RemoteRepository(owner: "acme", name: "web", cloneURL: "https://github.com/acme/web.git", sshURL: "git@github.com:acme/web.git", isPrivate: false, summary: nil),
            RemoteRepository(owner: "acme", name: "bonsai-app", cloneURL: "https://github.com/acme/bonsai-app.git", sshURL: "git@github.com:acme/bonsai-app.git", isPrivate: true, summary: "The app"),
            RemoteRepository(owner: "me", name: "bonsai-notes", cloneURL: "https://github.com/me/bonsai-notes.git", sshURL: "git@github.com:me/bonsai-notes.git", isPrivate: false, summary: nil),
        ]
        for (name, look) in [("light", NSAppearance.Name.aqua), ("dark", NSAppearance.Name.darkAqua)] {
            let defaults = try XCTUnwrap(UserDefaults(suiteName: "app.gitbonsai.tests.clone.\(UUID().uuidString)"))
            let settings = AppSettings(persistence: Persistence(defaults: defaults))
            settings.repositoryFolders = [FilePath("/tmp/gitbonsai-clone-search")]
            let pasteboard = Pasteboard(pasteboard: NSPasteboard.withUniqueName())
            let sheet = CloneSheet(settings: settings, pasteboard: pasteboard, trace: TraceSink(subsystem: "app.gitbonsai.tests"), repositories: { listed })
            let parent = Snapshot.window(for: NSView(), size: Theme.Window.defaultSize, appearance: look)
            let result = Task { await sheet.run(on: parent) }

            try await waitUntil { parent.attachedSheet != nil }
            let window = try XCTUnwrap(parent.attachedSheet)
            let content = try XCTUnwrap(window.contentView)
            let views = descendants(of: content)
            let picker = try XCTUnwrap(sheet.picker)
            let urlField = try XCTUnwrap(views.first { $0.accessibilityIdentifier() == "clone.url" } as? NSTextField)
            let destinationField = try XCTUnwrap(views.first { $0.accessibilityIdentifier() == "clone.destination" } as? NSTextField)
            try await waitUntil { picker.table.numberOfRows == 3 }

            picker.input.stringValue = "bons"
            picker.input.onChange?("bons")
            XCTAssertEqual(picker.table.numberOfRows, 2)
            _ = picker.input.onCommand?(#selector(NSResponder.insertNewline(_:)))

            XCTAssertEqual(picker.input.stringValue, "acme/bonsai-app")
            XCTAssertEqual(urlField.stringValue, "https://github.com/acme/bonsai-app.git")
            XCTAssertEqual(destinationField.stringValue, "/tmp/gitbonsai-clone-search/bonsai-app")
            let transport = try XCTUnwrap(views.first { $0.accessibilityIdentifier() == "clone.transport" } as? NSSegmentedControl)
            transport.selectedSegment = 1
            transport.sendAction(transport.action, to: transport.target)
            XCTAssertEqual(urlField.stringValue, "git@github.com:acme/bonsai-app.git")
            XCTAssertTrue(settings.clonesOverSSH)
            transport.selectedSegment = 0
            transport.sendAction(transport.action, to: transport.target)
            try Snapshot.assert(sheet: window, named: "clone-search-\(name)")
            window.cancelOperation(nil)
            _ = await result.value
            parent.close()
        }
    }

    private func descendants(of view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }
}
