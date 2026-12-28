import GitEngine

/// The disk space a repository's objects take. It is read only when someone shows it, and again only after a fetch or pull may have brought many objects.
@MainActor
package final class RepositorySize {
    /// The last answer, kept while a newer one is read; nil until the first, and when git could not tell.
    package private(set) var bytes: Int64?
    package var onChange: (() -> Void)?
    private let repository: Repository
    private var isOutdated = true
    private var isReading = false

    init(repository: Repository) {
        self.repository = repository
    }

    /// The next `readIfNeeded` asks git again.
    func outdate() { isOutdated = true }

    /// Asks git unless the last answer still counts; the new one arrives through `onChange`.
    package func readIfNeeded() {
        guard isOutdated, !isReading else { return }
        isOutdated = false
        isReading = true
        Task {
            let read = try? await repository.objectsSize()
            isReading = false
            guard read != bytes else { return }
            bytes = read
            onChange?()
        }
    }
}
