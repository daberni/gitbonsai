import Foundation

/// GitHub's API with one account's token: the signed-in account's name, its repositories, and the pull requests of a repository.
private struct GitHubClient: Sendable {
    let transport: any HTTPTransport
    let token: String

    /// The login of the token's account.
    func viewerLogin() async throws -> String {
        var request = URLRequest(url: URL(string: "https://api.github.com/user")!)
        authorize(&request)
        let (data, response) = try await transport.send(request)
        try check(response)
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let login = object["login"] as? String else { throw HostingError.unexpected("user") }
        return login
    }

    func pullRequests(in repository: HostedRepository, branches: [String]) async throws -> [PullRequest] {
        var found: [PullRequest] = []
        for start in stride(from: 0, to: branches.count, by: GitHubPullRequestQuery.branchesPerRequest) {
            let chunk = Array(branches[start..<min(start + GitHubPullRequestQuery.branchesPerRequest, branches.count)])
            var request = URLRequest(url: URL(string: "https://api.github.com/graphql")!)
            request.httpMethod = "POST"
            request.httpBody = GitHubPullRequestQuery.body(owner: repository.owner, name: repository.name, branches: chunk)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            authorize(&request)
            let (data, response) = try await transport.send(request)
            try check(response)
            found += try GitHubPullRequestQuery.parse(data)
        }
        return found
    }

    func repositories() async throws -> [RemoteRepository] {
        var found: [RemoteRepository] = []
        var next: URL? = GitHubRepositoryListing.firstPage()
        var pages = 0
        while let url = next, pages < GitHubRepositoryListing.maximumPages {
            var request = URLRequest(url: url)
            authorize(&request)
            let (data, response) = try await transport.send(request)
            try check(response)
            found += try GitHubRepositoryListing.parse(data)
            next = GitHubRepositoryListing.nextPage(response.value(forHTTPHeaderField: "Link"))
            pages += 1
        }
        return found
    }

    private func authorize(_ request: inout URLRequest) {
        Self.authorize(&request, token: token)
    }

    static func authorize(_ request: inout URLRequest, token: String) {
        request.setValue("bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("GitBonsai", forHTTPHeaderField: "User-Agent")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
    }

    private func check(_ response: HTTPURLResponse) throws {
        switch response.statusCode {
        case 200..<300: return
        case 401: throw HostingError.unauthorized
        case 403, 429: throw HostingError.rateLimited
        case 404: throw HostingError.notFound
        default: throw HostingError.unexpected("HTTP \(response.statusCode)")
        }
    }
}

/// GitHub as a hosting provider: device-flow sign-in with the app's OAuth App, the GraphQL API for pull requests.
public struct GitHubProvider: HostingProvider {
    private let transport: any HTTPTransport
    private let clientID: String

    public init(transport: any HTTPTransport, clientID: String = GitHubOAuth.clientID) {
        self.transport = transport
        self.clientID = clientID
    }

    public var service: HostingService { .gitHub }
    public var canSignIn: Bool { !clientID.isEmpty }

    public func startSignIn() async throws -> DeviceAuthorization {
        try await GitHubDeviceFlow(transport: transport, clientID: clientID).start()
    }

    public func credential(for authorization: DeviceAuthorization) async throws -> HostingCredential {
        try await GitHubDeviceFlow(transport: transport, clientID: clientID).credential(for: authorization)
    }

    public func refresh(_ credential: HostingCredential) async throws -> HostingCredential {
        guard let refreshToken = credential.refreshToken else { throw HostingError.unauthorized }
        return try await GitHubDeviceFlow(transport: transport, clientID: clientID).refresh(refreshToken)
    }

    public func login(token: String) async throws -> String {
        try await GitHubClient(transport: transport, token: token).viewerLogin()
    }

    public func pullRequests(in repository: HostedRepository, branches: [String], token: String) async throws -> [PullRequest] {
        try await GitHubClient(transport: transport, token: token).pullRequests(in: repository, branches: branches)
    }

    public func repositories(token: String) async throws -> [RemoteRepository] {
        try await GitHubClient(transport: transport, token: token).repositories()
    }

    public func authorize(_ request: inout URLRequest, token: String) {
        GitHubClient.authorize(&request, token: token)
    }
}
