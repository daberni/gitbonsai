import Foundation
import GitEngine

@MainActor
package protocol SavePatchDelegate: UseCaseDelegate {
    func savePatchLocation(for commit: Commit, suggestedName: String) async -> URL?
    func savePatchDidFail(_ error: Error)
}

@MainActor
package final class SavePatchUseCase {
    package weak var delegate: (any SavePatchDelegate)?
    private let repository: Repository

    package init(repository: Repository) {
        self.repository = repository
    }

    package func savePatch(_ commit: Commit) {
        Task {
            guard let url = await delegate?.savePatchLocation(for: commit, suggestedName: Self.patchName(for: commit)) else {
                delegate?.useCaseDidFinish(.declined)
                return
            }
            do {
                try await repository.patch(of: commit.id).write(to: url)
                delegate?.useCaseDidFinish(.succeeded)
            } catch {
                delegate?.savePatchDidFail(error)
                delegate?.useCaseDidFinish(.failed)
            }
        }
    }

    private static func patchName(for commit: Commit) -> String {
        let allowed = CharacterSet.alphanumerics
        let words = commit.subject.lowercased().unicodeScalars.split { !allowed.contains($0) }.map { String(String.UnicodeScalarView($0)) }
        let slug = words.joined(separator: "-").prefix(52)
        return slug.isEmpty ? "\(commit.id.short).patch" : "\(commit.id.short)-\(slug).patch"
    }
}
