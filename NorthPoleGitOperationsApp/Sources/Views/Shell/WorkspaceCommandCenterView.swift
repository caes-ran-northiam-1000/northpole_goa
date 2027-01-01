import SwiftUI

private enum ChangeInboxFilter: String, CaseIterable, Identifiable {
    case all
    case conflicts
    case changes
    case sync
    case stale

    var id: Self { self }

    var title: String {
        switch self {
        case .all: "All"
        case .conflicts: "Conflicts"
        case .changes: "Changes"
        case .sync: "Branch sync"
        case .stale: "Stale"
        }
    }
}

private struct CommandCenterRepository: Identifiable {
    let root: URL
    let status: GitStatus
    var id: String { root.standardizedFileURL.path }
    var changedCount: Int { status.entries.count }
    var conflictCount: Int { status.entries.filter(\.isConflicted).count }
    var isActionable: Bool {
        changedCount > 0 || status.ahead > 0 || status.behind > 0 || status.snapshotIsStale
    }
}

struct WorkspaceCommandCenterView: View {
    let repositories: [URL]
    let statuses: [String: GitStatus]
    let onOpenRepository: (URL) -> Void
    let onOpenInsights: () -> Void
    let onRefresh: () async -> Void

    @State private var isFetchingAll = false
    @State private var fetchProgress: String?
    @State private var fetchSummary: String?
    @State private var fetchTask: Task<Void, Never>?
    @State private var isRunningWorkflow = false
    @State private var workflowProgress: String?
    @State private var workflowSummary: String?
    @State private var workflowTask: Task<Void, Never>?
    @State private var pendingCustomWorkflow: QuickAction?
    @State private var isFetchConfirmationPresented = false
    @State private var isWorkflowLibraryPresented = false
    @State private var inboxFilter: ChangeInboxFilter = .all
    @AppStorage("rbwm.quickActionsJSON") private var quickActionsJSON = "[]"

    private let git = GitService()

    private var snapshots: [CommandCenterRepository] {
        repositories.compactMap { root in
            statuses[root.standardizedFileURL.path].map { CommandCenterRepository(root: root, status: $0) }
        }
    }
    private var changedCount: Int { snapshots.filter { $0.changedCount > 0 }.count }
    private var conflictCount: Int { snapshots.filter { $0.conflictCount > 0 }.count }
    private var divergedCount: Int { snapshots.filter { $0.status.ahead > 0 || $0.status.behind > 0 }.count }
    private var staleCount: Int { snapshots.filter { $0.status.snapshotIsStale }.count }
    private var customWorkflows: [QuickAction] {
        guard let data = quickActionsJSON.data(using: .utf8) else { return [] }
        return (try? JSONDecoder().decode([QuickAction].self, from: data)) ?? []
    }
    private var attention: [CommandCenterRepository] {
        snapshots.filter(\.isActionable).sorted {
            if ($0.conflictCount > 0) != ($1.conflictCount > 0) { return $0.conflictCount > 0 }
            if $0.status.snapshotIsStale != $1.status.snapshotIsStale { return $0.status.snapshotIsStale }
            let lhsDiverged = $0.status.ahead > 0 || $0.status.behind > 0
            let rhsDiverged = $1.status.ahead > 0 || $1.status.behind > 0
            if lhsDiverged != rhsDiverged { return lhsDiverged }
            return $0.changedCount > $1.changedCount
        }
    }
    private var filteredAttention: [CommandCenterRepository] {
        attention.filter { item in
            switch inboxFilter {
            case .all: true
            case .conflicts: item.conflictCount > 0
            case .changes: item.changedCount > 0 && item.conflictCount == 0
            case .sync: item.status.ahead > 0 || item.status.behind > 0
            case .stale: item.status.snapshotIsStale
            }
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Command center").font(.system(size: 17, weight: .semibold))
                    Text("\(snapshots.count) of \(repositories.count) repositories have a current or last-known snapshot")
                        .font(.caption).foregroundStyle(Color.textSecondary)
                }
                Spacer()
                if isFetchingAll {
                    Button("Cancel fetch") { fetchTask?.cancel() }
                        .buttonStyle(.borderless)
                        .disabled(isRunningWorkflow)
                        .help("Stop before the next repository begins; the active fetch may finish first.")
                } else {
                    Button {
                        isFetchConfirmationPresented = true
                    } label: {
                        Label("Fetch all", systemImage: "arrow.down.circle")
                    }
                    .buttonStyle(.borderless)
                    .disabled(repositories.isEmpty || isRunningWorkflow)
                    .help("Fetch configured remotes across all repositories. This updates refs but not checked-out files.")
                }
                Menu {
                    Button("Pre-PR readiness") { runWorkflow(.pullRequest) }
                    Button("Release readiness") { runWorkflow(.release) }
                    if !customWorkflows.isEmpty {
                        Divider()
                        ForEach(customWorkflows) { workflow in
                            Button("Run \(workflow.name) across workspace") {
                                pendingCustomWorkflow = workflow
                            }
                        }
                    }
                } label: {
                    Label("Workflows", systemImage: "checklist")
                }
                .menuStyle(.borderlessButton)
                .disabled(repositories.isEmpty || isFetchingAll || isRunningWorkflow)
                if isRunningWorkflow {
                    Button("Cancel workflow") { workflowTask?.cancel() }
                        .buttonStyle(.borderless)
                        .help("Stop before the next repository begins; the current command may finish first.")
                }
                Button {
                    isWorkflowLibraryPresented = true
                } label: {
                    Label("Workflow library", systemImage: "books.vertical")
                }
                .buttonStyle(.borderless)
                .font(.caption.weight(.semibold))
                Button("Open insights", action: onOpenInsights).buttonStyle(.borderless)
                    .font(.caption.weight(.semibold))
            }
            if let fetchProgress {
                Label(fetchProgress, systemImage: "arrow.down.circle")
                    .font(.caption).foregroundStyle(Color.textSecondary)
            }
            if let fetchSummary {
                Label(fetchSummary, systemImage: "checkmark.circle")
                    .font(.caption).foregroundStyle(Color.textSecondary)
                    .textSelection(.enabled)
            }
            if let workflowProgress {
                Label(workflowProgress, systemImage: "checklist")
                    .font(.caption).foregroundStyle(Color.textSecondary)
            }
            if let workflowSummary {
                Text(workflowSummary)
                    .font(.caption).foregroundStyle(Color.textSecondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(9)
                    .background(Color.searchAddressBackground, in: RoundedRectangle(cornerRadius: 8))
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 124), spacing: 9)], spacing: 9) {
                metric("With changes", changedCount, "doc.text", Color.primary)
                metric("Conflicts", conflictCount, "exclamationmark.triangle", conflictCount > 0 ? Color.statusDanger : Color.secondary)
                metric("Branch sync", divergedCount, "arrow.triangle.branch", divergedCount > 0 ? Color.statusWarning : Color.secondary)
                metric("Stale snapshots", staleCount, "clock.badge.exclamationmark", staleCount > 0 ? Color.statusWarning : Color.secondary)
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Change inbox").font(.subheadline.weight(.semibold))
                        Text("\(attention.count) repositories need attention")
                            .font(.caption2).foregroundStyle(Color.textSecondary)
                    }
                    Spacer()
                    Picker("Filter change inbox", selection: $inboxFilter) {
                        ForEach(ChangeInboxFilter.allCases) { filter in
                            Text(filter.title).tag(filter)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .accessibilityLabel("Filter change inbox")
                }
                if attention.isEmpty {
                    Label(repositories.isEmpty ? "Add a repository to begin." : "No repositories need attention.", systemImage: "checkmark.circle")
                        .font(.callout).foregroundStyle(Color.textSecondary).padding(.vertical, 3)
                } else if filteredAttention.isEmpty {
                    Label("No repositories match this inbox filter.", systemImage: "line.3.horizontal.decrease.circle")
                        .font(.callout).foregroundStyle(Color.textSecondary).padding(.vertical, 3)
                } else {
                    LazyVStack(spacing: 7) {
                        ForEach(filteredAttention) { item in
                            Button { onOpenRepository(item.root) } label: {
                                HStack(spacing: 9) {
                                    Image(systemName: item.conflictCount > 0 ? "exclamationmark.triangle.fill" : item.status.snapshotIsStale ? "clock.badge.exclamationmark" : "arrow.triangle.branch")
                                        .foregroundStyle(item.conflictCount > 0 ? Color.statusDanger : item.status.snapshotIsStale ? Color.statusWarning : Color.themeAccent)
                                        .frame(width: 18)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.root.lastPathComponent).font(.callout.weight(.medium))
                                            .foregroundStyle(Color.textPrimary).lineLimit(1)
                                        Text(detail(for: item)).font(.caption).foregroundStyle(Color.textSecondary).lineLimit(1)
                                        Text("Updated \(item.status.snapshotUpdatedAt, style: .relative) ago")
                                            .font(.caption2).foregroundStyle(Color.textSecondary)
                                    }
                                    Spacer(minLength: 6)
                                    if item.status.snapshotIsStale {
                                        Text("Stale").font(.caption2.weight(.semibold)).foregroundStyle(Color.statusWarning)
                                    }
                                    Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(Color.textSecondary)
                                }
                                .padding(.horizontal, 10).padding(.vertical, 8)
                                .background(Color.searchAddressBackground, in: RoundedRectangle(cornerRadius: 9))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Open \(item.root.lastPathComponent), \(detail(for: item))")
                        }
                    }
                }
            }
        }
        .padding(15)
        .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .strokeBorder(Color.outline.opacity(0.75)).allowsHitTesting(false)
        }
        .accessibilityIdentifier("northpole.workspace.commandCenter")
        .sheet(isPresented: $isWorkflowLibraryPresented) {
            WorkflowLibraryView(repositories: repositories, statuses: statuses, onRefresh: onRefresh)
        }
        .confirmationDialog(
            "Fetch all workspace repositories?",
            isPresented: $isFetchConfirmationPresented,
            titleVisibility: .visible
        ) {
            Button("Fetch repositories") { fetchAllRepositories() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("NorthPole will fetch and prune configured remotes one repository at a time. This changes remote-tracking references, not checked-out files.")
        }
        .confirmationDialog(
            "Run \(pendingCustomWorkflow?.name ?? "custom workflow")?",
            isPresented: Binding(
                get: { pendingCustomWorkflow != nil },
                set: { if !$0 { pendingCustomWorkflow = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingCustomWorkflow
        ) { workflow in
            Button("Run across workspace") {
                pendingCustomWorkflow = nil
                runCustomWorkflow(workflow)
            }
            Button("Cancel", role: .cancel) { pendingCustomWorkflow = nil }
        } message: { workflow in
            Text("NorthPole will run the saved “\(workflow.name)” command from each repository root, one at a time. Commands can modify files; output is shown locally and is not uploaded.")
        }
    }

    private func metric(_ title: String, _ value: Int, _ symbol: String, _ tint: Color) -> some View {
        Button(action: onOpenInsights) {
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: symbol).font(.system(size: 13, weight: .semibold)).foregroundStyle(tint)
                Text(value.formatted()).font(.system(size: 23, weight: .bold))
                    .monospacedDigit().foregroundStyle(Color.textPrimary)
                Text(title).font(.caption).foregroundStyle(Color.textSecondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(11)
            .background(Color.searchAddressBackground, in: RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
    }

    private func detail(for item: CommandCenterRepository) -> String {
        var parts: [String] = []
        if item.conflictCount > 0 { parts.append("\(item.conflictCount) conflicts") }
        if item.changedCount > 0 { parts.append("\(item.changedCount) changed files") }
        if item.status.ahead > 0 || item.status.behind > 0 { parts.append("↑\(item.status.ahead) ↓\(item.status.behind)") }
        if item.status.snapshotIsStale { parts.append("last known data") }
        return parts.isEmpty ? (item.status.branch ?? "Detached HEAD") : parts.joined(separator: " · ")
    }

    private func fetchAllRepositories() {
        guard !isFetchingAll else { return }
        isFetchingAll = true
        fetchSummary = nil
        fetchTask = Task {
            var fetched = 0
            var failures: [String] = []
            var historyWarning: String?
            for (index, repository) in repositories.enumerated() {
                guard !Task.isCancelled else { break }
                fetchProgress = "Fetching \(index + 1) of \(repositories.count): \(repository.lastPathComponent)"
                do {
                    try await git.fetchAll(
                        in: repository,
                        overridePath: UserDefaults.standard.string(forKey: "rbwm.gitPathOverride")
                    )
                    fetched += 1
                    do {
                        try await ActivityLog.shared.record(
                            .gitFetch,
                            "Fetched repository remotes",
                            location: repository
                        )
                    } catch {
                        historyWarning = " Activity history could not be saved: \(error.localizedDescription)"
                    }
                } catch {
                    failures.append("\(repository.lastPathComponent): \(error.localizedDescription)")
                }
            }
            isFetchingAll = false
            fetchProgress = nil
            fetchTask = nil
            await onRefresh()
            let stopped = Task.isCancelled
            let completion = stopped ? "Stopped after fetching \(fetched) of \(repositories.count) repositories."
                : "Fetched \(fetched) of \(repositories.count) repositories."
            fetchSummary = completion
                + (failures.isEmpty ? "" : " \(failures.count) failed: \(failures.joined(separator: " · "))")
                + (historyWarning ?? "")
        }
    }

    private enum ReadinessWorkflow {
        case pullRequest
        case release

        var title: String {
            switch self {
            case .pullRequest: "Pre-PR readiness"
            case .release: "Release readiness"
            }
        }
    }

    private func runWorkflow(_ workflow: ReadinessWorkflow) {
        guard !isRunningWorkflow else { return }
        isRunningWorkflow = true
        workflowSummary = nil
        workflowTask = Task {
            var ready: [String] = []
            var attention: [String] = []
            for (index, repository) in repositories.enumerated() {
                guard !Task.isCancelled else { break }
                workflowProgress = "\(workflow.title) · \(index + 1) of \(repositories.count)"
                do {
                    guard let status = try await git.status(
                        for: repository,
                        overridePath: UserDefaults.standard.string(forKey: "rbwm.gitPathOverride"),
                        forceRefresh: true
                    ) else {
                        attention.append("\(repository.lastPathComponent): not a Git worktree")
                        continue
                    }
                    let reasons: [String]
                    switch workflow {
                    case .pullRequest:
                        var issues: [String] = []
                        if status.branch == nil { issues.append("detached HEAD") }
                        if status.upstream == nil { issues.append("no upstream branch") }
                        if !status.entries.isEmpty { issues.append("\(status.entries.count) uncommitted changes") }
                        let conflicts = status.entries.filter(\.isConflicted).count
                        if conflicts > 0 { issues.append("\(conflicts) conflicts") }
                        if status.upstream != nil, status.ahead == 0 { issues.append("no commits ahead of upstream") }
                        if status.behind > 0 { issues.append("\(status.behind) commits behind") }
                        reasons = issues
                    case .release:
                        var issues: [String] = []
                        if status.branch == nil { issues.append("detached HEAD") }
                        if status.upstream == nil { issues.append("no upstream branch") }
                        if !status.entries.isEmpty { issues.append("\(status.entries.count) uncommitted changes") }
                        if status.behind > 0 { issues.append("\(status.behind) commits behind") }
                        if status.ahead > 0 { issues.append("\(status.ahead) unpushed commits") }
                        reasons = issues
                    }
                    if reasons.isEmpty {
                        ready.append(repository.lastPathComponent)
                    } else {
                        attention.append("\(repository.lastPathComponent): \(reasons.joined(separator: ", "))")
                    }
                } catch {
                    if error is CancellationError { break }
                    attention.append("\(repository.lastPathComponent): status unavailable (\(error.localizedDescription))")
                }
            }
            let stopped = Task.isCancelled
            isRunningWorkflow = false
            workflowProgress = nil
            workflowTask = nil
            workflowSummary = "\(stopped ? "Stopped" : workflow.title): \(ready.count) ready · \(attention.count) need attention."
                + (attention.isEmpty ? "" : "\n" + attention.joined(separator: "\n"))
            do {
                try await ActivityLog.shared.record(
                    .gitWorkflow,
                    workflow.title,
                    details: "\(ready.count) ready · \(attention.count) need attention"
                )
            } catch {
                workflowSummary = (workflowSummary ?? "")
                    + "\nWorkflow completed, but its history entry could not be saved: \(error.localizedDescription)"
            }
        }
    }

    private func runCustomWorkflow(_ workflow: QuickAction) {
        guard !isRunningWorkflow, !isFetchingAll else { return }
        isRunningWorkflow = true
        workflowSummary = nil
        workflowTask = Task {
            var completed: [String] = []
            var failures: [String] = []
            var capturedOutput: [String] = []
            for (index, repository) in repositories.enumerated() {
            guard !Task.isCancelled else { break }
            workflowProgress = "\(workflow.name) · \(index + 1) of \(repositories.count) · \(repository.lastPathComponent)"
            do {
                let output = try await QuickActionService().run(
                    workflow,
                    selectedURLs: [],
                    workingDirectory: repository
                )
                completed.append(repository.lastPathComponent)
                let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty, capturedOutput.joined(separator: "\n").count < 10_000 {
                    capturedOutput.append("\(repository.lastPathComponent):\n\(trimmed.prefix(1_500))")
                }
            } catch {
                failures.append("\(repository.lastPathComponent): \(error.localizedDescription)")
            }
            }
            let stopped = Task.isCancelled
            isRunningWorkflow = false
            workflowProgress = nil
            workflowTask = nil
            workflowSummary = "\(stopped ? "Stopped" : workflow.name): \(completed.count) completed · \(failures.count) failed."
            + (failures.isEmpty ? "" : "\n" + failures.joined(separator: "\n"))
            + (capturedOutput.isEmpty ? "" : "\n\nOutput:\n" + capturedOutput.joined(separator: "\n\n"))
            do {
            try await ActivityLog.shared.record(
                .gitWorkflow,
                "Ran custom repository workflow",
                details: "\(completed.count) completed · \(failures.count) failed"
            )
            } catch {
            workflowSummary = (workflowSummary ?? "")
                + "\nWorkflow completed, but its history entry could not be saved: \(error.localizedDescription)"
            }
        }
    }
}
