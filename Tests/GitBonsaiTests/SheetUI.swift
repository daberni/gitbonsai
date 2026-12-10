import GitBonsaiTestSupport
import AppKit
import XCTest
@testable import GitBonsai

@MainActor
enum SheetUI {
    static func parent(for tab: TabFixture) -> NSWindow {
        Snapshot.window(for: tab.controller.view, size: Theme.Window.defaultSize, appearance: .aqua)
    }

    static func close(_ parent: NSWindow) {
        dismiss(on: parent)
        parent.close()
    }

    static func descendants(of view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }

    static func find<T: NSView>(_ type: T.Type, identifiedBy identifier: String, in window: NSWindow) -> T? {
        guard let content = window.contentView else { return nil }
        return descendants(of: content).compactMap { $0 as? T }.first { $0.accessibilityIdentifier() == identifier }
    }

    static func control<T: NSView>(_ type: T.Type, identifiedBy identifier: String, in window: NSWindow) throws -> T {
        try XCTUnwrap(find(type, identifiedBy: identifier, in: window), "Missing control \(identifier)")
    }

    static func presented(on parent: NSWindow) async throws -> NSWindow {
        try await waitUntil { parent.attachedSheet != nil }
        return try XCTUnwrap(parent.attachedSheet)
    }

    static func enter(_ text: String, in field: NSTextField) {
        field.stringValue = text
        field.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field))
    }

    static func dismiss(on parent: NSWindow) {
        if let sheet = parent.attachedSheet { parent.endSheet(sheet, returnCode: .cancel) }
    }
}
