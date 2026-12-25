/// Something the app does only with a git newer than `GitVersion.minimumSupported`. The engine's version checks and the list in the Git settings both read it from here; a new case needs its first git version below and a title in the app.
public enum GitFeature: CaseIterable, Sendable {
    /// `git cherry-pick --empty=drop`, which skips a commit whose changes are already there instead of stopping.
    case cherryPickDropsEmpty

    /// The first git release that has it.
    public var minimumVersion: GitVersion {
        switch self {
        case .cherryPickDropsEmpty: GitVersion(major: 2, minor: 45, patch: 0)
        }
    }
}

extension GitVersion {
    public func supports(_ feature: GitFeature) -> Bool { self >= feature.minimumVersion }

    /// What the app cannot offer with this git, the oldest requirement first.
    public var missingFeatures: [GitFeature] {
        GitFeature.allCases.filter { !supports($0) }.sorted { $0.minimumVersion < $1.minimumVersion }
    }
}

extension GitScope {
    /// Whether the git that runs here has `feature`; a git that does not tell its version counts as one without it.
    func supports(_ feature: GitFeature) async -> Bool {
        await GitRunner.cachedVersion(ofGitAt: runner.gitPath)?.supports(feature) ?? false
    }
}
