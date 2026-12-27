import GitEngine
import System
import XCTest
@testable import GitBonsai

@MainActor
final class WelcomeFavoritesTests: XCTestCase {
    private var suite = ""
    private var defaults: UserDefaults!

    override func setUp() async throws {
        suite = "welcome-favorites-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
    }

    func testPinnedRepositoriesSurviveARestartInPinOrder() {
        let first = AppSettings(persistence: Persistence(defaults: defaults))
        first.toggleFavorite(FilePath("/work/b"))
        first.toggleFavorite(FilePath("/work/a"))
        first.toggleFavorite(FilePath("/work/c"))
        first.toggleFavorite(FilePath("/work/a"))
        let restarted = AppSettings(persistence: Persistence(defaults: defaults))
        XCTAssertEqual(restarted.favoriteRepositories, [FilePath("/work/b"), FilePath("/work/c")])
    }

    func testDraggedFavouriteKeepsItsNewPlace() {
        let settings = AppSettings(persistence: Persistence(defaults: defaults))
        for name in ["a", "b", "c"] { settings.toggleFavorite(FilePath("/work/\(name)")) }
        settings.moveFavorite(FilePath("/work/c"), to: 0)
        settings.moveFavorite(FilePath("/work/a"), to: 2)
        let restarted = AppSettings(persistence: Persistence(defaults: defaults))
        XCTAssertEqual(restarted.favoriteRepositories, [FilePath("/work/c"), FilePath("/work/b"), FilePath("/work/a")])
    }

    func testFavouritesLeadTheFirstColumnAndLeaveRecent() {
        let folder = RepositoryDiscoveryStore.Folder(path: FilePath("/work"), repositories: [DiscoveredRepository(path: FilePath("/work/a"), branch: "main"), DiscoveredRepository(path: FilePath("/work/b"), branch: "main")])
        let other = RepositoryDiscoveryStore.Folder(path: FilePath("/code"), repositories: [DiscoveredRepository(path: FilePath("/code/c"), branch: "main")])
        let list = WelcomeList(favorites: [FilePath("/work/b")], recents: [FilePath("/work/a"), FilePath("/work/b")], folders: [folder, other], openPaths: [], filter: "", recentLimit: 8)
        XCTAssertEqual(list.columns.map { $0.map(\.kind) }, [[.favorites, .recents], [.folder], [.folder]])
        XCTAssertEqual(list.columns[0][1].entries.map(\.path), [FilePath("/work/a")])
        XCTAssertEqual(list.columns[1][0].entries.first { $0.path == FilePath("/work/b") }?.isFavorite, true)
    }

    func testWithoutFoldersFavouritesAndRecentStandSideBySide() {
        let list = WelcomeList(favorites: [FilePath("/work/b")], recents: [FilePath("/work/a")], folders: [], openPaths: [], filter: "", recentLimit: 8)
        XCTAssertEqual(list.columns.map { $0.map(\.kind) }, [[.favorites], [.recents]])
    }

    func testSearchDropsColumnsWithoutMatches() {
        let folder = RepositoryDiscoveryStore.Folder(path: FilePath("/work"), repositories: [DiscoveredRepository(path: FilePath("/work/alpha"), branch: "main")])
        let other = RepositoryDiscoveryStore.Folder(path: FilePath("/code"), repositories: [DiscoveredRepository(path: FilePath("/code/beta"), branch: "main")])
        let list = WelcomeList(favorites: [], recents: [FilePath("/code/beta")], folders: [folder, other], openPaths: [], filter: "alp", recentLimit: 8)
        XCTAssertEqual(list.entries.map(\.path), [FilePath("/work/alpha")])
        XCTAssertEqual(list.columns.count, 1)
    }
}
