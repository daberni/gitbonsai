import AppKit
import Hosting
import Observation

/// The signed-in hosting accounts for the settings pane and the tabs: who is signed in, whose token stopped working, and a sign-in under way.
/// The accounts themselves live in `HostingAccounts`; this model mirrors them and posts `didChange`, after which tabs load their pull requests again.
@Observable
@MainActor
final class AccountsModel {
    static let didChange = Notification.Name("AccountsModel.didChange")

    struct Entry: Identifiable, Equatable {
        let account: HostingAccount
        let state: HostingAccounts.State
        var id: String { account.id }
        var needsSignIn: Bool { state != .signedIn }
    }

    /// Where a sign-in stands; one at a time, to one service.
    enum SignIn: Equatable {
        case idle
        case starting(HostingService)
        /// The service waits for the user to enter the authorization's code at its verification page.
        case waiting(HostingService, DeviceAuthorization)
        case failed(HostingService, Failure)

        var service: HostingService? {
            switch self {
            case .idle: nil
            case .starting(let service), .waiting(let service, _), .failed(let service, _): service
            }
        }
    }

    enum Failure: Equatable {
        /// The app's OAuth client id is not set up.
        case notConfigured
        case denied
        case expired
        /// Offline, or the service did not answer as expected.
        case unreachable
        case keychain
    }

    private(set) var entries: [Entry] = []
    private(set) var signIn = SignIn.idle
    /// Each account's own picture by its id, or its stand-in until the picture arrives.
    private(set) var avatars: [String: OwnerAvatar] = [:]

    @ObservationIgnored let source: HostingAccounts
    @ObservationIgnored private let pasteboard: Pasteboard
    @ObservationIgnored private var signInTask: Task<Void, Never>?
    @ObservationIgnored private var watcher: Task<Void, Never>?
    @ObservationIgnored private let avatarStore: AvatarStore
    @ObservationIgnored private let observers = NotificationObservers()

    init(source: HostingAccounts, pasteboard: Pasteboard, avatars: AvatarStore) {
        self.source = source
        self.pasteboard = pasteboard
        avatarStore = avatars
        observers.observe(AvatarStore.didChange) { [weak self] in self?.updateAvatars() }
        watcher = Task { [weak self, changes = source.changes] in
            for await _ in changes {
                await self?.reload()
                NotificationCenter.default.post(name: Self.didChange, object: self)
            }
        }
        Task { await reload() }
    }

    func reload() async {
        entries = await source.accounts().map { Entry(account: $0.account, state: $0.state) }
        updateAvatars()
    }

    private func updateAvatars() {
        avatars = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, avatarStore.ownerAvatar(of: $0.account)) })
    }

    /// The services this build can show accounts for.
    var services: [HostingService] { source.services }

    func entries(on service: HostingService) -> [Entry] {
        entries.filter { $0.account.service == service }
    }

    /// Starts a sign-in to `service`; the pane shows the code while the app waits for the user to enter it.
    func startSignIn(to service: HostingService) {
        signInTask?.cancel()
        guard source.canSignIn(to: service) else {
            signIn = .failed(service, .notConfigured)
            return
        }
        signIn = .starting(service)
        let source = source
        signInTask = Task { [weak self] in
            do {
                let authorization = try await source.startSignIn(to: service)
                guard !Task.isCancelled else { return }
                self?.signIn = .waiting(service, authorization)
                try await source.completeSignIn(authorization, to: service)
                guard !Task.isCancelled else { return }
                self?.signIn = .idle
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled else { return }
                self?.signIn = .failed(service, Self.failure(error))
            }
        }
    }

    func cancelSignIn() {
        signInTask?.cancel()
        signInTask = nil
        signIn = .idle
    }

    /// Copies the code and opens the service's page where it goes.
    func copyCodeAndOpenVerificationPage() {
        guard case .waiting(_, let authorization) = signIn else { return }
        pasteboard.copy(authorization.userCode)
        NSWorkspace.shared.open(authorization.verificationURL)
    }

    func signOut(_ account: HostingAccount) {
        Task {
            try? await source.signOut(account)
        }
    }

    private static func failure(_ error: Error) -> Failure {
        switch error {
        case SignInError.notConfigured: .notConfigured
        case SignInError.denied: .denied
        case SignInError.expired: .expired
        case is KeychainError: .keychain
        default: .unreachable
        }
    }
}
