import Foundation
import XCTest

/// GitBonsaiCore decides what happens and never shows anything, so the compiler can keep views out of it: none of its files may import a UI framework.
final class CoreImportTests: XCTestCase {
    private static let coreSources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources/GitBonsaiCore")
    private static let forbidden = ["AppKit", "SwiftUI", "Cocoa", "UIKit", "CodeEditTextView"]

    func testCoreImportsNoUIFramework() throws {
        let enumerator = try XCTUnwrap(FileManager.default.enumerator(at: Self.coreSources, includingPropertiesForKeys: nil))
        var files = 0
        var findings: [String] = []
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            files += 1
            let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false)
            for (index, line) in lines.enumerated() where Self.importsForbidden(line) {
                findings.append("\(url.lastPathComponent):\(index + 1): \(line.trimmingCharacters(in: .whitespaces))")
            }
        }
        XCTAssertGreaterThan(files, 0, "No Swift files under \(Self.coreSources.path)")
        XCTAssert(findings.isEmpty, "GitBonsaiCore must not import AppKit or SwiftUI; move the UI part into the app:\n" + findings.joined(separator: "\n"))
    }

    func testCheckSeesTypicalImports() {
        for line in ["import AppKit", "@preconcurrency import SwiftUI", "import struct AppKit.NSColor", "@_exported import Cocoa"] { XCTAssertTrue(Self.importsForbidden(Substring(line)), line) }
        for line in ["import Foundation", "import GitEngine", "// import AppKit", "let appKit = \"import AppKit\""] { XCTAssertFalse(Self.importsForbidden(Substring(line)), line) }
    }

    /// An import declaration of a forbidden module, with attributes or an imported kind such as `import struct AppKit.NSColor`.
    private static func importsForbidden(_ line: Substring) -> Bool {
        let words = line.split(whereSeparator: \.isWhitespace).filter { !$0.hasPrefix("@") }
        guard words.first == "import", let module = words.dropFirst().last?.split(separator: ".").first else { return false }
        return forbidden.contains(String(module))
    }
}
