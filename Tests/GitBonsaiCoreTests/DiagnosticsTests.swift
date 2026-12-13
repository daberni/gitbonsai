import Foundation
import XCTest
@testable import GitBonsaiCore

final class DiagnosticsTests: XCTestCase {
    func testRedactorReplacesPathsAndWholeRefNamesOnly() {
        let redactor = DiagnosticsRedactor(repositoryPaths: ["/Users/ann/Developer/leaf", "/Users/ann/Developer/leaf/.worktrees/fix"], refNames: ["main", "origin/main", "feature/roots"], home: "/Users/ann")
        let text = "git checkout main in /Users/ann/Developer/leaf/.worktrees/fix\npush origin/main from /Users/ann/Developer/leaf, MainWindow main.swift domain feature/roots-2 feature/roots\n/Users/ann/bin/git"
        let redacted = redactor.redact(text)
        XCTAssertEqual(redacted, "git checkout <ref-3> in <repository-1>\npush <ref-2> from <repository-2>, MainWindow main.swift domain feature/roots-2 <ref-1>\n~/bin/git")
    }

    func testRedactorWithoutNamesOnlyShortensHome() {
        let redactor = DiagnosticsRedactor(repositoryPaths: [], refNames: [""], home: "/Users/ann")
        XCTAssertEqual(redactor.redact("/Users/ann/x main"), "~/x main")
    }

    func testArchiveHoldsTheFilesInOneFolder() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let archive = folder.appendingPathComponent("Diagnostics.zip")
        try DiagnosticsArchive.write([DiagnosticsArchive.logFileName: "line one\nline two", DiagnosticsArchive.infoFileName: "GitBonsai"], to: archive)

        let unzipped = folder.appendingPathComponent("out", isDirectory: true)
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-x", "-k", archive.path, unzipped.path]
        try ditto.run()
        ditto.waitUntilExit()
        XCTAssertEqual(ditto.terminationStatus, 0)
        let root = unzipped.appendingPathComponent("Diagnostics")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).sorted(), ["info.txt", "log.txt"])
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("log.txt"), encoding: .utf8), "line one\nline two")
    }

    func testLogLinesContainThisProcessesEntries() throws {
        let marker = UUID().uuidString
        Log.settings.info("diagnostics test \(marker, privacy: .private)")
        let lines = try DiagnosticsArchive.logLines(since: Date().addingTimeInterval(-60))
        XCTAssertTrue(lines.contains { $0.contains("[settings]") && $0.contains("diagnostics test") }, "\(lines.suffix(5))")
        print("private value visible: \(lines.contains { $0.contains(marker) })")
    }
}

final class LogSubcommandTests: XCTestCase {
    func testSubcommandSkipsGlobalOptionsAndTheirValues() {
        XCTAssertEqual(Log.subcommand(of: "git -C /Users/ann/leaf merge --ff-only abc123"), "merge")
        XCTAssertEqual(Log.subcommand(of: "git push origin main"), "push")
        XCTAssertEqual(Log.subcommand(of: "Stage all"), "")
    }
}
