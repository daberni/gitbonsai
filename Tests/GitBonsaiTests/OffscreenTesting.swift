import AppKit
import XCTest

/// Keeps the test process in the background: it never becomes the active app, and the windows the tests put on screen lie outside every display, so nothing takes the keyboard from whoever works at the machine.
@MainActor
enum OffscreenTesting {
    /// Tests that must show a window on screen and take the focus.
    nonisolated static let onScreenTests: Set<String> = ["-[ReadmeScreenshotTests testMainWindow]"]

    /// Prepares the process once; every window a test creates comes through here.
    static let prepared: Void = {
        // A bare test executable turns into a regular app the first time it orders a window in, and AppKit then activates it; an accessory app has no Dock icon and is not activated by its windows.
        NSApplication.shared.setActivationPolicy(.accessory)
        XCTestObservationCenter.shared.addTestObserver(Guard())
        // The test running now started before the guard was added; its windows are hidden too, though only later tests fail on a window shown.
        checking = true
        // The notification centre does not retain its observers.
        windowObserver = WindowObserver()
        for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didMoveNotification, NSWindow.didResizeNotification, NSWindow.didChangeScreenNotification, NSWindow.didBecomeKeyNotification, NSWindow.willBeginSheetNotification] {
            NotificationCenter.default.addObserver(windowObserver!, selector: #selector(WindowObserver.windowChanged(_:)), name: name, object: nil)
        }
    }()

    /// An origin to the right of every display, where an ordered-in window stays invisible.
    static var origin: CGPoint {
        let screens = NSScreen.screens.map(\.frame).reduce(CGRect.null) { $0.union($1) }
        return CGPoint(x: (screens.isNull ? 0 : screens.maxX) + 10_000, y: 0)
    }

    /// Windows the window server shows on a display for this process; it sees what AppKit hides, such as the glass windows of a sheet.
    static func windowsOnScreen() -> [String] {
        let screens = NSScreen.screens.map(\.frame)
        let mainHeight = screens.first?.height ?? 0
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.compactMap { info in
            guard info[kCGWindowOwnerPID as String] as? pid_t == getpid(), (info[kCGWindowAlpha as String] as? Double ?? 0) > 0 else { return nil }
            guard let bounds = (info[kCGWindowBounds as String]).flatMap({ CGRect(dictionaryRepresentation: $0 as! CFDictionary) }), !bounds.isEmpty else { return nil }
            // The window server counts from the top of the main display, AppKit from its bottom.
            let frame = CGRect(x: bounds.minX, y: mainHeight - bounds.maxY, width: bounds.width, height: bounds.height)
            guard screens.contains(where: { $0.intersects(frame) }) else { return nil }
            let number = info[kCGWindowNumber as String] as? Int ?? 0
            let window = NSApp.window(withWindowNumber: number)
            return "\(window.map { String(describing: type(of: $0)) } ?? "window") '\(window?.title ?? "")' at \(frame)"
        }
    }

    /// Windows seen on a display during the current test; a sheet is gone again by teardown, so the window server is asked whenever a window moves, resizes or becomes visible.
    private static var shown: Set<String> = []
    private static var checking = false
    private static var windowObserver: WindowObserver?

    @MainActor private final class WindowObserver: NSObject {
        @objc func windowChanged(_ notification: Notification) {
            guard OffscreenTesting.checking, let window = notification.object as? NSWindow else { return }
            // AppKit slides a sheet and its parent onto a display and places the windows that app code opens there itself; a transparent window shows nothing there and lets clicks through. A window turns transparent with the first notification it sends, before the window server draws it.
            window.alphaValue = 0
            OffscreenTesting.shown.formUnion(OffscreenTesting.windowsOnScreen())
        }
    }

    /// Fails the test that shows a window on a display at any moment, sheets and alerts included, or makes the app active.
    private final class Guard: NSObject, XCTestObservation {
        func testCaseWillStart(_ testCase: XCTestCase) {
            let checked = !OffscreenTesting.onScreenTests.contains(testCase.name)
            MainActor.assumeIsolated {
                OffscreenTesting.shown = []
                OffscreenTesting.checking = checked
            }
            guard checked else { return }
            testCase.addTeardownBlock { @MainActor in
                OffscreenTesting.shown.formUnion(OffscreenTesting.windowsOnScreen())
                XCTAssertFalse(NSApplication.shared.isActive, "The test made the app active")
                XCTAssertTrue(OffscreenTesting.shown.isEmpty, "The test showed windows on screen: \(OffscreenTesting.shown.sorted())")
                OffscreenTesting.checking = false
            }
        }
    }
}

/// A test window that keeps the frame it is given instead of being moved onto a display when it is ordered in.
final class OffscreenWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}
