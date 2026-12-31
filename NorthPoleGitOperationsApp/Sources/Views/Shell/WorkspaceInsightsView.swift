import AppKit
import SwiftUI

struct WorkspaceInsightsWindow: Codable, Hashable {
    let workspaceID: String
}

private struct WorkspaceRepositoryInsight: Identifiable {
    let root: URL
    var status: GitStatus?
    var branches: [GitBranch] = []
    var modified: Date
    var issue: String?

    var id: String { root.path }
    var name: String { root.lastPathComponent }
    var changed: Bool { !(status?.entries.isEmpty ?? true) }
    var conflicts: Int { status?.entries.filter(\.isConflicted).count ?? 0 }
    var untrackedBranches: [GitBranch] {
        branches.filter { !$0.isRemote && $0.upstream == nil }
    }
    var divergentBranches: [GitBranch] {
        branches.filter { !$0.isRemote && ($0.ahead > 0 || $0.behind > 0) }
    }
}

private enum InsightCategory: String, CaseIterable, Identifiable {
    case overview = "Overview"
    case changes = "Changes"
    case sync = "Branch sync"
    case recent = "Recently modified"
    case attention = "Needs attention"

    var id: Self { self }
    var icon: String {
        switch self {
        case .overview: "square.grid.2x2"
        case .changes: "doc.badge.ellipsis"
        case .sync: "arrow.triangle.branch"
        case .recent: "clock"
        case .attention: "exclamationmark.triangle"
        }
    }
}

private struct InsightCommitTarget: Identifiable {
    let root: URL
    let count: Int
    var id: String { root.path }
}

private struct InsightSyncTarget {
    let root: URL
    let branch: GitBranch
    let push: Bool
    var title: String { push ? "Push to upstream" : "Pull from upstream" }
}

@MainActor
struct WorkspaceInsightsView: View {
    let workspaceID: String
    @AppStorage("northpole.workspaces.v1") private var workspacesJSON = "[]"
    @Environment(\.openWindow) private var openWindow
    @State private var category: InsightCategory = .overview
    @State private var insights: [WorkspaceRepositoryInsight] = []
    @State private var loading = false
    @State private var busyPaths = Set<String>()
    @State private var commitTarget: InsightCommitTarget?
    @State private var syncTarget: InsightSyncTarget?
    @State private var confirmFetch = false
    @State private var scanID = UUID()
    @State private var notice: String?
    @State private var search = ""
    private let git = GitService()

    private var workspaces: [NorthPoleWorkspace] {
        (try? JSONDecoder().decode([NorthPoleWorkspace].self, from: Data(workspacesJSON.utf8))) ?? []
    }
    private var workspace: NorthPoleWorkspace? {
        workspaces.first { $0.id.uuidString == workspaceID }
    }
    private var paths: [String] { workspace?.folderPaths ?? [] }
    private var filtered: [WorkspaceRepositoryInsight] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return insights.filter {
            query.isEmpty || $0.name.localizedCaseInsensitiveContains(query)
                || $0.root.path.localizedCaseInsensitiveContains(query)
        }
    }
    private var changed: [WorkspaceRepositoryInsight] { filtered.filter(\.changed) }
    private var syncing: [WorkspaceRepositoryInsight] { filtered.filter { !$0.divergentBranches.isEmpty } }
    private var attention: [WorkspaceRepositoryInsight] {
        filtered.filter { $0.issue != nil || $0.conflicts > 0 || !$0.untrackedBranches.isEmpty }
    }
    private var recent: [WorkspaceRepositoryInsight] {
        Array(filtered.sorted { $0.modified > $1.modified }.prefix(10))
    }

    var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top, spacing: 14) {
                    Image(systemName: "info.circle.fill")
                        .font(.system(size: 32))
                        .foregroundStyle(Color.themeAccent)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Workspace Insights").rbwmFont(size: 25, weight: .bold)
                        Text("\(workspace?.name ?? "Workspace") · \(paths.count) folders")
                            .foregroundStyle(Color.textSecondary)
                    }
                    Spacer()
                    Button("Fetch remotes") { confirmFetch = true }
                        .disabled(loading || !busyPaths.isEmpty || paths.isEmpty)
                    Button {
                        Task { await refresh() }
                    } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                    .disabled(loading || !busyPaths.isEmpty)
                }
                .padding(22)
                NorthPoleInlineTabs(items: InsightCategory.allCases, selection: $category,
                                    title: { $0.rawValue }, icon: { $0.icon })
                    .padding(.horizontal, 22)
                    .padding(.bottom, 12)
                Divider()
                HStack {
                    TextField("Filter folders", text: $search)
                        .textFieldStyle(.roundedBorder)
                    if loading { ProgressView().controlSize(.small) }
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 12)
                if let notice {
                    HStack {
                        Text(notice).textSelection(.enabled)
                        Spacer()
                        Button("Dismiss") { self.notice = nil }
                    }
                    .padding(12)
                    .background(.regularMaterial)
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        if workspace == nil {
                            Text("This workspace is no longer available.")
                        } else if loading && insights.isEmpty {
                            ProgressView("Reading repositories…")
                        } else if paths.isEmpty {
                            Text("Add folders to the workspace to see insights.")
                        } else {
                            switch category {
                            case .overview:
                                overview
                            case .changes:
                                heading("Uncommitted changes", subtitle: "Review changes before staging and committing.")
                                if changed.isEmpty { empty("No matching folders have uncommitted changes.") }
                                ForEach(changed) { changeCard($0) }
                            case .sync:
                                heading("Branch sync", subtitle: "Compared with locally recorded upstream refs. Refresh remote refs in each Git workspace for current server state.")
                                if syncing.isEmpty { empty("No matching branches are ahead or behind their upstream.") }
                                ForEach(syncing) { syncCard($0) }
                            case .recent:
                                heading("Recently modified", subtitle: "Up to 10 folders, using folder and changed-file modification times and the latest commit time.")
                                ForEach(recent) { recentCard($0) }
                            case .attention:
                                heading("Needs attention", subtitle: "Conflicts, unavailable folders and branches without an upstream.")
                                if attention.isEmpty { empty("Nothing needs attention in matching folders.") }
                                ForEach(attention) { attentionCard($0) }
                            }
                        }
                    }
                    .padding(22)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .background(Color.canvasBackground)
        .frame(minWidth: 480, minHeight: 420)
        .task(id: paths) { await refresh() }
        .sheet(item: $commitTarget) { target in
            InsightCommitSheet(target: target) { message in
                try await stageAndCommit(target.root, message: message)
            }
        }
        .confirmationDialog("Fetch workspace remotes?", isPresented: $confirmFetch) {
            Button("Fetch remotes") { Task { await fetchRemotes() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Contact configured remotes for each Git repository and update local remote-tracking refs.")
        }
        .confirmationDialog(
            syncTarget?.title ?? "Sync branch",
            isPresented: Binding(get: { syncTarget != nil }, set: { if !$0 { syncTarget = nil } }),
            titleVisibility: .visible
        ) {
            if let target = syncTarget {
                Button(target.title) {
                    syncTarget = nil
                    Task { await sync(target) }
                }
            }
            Button("Cancel", role: .cancel) { syncTarget = nil }
        } message: {
            if let target = syncTarget {
                Text("\(target.root.lastPathComponent) · \(target.branch.name) → \(target.branch.upstream ?? "upstream")")
            }
        }
    }

    private var overview: some View {
        Group {
            heading("Workspace overview", subtitle: "A live view of the folders in this workspace.")
            HStack(spacing: 10) {
                metric("Changes", changed.count, .changes)
                metric("Branch sync", syncing.count, .sync)
                metric("Attention", attention.count, .attention)
            }
            heading("Uncommitted changes", subtitle: nil)
            if changed.isEmpty { empty("All matching working trees are clean.") }
            ForEach(changed) { changeCard($0) }
            heading("Branches to sync", subtitle: nil)
            if syncing.isEmpty { empty("No tracked branches are ahead or behind.") }
            ForEach(syncing) { syncCard($0) }
            heading("Recently modified", subtitle: "The 10 most recent matching folders.")
            ForEach(recent) { recentCard($0) }
            heading("Needs attention", subtitle: nil)
            if attention.isEmpty { empty("No issues found.") }
            ForEach(attention) { attentionCard($0) }
        }
    }

    private func metric(_ title: String, _ count: Int, _ destination: InsightCategory) -> some View {
        Button {
            category = destination
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                Text("\(count)").font(.system(size: 25, weight: .semibold))
                Label(title, systemImage: destination.icon).font(.caption)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .modifier(NorthPoleSurface(radius: 12))
        }
        .buttonStyle(.plain)
    }

    private func heading(_ title: String, subtitle: String?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 19, weight: .semibold))
            if let subtitle { Text(subtitle).font(.callout).foregroundStyle(Color.textSecondary) }
        }
        .padding(.top, 6)
    }

    private func empty(_ text: String) -> some View {
        Label(text, systemImage: "checkmark.circle")
            .font(.callout)
            .foregroundStyle(Color.textSecondary)
            .padding(.vertical, 6)
    }

    private func cardHeader(_ item: WorkspaceRepositoryInsight, detail: String) -> some View {
        HStack {
            Image(systemName: "folder.fill").foregroundStyle(Color.themeAccent)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).font(.headline)
                Text(detail).font(.caption).foregroundStyle(Color.textSecondary)
            }
            Spacer()
            if busyPaths.contains(item.id) { ProgressView().controlSize(.small) }
            Button {
                openWindow(value: RepositoryInfoWindow(root: item.root))
            } label: {
                Label("Info", systemImage: "info.circle")
            }
            Button("Git Workspace") {
                openWindow(value: GitWorkspaceWindow(root: item.root))
            }
            .disabled(item.status == nil)
        }
    }

    private func changeCard(_ item: WorkspaceRepositoryInsight) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            cardHeader(item, detail: "\(item.status?.entries.count ?? 0) changed files · \(item.status?.branch ?? "Detached HEAD")")
            HStack {
                if item.conflicts > 0 {
                    Label("\(item.conflicts) conflicts", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                }
                Spacer()
                Button("Stage all and commit…") {
                    commitTarget = InsightCommitTarget(root: item.root, count: item.status?.entries.count ?? 0)
                }
                .disabled(item.conflicts > 0 || busyPaths.contains(item.id))
            }
        }
        .insightCard()
    }

    private func syncCard(_ item: WorkspaceRepositoryInsight) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            cardHeader(item, detail: item.root.path)
            ForEach(item.divergentBranches) { branch in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(branch.name + (branch.isCurrent ? " · current" : ""))
                        Text("\(branch.upstream ?? "") · ↑\(branch.ahead) ↓\(branch.behind)")
                            .font(.caption).foregroundStyle(Color.textSecondary)
                    }
                    Spacer()
                    Button("Push to upstream") {
                        syncTarget = InsightSyncTarget(root: item.root, branch: branch, push: true)
                    }
                    .disabled(branch.ahead == 0 || branch.behind > 0 || busyPaths.contains(item.id))
                    Button("Pull from upstream") {
                        syncTarget = InsightSyncTarget(root: item.root, branch: branch, push: false)
                    }
                    .disabled(branch.behind == 0 || branch.ahead > 0 || busyPaths.contains(item.id))
                }
                .buttonStyle(.bordered)
            }
        }
        .insightCard()
    }

    private func recentCard(_ item: WorkspaceRepositoryInsight) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            cardHeader(item, detail: item.root.path)
            Label(item.modified.formatted(date: .abbreviated, time: .shortened), systemImage: "clock")
                .font(.caption).foregroundStyle(Color.textSecondary)
        }
        .insightCard()
    }

    private func attentionCard(_ item: WorkspaceRepositoryInsight) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            cardHeader(item, detail: item.root.path)
            if let issue = item.issue { Text(issue).foregroundStyle(.orange) }
            if item.conflicts > 0 { Text("\(item.conflicts) conflicted files").foregroundStyle(.red) }
            if !item.untrackedBranches.isEmpty {
                Text("No upstream: " + item.untrackedBranches.map(\.name).joined(separator: ", "))
                    .font(.callout).foregroundStyle(Color.textSecondary)
            }
        }
        .insightCard()
    }

    private func refresh() async {
        let generation = UUID()
        scanID = generation
        loading = true
        defer { if scanID == generation { loading = false } }
        let roots = paths.map { URL(fileURLWithPath: $0, isDirectory: true).standardizedFileURL }
        var results: [WorkspaceRepositoryInsight] = []
        await withTaskGroup(of: WorkspaceRepositoryInsight.self) { group in
            var next = 0
            while next < min(6, roots.count) {
                let root = roots[next]
                group.addTask { await Self.inspect(root) }
                next += 1
            }
            while let result = await group.next() {
                guard !Task.isCancelled, scanID == generation else {
                    group.cancelAll()
                    return
                }
                results.append(result)
                if next < roots.count {
                    let root = roots[next]
                    group.addTask { await Self.inspect(root) }
                    next += 1
                }
            }
        }
        guard !Task.isCancelled, scanID == generation else { return }
        let order = Dictionary(roots.enumerated().map { ($0.element.path, $0.offset) }, uniquingKeysWith: { first, _ in first })
        insights = results.sorted { (order[$0.id] ?? 0) < (order[$1.id] ?? 0) }
    }

    private func fetchRemotes() async {
        guard !loading, busyPaths.isEmpty else { return }
        let roots = insights.filter { $0.status != nil }.map(\.root)
        var failures: [String] = []
        for root in roots {
            busyPaths.insert(root.path)
            do {
                try await git.runGit(["fetch", "--all", "--no-prune"], in: root, authenticateWithGitHub: true)
            } catch {
                failures.append("\(root.lastPathComponent): \(error.localizedDescription)")
            }
            busyPaths.remove(root.path)
        }
        notice = failures.isEmpty ? "Remote refs updated." : failures.joined(separator: "\n")
        for root in roots {
            NotificationCenter.default.post(name: .northPoleRepositoryChanged, object: root)
        }
        await refresh()
    }

    nonisolated private static func inspect(_ root: URL) async -> WorkspaceRepositoryInsight {
        let git = GitService()
        var result = WorkspaceRepositoryInsight(root: root, modified: .distantPast)
        do {
            let values = try root.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey])
            guard values.isDirectory == true else {
                result.issue = "Folder is unavailable."
                return result
            }
            result.modified = values.contentModificationDate ?? .distantPast
            guard let status = try await git.status(for: root) else {
                result.issue = "Git is not initialized."
                return result
            }
            result.status = status
            result.branches = try await git.branches(in: status.root)
            for entry in status.entries {
                let file = status.root.appendingPathComponent(entry.path)
                if let date = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate {
                    result.modified = max(result.modified, date)
                }
            }
            if let output = try? await git.runGitOutput(["log", "-1", "--format=%ct"], in: status.root),
               let seconds = TimeInterval(output.trimmingCharacters(in: .whitespacesAndNewlines)) {
                result.modified = max(result.modified, Date(timeIntervalSince1970: seconds))
            }
        } catch {
            result.issue = error.localizedDescription
        }
        return result
    }

    private func stageAndCommit(_ root: URL, message: String) async throws {
        guard busyPaths.insert(root.path).inserted else {
            throw GitServiceError.commandFailed("An operation is already running.")
        }
        defer { busyPaths.remove(root.path) }
        do {
            guard let status = try await git.status(for: root),
                  !status.entries.isEmpty,
                  !status.entries.contains(where: \.isConflicted) else {
                throw GitServiceError.commandFailed("There are no changes to commit, or conflicts need resolution.")
            }
            try await git.stageAll(in: status.root)
            try await git.commit(message, in: status.root)
            notice = "Committed changes in \(root.lastPathComponent)."
        } catch {
            await update(root)
            throw error
        }
        await update(root)
    }

    private func sync(_ target: InsightSyncTarget) async {
        guard busyPaths.insert(target.root.path).inserted else { return }
        defer { busyPaths.remove(target.root.path) }
        do {
            let branch = target.branch
            let remote = try await git.runGitOutput(["config", "--get", "branch.\(branch.name).remote"], in: target.root)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let ref = try await git.runGitOutput(["config", "--get", "branch.\(branch.name).merge"], in: target.root)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !remote.isEmpty, ref.hasPrefix("refs/heads/") else {
                throw GitServiceError.commandFailed("The branch has no usable upstream.")
            }
            let current = try await git.status(for: target.root)?.branch
            if target.push {
                try await git.runGit(["push", "--", remote, "\(branch.fullName):\(ref)"], in: target.root, authenticateWithGitHub: true)
            } else if current == branch.name {
                try await git.pullFastForward(in: target.root)
            } else {
                // Fetch without force. Git rejects non-fast-forward updates and checked-out branches.
                try await git.runGit(["fetch", "--no-tags", "--", remote, "\(ref):\(branch.fullName)"], in: target.root, authenticateWithGitHub: true)
            }
            notice = "\(target.title) completed for \(branch.name)."
        } catch {
            notice = error.localizedDescription
        }
        await update(target.root)
    }

    private func update(_ root: URL) async {
        let result = await Self.inspect(root)
        NotificationCenter.default.post(name: .northPoleRepositoryChanged, object: root)
        if let index = insights.firstIndex(where: { $0.id == root.path }) {
            insights[index] = result
        }
    }
}

private extension View {
    func insightCard() -> some View {
        padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(NorthPoleSurface(radius: 12))
    }
}

private struct InsightCommitSheet: View {
    let target: InsightCommitTarget
    let onCommit: (String) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var message = ""
    @State private var error: String?
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Stage all and commit").font(.title2.bold())
            Text("Stage all current changes in \(target.root.lastPathComponent), including untracked files and deletions, then create a commit.")
                .foregroundStyle(Color.textSecondary)
            TextField("Commit message", text: $message)
                .textFieldStyle(.roundedBorder)
            if let error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.disabled(busy)
                Button("Stage all and commit") {
                    busy = true
                    Task {
                        defer { busy = false }
                        do {
                            try await onCommit(message)
                            dismiss()
                        } catch {
                            self.error = error.localizedDescription
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(busy || message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(22)
        .frame(width: 460)
    }
}
