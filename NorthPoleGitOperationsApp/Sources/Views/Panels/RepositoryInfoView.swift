import AppKit
import SwiftUI

struct RepositoryInfoWindow: Codable, Hashable {
    let root: URL
    init(root: URL) { self.root = root.standardizedFileURL }
}

struct RepositoryPublishWindow: Codable, Hashable {
    let root: URL
    init(root: URL) { self.root = root.standardizedFileURL }
}

private enum RepositoryInfoSection: String, CaseIterable, Identifiable {
    case overview = "Overview"
    case changes = "Staging & changes"
    case branches = "Branches"
    case worktrees = "Worktrees"
    case history = "History"
    case remotes = "Remotes"
    case activity = "Tags & stashes"

    var id: Self { self }
    var icon: String {
        switch self {
        case .overview: "square.grid.2x2"
        case .changes: "tray.full"
        case .branches: "arrow.triangle.branch"
        case .worktrees: "rectangle.stack"
        case .history: "clock.arrow.circlepath"
        case .remotes: "network"
        case .activity: "tag"
        }
    }
}

private struct RepositoryRemote: Identifiable {
    let name: String
    let url: String
    var id: String { name }
}

private struct RepositoryAction {
    let title: String
    let detail: String
    let operation: () async throws -> Void
}

@MainActor
struct RepositoryInfoView: View {
    let root: URL
    @Environment(\.openWindow) private var openWindow
    @State private var section: RepositoryInfoSection = .overview
    @State private var status: GitStatus?
    @State private var branches: [GitBranch] = []
    @State private var worktrees: [GitWorktree] = []
    @State private var remotes: [RepositoryRemote] = []
    @State private var commits: [GitCommit] = []
    @State private var hasMore = false
    @State private var loading = false
    @State private var historyLoading = false
    @State private var historyRequestID = UUID()
    @State private var busy = false
    @State private var issue: String?
    @State private var notice: String?
    @State private var commitMessage = ""
    @State private var branchFilter = ""
    @State private var historyRevision = "HEAD"
    @State private var stashMessage = ""
    @State private var stashUntracked = false
    @State private var metadata: [(String, String)] = []
    @State private var tags: [String] = []
    @State private var stashes: [String] = []
    @State private var pending: RepositoryAction?
    private let git = GitService()
    private var gitPath: String? { UserDefaults.standard.string(forKey: "rbwm.gitPathOverride") }
    private var repository: URL { status?.root ?? root }
    private var staged: [GitEntry] { status?.entries.filter { $0.index != nil } ?? [] }
    private var unstaged: [GitEntry] { status?.entries.filter { $0.worktree != nil || $0.isUntracked } ?? [] }
    private var conflicts: [GitEntry] { status?.entries.filter(\.isConflicted) ?? [] }
    private var localBranches: [GitBranch] { branches.filter { !$0.isRemote } }
    private var remoteBranches: [GitBranch] { branches.filter(\.isRemote) }

    var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 12) {
                    Image(systemName: "folder.fill")
                        .font(.system(size: 28))
                        .foregroundStyle(Color.themeAccent)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(root.lastPathComponent).font(.title2.bold())
                        Text(root.path).font(.caption).foregroundStyle(Color.textSecondary)
                            .textSelection(.enabled).lineLimit(2)
                    }
                    Spacer()
                    if loading || busy { ProgressView().controlSize(.small) }
                    Button("Refresh", systemImage: "arrow.clockwise") {
                        Task { await reload() }
                    }.disabled(loading || busy)
                    if status != nil {
                        Button("Git Workspace", systemImage: "macwindow") {
                            openWindow(value: GitWorkspaceWindow(root: repository))
                        }
                    }
                }
                .padding(20)
                NorthPoleInlineTabs(items: RepositoryInfoSection.allCases, selection: $section,
                                    title: { $0.rawValue }, icon: { $0.icon })
                    .padding(.horizontal, 20)
                    .padding(.bottom, 12)
                Divider()
                if let notice {
                    HStack {
                        Text(notice).textSelection(.enabled)
                        Spacer()
                        Button("Dismiss") { self.notice = nil }
                    }
                    .padding(10)
                    .background(.regularMaterial)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if loading && status == nil {
                            ProgressView("Reading repository…")
                        } else if let issue {
                            Label(issue, systemImage: "exclamationmark.triangle")
                                .foregroundStyle(.orange).textSelection(.enabled)
                            Button("Initialize Git…") {
                                openWindow(value: GitInitializationWindow(root: root))
                            }
                        } else if status != nil {
                            switch section {
                            case .overview: overview
                            case .changes: changes
                            case .branches: branchList
                            case .worktrees: worktreeList
                            case .history: history
                            case .remotes: remoteList
                            case .activity: activity
                            }
                        }
                    }
                    .padding(20)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .background(Color.canvasBackground)
        .frame(minWidth: 780, minHeight: 540)
        .task(id: root) { await reload() }
        .confirmationDialog(
            pending?.title ?? "Confirm operation",
            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
            titleVisibility: .visible
        ) {
            if let action = pending {
                Button(action.title) {
                    pending = nil
                    run(action.operation)
                }
            }
            Button("Cancel", role: .cancel) { pending = nil }
        } message: {
            if let action = pending { Text(action.detail) }
        }
    }

    private var overview: some View {
        Group {
            title("Repository overview", "Local state and recorded upstream information.")
            HStack(spacing: 10) {
                metric("Changes", status?.entries.count ?? 0, .changes)
                metric("Branches", localBranches.count, .branches)
                metric("Worktrees", worktrees.count, .worktrees)
            }
            card {
                LabeledContent("Current branch", value: status?.branch ?? "Detached HEAD")
                LabeledContent("Upstream", value: status?.upstream ?? "Not configured")
                LabeledContent("Ahead / behind", value: "↑\(status?.ahead ?? 0)  ↓\(status?.behind ?? 0)")
                LabeledContent("Working tree", value: conflicts.isEmpty
                    ? ((status?.entries.isEmpty ?? true) ? "Clean" : "Changes present")
                    : "\(conflicts.count) conflicts")
            }
            if !metadata.isEmpty {
                card {
                    Text("Repository details").font(.headline)
                    ForEach(metadata, id: \.0) { item in
                        LabeledContent(item.0) {
                            Text(item.1).textSelection(.enabled).multilineTextAlignment(.trailing)
                        }
                    }
                }
            }
            card {
                Text("Quick actions").font(.headline)
                HStack {
                    Button("Review changes") { section = .changes }
                    Button("Fetch remotes") { requestFetch() }.disabled(remotes.isEmpty || busy)
                    Button("Publish to GitHub…") { publish() }
                }
                HStack {
                    Button("Push") { requestCurrentSync(push: true) }
                        .disabled(busy || status?.upstream == nil || (status?.ahead ?? 0) == 0 || (status?.behind ?? 0) > 0)
                    Button("Pull (fast-forward)") { requestCurrentSync(push: false) }
                        .disabled(busy || status?.upstream == nil || (status?.behind ?? 0) == 0 || (status?.ahead ?? 0) > 0)
                }
            }
        }
    }

    private var changes: some View {
        Group {
            title("Staging & changes", "A file can appear in both lists when it has staged and unstaged edits.")
            HStack {
                Text("\(staged.count) staged · \(unstaged.count) unstaged · \(conflicts.count) conflicted")
                    .foregroundStyle(Color.textSecondary)
                Spacer()
                Button("Stage all") { run { try await git.stageAll(in: repository, overridePath: gitPath) } }
                    .disabled(busy || unstaged.isEmpty || !conflicts.isEmpty)
            }
            if !conflicts.isEmpty {
                Label("Resolve conflicts before committing.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            card {
                Text("Commit staged changes").font(.headline)
                TextField("Commit message", text: $commitMessage).textFieldStyle(.roundedBorder)
                Button("Commit staged changes") {
                    let message = commitMessage
                    run {
                        try await git.commit(message, in: repository, overridePath: gitPath)
                        commitMessage = ""
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(busy || staged.isEmpty || !conflicts.isEmpty ||
                    commitMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            fileList("Unstaged and untracked", entries: unstaged, isStaged: false)
            fileList("Staged", entries: staged, isStaged: true)
        }
    }

    private func fileList(_ name: String, entries: [GitEntry], isStaged: Bool) -> some View {
        card {
            Text("\(name) · \(entries.count)").font(.headline)
            if entries.isEmpty { muted("No files in this section.") }
            ForEach(entries) { entry in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.path).textSelection(.enabled)
                        Text(entry.isConflicted ? "Conflict" : (entry.isUntracked ? "Untracked" :
                            ((isStaged ? entry.index : entry.worktree)?.rawValue.capitalized ?? "Changed")))
                            .font(.caption).foregroundStyle(Color.textSecondary)
                    }
                    Spacer()
                    Button("Diff") {
                        openWindow(value: GitDiffWindow(entry: entry, root: repository,
                            entries: status?.entries ?? [], scope: isStaged ? .staged : .unstaged))
                    }
                    Button(isStaged ? "Unstage" : "Stage") {
                        run {
                            if isStaged { try await git.unstage(entry.path, in: repository, overridePath: gitPath) }
                            else { try await git.stage(entry.path, in: repository, overridePath: gitPath) }
                        }
                    }.disabled(busy || entry.isConflicted)
                }
                Divider()
            }
        }
    }

    private var branchList: some View {
        Group {
            title("Branches", "Tracking counts use the last fetched remote refs.")
            TextField("Filter branches", text: $branchFilter).textFieldStyle(.roundedBorder)
            branchGroup("Local branches", list: localBranches)
            branchGroup("Remote branches", list: remoteBranches)
        }
    }

    private func branchGroup(_ name: String, list: [GitBranch]) -> some View {
        card {
            let matches = list.filter { branchFilter.isEmpty || $0.name.localizedCaseInsensitiveContains(branchFilter) }
            Text("\(name) · \(matches.count)").font(.headline)
            if matches.isEmpty { muted("No matching branches.") }
            ForEach(matches) { branch in
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(branch.name + (branch.isCurrent ? " · current" : ""))
                            .fontWeight(branch.isCurrent ? .semibold : .regular)
                        Text(branch.isRemote ? branch.objectID :
                            "\(branch.upstream ?? "No upstream") · ↑\(branch.ahead) ↓\(branch.behind)")
                            .font(.caption).foregroundStyle(Color.textSecondary)
                    }
                    Spacer()
                    if !branch.isRemote, branch.upstream != nil {
                        Button("Push") { requestBranchSync(branch, push: true) }
                            .disabled(busy || branch.ahead == 0 || branch.behind > 0)
                        Button("Pull") { requestBranchSync(branch, push: false) }
                            .disabled(busy || branch.behind == 0 || branch.ahead > 0)
                    }
                    if !branch.isRemote && !remotes.isEmpty {
                        Menu("Publish to…") {
                            ForEach(remotes) { remote in
                                Button(remote.name) {
                                    pending = RepositoryAction(title: "Publish branch",
                                        detail: "Push \(branch.name) to \(remote.name) and set its upstream.") {
                                        try await git.publishBranch(branch.name, to: remote.name,
                                            in: repository, overridePath: gitPath)
                                    }
                                }
                            }
                        }
                        .menuIndicator(.hidden)
                        .disabled(busy)
                    }
                }
                Divider()
            }
        }
    }

    private var worktreeList: some View {
        Group {
            title("Worktrees", "Registered working directories for this repository.")
            if worktrees.isEmpty { muted("No worktrees found.") }
            ForEach(worktrees) { tree in
                card {
                    HStack {
                        Text(tree.path.lastPathComponent).font(.headline)
                        Spacer()
                        Button("Git Workspace") { openWindow(value: GitWorkspaceWindow(root: tree.path)) }
                            .disabled(tree.isBare)
                        Button("Reveal") { NSWorkspace.shared.activateFileViewerSelecting([tree.path]) }
                    }
                    Text(tree.path.path).font(.caption).textSelection(.enabled)
                    Text("\(tree.branch ?? (tree.isDetached ? "Detached HEAD" : "No branch")) · \(tree.head.map { String($0.prefix(8)) } ?? "No HEAD")")
                        .foregroundStyle(Color.textSecondary)
                    if tree.isLocked { Label(tree.lockReason ?? "Locked", systemImage: "lock") }
                    if tree.isBare { Text("Bare repository") }
                }
            }
        }
    }

    private var history: some View {
        Group {
            title("Commit history", "Choose a branch to browse its history, 20 commits at a time.")
            Picker("History for", selection: $historyRevision) {
                Text("Current HEAD").tag("HEAD")
                ForEach(localBranches) { branch in
                    Text(branch.name).tag(branch.fullName)
                }
            }
            .onChange(of: historyRevision) { _, _ in
                Task { await loadHistory(reset: true) }
            }
            card {
                if commits.isEmpty { muted("No commits loaded.") }
                ForEach(commits) { commit in
                    Button {
                        openWindow(value: GitCommitDiffWindow(commit: commit, root: repository, gitOverridePath: gitPath))
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(commit.subject).font(.headline)
                            Text("\(commit.shortHash) · \(commit.authorName) · \(commit.authoredAt)")
                                .font(.caption).foregroundStyle(Color.textSecondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    Divider()
                }
                if hasMore {
                    Button(historyLoading ? "Loading…" : "Load 20 more") {
                        Task { await loadHistory(reset: false) }
                    }.disabled(historyLoading || busy)
                }
            }
        }
    }

    private var remoteList: some View {
        Group {
            title("Remotes", "Configured destinations and the current branch's recorded tracking state.")
            HStack {
                Button("Fetch remotes") { requestFetch() }.disabled(remotes.isEmpty || busy)
                Button("Publish to GitHub…") { publish() }
            }
            if remotes.isEmpty { muted("No remotes configured. Publish to create a GitHub repository.") }
            ForEach(remotes) { remote in
                card {
                    Text(remote.name).font(.headline)
                    Text(remote.url).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                    Text("\(branches.filter { $0.isRemote && $0.name.hasPrefix(remote.name + "/") }.count) recorded remote branches")
                        .foregroundStyle(Color.textSecondary)
                }
            }
            card {
                LabeledContent("Current upstream", value: status?.upstream ?? "Not configured")
                LabeledContent("Ahead / behind", value: "↑\(status?.ahead ?? 0)  ↓\(status?.behind ?? 0)")
                HStack {
                    Button("Push to upstream") { requestCurrentSync(push: true) }
                        .disabled(busy || status?.upstream == nil || (status?.ahead ?? 0) == 0 || (status?.behind ?? 0) > 0)
                    Button("Pull from upstream") { requestCurrentSync(push: false) }
                        .disabled(busy || status?.upstream == nil || (status?.behind ?? 0) == 0 || (status?.ahead ?? 0) > 0)
                }
            }
        }
    }

    private var activity: some View {
        Group {
            title("Tags & stashes", "Local tags and saved work in the stash.")
            card {
                Text("Tags · \(tags.count)").font(.headline)
                if tags.isEmpty { muted("No tags.") }
                ForEach(tags, id: \.self) { Text($0).textSelection(.enabled) }
            }
            card {
                Text("Stashes · \(stashes.count)").font(.headline)
                if stashes.isEmpty { muted("No stashes.") }
                ForEach(Array(stashes.enumerated()), id: \.offset) { index, stash in
                    HStack {
                        Text(stash).textSelection(.enabled)
                        Spacer()
                        Button("Apply") {
                            pending = RepositoryAction(title: "Apply stash",
                                detail: "Apply stash@{\(index)} to the working tree. This may cause conflicts.") {
                                try await git.runGit(["stash", "apply", "stash@{\(index)}"],
                                    in: repository, overridePath: gitPath)
                            }
                        }.disabled(busy)
                    }
                }
                Divider()
                TextField("Stash message (optional)", text: $stashMessage).textFieldStyle(.roundedBorder)
                Toggle("Include untracked files", isOn: $stashUntracked)
                Button("Create stash…") {
                    let message = stashMessage.trimmingCharacters(in: .whitespacesAndNewlines)
                    let includeUntracked = stashUntracked
                    pending = RepositoryAction(title: "Create stash",
                        detail: "Save current changes to the stash and remove them from the working tree.") {
                        var args = ["stash", "push"]
                        if includeUntracked { args.append("--include-untracked") }
                        if !message.isEmpty { args += ["-m", message] }
                        try await git.runGit(args, in: repository, overridePath: gitPath)
                        stashMessage = ""
                    }
                }.disabled(busy || (status?.entries.isEmpty ?? true) || !conflicts.isEmpty)
            }
        }
    }

    private func title(_ name: String, _ subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name).font(.title2.bold())
            Text(subtitle).foregroundStyle(Color.textSecondary)
        }
    }

    private func muted(_ text: String) -> some View {
        Text(text).foregroundStyle(Color.textSecondary).font(.callout)
    }

    private func card<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10, content: content)
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(NorthPoleSurface(radius: 12))
    }

    private func metric(_ name: String, _ count: Int, _ destination: RepositoryInfoSection) -> some View {
        Button { section = destination } label: {
            VStack(alignment: .leading, spacing: 5) {
                Text("\(count)").font(.title.bold())
                Text(name).font(.caption)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(NorthPoleSurface(radius: 12))
        }
        .buttonStyle(.plain)
    }

    private func publish() {
        openWindow(value: RepositoryPublishWindow(root: repository))
    }

    private func requestFetch() {
        pending = RepositoryAction(title: "Fetch remotes",
            detail: "Update recorded remote branches from all configured remotes.") {
            try await git.runGit(["fetch", "--all", "--no-prune"], in: repository,
                overridePath: gitPath, authenticateWithGitHub: true)
        }
    }

    private func requestCurrentSync(push: Bool) {
        pending = RepositoryAction(title: push ? "Push to upstream" : "Pull from upstream",
            detail: push ? "Upload the current branch using its configured upstream."
                         : "Update the current branch using a fast-forward pull.") {
            if push { try await git.push(in: repository, overridePath: gitPath) }
            else { try await git.pullFastForward(in: repository, overridePath: gitPath) }
        }
    }

    private func requestBranchSync(_ branch: GitBranch, push: Bool) {
        pending = RepositoryAction(title: push ? "Push to upstream" : "Pull from upstream",
            detail: "\(branch.name) · \(branch.upstream ?? "upstream"). Updates are non-forced.") {
            let remote = try await git.runGitOutput(["config", "--get", "branch.\(branch.name).remote"],
                in: repository, overridePath: gitPath).trimmingCharacters(in: .whitespacesAndNewlines)
            let ref = try await git.runGitOutput(["config", "--get", "branch.\(branch.name).merge"],
                in: repository, overridePath: gitPath).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !remote.isEmpty, ref.hasPrefix("refs/heads/") else {
                throw GitServiceError.commandFailed("No usable upstream configured.")
            }
            if push {
                try await git.runGit(["push", "--", remote, "\(branch.fullName):\(ref)"],
                    in: repository, overridePath: gitPath, authenticateWithGitHub: true)
            } else if branch.isCurrent {
                let current = try await git.status(for: repository, overridePath: gitPath)?.branch
                guard current == branch.name else {
                    throw GitServiceError.commandFailed("The current branch changed. Refresh and retry.")
                }
                try await git.pullFastForward(in: repository, overridePath: gitPath)
            } else {
                try await git.runGit(["fetch", "--no-tags", "--", remote, "\(ref):\(branch.fullName)"],
                    in: repository, overridePath: gitPath, authenticateWithGitHub: true)
            }
        }
    }

    private func run(_ operation: @escaping () async throws -> Void) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                try await operation()
                notice = "Operation completed."
            } catch { notice = error.localizedDescription }
            await reload()
            NotificationCenter.default.post(name: .northPoleRepositoryChanged, object: repository)
        }
    }

    private func reload() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        do {
            guard let updated = try await git.status(for: root, overridePath: gitPath) else {
                status = nil
                issue = "Git is not initialized in this folder."
                return
            }
            status = updated
            issue = nil
            let location = updated.root
            async let loadedBranches = git.branches(in: location, overridePath: gitPath)
            async let loadedTrees = GitWorktreeService().list(in: location, overridePath: gitPath)
            async let loadedRemotes = git.remotes(in: location, overridePath: gitPath)
            branches = (try? await loadedBranches) ?? []
            worktrees = (try? await loadedTrees) ?? []
            let names = (try? await loadedRemotes) ?? []
            var destinations: [RepositoryRemote] = []
            for name in names {
                let url = (try? await git.remoteURL(named: name, in: location, overridePath: gitPath)) ?? "Unavailable"
                destinations.append(RepositoryRemote(name: name, url: url))
            }
            remotes = destinations
            var details: [(String, String)] = []
            let queries: [(String, [String])] = [
                ("Git directory", ["rev-parse", "--absolute-git-dir"]),
                ("Common directory", ["rev-parse", "--git-common-dir"]),
                ("HEAD", ["rev-parse", "--short", "HEAD"]),
                ("Commit name", ["config", "--get", "user.name"]),
                ("Commit email", ["config", "--get", "user.email"])
            ]
            for (label, args) in queries {
                if let value = try? await git.runGitOutput(args, in: location, overridePath: gitPath)
                    .trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
                    details.append((label, value))
                }
            }
            metadata = details
            let tagOutput = (try? await git.runGitOutput(["tag", "--list"], in: location, overridePath: gitPath)) ?? ""
            tags = tagOutput.split(whereSeparator: \.isNewline).map(String.init)
            let stashOutput = (try? await git.runGitOutput(["stash", "list"], in: location, overridePath: gitPath)) ?? ""
            stashes = stashOutput.split(whereSeparator: \.isNewline).map(String.init)
            await loadHistory(reset: true)
        } catch {
            issue = error.localizedDescription
        }
    }

    private func loadHistory(reset: Bool) async {
        guard reset || !historyLoading else { return }
        let request = UUID()
        historyRequestID = request
        historyLoading = true
        defer { if historyRequestID == request { historyLoading = false } }
        do {
            let page = try await git.commitHistory(in: repository, limit: 21,
                skip: reset ? 0 : commits.count, overridePath: gitPath, revision: historyRevision)
            guard historyRequestID == request else { return }
            if reset { commits = Array(page.prefix(20)) }
            else { commits.append(contentsOf: page.prefix(20)) }
            hasMore = page.count > 20
        } catch {
            guard historyRequestID == request else { return }
            if reset { commits = []; hasMore = false }
            // An unborn branch has no history yet.
            if status?.branch == nil || !reset { notice = error.localizedDescription }
        }
    }
}

extension Notification.Name {
    static let northPoleRepositoryChanged = Notification.Name("northPoleRepositoryChanged")
}
