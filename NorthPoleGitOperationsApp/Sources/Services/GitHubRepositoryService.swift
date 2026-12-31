import Foundation

struct GitHubRepositoryOwner: Decodable, Equatable, Sendable {
    let login: String
    let avatarURL: URL?
    let htmlURL: URL?

    enum CodingKeys: String, CodingKey {
        case login
        case avatarURL = "avatar_url"
        case htmlURL = "html_url"
    }
}

struct GitHubAccountRepository: Decodable, Equatable, Identifiable, Sendable {
    let id: Int
    let name: String
    let fullName: String
    let owner: GitHubRepositoryOwner
    let description: String?
    let htmlURL: URL
    let cloneURL: URL
    let sshURL: String?
    let homepage: String?
    let language: String?
    let isPrivate: Bool
    let isFork: Bool
    let isArchived: Bool
    let isDisabled: Bool
    let hasIssues: Bool
    let hasWiki: Bool
    let defaultBranch: String
    let stargazersCount: Int
    let watchersCount: Int
    let forksCount: Int
    let openIssuesCount: Int
    let size: Int
    let topics: [String]?
    let createdAt: Date?
    let updatedAt: Date?
    let pushedAt: Date?

    enum CodingKeys: String, CodingKey {
        case id, name, owner, description, homepage, language, topics, size
        case fullName = "full_name"
        case htmlURL = "html_url"
        case cloneURL = "clone_url"
        case sshURL = "ssh_url"
        case isPrivate = "private"
        case isFork = "fork"
        case isArchived = "archived"
        case isDisabled = "disabled"
        case hasIssues = "has_issues"
        case hasWiki = "has_wiki"
        case defaultBranch = "default_branch"
        case stargazersCount = "stargazers_count"
        case watchersCount = "watchers_count"
        case forksCount = "forks_count"
        case openIssuesCount = "open_issues_count"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case pushedAt = "pushed_at"
    }
}

struct GitHubAccountProfile: Decodable, Equatable, Sendable {
    let login: String
    let name: String?
    let avatarURL: URL?
    let htmlURL: URL?
    let publicRepos: Int
    let followers: Int
    let following: Int
    let createdAt: Date?

    enum CodingKeys: String, CodingKey {
        case login, name, followers, following
        case avatarURL = "avatar_url"
        case htmlURL = "html_url"
        case publicRepos = "public_repos"
        case createdAt = "created_at"
    }
}

struct GitHubRepositoryDraft: Equatable, Sendable {
    var name: String
    var summary: String
    var homepage: String
    var hasIssues: Bool
    var hasWiki: Bool
    var initializeWithReadme: Bool

    var normalizedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var normalizedSummary: String {
        summary.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var normalizedHomepage: String {
        homepage.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var validationMessage: String? {
        let value = normalizedName
        guard !value.isEmpty else { return "Enter a repository name." }
        guard value.count <= 100 else { return "Repository names must be 100 characters or fewer." }
        guard value.range(of: #"^[A-Za-z0-9._-]+$"#, options: .regularExpression) != nil else {
            return "Use letters, numbers, periods, hyphens or underscores in the repository name."
        }
        guard value != "." && value != ".." else { return "Choose a different repository name." }
        guard normalizedSummary.count <= 350 else {
            return "Repository descriptions must be 350 characters or fewer."
        }
        guard normalizedHomepage.count <= 255 else {
            return "Homepage URLs must be 255 characters or fewer."
        }
        if !normalizedHomepage.isEmpty {
            guard let components = URLComponents(string: normalizedHomepage),
                  let scheme = components.scheme?.lowercased(),
                  ["http", "https"].contains(scheme),
                  let host = components.host,
                  !host.isEmpty else {
                return "Enter a complete homepage URL beginning with https:// or http://."
            }
        }
        return nil
    }
}

enum GitHubRepositoryAPIError: LocalizedError, Equatable {
    case missingCredential
    case authenticationFailed
    case publicRepositoriesOnly
    case repositoryUnavailable
    case rateLimited
    case accessDenied
    case notFound
    case validation(String)
    case server(Int, String)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .missingCredential:
            "Connect your GitHub account in Settings before using My Repo."
        case .authenticationFailed:
            "GitHub rejected the saved token. Disconnect and reconnect your account in Settings → Git & GitHub."
        case .publicRepositoriesOnly:
            "NorthPole can manage public repositories through the current connection only."
        case .repositoryUnavailable:
            "This repository is archived or disabled and cannot be edited here."
        case .rateLimited:
            "GitHub's API rate limit has been reached. Try again after the limit resets."
        case .accessDenied:
            "GitHub denied this operation. Check the account's repository permissions or organization access."
        case .notFound:
            "GitHub could not find that repository or account."
        case .validation(let message):
            message
        case .server(let status, let message):
            "GitHub returned an error (\(status)): \(message)"
        case .invalidResponse:
            "GitHub returned a response that NorthPole could not understand."
        }
    }
}

private struct GitHubAuthenticatedUserPayload: Decodable {
    let login: String
    let name: String?
    let avatarURL: URL?
    let htmlURL: URL?
    let publicRepos: Int
    let followers: Int
    let following: Int
    let createdAt: Date?

    enum CodingKeys: String, CodingKey {
        case login, name, followers, following
        case avatarURL = "avatar_url"
        case htmlURL = "html_url"
        case publicRepos = "public_repos"
        case createdAt = "created_at"
    }

    var profile: GitHubAccountProfile {
        GitHubAccountProfile(
            login: login,
            name: name,
            avatarURL: avatarURL,
            htmlURL: htmlURL,
            publicRepos: publicRepos,
            followers: followers,
            following: following,
            createdAt: createdAt
        )
    }
}

private struct GitHubCreateRepositoryPayload: Encodable {
    let name: String
    let description: String?
    let homepage: String?
    let isPrivate: Bool
    let hasIssues: Bool
    let hasWiki: Bool
    let autoInit: Bool

    enum CodingKeys: String, CodingKey {
        case name, description, homepage
        case isPrivate = "private"
        case hasIssues = "has_issues"
        case hasWiki = "has_wiki"
        case autoInit = "auto_init"
    }
}

private struct GitHubRepositoryRenamePayload: Encodable {
    let name: String
}

private struct GitHubCreatePullRequestPayload: Encodable {
    let title: String
    let head: String
    let base: String
    let body: String
    let draft: Bool
}

private struct GitHubDefaultBranchResponse: Decodable {
    let defaultBranch: String
    enum CodingKeys: String, CodingKey { case defaultBranch = "default_branch" }
}

private struct GitHubCreateReleasePayload: Encodable {
    let tagName: String
    let name: String
    let body: String
    let draft: Bool
    let prerelease: Bool
    let generateReleaseNotes: Bool

    enum CodingKeys: String, CodingKey {
        case name, body, draft, prerelease
        case tagName = "tag_name"
        case generateReleaseNotes = "generate_release_notes"
    }
}

struct GitHubRelease: Decodable, Equatable, Sendable {
    let id: Int
    let tagName: String
    let name: String?
    let htmlURL: URL
    let draft: Bool
    let prerelease: Bool

    enum CodingKeys: String, CodingKey {
        case id, name, draft, prerelease
        case tagName = "tag_name"
        case htmlURL = "html_url"
    }
}

struct GitHubRepositoryUpdatePayload: Encodable {
    let description: String?
    let homepage: String?
    let hasIssues: Bool
    let hasWiki: Bool

    enum CodingKeys: String, CodingKey {
        case description, homepage
        case hasIssues = "has_issues"
        case hasWiki = "has_wiki"
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        // Encode nil explicitly so an empty editor field clears the GitHub value.
        try container.encode(description, forKey: .description)
        try container.encode(homepage, forKey: .homepage)
        try container.encode(hasIssues, forKey: .hasIssues)
        try container.encode(hasWiki, forKey: .hasWiki)
    }
}

/// Authenticated access limited to the permissions granted by the existing Device Flow token.
/// The workflow scope is requested only to permit publishing GitHub Actions workflow files.
actor GitHubRepositoryService {
    private let session: URLSession
    private let credentialToken: @Sendable () throws -> String?

    init(
        session: URLSession = .shared,
        credentialToken: @escaping @Sendable () throws -> String? = {
            try GitHubCredentialStore.credential()?.token
        }
    ) {
        self.session = session
        self.credentialToken = credentialToken
    }

    func accountProfile() async throws -> GitHubAccountProfile {
        let data = try await request(method: "GET", path: "/user")
        do {
            return try makeDecoder().decode(GitHubAuthenticatedUserPayload.self, from: data).profile
        } catch {
            throw GitHubRepositoryAPIError.invalidResponse
        }
    }

    func defaultBranch(remoteURL: String) async throws -> String {
        guard let repository = GitHubStatusService.parseGitHubRemote(remoteURL) else {
            throw GitHubRepositoryAPIError.validation("Pull requests are currently supported for github.com remotes.")
        }
        let data = try await request(
            method: "GET",
            path: "/repos/\(repository.owner)/\(repository.repository)"
        )
        do {
            let response = try makeDecoder().decode(GitHubDefaultBranchResponse.self, from: data)
            guard !response.defaultBranch.isEmpty else { throw GitHubRepositoryAPIError.invalidResponse }
            return response.defaultBranch
        } catch let error as GitHubRepositoryAPIError {
            throw error
        } catch {
            throw GitHubRepositoryAPIError.invalidResponse
        }
    }

    func createPullRequest(
        remoteURL: String,
        head: String,
        base: String,
        title: String,
        body: String
    ) async throws -> GitHubPullRequestStatus {
        guard let repository = GitHubStatusService.parseGitHubRemote(remoteURL) else {
            throw GitHubRepositoryAPIError.validation("Pull requests are currently supported for github.com remotes.")
        }
        let normalizedHead = head.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedBase = base.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedHead.isEmpty, !normalizedBase.isEmpty, !normalizedTitle.isEmpty,
              ![normalizedHead, normalizedBase, normalizedTitle].contains(where: { $0.contains(where: \.isNewline) }) else {
            throw GitHubRepositoryAPIError.validation("Enter a title, head branch and base branch on one line.")
        }
        let payload = GitHubCreatePullRequestPayload(
            title: normalizedTitle,
            head: normalizedHead,
            base: normalizedBase,
            body: body.trimmingCharacters(in: .whitespacesAndNewlines),
            draft: false
        )
        let data = try await request(
            method: "POST",
            path: "/repos/\(repository.owner)/\(repository.repository)/pulls",
            body: try JSONEncoder().encode(payload)
        )
        do {
            return try makeDecoder().decode(GitHubPullRequestStatus.self, from: data)
        } catch {
            throw GitHubRepositoryAPIError.invalidResponse
        }
    }

    func createRelease(
        remoteURL: String,
        tagName: String,
        title: String,
        notes: String,
        isPrerelease: Bool
    ) async throws -> GitHubRelease {
        guard let repository = GitHubStatusService.parseGitHubRemote(remoteURL) else {
            throw GitHubRepositoryAPIError.validation("GitHub Releases are currently supported for github.com remotes.")
        }
        let normalizedTag = tagName.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedTag.isEmpty, !normalizedTitle.isEmpty,
              ![normalizedTag, normalizedTitle].contains(where: { $0.contains(where: \.isNewline) }) else {
            throw GitHubRepositoryAPIError.validation("Enter a tag name and single-line release title.")
        }
        let payload = GitHubCreateReleasePayload(
            tagName: normalizedTag,
            name: normalizedTitle,
            body: notes.trimmingCharacters(in: .whitespacesAndNewlines),
            draft: false,
            prerelease: isPrerelease,
            generateReleaseNotes: false
        )
        let data = try await request(
            method: "POST",
            path: "/repos/\(repository.owner)/\(repository.repository)/releases",
            body: try JSONEncoder().encode(payload)
        )
        do {
            return try makeDecoder().decode(GitHubRelease.self, from: data)
        } catch {
            throw GitHubRepositoryAPIError.invalidResponse
        }
    }

    func listOwnedPublicRepositories() async throws -> [GitHubAccountRepository] {
        var repositories: [GitHubAccountRepository] = []
        var page = 1
        while page <= 1_000 {
            try Task.checkCancellation()
            var components = URLComponents(string: "https://api.github.com/user/repos")
            components?.queryItems = [
                URLQueryItem(name: "visibility", value: "public"),
                URLQueryItem(name: "affiliation", value: "owner"),
                URLQueryItem(name: "sort", value: "updated"),
                URLQueryItem(name: "direction", value: "desc"),
                URLQueryItem(name: "per_page", value: "100"),
                URLQueryItem(name: "page", value: String(page))
            ]
            guard let path = components?.url?.pathAndQuery else {
                throw GitHubRepositoryAPIError.invalidResponse
            }
            let data = try await request(method: "GET", path: path)
            let batch: [GitHubAccountRepository]
            do {
                batch = try makeDecoder().decode([GitHubAccountRepository].self, from: data)
            } catch {
                throw GitHubRepositoryAPIError.invalidResponse
            }
            repositories.append(contentsOf: batch)
            if batch.count < 100 { break }
            page += 1
        }
        return repositories
    }

    func createPublicRepository(_ draft: GitHubRepositoryDraft) async throws -> GitHubAccountRepository {
        try await createRepository(draft, isPrivate: false)
    }

    func createRepository(_ draft: GitHubRepositoryDraft, isPrivate: Bool) async throws -> GitHubAccountRepository {
        guard draft.validationMessage == nil else {
            throw GitHubRepositoryAPIError.validation(draft.validationMessage ?? "Invalid repository name.")
        }
        let payload = GitHubCreateRepositoryPayload(
            name: draft.normalizedName,
            description: cleaned(draft.summary),
            homepage: cleaned(draft.homepage),
            isPrivate: isPrivate,
            hasIssues: draft.hasIssues,
            hasWiki: draft.hasWiki,
            autoInit: draft.initializeWithReadme
        )
        let data = try await request(method: "POST", path: "/user/repos", body: try JSONEncoder().encode(payload))
        do {
            return try makeDecoder().decode(GitHubAccountRepository.self, from: data)
        } catch {
            throw GitHubRepositoryAPIError.invalidResponse
        }
    }

    func updatePublicRepository(
        _ repository: GitHubAccountRepository,
        draft: GitHubRepositoryDraft
    ) async throws -> GitHubAccountRepository {
        guard !repository.isPrivate else {
            throw GitHubRepositoryAPIError.publicRepositoriesOnly
        }
        guard !repository.isArchived && !repository.isDisabled else {
            throw GitHubRepositoryAPIError.repositoryUnavailable
        }
        guard draft.validationMessage == nil else {
            throw GitHubRepositoryAPIError.validation(
                draft.validationMessage ?? "Review the repository details."
            )
        }
        let payload = GitHubRepositoryUpdatePayload(
            description: cleaned(draft.normalizedSummary),
            homepage: cleaned(draft.normalizedHomepage),
            hasIssues: draft.hasIssues,
            hasWiki: draft.hasWiki
        )
        let path = "/repos/\(repository.owner.login)/\(repository.name)"
        let data = try await request(method: "PATCH", path: path, body: try JSONEncoder().encode(payload))
        do {
            return try makeDecoder().decode(GitHubAccountRepository.self, from: data)
        } catch {
            throw GitHubRepositoryAPIError.invalidResponse
        }
    }

    func renameRepository(owner: String, currentName: String, to newName: String) async throws -> GitHubAccountRepository {
        let draft = GitHubRepositoryDraft(
            name: newName,
            summary: "",
            homepage: "",
            hasIssues: true,
            hasWiki: true,
            initializeWithReadme: false
        )
        guard draft.validationMessage == nil else {
            throw GitHubRepositoryAPIError.validation(draft.validationMessage ?? "Enter a valid repository name.")
        }
        let pathSegmentCharacters = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#"))
        guard let encodedOwner = owner.addingPercentEncoding(withAllowedCharacters: pathSegmentCharacters),
              let encodedName = currentName.addingPercentEncoding(withAllowedCharacters: pathSegmentCharacters) else {
            throw GitHubRepositoryAPIError.invalidResponse
        }
        let payload = GitHubRepositoryRenamePayload(name: draft.normalizedName)
        let data = try await request(
            method: "PATCH",
            path: "/repos/\(encodedOwner)/\(encodedName)",
            body: try JSONEncoder().encode(payload)
        )
        do {
            return try makeDecoder().decode(GitHubAccountRepository.self, from: data)
        } catch {
            throw GitHubRepositoryAPIError.invalidResponse
        }
    }

    private func cleaned(_ value: String) -> String? {
        let result = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return result.isEmpty ? nil : result
    }

    private func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let value = try decoder.singleValueContainer().decode(String.self)
            let fractional = ISO8601DateFormatter()
            fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = fractional.date(from: value) { return date }
            let standard = ISO8601DateFormatter()
            guard let date = standard.date(from: value) else {
                throw DecodingError.dataCorruptedError(
                    in: try decoder.singleValueContainer(),
                    debugDescription: "Invalid GitHub timestamp."
                )
            }
            return date
        }
        return decoder
    }

    private func request(method: String, path: String, body: Data? = nil) async throws -> Data {
        guard let token = try credentialToken(), !token.isEmpty else {
            throw GitHubRepositoryAPIError.missingCredential
        }
        let urlString = path.hasPrefix("https://")
            ? path
            : "https://api.github.com\(path)"
        guard let url = URL(string: urlString) else {
            throw GitHubRepositoryAPIError.invalidResponse
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("NorthPole-Git-Operations-App", forHTTPHeaderField: "User-Agent")
        if body != nil {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        request.timeoutInterval = 30
        try Task.checkCancellation()
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw GitHubRepositoryAPIError.invalidResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            throw apiError(for: http, data: data)
        }
        return data
    }

    private func apiError(for response: HTTPURLResponse, data: Data) -> GitHubRepositoryAPIError {
        let message = (try? JSONDecoder().decode(GitHubAPIErrorPayload.self, from: data).message)
            ?? "The request could not be completed."
        if response.statusCode == 429
            || (response.statusCode == 403
                && response.value(forHTTPHeaderField: "X-RateLimit-Remaining") == "0")
            || (response.statusCode == 403 && message.localizedCaseInsensitiveContains("rate limit")) {
            return .rateLimited
        }
        switch response.statusCode {
        case 401: return .authenticationFailed
        case 403: return .accessDenied
        case 404: return .notFound
        case 422: return .validation(message)
        default: return .server(response.statusCode, message)
        }
    }
}

private struct GitHubAPIErrorPayload: Decodable {
    let message: String
}

private extension URL {
    var pathAndQuery: String {
        (URLComponents(url: self, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? path)
            + (URLComponents(url: self, resolvingAgainstBaseURL: false)?.percentEncodedQuery.map { "?\($0)" } ?? "")
    }
}
