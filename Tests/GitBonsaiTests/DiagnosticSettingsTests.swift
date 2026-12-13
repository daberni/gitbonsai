import System
import XCTest
@testable import GitBonsai
@testable import GitBonsaiCore

@MainActor
final class DiagnosticSettingsTests: XCTestCase {
    func testSummaryLeavesOutPathsAndLicensee() throws {
        let suite = "diagnostics-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(persistence: Persistence(defaults: defaults))
        settings.licensee = "Ann Example"
        settings.gitPath = FilePath("/Users/ann/bin/git")
        settings.repositoryFolders = [FilePath("/Users/ann/Secret")]
        settings.autoFetchMinutes = 15
        let text = settings.diagnosticSummary.map { "\($0.key)=\($0.value)" }.joined(separator: "\n")
        XCTAssertFalse(text.contains("Ann"))
        XCTAssertFalse(text.contains("/Users"))
        XCTAssertTrue(text.contains("gitPath=chosen"))
        XCTAssertTrue(text.contains("repositoryFolders=1 folders"))
        XCTAssertTrue(text.contains("autoFetchMinutes=15"))
    }
}
