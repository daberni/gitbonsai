import AppKit
import XCTest
@testable import GitBonsai
@testable import GitBonsaiCore

/// Renders views off screen in light and dark and compares them with reference PNGs in `Tests/__Snapshots__`, outside the test target, which stay on the machine and out of the repository.
/// A missing reference is recorded on the first run and compared on later ones; delete the folder to record anew after an intended change or an OS update. The references belong to the machine and OS build that recorded them (`machine.txt`); on another the comparison is skipped.
/// `GITBONSAI_RECORD_SNAPSHOTS=1 swift test --filter Snapshot` records all of them anew.
@MainActor
enum Snapshot {
    static let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("__Snapshots__", isDirectory: true)
    static var records: Bool { ProcessInfo.processInfo.environment["GITBONSAI_RECORD_SNAPSHOTS"] == "1" }

    /// The machine the references were recorded on.
    static var machine: String {
        let build = (try? String(contentsOf: URL(fileURLWithPath: "/System/Library/CoreServices/SystemVersion.plist"), encoding: .utf8)).flatMap { plist in
            plist.range(of: "<key>ProductBuildVersion</key>").flatMap { key in
                plist[key.upperBound...].range(of: "<string>").flatMap { open in
                    plist[open.upperBound...].range(of: "</string>").map { close in String(plist[open.upperBound..<close.lowerBound]) }
                }
            }
        } ?? "unknown"
        return "macOS \(build) @\(Int(NSScreen.main?.backingScaleFactor ?? 2))x"
    }

    /// A window of `size` in `appearance` holding `view`, placed outside every display so that ordering it in, or a sheet on it, shows nothing.
    static func window(for view: NSView, size: CGSize, appearance: NSAppearance.Name) -> NSWindow {
        OffscreenTesting.prepared
        let window = OffscreenWindow(contentRect: CGRect(origin: OffscreenTesting.origin, size: size), styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        // NSWindow's initializer moves the frame onto a display, and a sheet that opens slides its parent back onto one; a transparent window shows nothing and lets clicks through wherever it ends up.
        window.setFrameOrigin(OffscreenTesting.origin)
        window.alphaValue = 0
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        window.contentView = view
        window.layoutIfNeeded()
        return window
    }

    /// Compares `view` with the reference `name`. Text fields whose text matches `volatile` (load times and relative dates by default) are blanked first.
    /// A sheet's window with its frame view; the glass and vibrant text of sheets blend with what lies behind them, so the window background goes underneath.
    static func assert(sheet window: NSWindow, named name: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let view = try XCTUnwrap(window.contentView?.superview ?? window.contentView, file: file, line: line)
        view.layoutSubtreeIfNeeded()
        try assert(view, named: name, background: true, file: file, line: line)
    }

    static func assert(_ view: NSView, named name: String, volatile: String = #"\d+(\.\d+)? ms|\d+ \w+\.? ago|yesterday"#, background: Bool = false, file: StaticString = #filePath, line: UInt = #line) throws {
        let machineFile = directory.appendingPathComponent("machine.txt")
        let recorded = (try? String(contentsOf: machineFile, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        if !records, let recorded, recorded != machine { throw XCTSkip("snapshots were recorded on \(recorded), this is \(machine); delete \(directory.path) to record them here") }
        blank(view, matching: try Regex(volatile))
        view.window?.layoutIfNeeded()
        view.window?.displayIfNeeded()
        guard let rep = background ? renderOverBackground(view) : render(view), let png = rep.representation(using: .png, properties: [:]) else { return XCTFail("could not render \(name)", file: file, line: line) }
        let reference = directory.appendingPathComponent("\(name).png")
        guard !records, FileManager.default.fileExists(atPath: reference.path) else {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try png.write(to: reference)
            try machine.write(to: machineFile, atomically: true, encoding: .utf8)
            print("Recorded snapshot \(reference.path)")
            return
        }
        let referencePNG = try Data(contentsOf: reference)
        // The same pixels encode to the same bytes; counting pixels one by one takes seconds in a debug build.
        guard png != referencePNG else { return }
        let difference = differingPixels(png, referencePNG)
        guard difference.count > 0 else { return }
        let actual = FileManager.default.temporaryDirectory.appendingPathComponent("snapshot-\(name).png")
        try png.write(to: actual)
        XCTFail("\(name): \(difference.count) pixels differ in \(difference.bounds); rendered: \(actual.path)", file: file, line: line)
    }

    private static func blank(_ view: NSView, matching volatile: Regex<AnyRegexOutput>) {
        if let field = view as? NSTextField, field.stringValue.contains(volatile) { field.stringValue = field.stringValue.replacing(volatile, with: "—") }
        view.subviews.forEach { blank($0, matching: volatile) }
    }

    private static func differingPixels(_ a: Data, _ b: Data) -> (count: Int, bounds: CGRect) {
        guard let x = pixels(a), let y = pixels(b) else { return (1, .null) }
        guard x.width == y.width, x.height == y.height else { return (max(x.bytes.count, y.bytes.count) / 4, .null) }
        guard memcmp(x.bytes, y.bytes, x.bytes.count) != 0 else { return (0, .null) }
        var count = 0
        var bounds = CGRect.null
        for index in stride(from: 0, to: x.bytes.count, by: 4) where x.bytes[index..<index + 4] != y.bytes[index..<index + 4] {
            count += 1
            let pixel = index / 4
            bounds = bounds.union(CGRect(x: pixel % x.width, y: pixel / x.width, width: 1, height: 1))
        }
        return (count, bounds)
    }

    private static func pixels(_ data: Data) -> (width: Int, height: Int, bytes: [UInt8])? {
        guard let image = NSBitmapImageRep(data: data)?.cgImage else { return nil }
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        guard let context = CGContext(data: &bytes, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return (image.width, image.height, bytes)
    }

    private static func renderOverBackground(_ view: NSView) -> NSBitmapImageRep? {
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds), let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            NSColor.windowBackgroundColor.setFill()
            view.bounds.fill()
            NSGraphicsContext.restoreGraphicsState()
        }
        view.displayIgnoringOpacity(view.bounds, in: context)
        return rep
    }

    /// Renders the view as its own views draw it; a glass view's material comes only from the window server, so its content shows on the plain ground.
    /// A tinted glass view (the panels in dark) erases everything drawn before it when it is cached as part of a larger view, so each visible tinted glass view is cached on its own and drawn over the rest; nothing in the app draws above one.
    static func render(_ view: NSView) -> NSBitmapImageRep? {
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds), let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        let glasses = glassViews(in: view).filter { $0.tintColor != nil && !$0.isHiddenOrHasHiddenAncestor }
        glasses.forEach { $0.isHidden = true }
        view.cacheDisplay(in: view.bounds, to: rep)
        glasses.forEach { $0.isHidden = false }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        for glass in glasses {
            guard let glassRep = glass.bitmapImageRepForCachingDisplay(in: glass.bounds) else { continue }
            glass.cacheDisplay(in: glass.bounds, to: glassRep)
            var frame = glass.convert(glass.bounds, to: view)
            if view.isFlipped { frame.origin.y = view.bounds.height - frame.maxY }
            glassRep.draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
        }
        NSGraphicsContext.restoreGraphicsState()
        return rep
    }

    private static func glassViews(in view: NSView) -> [NSGlassEffectView] {
        if let glass = view as? NSGlassEffectView { return [glass] }
        return view.subviews.flatMap(glassViews)
    }
}
