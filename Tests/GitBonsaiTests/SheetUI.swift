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

    /// The first view of `type` anywhere below `view`.
    static func first<T: NSView>(_ type: T.Type, in view: NSView) throws -> T {
        try XCTUnwrap(descendants(of: view).lazy.compactMap { $0 as? T }.first, "Missing \(type)")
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

extension FileListView {
    /// The table row that shows a folder under `name`, searched from the header of the section at `section` on; nil while it is hidden in a collapsed one.
    func row(ofFolder name: String, inSection section: Int) -> Int? {
        guard let table = subviews.lazy.compactMap({ $0 as? FileTable }).first else { return nil }
        var header = -1
        for row in 0..<table.numberOfRows {
            let cell = table.view(atColumn: 0, row: row, makeIfNecessary: true)
            if cell is FileSectionHeaderView { header += 1 }
            if header == section, (cell as? FolderRowView)?.model.name == name { return row }
        }
        return nil
    }
}

/// The open merge window, nil once it is closed.
@MainActor var shownMergeWindow: MergeWindowController? {
    NSApp.windows.lazy.filter(\.isVisible).compactMap { $0.windowController as? MergeWindowController }.first
}
