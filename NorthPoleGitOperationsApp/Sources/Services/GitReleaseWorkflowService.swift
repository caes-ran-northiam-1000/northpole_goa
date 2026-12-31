import Foundation

struct GitReleaseReadiness: Equatable, Sendable {
    let branch: String
    let upstream: String
    let objectID: String
}

struct GitReleasePushPreview: Equatable, Sendable {
    let remote: String
    let tag: String
    let objectID: String
    let output: String
}

enum GitReleaseWorkflowError: LocalizedError {
    case repositoryNotReady(String)
    case invalidTag
    case tagAlreadyPointsElsewhere(String)
    case previewStale
    case invalidRemote

    var errorDescription: String? {
        switch self {
        case .repositoryNotReady(let reason): "Release preflight failed: \(reason)"
        case .invalidTag: "Enter a valid Git tag name."
        case .tagAlreadyPointsElsewhere(let tag): "Tag \(tag) already points to a different commit."
        case .previewStale: "The release target or remote tag changed after review. Review the release again."
        case .invalidRemote: "Choose a configured remote before publishing the release tag."
        }
    }
}

struct GitReleaseWorkflowService: Sendable {
    private let git = GitService()

    func checkReadiness(in root: URL, overridePath: String? = nil) async throws -> GitReleaseReadiness {
        try await git.fetchAll(in: root, overridePath: overridePath)
        guard let status = try await git.status(for: root, overridePath: overridePath, forceRefresh: true) else {
            throw GitReleaseWorkflowError.repositoryNotReady("the selected folder is not a Git worktree.")
        }
        guard let branch = status.branch else {
            throw GitReleaseWorkflowError.repositoryNotReady("check out a named branch.")
        }
        guard let upstream = status.upstream else {
            throw GitReleaseWorkflowError.repositoryNotReady("configure an upstream branch.")
        }
        guard status.entries.isEmpty else {
            throw GitReleaseWorkflowError.repositoryNotReady("commit or stash working-tree changes.")
        }
        guard status.ahead == 0, status.behind == 0 else {
            throw GitReleaseWorkflowError.repositoryNotReady(
                "synchronize the branch first (↑\(status.ahead) local-only, ↓\(status.behind) incoming)."
            )
        }
        let objectID = try await git.runGitOutput(
            ["rev-parse", "--verify", "HEAD^{commit}"],
            in: root,
            overridePath: overridePath
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        return GitReleaseReadiness(branch: branch, upstream: upstream, objectID: objectID)
    }

    func createOrReuseTag(
        _ name: String,
        title: String,
        reviewedBranch: String,
        reviewedUpstream: String,
        reviewedObjectID: String,
        in root: URL,
        overridePath: String? = nil
    ) async throws {
        guard !name.isEmpty, !name.contains(where: \.isNewline) else {
            throw GitReleaseWorkflowError.invalidTag
        }
        do {
            try await git.runGit(
                ["check-ref-format", "refs/tags/\(name)"],
                in: root,
                overridePath: overridePath
            )
        } catch let error as GitServiceError {
            if case .commandFailed = error { throw GitReleaseWorkflowError.invalidTag }
            throw error
        }
        guard let status = try await git.status(for: root, overridePath: overridePath, forceRefresh: true),
              status.branch == reviewedBranch,
              status.upstream == reviewedUpstream,
              status.entries.isEmpty,
              status.ahead == 0,
              status.behind == 0 else {
            throw GitReleaseWorkflowError.previewStale
        }
        let currentHead = try await git.runGitOutput(
            ["rev-parse", "--verify", "HEAD^{commit}"],
            in: root,
            overridePath: overridePath
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        guard currentHead == reviewedObjectID else { throw GitReleaseWorkflowError.previewStale }

        let existing = try await git.runGitOutput(
            ["tag", "--list", name],
            in: root,
            overridePath: overridePath
        ).split(whereSeparator: \.isNewline).map(String.init)
        if existing.contains(name) {
            let existingHead = try await git.runGitOutput(
                ["rev-parse", "--verify", "refs/tags/\(name)^{commit}"],
                in: root,
                overridePath: overridePath
            ).trimmingCharacters(in: .whitespacesAndNewlines)
            guard existingHead == reviewedObjectID else {
                throw GitReleaseWorkflowError.tagAlreadyPointsElsewhere(name)
            }
            return
        }
        try await git.runGit(
            ["tag", "--annotate", name, "--message", title, reviewedObjectID],
            in: root,
            overridePath: overridePath
        )
    }

    func previewTagPush(
        _ tag: String,
        to remote: String,
        reviewedObjectID: String,
        in root: URL,
        overridePath: String? = nil
    ) async throws -> GitReleasePushPreview {
        guard !remote.isEmpty, !remote.hasPrefix("-"), !remote.contains(where: \.isNewline),
              try await git.remotes(in: root, overridePath: overridePath).contains(remote) else {
            throw GitReleaseWorkflowError.invalidRemote
        }
        let tagObjectID = try await git.runGitOutput(
            ["rev-parse", "--verify", "refs/tags/\(tag)^{commit}"],
            in: root,
            overridePath: overridePath
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        guard tagObjectID == reviewedObjectID else { throw GitReleaseWorkflowError.previewStale }
        let output = try await git.runGitOutput(
            ["push", "--dry-run", "--porcelain", remote, "refs/tags/\(tag)"],
            in: root,
            overridePath: overridePath,
            authenticateWithGitHub: true
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        return GitReleasePushPreview(remote: remote, tag: tag, objectID: tagObjectID, output: output)
    }

    func publishTag(
        _ preview: GitReleasePushPreview,
        reviewedObjectID: String,
        in root: URL,
        overridePath: String? = nil
    ) async throws {
        let freshPreview = try await previewTagPush(
            preview.tag,
            to: preview.remote,
            reviewedObjectID: reviewedObjectID,
            in: root,
            overridePath: overridePath
        )
        guard freshPreview == preview else { throw GitReleaseWorkflowError.previewStale }
        try await git.runGit(
            ["push", preview.remote, "refs/tags/\(preview.tag)"],
            in: root,
            overridePath: overridePath,
            authenticateWithGitHub: true
        )
    }
}
