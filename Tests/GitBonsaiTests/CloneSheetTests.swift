import GitBonsaiTestSupport
import AppKit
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
        let sheet = CloneSheet(settings: settings, pasteboard: pasteboard, trace: TraceSink(subsystem: "app.gitbonsai.tests"))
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
        let urlChanged = Notification(name: NSControl.textDidChangeNotification, object: urlField)
        urlField.stringValue = missing
        destinationField.stringValue = destination.string
        urlField.delegate?.controlTextDidChange?(urlChanged)

        cloneButton.performClick(nil)
        try await waitUntil {
            self.descendants(of: content).contains { $0 is FailureDetailsView && !$0.isHiddenOrHasHiddenAncestor }
        }
        XCTAssertTrue(parent.attachedSheet === window)
        XCTAssertEqual(urlField.stringValue, missing)
        XCTAssertEqual(destinationField.stringValue, destination.string)

        urlField.stringValue = source.path
        urlField.delegate?.controlTextDidChange?(urlChanged)
        cloneButton.performClick(nil)
        try await waitUntil { parent.attachedSheet == nil }

        let clonedPath = await result.value
        XCTAssertEqual(clonedPath, destination)
        XCTAssertEqual(try source.git("-C", destination.string, "rev-parse", "HEAD"), head.rawValue)
    }

    private func descendants(of view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }
}
