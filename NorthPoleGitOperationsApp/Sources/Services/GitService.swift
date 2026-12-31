import Foundation

/// Local Git integration. Commands are argument-array based; user paths are never shell-interpolated.
struct GitService: Sendable {
    static func locateGit(overridePath: String? = nil) -> URL? {
        let fileManager = FileManager.default
        var candidates: [String] = []
        if let overridePath, !overridePath.isEmpty { candidates.append(overridePath) }
        if let developer = developerDirectoryGit() { candidates.append(developer) }
        candidates += ["/opt/homebrew/bin/git", "/usr/local/bin/git", "/usr/bin/git"]
        return candidates.first { fileManager.isExecutableFile(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }
    }

    func status(
        for directory: URL,
        overridePath: String? = nil,
        forceRefresh: Bool = false
    ) async throws -> GitStatus? {
        try await GitRepositoryStateBroker.shared.status(
            for: directory, overridePath: overridePath, forceRefresh: forceRefresh
        )
    }

    /// Uncached entry point used only by the shared broker.
    func uncachedStatus(for directory: URL, overridePath: String? = nil) async throws -> GitStatus? {
        try await Task.detached(priority: .utility) {
            try Self.readStatus(directory, gitURL: Self.locateGit(overridePath: overridePath))
        }.value
    }

    func stage(_ relativePath: String, in root: URL, overridePath: String? = nil) async throws {
        try await runGit(["add", "--", relativePath], in: root, overridePath: overridePath)
    }

    func unstage(_ relativePath: String, in root: URL, overridePath: String? = nil) async throws {
        try await runGit(["restore", "--staged", "--", relativePath], in: root, overridePath: overridePath)
    }

    func stageAll(in root: URL, overridePath: String? = nil) async throws {
        try await runGit(["add", "--all"], in: root, overridePath: overridePath)
    }

    /// Applies a selected, pre-reviewed file patch to the Git index without touching
    /// the working tree. A preflight check keeps stale patches from partially applying.
    func applyPatchToIndex(
        _ patch: String,
        reverse: Bool = false,
        in root: URL,
        overridePath: String? = nil
    ) async throws {
        guard patch.utf8.count <= 8_000_000,
              patch.contains("diff --git "),
              patch.contains("@@ ") else {
            throw GitServiceError.commandFailed("The selected diff does not contain an applicable text patch.")
        }

        let temporaryDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("NorthPoleGitPatch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: temporaryDirectory,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

        let patchURL = temporaryDirectory.appendingPathComponent("selected.patch")
        try Data(patch.utf8).write(to: patchURL, options: .atomic)

        var arguments = ["apply", "--cached", "--recount", "--whitespace=nowarn"]
        if reverse { arguments.append("--reverse") }
        arguments.append("--check")
        arguments.append(patchURL.path)
        try await runGit(arguments, in: root, overridePath: overridePath)

        arguments.removeLast()
        arguments.removeLast()
        arguments.append(patchURL.path)
        try await runGit(arguments, in: root, overridePath: overridePath)
    }

    func conflictStageContent(
        _ stage: Int,
        relativePath: String,
        in root: URL,
        overridePath: String? = nil
    ) async -> String? {
        guard (1...3).contains(stage), !relativePath.isEmpty else { return nil }
        return try? await runGitOutput(
            ["show", ":\(stage):\(relativePath)"],
            in: root,
            overridePath: overridePath
        )
    }

    func resolveConflict(
        _ relativePath: String,
        using side: GitConflictSide,
        in root: URL,
        overridePath: String? = nil
    ) async throws {
        let selector = side == .ours ? "--ours" : "--theirs"
        try await runGit(["checkout", selector, "--", relativePath], in: root, overridePath: overridePath)
        try await runGit(["add", "--", relativePath], in: root, overridePath: overridePath)
    }

    func markConflictResolved(
        _ relativePath: String,
        in root: URL,
        overridePath: String? = nil
    ) async throws {
        try await runGit(["add", "--", relativePath], in: root, overridePath: overridePath)
    }

    /// Abort whichever sequenced Git operation owns the current unmerged index.
    func abortConflictedOperation(in root: URL, overridePath: String? = nil) async throws {
        let operations: [(marker: String, arguments: [String])] = [
            ("rebase-merge", ["rebase", "--abort"]),
            ("rebase-apply", ["rebase", "--abort"]),
            ("CHERRY_PICK_HEAD", ["cherry-pick", "--abort"]),
            ("REVERT_HEAD", ["revert", "--abort"]),
            ("MERGE_HEAD", ["merge", "--abort"])
        ]

        for operation in operations {
            guard let markerPath = try? await runGitOutput(
                ["rev-parse", "--path-format=absolute", "--git-path", operation.marker],
                in: root,
                overridePath: overridePath
            ).trimmingCharacters(in: .whitespacesAndNewlines),
            !markerPath.isEmpty,
            FileManager.default.fileExists(atPath: markerPath) else { continue }

            try await runGit(operation.arguments, in: root, overridePath: overridePath)
            return
        }

        throw GitServiceError.commandFailed("No merge, rebase, cherry-pick or revert operation is currently in progress.")
    }

    func discardTrackedChanges(_ relativePath: String, in root: URL, overridePath: String? = nil) async throws {
        try await runGit(["restore", "--worktree", "--", relativePath], in: root, overridePath: overridePath)
    }

    func unstagedDiff(
        for entry: GitEntry,
        in root: URL,
        overridePath: String? = nil
    ) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            guard let gitURL = Self.locateGit(overridePath: overridePath) else {
                throw GitServiceError.gitNotFound
            }
            let arguments = entry.isUntracked
                ? ["diff", "--no-index", "--no-color", "--", "/dev/null", entry.path]
                : ["diff", "--no-ext-diff", "--no-color", "--", entry.path]
            let result = try Self.execute(gitURL, arguments: arguments, directory: root)
            guard result.status == 0 || (entry.isUntracked && result.status == 1) else {
                throw GitServiceError.commandFailed(result.output.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            return result.output
        }.value
    }

    func stagedDiff(
        for entry: GitEntry,
        in root: URL,
        overridePath: String? = nil
    ) async throws -> String {
        try await runGitOutput(
            ["diff", "--cached", "--no-ext-diff", "--no-color", "--", entry.path],
            in: root,
            overridePath: overridePath
        )
    }

    func commitHistory(
        in root: URL,
        limit: Int = 20,
        skip: Int = 0,
        overridePath: String? = nil,
        revision: String = "HEAD"
    ) async throws -> [GitCommit] {
        let output = try await runGitOutput(
            [
                "log",
                "--max-count=\(limit)",
                "--skip=\(skip)",
                "-z",
                "--format=%H%x00%h%x00%an%x00%ae%x00%aI%x00%s%x00%b",
                revision,
                "--"
            ],
            in: root,
            overridePath: overridePath
        )
        return Self.parseCommitHistory(output)
    }

    static func parseCommitHistory(_ output: String) -> [GitCommit] {
        var fields = output.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
        while fields.last?.isEmpty == true {
            fields.removeLast()
        }
        return stride(from: 0, to: fields.count, by: 7).compactMap { offset in
            guard offset + 6 < fields.count else { return nil }
            return GitCommit(
                hash: fields[offset],
                shortHash: fields[offset + 1],
                authorName: fields[offset + 2],
                authorEmail: fields[offset + 3],
                authoredAt: fields[offset + 4],
                subject: fields[offset + 5],
                body: fields[offset + 6]
            )
        }
    }

    func commitDetails(_ commit: GitCommit, in root: URL, overridePath: String? = nil) async throws -> String {
        try await runGitOutput(
            [
                "show",
                "--format=fuller",
                "--stat",
                "--patch",
                "--no-color",
                "--no-ext-diff",
                commit.hash,
                "--"
            ],
            in: root,
            overridePath: overridePath
        )
    }

    func localBranches(in root: URL, overridePath: String? = nil) async throws -> [String] {
        let output = try await runGitOutput(
            ["branch", "--format=%(refname:short)"],
            in: root,
            overridePath: overridePath
        )
        return output.split(whereSeparator: \.isNewline).map(String.init)
    }

    func branches(in root: URL, overridePath: String? = nil) async throws -> [GitBranch] {
        let output = try await runGitOutput(
            [
                "for-each-ref",
                "--format=%(refname)%09%(refname:short)%09%(objectname:short)%09%(upstream:short)%09%(upstream:track)%09%(HEAD)%09%(contents:subject)",
                "refs/heads",
                "refs/remotes"
            ],
            in: root,
            overridePath: overridePath
        )
        return Self.parseBranches(output)
    }

    func compareBranch(
        _ branch: GitBranch,
        to other: GitBranch,
        in root: URL,
        overridePath: String? = nil
    ) async throws -> GitBranchComparison {
        let output = try await runGitOutput(
            ["rev-list", "--left-right", "--count", "\(branch.fullName)...\(other.fullName)"],
            in: root,
            overridePath: overridePath
        )
        let counts = output.split(whereSeparator: \.isWhitespace).compactMap { Int($0) }
        guard counts.count == 2 else {
            throw GitServiceError.commandFailed("Git returned an invalid local-branch comparison.")
        }
        return GitBranchComparison(branchName: other.name, ahead: counts[0], behind: counts[1])
    }

    func compareBranchDetails(
        _ base: GitBranch,
        to compare: GitBranch,
        in root: URL,
        overridePath: String? = nil
    ) async throws -> GitBranchComparisonDetails {
        guard base.fullName != compare.fullName else {
            throw GitServiceError.commandFailed("Choose two different branches to compare.")
        }
        let range = "\(base.fullName)...\(compare.fullName)"
        let countsOutput = try await runGitOutput(
            ["rev-list", "--left-right", "--count", range],
            in: root,
            overridePath: overridePath
        )
        let counts = countsOutput.split(whereSeparator: \.isWhitespace).compactMap { Int($0) }
        guard counts.count == 2 else {
            throw GitServiceError.commandFailed("Git returned an invalid branch comparison.")
        }

        let filesOutput = try await runGitOutput(
            ["diff", "--name-only", "-z", range, "--"],
            in: root,
            overridePath: overridePath
        )
        let files = filesOutput
            .split(separator: "\0", omittingEmptySubsequences: true)
            .map(String.init)
        let summary = try await runGitOutput(
            ["diff", "--shortstat", range, "--"],
            in: root,
            overridePath: overridePath
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        let commits = try await commitHistory(
            in: root,
            limit: 16,
            skip: 0,
            overridePath: overridePath,
            revision: "\(base.fullName)..\(compare.fullName)"
        )

        return GitBranchComparisonDetails(
            baseName: base.name,
            compareName: compare.name,
            baseOnlyCommitCount: counts[0],
            compareOnlyCommitCount: counts[1],
            changedFiles: files,
            compareCommits: commits,
            summary: summary
        )
    }

    func branchComparisonDiff(
        base: GitBranch,
        compare: GitBranch,
        filePath: String,
        in root: URL,
        overridePath: String? = nil
    ) async throws -> String {
        try await runGitOutput(
            ["diff", "--no-color", "--no-ext-diff", "\(base.fullName)...\(compare.fullName)", "--", filePath],
            in: root,
            overridePath: overridePath
        )
    }

    static func parseBranches(_ output: String) -> [GitBranch] {
        output.split(whereSeparator: \.isNewline).compactMap { line in
            let fields = line.split(separator: "\t", maxSplits: 6, omittingEmptySubsequences: false)
                .map(String.init)
            guard fields.count == 7 else { return nil }
            let fullName = fields[0]
            guard !(fullName.hasPrefix("refs/remotes/") && fullName.hasSuffix("/HEAD")) else { return nil }
            return GitBranch(
                fullName: fullName,
                name: fields[1],
                objectID: fields[2],
                upstream: fields[3].isEmpty ? nil : fields[3],
                ahead: Self.trackCount("ahead", in: fields[4]),
                behind: Self.trackCount("behind", in: fields[4]),
                isCurrent: fields[5] == "*",
                subject: fields[6]
            )
        }
    }

    private static func trackCount(_ direction: String, in track: String) -> Int {
        guard let marker = track.range(of: direction) else { return 0 }
        let remainder = track[marker.upperBound...].drop(while: { !$0.isNumber })
        return Int(remainder.prefix(while: \.isNumber)) ?? 0
    }

    func remotes(in root: URL, overridePath: String? = nil) async throws -> [String] {
        let output = try await runGitOutput(["remote"], in: root, overridePath: overridePath)
        return output.split(whereSeparator: \.isNewline).map(String.init)
    }

    func remoteURL(
        named name: String,
        in root: URL,
        overridePath: String? = nil
    ) async throws -> String {
        try await runGitOutput(["remote", "get-url", name], in: root, overridePath: overridePath)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func addRemote(
        named name: String,
        url: String,
        in root: URL,
        overridePath: String? = nil
    ) async throws {
        let normalizedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedName.isEmpty,
              !normalizedName.hasPrefix("-"),
              !normalizedName.contains(where: \.isNewline) else {
            throw GitServiceError.invalidRemoteName
        }
        guard !normalizedURL.isEmpty,
              !normalizedURL.contains(where: \.isNewline) else {
            throw GitServiceError.invalidRemoteURL
        }
        try await runGit(
            ["remote", "add", normalizedName, normalizedURL],
            in: root,
            overridePath: overridePath
        )
    }

    func setRemoteURL(
        named name: String,
        url: String,
        in root: URL,
        overridePath: String? = nil
    ) async throws {
        let normalizedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedName.isEmpty,
              !normalizedName.hasPrefix("-"),
              !normalizedName.contains(where: \.isNewline) else {
            throw GitServiceError.invalidRemoteName
        }
        guard !normalizedURL.isEmpty,
              !normalizedURL.contains(where: \.isNewline) else {
            throw GitServiceError.invalidRemoteURL
        }
        try await runGit(
            ["remote", "set-url", normalizedName, normalizedURL],
            in: root,
            overridePath: overridePath
        )
    }

    func removeRemote(
        named name: String,
        in root: URL,
        overridePath: String? = nil
    ) async throws {
        guard !name.isEmpty, !name.hasPrefix("-"), !name.contains(where: \.isNewline) else {
            throw GitServiceError.invalidRemoteName
        }
        try await runGit(["remote", "remove", name], in: root, overridePath: overridePath)
    }

    func checkoutBranch(_ branch: String, in root: URL, overridePath: String? = nil) async throws {
        try await runGit(["switch", branch], in: root, overridePath: overridePath)
    }

    func checkoutRemoteBranch(_ branch: String, in root: URL, overridePath: String? = nil) async throws {
        try await runGit(["switch", "--track", branch], in: root, overridePath: overridePath)
    }

    func createBranch(
        _ name: String,
        from startPoint: String = "HEAD",
        checkout: Bool,
        in root: URL,
        overridePath: String? = nil
    ) async throws {
        guard !startPoint.isEmpty, !startPoint.hasPrefix("-"), !startPoint.contains(where: \.isNewline) else {
            throw GitServiceError.invalidStartPoint
        }
        try await validateBranchName(name, in: root, overridePath: overridePath)
        let arguments = checkout
            ? ["switch", "--create", name, startPoint]
            : ["branch", name, startPoint]
        try await runGit(arguments, in: root, overridePath: overridePath)
    }

    func renameBranch(
        _ branch: String,
        to newName: String,
        in root: URL,
        overridePath: String? = nil
    ) async throws {
        try await validateBranchName(newName, in: root, overridePath: overridePath)
        try await runGit(["branch", "--move", branch, newName], in: root, overridePath: overridePath)
    }

    func setUpstream(
        for branch: String,
        to upstream: String,
        in root: URL,
        overridePath: String? = nil
    ) async throws {
        try await runGit(
            ["branch", "--set-upstream-to=\(upstream)", branch],
            in: root,
            overridePath: overridePath
        )
    }

    func deleteBranch(_ branch: String, in root: URL, overridePath: String? = nil) async throws {
        try await runGit(["branch", "--delete", branch], in: root, overridePath: overridePath)
    }

    func fetchAll(in root: URL, overridePath: String? = nil) async throws {
        try await runGit(
            ["fetch", "--all", "--prune"],
            in: root,
            overridePath: overridePath,
            authenticateWithGitHub: true
        )
    }

    func pushBranch(
        _ branch: String,
        to remote: String,
        as destinationBranch: String,
        in root: URL,
        overridePath: String? = nil
    ) async throws {
        try await runGit(
            ["push", remote, "\(branch):refs/heads/\(destinationBranch)"],
            in: root,
            overridePath: overridePath,
            authenticateWithGitHub: true
        )
    }

    func mergeBranch(_ source: String, in root: URL, overridePath: String? = nil) async throws {
        try await runGit(["merge", "--no-edit", source], in: root, overridePath: overridePath)
    }

    func pullFastForward(
        branch: GitBranch,
        in root: URL,
        overridePath: String? = nil
    ) async throws {
        guard branch.upstream != nil else { throw GitServiceError.missingUpstream }
        if !branch.isCurrent {
            guard let status = try await status(for: root, overridePath: overridePath),
                  status.entries.isEmpty else {
                throw GitServiceError.dirtyWorkingTree
            }
            try await checkoutBranch(branch.name, in: root, overridePath: overridePath)
        }
        try await pullFastForward(in: root, overridePath: overridePath)
    }

    func bringBranches(
        _ sources: [GitBranch],
        into target: GitBranch,
        in root: URL,
        overridePath: String? = nil
    ) async throws {
        try validateBringSources(sources, target: target)
        let status = try await cleanWorkingTreeStatus(in: root, overridePath: overridePath)
        if sources.contains(where: \.isRemote) {
            try await fetchAll(in: root, overridePath: overridePath)
        }
        if status.branch != target.name {
            try await checkoutBranch(target.name, in: root, overridePath: overridePath)
        }
        try await mergeBringSources(sources, in: root, overridePath: overridePath)
    }

    private func mergeBringSources(
        _ sources: [GitBranch],
        in root: URL,
        overridePath: String?
    ) async throws {
        var completedMerges = 0
        for source in sources {
            do {
                try await mergeBranch(source.fullName, in: root, overridePath: overridePath)
                completedMerges += 1
            } catch {
                throw GitServiceError.bringMergeFailed(
                    source: source.name,
                    completedMerges: completedMerges,
                    reason: error.localizedDescription
                )
            }
        }
    }

    private func validateBringSources(_ sources: [GitBranch], target: GitBranch) throws {
        guard !target.isRemote else { throw GitServiceError.invalidBringTarget }
        guard !sources.isEmpty else { throw GitServiceError.noBringSources }
        guard !sources.contains(where: { $0.fullName == target.fullName }) else {
            throw GitServiceError.invalidBringTarget
        }
    }

    private func cleanWorkingTreeStatus(in root: URL, overridePath: String?) async throws -> GitStatus {
        guard let status = try await status(for: root, overridePath: overridePath) else {
            throw GitServiceError.notGitRepository
        }
        guard status.entries.isEmpty else { throw GitServiceError.dirtyWorkingTree }
        return status
    }

    func commit(_ message: String, in root: URL, overridePath: String? = nil) async throws {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw GitServiceError.emptyCommitMessage }
        try await runGit(["commit", "-m", trimmed], in: root, overridePath: overridePath)
    }

    func commit(
        subject: String,
        body: String,
        in root: URL,
        overridePath: String? = nil
    ) async throws {
        let normalizedSubject = subject.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedSubject.isEmpty else { throw GitServiceError.emptyCommitMessage }
        var arguments = ["commit", "-m", normalizedSubject]
        if !normalizedBody.isEmpty {
            arguments.append(contentsOf: ["-m", normalizedBody])
        }
        try await runGit(arguments, in: root, overridePath: overridePath)
    }

    func pullFastForward(in root: URL, overridePath: String? = nil) async throws {
        try await runGit(
            ["pull", "--ff-only"],
            in: root,
            overridePath: overridePath,
            authenticateWithGitHub: true
        )
    }

    func applyReviewedFastForwardUpdate(
        branch: String,
        upstream: String,
        localObjectID: String,
        upstreamObjectID: String,
        in root: URL,
        overridePath: String? = nil
    ) async throws -> Int {
        guard let current = try await status(for: root, overridePath: overridePath, forceRefresh: true),
              current.branch == branch,
              current.upstream == upstream else {
            throw GitServiceError.safeUpdatePreviewStale
        }
        guard current.entries.isEmpty else { throw GitServiceError.dirtyWorkingTree }

        let localHead = try await runGitOutput(["rev-parse", "--verify", "HEAD^{commit}"], in: root, overridePath: overridePath)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let upstreamHead = try await runGitOutput(
            ["rev-parse", "--verify", "\(upstream)^{commit}"],
            in: root,
            overridePath: overridePath
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        guard localHead == localObjectID, upstreamHead == upstreamObjectID else {
            throw GitServiceError.safeUpdatePreviewStale
        }
        guard current.ahead == 0 else { throw GitServiceError.safeUpdateCannotFastForward }
        guard current.behind > 0 else { return 0 }

        try await runGit(["merge", "--ff-only", upstream], in: root, overridePath: overridePath)
        return current.behind
    }

    func push(in root: URL, overridePath: String? = nil) async throws {
        try await runGit(["push"], in: root, overridePath: overridePath, authenticateWithGitHub: true)
    }

    func publishBranch(to remote: String, in root: URL, overridePath: String? = nil) async throws {
        try await runGit(
            ["push", "--set-upstream", remote, "HEAD"],
            in: root,
            overridePath: overridePath,
            authenticateWithGitHub: true
        )
    }

    func publishBranch(
        _ branch: String,
        to remote: String,
        in root: URL,
        overridePath: String? = nil
    ) async throws {
        try await runGit(
            ["push", "--set-upstream", remote, branch],
            in: root,
            overridePath: overridePath,
            authenticateWithGitHub: true
        )
    }

    func validateBranchName(
        _ name: String,
        in root: URL,
        overridePath: String?
    ) async throws {
        do {
            try await runGit(["check-ref-format", "--branch", name], in: root, overridePath: overridePath)
        } catch let error as GitServiceError {
            if case .commandFailed = error {
                throw GitServiceError.invalidBranchName(name)
            }
            throw error
        }
    }

    func setUpstreamOrPublishMatchingBranch(
        _ branch: String,
        to remote: String,
        in root: URL,
        overridePath: String? = nil
    ) async throws {
        let remoteBranch = "refs/heads/\(branch)"
        let remoteResult = try await runGitOutput(
            ["ls-remote", "--heads", remote, remoteBranch],
            in: root,
            overridePath: overridePath,
            authenticateWithGitHub: true
        )
        guard !remoteResult.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            try await publishBranch(branch, to: remote, in: root, overridePath: overridePath)
            return
        }
        try await runGit(
            ["fetch", remote, "\(remoteBranch):refs/remotes/\(remote)/\(branch)"],
            in: root,
            overridePath: overridePath,
            authenticateWithGitHub: true
        )
        try await setUpstream(for: branch, to: "\(remote)/\(branch)", in: root, overridePath: overridePath)
    }

    func runGit(
        _ arguments: [String],
        in root: URL,
        overridePath: String? = nil,
        authenticateWithGitHub: Bool = false
    ) async throws {
        _ = try await runGitOutput(
            arguments,
            in: root,
            overridePath: overridePath,
            authenticateWithGitHub: authenticateWithGitHub
        )
    }

    func runGitOutput(
        _ arguments: [String],
        in root: URL,
        overridePath: String? = nil,
        authenticateWithGitHub: Bool = false
    ) async throws -> String {
        let output = try await Task.detached(priority: .userInitiated) {
            guard let gitURL = Self.locateGit(overridePath: overridePath) else { throw GitServiceError.gitNotFound }
            let result = try Self.execute(
                gitURL,
                arguments: arguments,
                directory: root,
                authenticateWithGitHub: authenticateWithGitHub
            )
            guard result.status == 0 else { throw GitServiceError.commandFailed(result.output.trimmingCharacters(in: .whitespacesAndNewlines)) }
            return result.output
        }.value

        if Self.invalidatesRepositorySnapshot(arguments) {
            await GitRepositoryStateBroker.shared.invalidate(folder: root)
            NotificationCenter.default.post(name: .rbwmGitStatusChanged, object: root.standardizedFileURL)
        }
        return output
    }

    private static func invalidatesRepositorySnapshot(_ arguments: [String]) -> Bool {
        guard let command = arguments.first else { return false }
        let options = Array(arguments.dropFirst())
        switch command {
        case "add", "rm", "mv", "commit", "merge", "rebase", "cherry-pick",
             "revert", "reset", "restore", "switch", "checkout", "fetch",
             "pull", "push", "stash", "update-ref", "clean", "apply":
            return true
        case "branch":
            let readOnly = options.contains(where: {
                $0.hasPrefix("--format=") || [
                    "--format", "--list", "-a", "--all", "-r", "--remotes",
                    "--show-current", "-v", "--verbose", "--contains", "--merged",
                    "--no-merged"
                ].contains($0)
            })
            return !readOnly
        case "worktree":
            return options.contains(where: { ["add", "remove", "prune", "move", "lock", "unlock"].contains($0) })
        case "remote":
            return options.contains(where: { ["add", "remove", "rename", "set-url"].contains($0) })
        case "config":
            return !options.contains(where: { ["--get", "--get-all", "--get-regexp", "--list", "--show-origin"].contains($0) })
                && (options.contains("--unset") || options.contains("--unset-all") || options.contains("--replace-all")
                    || options.contains("--add") || options.count >= 2)
        default:
            return false
        }
    }

    private static func readStatus(_ directory: URL, gitURL: URL?) throws -> GitStatus? {
        guard let gitURL else { throw GitServiceError.gitNotFound }
        let rootResult = try execute(gitURL, arguments: ["rev-parse", "--show-toplevel"], directory: directory)
        guard rootResult.status == 0, let rootPath = rootResult.output.split(whereSeparator: \.isNewline).first else {
            return nil
        }
        let root = URL(fileURLWithPath: String(rootPath), isDirectory: true)
        let statusResult = try execute(
            gitURL,
            arguments: ["status", "--porcelain=v2", "--branch", "--untracked-files=all", "-z"],
            directory: root
        )
        guard statusResult.status == 0 else {
            throw GitServiceError.commandFailed(statusResult.output)
        }
        let initialStatus = parseStatus(statusResult.output, root: root)
        let unpushedPaths: Set<String>
        if initialStatus.ahead > 0, let upstream = initialStatus.upstream {
            let diffResult = try execute(
                gitURL,
                arguments: ["diff", "--name-only", "-z", "\(upstream)...HEAD"],
                directory: root
            )
            unpushedPaths = diffResult.status == 0
                ? Set(diffResult.output.split(separator: "\0", omittingEmptySubsequences: true).map(String.init))
                : []
        } else {
            unpushedPaths = []
        }
        return parseStatus(statusResult.output, root: root, unpushedPaths: unpushedPaths)
    }

    private struct ParsedStatus {
        var branch: String?
        var head: String?
        var upstream: String?
        var ahead = 0
        var behind = 0
        var entries: [GitEntry] = []
    }

    // swiftlint:disable:next function_body_length
    static func parseStatus(
        _ output: String,
        root: URL,
        unpushedPaths: Set<String> = []
    ) -> GitStatus {
        var parsed = ParsedStatus()
        let isNULTerminated = output.contains("\0")
        let records: [String]

        if isNULTerminated {
            records = output
                .split(separator: "\0", omittingEmptySubsequences: true)
                .flatMap { record in
                    guard record.hasPrefix("# ") else { return [String(record)] }
                    var remainder = record[...]
                    var headers: [String] = []
                    while remainder.hasPrefix("# ") {
                        if let newline = remainder.firstIndex(of: "\n") {
                            headers.append(String(remainder[..<newline]))
                            remainder = remainder[remainder.index(after: newline)...]
                        } else {
                            headers.append(String(remainder))
                            remainder = remainder[remainder.endIndex...]
                        }
                    }
                    if !remainder.isEmpty { headers.append(String(remainder)) }
                    return headers
                }
        } else {
            records = output.split(whereSeparator: \.isNewline).map(String.init)
        }

        var index = 0
        while index < records.count {
            let record = records[index]
            if record.hasPrefix("# branch.") {
                updateBranchMetadata(record, parsed: &parsed)
            } else if let entry = parseEntry(
                record,
                unpushedPaths: unpushedPaths,
                isNULTerminated: isNULTerminated
            ) {
                parsed.entries.append(entry)
                // Porcelain v2 -z stores a rename's source path in the next NUL record.
                if isNULTerminated && record.hasPrefix("2 ") {
                    index += 1
                }
            }
            index += 1
        }
        return GitStatus(
            root: root,
            repoName: root.lastPathComponent,
            branch: parsed.branch,
            shortHead: parsed.head,
            upstream: parsed.upstream,
            ahead: parsed.ahead,
            behind: parsed.behind,
            entries: parsed.entries,
            unpushedPaths: unpushedPaths
        )
    }

    private static func updateBranchMetadata(_ line: String, parsed: inout ParsedStatus) {
        if line.hasPrefix("# branch.head ") {
            let value = String(line.dropFirst("# branch.head ".count))
            parsed.branch = value == "(detached)" ? nil : value
        } else if line.hasPrefix("# branch.oid ") {
            parsed.head = String(line.dropFirst("# branch.oid ".count)).prefix(8).description
        } else if line.hasPrefix("# branch.upstream ") {
            parsed.upstream = String(line.dropFirst("# branch.upstream ".count))
        } else if line.hasPrefix("# branch.ab ") {
            let values = line.split(separator: " ")
            if values.count >= 4 {
                parsed.ahead = Int(values[2].dropFirst()) ?? 0
                parsed.behind = Int(values[3].dropFirst()) ?? 0
            }
        }
    }

    private static func parseEntry(
        _ line: String,
        unpushedPaths: Set<String>,
        isNULTerminated: Bool = false
    ) -> GitEntry? {
        if line.hasPrefix("? ") {
            return GitEntry(
                path: String(line.dropFirst(2)), index: nil, worktree: .added,
                isUntracked: true, isConflicted: false, isUnpushed: false, modifiedDate: nil
            )
        }
        guard line.hasPrefix("1 ") || line.hasPrefix("2 ") || line.hasPrefix("u ") else { return nil }
        let marker = line.first ?? "1"
        let limit = marker == "1" ? 8 : (marker == "2" ? 9 : 10)
        let fields = line.split(separator: " ", maxSplits: limit, omittingEmptySubsequences: false)
        guard fields.count > 2 else { return nil }
        let statusPair = String(fields[1])
        let indexCode = statusPair.first ?? "."
        let worktreeCode = statusPair.dropFirst().first ?? "."
        let rawPath = String(fields.last ?? "")
        let path = marker == "2" && !isNULTerminated
            ? String(rawPath.split(separator: "\t", maxSplits: 1).first ?? "")
            : rawPath
        return GitEntry(
            path: path,
            index: change(for: indexCode),
            worktree: change(for: worktreeCode),
            isUntracked: false,
            isConflicted: marker == "u" || statusPair.contains("U") || statusPair == "AA" || statusPair == "DD",
            isUnpushed: unpushedPaths.contains(path),
            modifiedDate: nil
        )
    }

    private static func change(for code: Character) -> GitChange? {
        switch code {
        case "M": .modified
        case "A", "C": .added
        case "D": .deleted
        case "R": .renamed
        case "T": .typeChanged
        default: nil
        }
    }

    private static func execute(
        _ gitURL: URL,
        arguments: [String],
        directory: URL,
        authenticateWithGitHub: Bool = false
    ) throws -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = gitURL
        process.currentDirectoryURL = directory
        var commandArguments = arguments
        var environment = ProcessInfo.processInfo.environment
        environment["GIT_TERMINAL_PROMPT"] = "0"
        environment["GCM_INTERACTIVE"] = "Never"
        if authenticateWithGitHub {
            try GitHubGitAskPass.configure(arguments: &commandArguments)
        }
        process.arguments = commandArguments
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(bytes: data, encoding: .utf8) ?? "")
    }

    private static func developerDirectoryGit() -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcode-select")
        process.arguments = ["-p"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return nil }
            let developer = (String(bytes: data, encoding: .utf8) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let path = URL(fileURLWithPath: developer).appendingPathComponent("usr/bin/git").path
            return FileManager.default.isExecutableFile(atPath: path) ? path : nil
        } catch {
            return nil
        }
    }
}

enum GitServiceError: Error, LocalizedError, Sendable {
    case gitNotFound
    case emptyCommitMessage
    case invalidBranchName(String)
    case invalidStartPoint
    case dirtyWorkingTree
    case notGitRepository
    case missingUpstream
    case invalidRemoteName
    case invalidRemoteURL
    case safeUpdatePreviewStale
    case safeUpdateCannotFastForward
    case remoteBranchAlreadyExists(String)
    case remoteBranchNotFound(String)
    case remoteBranchNameUnchanged(String)
    case remoteBranchTrackingUpdateFailed(name: String, reason: String)
    case remoteBranchRenameLocalUpdateFailed(oldName: String, newName: String, reason: String)
    case remoteBranchDeleteLocalCleanupFailed(name: String, reason: String)
    case noBringSources
    case invalidBringTarget
    case bringMergeFailed(source: String, completedMerges: Int, reason: String)
    case commandFailed(String)

    var errorDescription: String? {
        switch self {
        case .gitNotFound: "Git was not found. Install Xcode Command Line Tools or set a Git path in Settings."
        case .emptyCommitMessage: "Enter a commit message before committing."
        case .invalidBranchName(let name): "“\(name)” is not a valid Git branch name."
        case .invalidStartPoint: "Enter a valid branch or commit as the start point."
        case .dirtyWorkingTree: "Commit or stash your working-tree changes before switching branches or bringing changes."
        case .notGitRepository: "This folder is not inside a Git repository."
        case .missingUpstream: "This branch does not have an upstream configured."
        case .invalidRemoteName: "Enter a valid remote name."
        case .invalidRemoteURL: "Enter a valid remote URL."
        case .safeUpdatePreviewStale: "The branch or remote-tracking reference changed after review. Fetch and preview the update again."
        case .safeUpdateCannotFastForward: "This branch has local-only commits and cannot be safely fast-forwarded. Reconcile it manually."
        case .remoteBranchAlreadyExists(let name): "Remote branch \(name) already exists."
        case .remoteBranchNotFound(let name): "Remote branch \(name) was not found on the selected remote."
        case .remoteBranchNameUnchanged(let name): "Remote branch \(name) already has that name."
        case .remoteBranchTrackingUpdateFailed(let name, let reason):
            "Remote branch \(name) was created, but its local tracking reference could not be updated: \(reason)"
        case .remoteBranchRenameLocalUpdateFailed(let oldName, let newName, let reason):
            "Remote branch \(oldName) was renamed to \(newName), but local tracking information could not be updated: \(reason)"
        case .remoteBranchDeleteLocalCleanupFailed(let name, let reason):
            "Remote branch \(name) was deleted, but its local tracking reference could not be removed: \(reason)"
        case .noBringSources: "Select at least one source branch to bring."
        case .invalidBringTarget: "Choose a local target branch different from the selected source branches."
        case .bringMergeFailed(let source, let completedMerges, let reason):
            Self.bringMergeDescription(source: source, completedMerges: completedMerges, reason: reason)
        case .commandFailed(let output): output.isEmpty ? "Git command failed." : output
        }
    }

    private static func bringMergeDescription(source: String, completedMerges: Int, reason: String) -> String {
        let completedMessage = completedMerges == 0
            ? "No earlier source branches were merged."
            : "\(completedMerges) earlier source branch(es) were merged and remain in the target."
        return "Could not merge \(source). \(completedMessage) Resolve the conflict or abort the merge. \(reason)"
    }
}
