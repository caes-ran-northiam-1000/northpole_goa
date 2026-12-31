import Foundation

struct GitRemoteHead: Identifiable, Hashable, Sendable {
    let name: String
    let objectID: String

    var id: String { name }
    var shortObjectID: String { String(objectID.prefix(8)) }
}

struct GitRemotePushPreview: Equatable, Sendable {
    let remote: String
    let sourceBranch: String
    let destinationBranch: String
    let sourceObjectID: String
    let destinationObjectID: String?
    let output: String

    var summary: String {
        if output.localizedCaseInsensitiveContains("[up to date]") {
            return "The remote branch is already up to date."
        }
        if output.localizedCaseInsensitiveContains("[new branch]") {
            return "The dry run reports that this would create a new remote branch."
        }
        if output.localizedCaseInsensitiveContains("Everything up-to-date") {
            return "The remote already contains this branch state."
        }
        return "Git completed the push dry run. Review the server response before publishing."
    }
}

/// Remote inspection and preview operations. Dry runs do not update remote refs.
extension GitService {
    func remoteHeads(
        named remote: String,
        in root: URL,
        overridePath: String? = nil
    ) async throws -> [GitRemoteHead] {
        try Self.validateSyncRemoteName(remote)
        let output = try await runGitOutput(
            ["ls-remote", "--heads", remote],
            in: root,
            overridePath: overridePath,
            authenticateWithGitHub: true
        )
        return Self.parseRemoteHeads(output)
    }

    func previewFetch(
        from remote: String,
        in root: URL,
        overridePath: String? = nil
    ) async throws -> String {
        try Self.validateSyncRemoteName(remote)
        return try await runGitOutput(
            ["fetch", "--dry-run", "--prune", remote],
            in: root,
            overridePath: overridePath,
            authenticateWithGitHub: true
        ).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func fetchRemote(
        named remote: String,
        in root: URL,
        overridePath: String? = nil
    ) async throws {
        try Self.validateSyncRemoteName(remote)
        try await runGit(
            ["fetch", "--prune", remote],
            in: root,
            overridePath: overridePath,
            authenticateWithGitHub: true
        )
    }

    /// Pushes a branch and lets Git configure its upstream in the same operation.
    /// This works for a newly created remote branch before a remote-tracking ref exists locally.
    func pushBranchAndSetUpstream(
        _ sourceBranch: String,
        to remote: String,
        as destinationBranch: String,
        in root: URL,
        overridePath: String? = nil
    ) async throws {
        try Self.validateSyncRemoteName(remote)
        try await validateBranchName(sourceBranch, in: root, overridePath: overridePath)
        try await validateBranchName(destinationBranch, in: root, overridePath: overridePath)
        try await runGit(
            ["push", "--set-upstream", remote, "\(sourceBranch):refs/heads/\(destinationBranch)"],
            in: root,
            overridePath: overridePath,
            authenticateWithGitHub: true
        )
    }

    func remoteBranchObjectID(
        named remote: String,
        branch: String,
        in root: URL,
        overridePath: String? = nil
    ) async throws -> String? {
        try Self.validateSyncRemoteName(remote)
        try await validateBranchName(branch, in: root, overridePath: overridePath)
        let output = try await runGitOutput(
            ["ls-remote", "--heads", remote, "refs/heads/\(branch)"],
            in: root,
            overridePath: overridePath,
            authenticateWithGitHub: true
        )
        return output.split(whereSeparator: \.isWhitespace).first.map(String.init)
    }

    func previewPush(
        _ sourceBranch: String,
        to remote: String,
        as destinationBranch: String,
        in root: URL,
        overridePath: String? = nil
    ) async throws -> GitRemotePushPreview {
        try Self.validateSyncRemoteName(remote)
        try await validateBranchName(sourceBranch, in: root, overridePath: overridePath)
        try await validateBranchName(destinationBranch, in: root, overridePath: overridePath)
        let sourceObjectID = try await runGitOutput(
            ["rev-parse", "--verify", "--quiet", "\(sourceBranch)^{commit}"],
            in: root,
            overridePath: overridePath
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        let destinationObjectID = try await remoteBranchObjectID(
            named: remote,
            branch: destinationBranch,
            in: root,
            overridePath: overridePath
        )
        let output = try await runGitOutput(
            [
                "push", "--dry-run", "--porcelain",
                remote,
                "\(sourceBranch):refs/heads/\(destinationBranch)"
            ],
            in: root,
            overridePath: overridePath,
            authenticateWithGitHub: true
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        return GitRemotePushPreview(
            remote: remote,
            sourceBranch: sourceBranch,
            destinationBranch: destinationBranch,
            sourceObjectID: sourceObjectID,
            destinationObjectID: destinationObjectID,
            output: output
        )
    }

    static func parseRemoteHeads(_ output: String) -> [GitRemoteHead] {
        output.split(whereSeparator: \.isNewline).compactMap { line in
            let fields = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
            guard fields.count == 2 else { return nil }
            let ref = String(fields[1])
            guard ref.hasPrefix("refs/heads/") else { return nil }
            let name = String(ref.dropFirst("refs/heads/".count))
            let objectID = String(fields[0])
            guard !name.isEmpty, !objectID.isEmpty else { return nil }
            return GitRemoteHead(name: name, objectID: objectID)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private static func validateSyncRemoteName(_ remote: String) throws {
        guard !remote.isEmpty,
              !remote.hasPrefix("-"),
              !remote.contains(where: \.isNewline) else {
            throw GitServiceError.invalidRemoteName
        }
    }
}
