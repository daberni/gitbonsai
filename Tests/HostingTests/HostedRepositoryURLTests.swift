import Hosting
import XCTest

/// Web pages of commits and branches, from every remote URL form git accepts.
final class HostedRepositoryURLTests: XCTestCase {
    func testCommitPageFromSSHAndHTTPSRemotes() throws {
        let sha = "0123456789abcdef0123456789abcdef01234567"
        for remote in ["git@github.com:acme/app.git", "ssh://git@ssh.github.com:443/acme/app", "https://github.com/acme/app.git", "https://www.github.com/acme/app/"] {
            let repository = try XCTUnwrap(HostedRepository(remoteURL: remote), remote)
            XCTAssertEqual(repository.commitURL(sha).absoluteString, "https://github.com/acme/app/commit/\(sha)", remote)
        }
    }

    func testBranchPageKeepsSlashesAndEncodesTheRest() throws {
        let repository = try XCTUnwrap(HostedRepository(remoteURL: "git@github.com:acme/app.git"))
        XCTAssertEqual(repository.branchURL("main").absoluteString, "https://github.com/acme/app/tree/main")
        XCTAssertEqual(repository.branchURL("feature/login").absoluteString, "https://github.com/acme/app/tree/feature/login")
        XCTAssertEqual(repository.branchURL("fix/größe#1 50%?").absoluteString, "https://github.com/acme/app/tree/fix/gr%C3%B6%C3%9Fe%231%2050%25%3F")
    }

    func testOtherHostsHaveNoPages() {
        XCTAssertNil(HostedRepository(remoteURL: "git@gitlab.com:acme/app.git"))
        XCTAssertNil(HostedRepository(remoteURL: "/srv/git/app.git"))
    }
}
