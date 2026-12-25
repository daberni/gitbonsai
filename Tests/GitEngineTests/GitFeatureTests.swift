import XCTest
@testable import GitEngine

/// Which features a git version lacks: what the engine checks and the Git settings list.
final class GitFeatureTests: XCTestCase {
    func testFeaturesMissingFromAGitVersion() {
        func missing(_ minor: Int, _ patch: Int = 0) -> [GitFeature] { GitVersion(major: 2, minor: minor, patch: patch).missingFeatures }
        XCTAssertTrue(missing(44, 9).contains(.cherryPickDropsEmpty))
        XCTAssertFalse(missing(45).contains(.cherryPickDropsEmpty))
        XCTAssertEqual(missing(38).map(\.minimumVersion), missing(38).map(\.minimumVersion).sorted())
        XCTAssertEqual(GitVersion(major: 3, minor: 0, patch: 0).missingFeatures, [])
        for feature in GitFeature.allCases { XCTAssertGreaterThan(feature.minimumVersion, .minimumSupported, "a feature every supported git has needs no check") }
    }
}
