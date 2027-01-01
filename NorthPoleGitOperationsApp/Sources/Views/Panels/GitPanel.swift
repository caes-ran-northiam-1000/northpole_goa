import AppKit
import SwiftUI

/// Repository status and conservative Git actions. Discard never invokes `git clean`.
struct GitPanel: View {
    let folderURL: URL?
    var isStandalone = false
    var onOpenStandalone: (() -> Void)?

    @State private var status: GitStatus?
    @State private var branches: [GitBranch] = []
    @State private var remotes: [String] = []
    @State private var githubConnection: GitHubConnection?
    @State private var githubConnectionError: String?
    @State private var selectedSection: GitPanelSection
    @State private var errorMessage: String?
    @State private var isBusy = false
    @State private var isRefreshing = false
    @State private var refreshGeneration = 0
    @State private var lastLoadedFolderPath: String?
    @State private var pendingTrackedDiscard: GitEntry?
    @State private var pendingUntrackedTrash: GitEntry?
    @State private var selectedDiffRequest: GitFileDiffRequest?
    @State private var selectedHunkRequest: GitHunkReviewRequest?
    @State private var activeSheet: GitPanelSheetRequest?
    @AppStorage("rbwm.git.diff.presentation") private var diffPresentationRaw = GitDiffPresentation.inline.rawValue
    @Environment(\.openWindow) private var openWindow
    @Environment(\.undoManager) private var undoManager
    private let service = GitService()

    init(folderURL: URL?, isStandalone: Bool = false, onOpenStandalone: (() -> Void)? = nil) {
        self.folderURL = folderURL
        self.isStandalone = isStandalone
        self.onOpenStandalone = onOpenStandalone
        _selectedSection = State(initialValue: isStandalone ? .overview : .changes)
    }

    private var gitOverridePath: String? {
        UserDefaults.standard.string(forKey: "rbwm.gitPathOverride")
    }

    private var navigationSections: [GitPanelSection] {
        isStandalone ? GitPanelSection.allCases : GitPanelSection.allCases.filter { $0 != .overview }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: isStandalone ? 12 : 10) {
            gitHeader
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            sectionPicker
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if isStandalone, let status {
                workspaceSummary(status)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
            if selectedSection == .overview, isStandalone, let status {
                workspaceOverview(status)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            } else if selectedSection == .myRepo {
                GitMyRepositoriesPanel()
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            } else if selectedSection == .moreOperations, let folderURL {
                GitMoreOperationsPanel(
                    folderURL: status?.root ?? folderURL,
                    gitOverridePath: gitOverridePath,
                    onRefresh: refresh
                )
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            } else if selectedSection == .sync, let status {
                GitRemoteSyncPanel(
                    status: status,
                    branches: branches,
                    remotes: remotes,
                    githubConnection: githubConnection,
                    githubConnectionError: githubConnectionError,
                    gitOverridePath: gitOverridePath,
                    onRefresh: refresh
                )
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            } else if let status {
                if selectedSection == .branches {
                    GitBranchesPanel(
                        status: status,
                        branches: branches,
                        remotes: remotes,
                        githubConnection: githubConnection,
                        githubConnectionError: githubConnectionError,
                        gitOverridePath: gitOverridePath,
                        onRefresh: refresh
                    )
                } else if selectedSection == .history {
                    GitHistoryPanel(status: status, gitOverridePath: gitOverridePath)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 9) {
                            let stagedCount = status.entries.filter { $0.index != nil }.count
                            let unstagedCount = status.entries.filter {
                                $0.worktree != nil || $0.isUntracked
                            }.count
                            if !isStandalone {
                                Menu {
                                    ForEach(branches.filter { !$0.isRemote }, id: \.id) { branch in
                                        Button {
                                            guard branch.name != status.branch else { return }
                                            Task {
                                                _ = await perform {
                                                    try await service.checkoutBranch(
                                                        branch.name,
                                                        in: status.root,
                                                        overridePath: gitOverridePath
                                                    )
                                                }
                                            }
                                        } label: {
                                            if branch.name == status.branch {
                                                Label(branch.name, systemImage: "checkmark")
                                            } else {
                                                Text(branch.name)
                                            }
                                        }
                                        .disabled(isBusy || branch.name == status.branch)
                                    }
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(
                                            systemName: status.pillState == .conflicts
                                                ? "exclamationmark.triangle.fill"
                                                : "arrow.triangle.branch"
                                        )
                                        Text(status.branch ?? status.shortHead ?? "Detached HEAD")
                                            .rbwmFont(size: 15, weight: .semibold)
                                            .lineLimit(1)
                                        Spacer(minLength: 0)
                                    }
                                    .padding(.horizontal, 10)
                                    .frame(height: 34)
                                    .background(Color.searchAddressBackground, in: Capsule())
                                }
                                .menuIndicator(.hidden)
                                .menuStyle(.borderlessButton)
                                .accessibilityLabel("Local branches")
                                .accessibilityIdentifier("git.branch.selector")
                                Text(
                                    "\(status.entries.count) changed files · \(stagedCount) staged · \(unstagedCount) unstaged · ↑\(status.ahead) ↓\(status.behind)"
                                )
                                .rbwmFont(size: 12)
                                .foregroundStyle(Color.textSecondary)
                                .lineLimit(2)
                                if let upstream = status.upstream {
                                    Text("Tracking \(upstream)")
                                        .rbwmFont(size: 11)
                                        .foregroundStyle(Color.textSecondary)
                                } else if remotes.isEmpty {
                                    Text("No remote configured")
                                        .rbwmFont(size: 11)
                                        .foregroundStyle(Color.textSecondary)
                                } else {
                                    Text("No upstream branch configured")
                                        .rbwmFont(size: 11)
                                        .foregroundStyle(Color.textSecondary)
                                }
                                if !remotes.isEmpty {
                                    Text("Remotes: \(remotes.joined(separator: ", "))")
                                        .rbwmFont(size: 11)
                                        .foregroundStyle(Color.textSecondary)
                                        .lineLimit(1)
                                }
                            }
                            Divider()
                            if status.entries.isEmpty {
                                ContentUnavailableView(
                                    status.ahead > 0
                                        ? "Working tree clean · commits to push"
                                        : "Working tree clean",
                                    systemImage: status.ahead > 0
                                        ? "arrow.up.circle"
                                        : "checkmark.circle",
                                    description: Text(
                                        status.ahead > 0
                                            ? "Your local branch has commits that have not been pushed."
                                            : "No staged, modified or untracked files."
                                    )
                                )
                            } else {
                                HStack {
                                    Text("Changes")
                                        .rbwmFont(size: 12, weight: .semibold)
                                        .foregroundStyle(Color.textSecondary)
                                    Spacer()
                                    Button {
                                        Task {
                                            _ = await perform {
                                                try await service.stageAll(
                                                    in: status.root,
                                                    overridePath: gitOverridePath
                                                )
                                            }
                                        }
                                    } label: {
                                        Label("Stage All", systemImage: "square.stack.3d.up")
                                            .rbwmFont(size: 11, weight: .semibold)
                                            .foregroundStyle(Color.textPrimary)
                                            .padding(.horizontal, 11)
                                            .padding(.vertical, 7)
                                            .background(
                                                Color.cardBackground,
                                                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            )
                                            .overlay {
                                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                    .strokeBorder(Color.outline, lineWidth: 1)
                                            }
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(unstagedCount == 0 || isBusy)
                                    .accessibilityIdentifier("git.stageAll")
                                }
                                LazyVStack(spacing: 0) {
                                    ForEach(status.entries) { entry in
                                        HStack(spacing: 8) {
                                            Group {
                                                if entry.worktree != nil || entry.isUntracked || entry.index != nil {
                                                    Button {
                                                        showDiff(for: entry, in: status.root)
                                                    } label: {
                                                        changedFileDescription(entry)
                                                    }
                                                    .buttonStyle(.plain)
                                                    .accessibilityHint("Show unstaged diff")
                                                } else {
                                                    changedFileDescription(entry)
                                                }
                                            }
                                            .popover(
                                                isPresented: diffPopoverBinding(for: entry, root: status.root),
                                                arrowEdge: .trailing
                                            ) {
                                                if let request = selectedDiffRequest {
                                                    inlineDiffPopover(request)
                                                }
                                            }
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            Spacer(minLength: 4)
                                            if entry.isConflicted {
                                                Button("Resolve…") {
                                                    activeSheet = .conflict(entry: entry, root: status.root)
                                                }
                                                .buttonStyle(.borderless)
                                                .disabled(isBusy)
                                            }
                                            if entry.isUntracked || entry.worktree != nil {
                                                Button("Hunks") {
                                                    selectedHunkRequest = GitHunkReviewRequest(
                                                        entry: entry,
                                                        root: status.root,
                                                        scope: .unstaged
                                                    )
                                                }
                                                .buttonStyle(.borderless)
                                                .disabled(isBusy || entry.isConflicted)
                                                .help("Review and stage selected diff hunks")
                                                .popover(
                                                    isPresented: hunkPopoverBinding(
                                                        entry: entry,
                                                        root: status.root,
                                                        scope: .unstaged
                                                    ),
                                                    arrowEdge: .trailing
                                                ) {
                                                    GitHunkReviewSheet(
                                                        entry: entry,
                                                        root: status.root,
                                                        scope: .unstaged,
                                                        gitOverridePath: gitOverridePath,
                                                        onApplied: { Task { await refresh() } },
                                                        isPopover: true
                                                    )
                                                }
                                                Button("Stage") {
                                                    Task {
                                                        _ = await perform {
                                                            try await service.stage(
                                                                entry.path,
                                                                in: status.root,
                                                                overridePath: gitOverridePath
                                                            )
                                                        }
                                                    }
                                                }
                                                .buttonStyle(.borderless)
                                                .disabled(isBusy || entry.isConflicted)
                                            }
                                            if entry.index != nil {
                                                Button {
                                                    selectedHunkRequest = GitHunkReviewRequest(
                                                        entry: entry,
                                                        root: status.root,
                                                        scope: .staged
                                                    )
                                                } label: {
                                                    Image(systemName: "square.stack.3d.up")
                                                }
                                                .buttonStyle(.borderless)
                                                .disabled(isBusy || entry.isConflicted)
                                                .help("Review and unstage selected diff hunks")
                                                .accessibilityLabel("Review staged hunks for \(entry.path)")
                                                .popover(
                                                    isPresented: hunkPopoverBinding(
                                                        entry: entry,
                                                        root: status.root,
                                                        scope: .staged
                                                    ),
                                                    arrowEdge: .trailing
                                                ) {
                                                    GitHunkReviewSheet(
                                                        entry: entry,
                                                        root: status.root,
                                                        scope: .staged,
                                                        gitOverridePath: gitOverridePath,
                                                        onApplied: { Task { await refresh() } },
                                                        isPopover: true
                                                    )
                                                }
                                                Button("Unstage") {
                                                    Task {
                                                        _ = await perform {
                                                            try await service.unstage(
                                                                entry.path,
                                                                in: status.root,
                                                                overridePath: gitOverridePath
                                                            )
                                                        }
                                                    }
                                                }
                                                .buttonStyle(.borderless)
                                                .disabled(isBusy || entry.isConflicted)
                                            }
                                            Menu {
                                                if entry.isUntracked {
                                                    Button(
                                                        "Move untracked file to Bin…",
                                                        role: .destructive
                                                    ) {
                                                        pendingUntrackedTrash = entry
                                                    }
                                                } else if entry.worktree != nil {
                                                    Button(
                                                        "Discard unstaged changes…",
                                                        role: .destructive
                                                    ) {
                                                        pendingTrackedDiscard = entry
                                                    }
                                                }
                                                Button("Reveal in Finder") {
                                                    NSWorkspace.shared.activateFileViewerSelecting([
                                                        status.root.appendingPathComponent(entry.path)
                                                    ])
                                                }
                                                Button("Copy Relative Path") {
                                                    NSPasteboard.general.clearContents()
                                                    NSPasteboard.general.setString(
                                                        entry.path,
                                                        forType: .string
                                                    )
                                                }
                                            } label: {
                                                Image(systemName: "ellipsis.circle")
                                            }
                                            .menuIndicator(.hidden)
                                            .menuStyle(.borderlessButton)
                                            .accessibilityLabel("Actions for \(entry.path)")
                                        }
                                        .padding(.vertical, 3)
                                        .overlay(alignment: .bottom) { Divider() }
                                    }
                                }
                            }
                            let stagedEntries = status.entries.filter { $0.index != nil }
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("Commit preparation")
                                        .rbwmFont(size: 13, weight: .semibold)
                                    Text("\(stagedEntries.count) staged files ready · \(status.entries.filter { $0.worktree != nil || $0.isUntracked }.count) unstaged")
                                        .rbwmFont(size: 11)
                                        .foregroundStyle(Color.textSecondary)
                                }
                                Spacer()
                                Button {
                                    activeSheet = .commit(root: status.root, branch: status.branch, entries: stagedEntries)
                                } label: {
                                    Label("Compose commit…", systemImage: "square.and.pencil")
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(stagedEntries.isEmpty || isBusy || stagedEntries.contains(where: \.isConflicted))
                                .accessibilityIdentifier("git.commit.compose")
                            }
                            .padding(12)
                            .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: 12))
                            LazyVGrid(
                                columns: [GridItem(.adaptive(minimum: 112), alignment: .leading)],
                                alignment: .leading,
                                spacing: 8
                            ) {
                                Button("Pull --ff-only") {
                                    Task {
                                        _ = await perform {
                                            try await service.pullFastForward(
                                                in: status.root,
                                                overridePath: gitOverridePath
                                            )
                                        }
                                    }
                                }
                                .disabled(status.upstream == nil || isBusy)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                Button("Push") {
                                    Task {
                                        _ = await perform {
                                            try await service.push(
                                                in: status.root,
                                                overridePath: gitOverridePath
                                            )
                                        }
                                    }
                                }
                                .disabled(status.upstream == nil || status.ahead == 0 || isBusy)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                if status.upstream == nil, !remotes.isEmpty {
                                    Menu("Publish Branch") {
                                        ForEach(remotes, id: \.self) { remote in
                                            Button(remote) {
                                                Task {
                                                    _ = await perform {
                                                        try await service.publishBranch(
                                                            to: remote,
                                                            in: status.root,
                                                            overridePath: gitOverridePath
                                                        )
                                                    }
                                                }
                                            }
                                            .disabled(
                                                isBusy || status.branch == nil
                                                    || status.shortHead == nil
                                            )
                                        }
                                    }
                                    .menuIndicator(.hidden)
                                    .accessibilityIdentifier("git.publishBranch")
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                        }
                    }
                    .frame(maxHeight: .infinity)
                }
            } else if isRefreshing {
                ProgressView("Checking this folder for a Git repository…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorMessage {
                ContentUnavailableView(
                    "Git status unavailable",
                    systemImage: "exclamationmark.triangle",
                    description: Text(errorMessage)
                )
            } else {
                ContentUnavailableView(
                    "No Git repository",
                    systemImage: "arrow.triangle.branch",
                    description: Text("Open a folder inside a Git repository to inspect its status.")
                )
            }
            if let errorMessage, status != nil {
                Text(errorMessage).rbwmFont(size: 12).foregroundStyle(Color.statusDanger)
            }
        }
        .padding(isStandalone ? 22 : 12)
        .frame(minWidth: isStandalone ? 320 : nil, minHeight: isStandalone ? 480 : nil)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(isStandalone ? Color.canvasBackground : Color.sidePanelBackground)
        .rbwmAnimate(selectedDiffRequest?.id ?? "", using: RBWMMotion.disclosure)
        .sheet(item: $activeSheet) { request in
            switch request {
            case .commit(let root, let branch, let entries):
                GitCommitComposerSheet(
                    root: root,
                    branch: branch,
                    stagedEntries: entries,
                    gitOverridePath: gitOverridePath,
                    onCommitted: { await refresh() }
                )
            case .conflict(let entry, let root):
                GitConflictResolutionSheet(
                    entry: entry,
                    root: root,
                    gitOverridePath: gitOverridePath,
                    onResolved: { await refresh() }
                )
            }
        }
        .confirmationDialog(
            "Discard unstaged changes to \(pendingTrackedDiscard?.path ?? "this file")?",
            isPresented: Binding(
                get: { pendingTrackedDiscard != nil },
                set: { if !$0 { pendingTrackedDiscard = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Discard Working-Copy Changes", role: .destructive) {
                guard let entry = pendingTrackedDiscard, let status else { return }
                pendingTrackedDiscard = nil
                Task {
                    _ = await perform {
                        try await service.discardTrackedChanges(
                            entry.path,
                            in: status.root,
                            overridePath: gitOverridePath
                        )
                    }
                }
            }
            Button("Cancel", role: .cancel) { pendingTrackedDiscard = nil }
        } message: {
            Text("This restores the tracked file to its index version. Staged changes are not removed.")
        }
        .confirmationDialog(
            "Move \(pendingUntrackedTrash?.path ?? "this file") to the Bin?",
            isPresented: Binding(
                get: { pendingUntrackedTrash != nil },
                set: { if !$0 { pendingUntrackedTrash = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Move to Bin", role: .destructive) {
                guard let entry = pendingUntrackedTrash, let status else { return }
                pendingUntrackedTrash = nil
                let url = status.root.appendingPathComponent(entry.path)
                Task {
                    do {
                        let undo = try await Task.detached {
                            try FileOperations().trashUndoable(url)
                        }.value
                        if let undo {
                            await FileUndoCoordinator.shared.registerDurably(undo, with: undoManager)
                        }
                        NotificationCenter.default.post(
                            name: .rbwmFolderContentsChanged,
                            object: status.root
                        )
                        await refresh()
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
            }
            Button("Cancel", role: .cancel) { pendingUntrackedTrash = nil }
        } message: {
            Text("RBWM moves untracked files to the macOS Bin. It never runs git clean.")
        }
        .task(id: folderURL?.path) { await refresh() }
        .onDisappear {
            refreshGeneration &+= 1
            isRefreshing = false
        }
        .onReceive(NotificationCenter.default.publisher(for: .rbwmGitSettingsChanged)) { _ in
            Task { await refresh() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .rbwmGitStatusChanged)) { notification in
            guard let folderURL,
                  let changedRoot = notification.object as? URL,
                  changedRoot.standardizedFileURL.path == folderURL.standardizedFileURL.path else { return }
            Task { await refresh() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .rbwmGitHubConnectionChanged)) { _ in
            refreshGitHubConnection()
        }
    }

    private var gitHeader: some View {
        HStack(spacing: isStandalone ? 14 : 12) {
            Image(systemName: "arrow.triangle.branch")
                .font(.system(size: isStandalone ? 20 : 15, weight: .semibold))
                .foregroundStyle(Color.themeAccent)
                .frame(width: isStandalone ? 48 : 32, height: isStandalone ? 48 : 32)
                .background(
                    LinearGradient(
                        colors: [Color.themeAccent.opacity(0.22), Color.themeAccent.opacity(0.08)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    in: RoundedRectangle(cornerRadius: 15, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 15, style: .continuous)
                        .strokeBorder(Color.themeAccent.opacity(0.22), lineWidth: 1)
                }
            VStack(alignment: .leading, spacing: isStandalone ? 4 : 3) {
                if isStandalone {
                    NorthPoleEyebrow(title: "Repository workspace")
                }
                Text(isStandalone ? (status?.repoName ?? "Git Workspace") : "Git")
                    .rbwmFont(size: isStandalone ? 21 : 17, weight: .bold)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let status {
                    Text(status.root.path)
                        .rbwmFont(size: isStandalone ? 11 : 9)
                        .foregroundStyle(Color.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                } else {
                    Text("Changes, branches, history and GitHub")
                        .rbwmFont(size: isStandalone ? 11 : 9)
                        .foregroundStyle(Color.textSecondary)
                }
            }
            Spacer(minLength: 6)
            if isStandalone, let status {
                statusPill(status)
            }
            if !isStandalone, let onOpenStandalone {
                Button(action: onOpenStandalone) {
                    Image(systemName: "macwindow")
                        .font(.system(size: 12, weight: .medium))
                        .frame(width: 30, height: 28)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityLabel("Open Git in a standalone window")
                .help("Open full Git workspace")
            }
            Button {
                Task { await refresh() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 12, weight: .medium))
                    .frame(width: 30, height: 28)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .accessibilityLabel("Refresh Git status")
            .disabled(isBusy || isRefreshing)
        }
        .padding(.bottom, isStandalone ? 2 : 0)
        .padding(isStandalone ? 14 : 0)
        .background(isStandalone ? Color.cardBackground : Color.clear,
                    in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            if isStandalone {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color.outline, lineWidth: 1)
                    .allowsHitTesting(false)
            }
        }
        .rbwmSurfaceMotion()
    }

    private var sectionPicker: some View {
        Group {
            if isStandalone {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 7) {
                        ForEach(navigationSections) { section in
                            Button {
                                withAnimation(.easeOut(duration: 0.18)) {
                                    selectedSection = section
                                }
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: section.symbol)
                                        .font(.system(size: 12, weight: .semibold))
                                        .frame(width: 16)
                                    Text(section.workspaceTitle)
                                        .rbwmFont(size: 12, weight: selectedSection == section ? .semibold : .medium)
                                        .lineLimit(1)
                                    if let count = sectionCount(section), count > 0 {
                                        Text("\(count)")
                                            .rbwmFont(size: 10, weight: .bold)
                                            .monospacedDigit()
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 3)
                                            .background(
                                                selectedSection == section
                                                    ? Color.themeAccent.opacity(0.16)
                                                    : Color.searchAddressBackground,
                                                in: Capsule()
                                            )
                                    }
                                }
                                .foregroundStyle(selectedSection == section ? Color.themeAccent : Color.textSecondary)
                                .padding(.horizontal, 12)
                                .frame(height: 38)
                                .background(
                                    selectedSection == section ? Color.cardSelected : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                                )
                                .overlay {
                                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                                        .strokeBorder(
                                            selectedSection == section ? Color.themeAccent.opacity(0.3) : Color.clear,
                                            lineWidth: 1
                                        )
                                }
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("git.panel.section.\(section.rawValue)")
                            .accessibilityAddTraits(selectedSection == section ? .isSelected : [])
                        }
                    }
                    .padding(4)
                }
                .background(Color.searchAddressBackground.opacity(0.65),
                            in: RoundedRectangle(cornerRadius: 15, style: .continuous))
            } else {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 92), spacing: 6)],
                    alignment: .leading,
                    spacing: 6
                ) {
                    ForEach(navigationSections) { section in
                        Button {
                            selectedSection = section
                        } label: {
                            Text(section.title)
                                .rbwmFont(size: 12, weight: selectedSection == section ? .semibold : .medium)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                                .frame(maxWidth: .infinity, minHeight: 32)
                                .foregroundStyle(selectedSection == section ? Color.themeAccent : Color.textSecondary)
                                .background(
                                    selectedSection == section ? Color.cardSelected : Color.searchAddressBackground,
                                    in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                                )
                                .overlay {
                                    RoundedRectangle(cornerRadius: 9)
                                        .strokeBorder(selectedSection == section ? Color.themeAccent.opacity(0.4) : Color.outline)
                                }
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("git.panel.section.\(section.rawValue)")
                        .accessibilityAddTraits(selectedSection == section ? .isSelected : [])
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("git.panel.section")
        .rbwmAnimate(selectedSection, using: RBWMMotion.disclosure)
    }

    private func sectionCount(_ section: GitPanelSection) -> Int? {
        guard let status else { return nil }
        switch section {
        case .overview: return nil
        case .changes: return status.entries.count
        case .sync: return status.ahead + status.behind
        case .branches, .history, .myRepo, .moreOperations: return nil
        }
    }

    private func statusPill(_ status: GitStatus) -> some View {
        let title: String
        let symbol: String
        let tint: Color
        if status.pillState == .conflicts {
            title = "Conflicts"
            symbol = "exclamationmark.triangle.fill"
            tint = Color.statusDanger
        } else if status.snapshotIsStale {
            title = "Stale snapshot"
            symbol = "clock.badge.exclamationmark"
            tint = Color.statusWarning
        } else if status.behind > 0 && status.entries.isEmpty && status.ahead == 0 {
            title = "Behind"
            symbol = "arrow.down.circle.fill"
            tint = Color.statusInfo
        } else {
            switch status.pillState {
            case .clean:
                title = "Clean"
                symbol = "checkmark.circle.fill"
                tint = Color.statusSuccess
            case .changes:
                title = "Changes"
                symbol = "circle.lefthalf.filled"
                tint = Color.statusWarning
            case .conflicts:
                title = "Conflicts"
                symbol = "exclamationmark.triangle.fill"
                tint = Color.statusDanger
            }
        }
        return Label(title, systemImage: symbol)
            .rbwmFont(size: 11, weight: .semibold)
            .foregroundStyle(tint)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(tint.opacity(0.1), in: Capsule())
            .overlay { Capsule().strokeBorder(tint.opacity(0.2), lineWidth: 1) }
    }

    private func workspaceSummary(_ status: GitStatus) -> some View {
        let staged = status.entries.filter { $0.index != nil }.count
        let unstaged = status.entries.filter { $0.worktree != nil || $0.isUntracked }.count
        return HStack(spacing: 0) {
            branchSwitcher(status)
                .frame(maxWidth: .infinity, alignment: .leading)
            Rectangle().fill(Color.outline).frame(width: 1, height: 40)
            summaryMetric(title: "CHANGES", value: "\(status.entries.count)",
                          detail: "\(staged) staged · \(unstaged) unstaged",
                          symbol: "square.stack.3d.up", tint: status.entries.isEmpty ? Color.statusSuccess : Color.statusWarning)
            Rectangle().fill(Color.outline).frame(width: 1, height: 40)
            summaryMetric(title: "OUTGOING", value: "\(status.ahead)",
                          detail: status.upstream == nil ? "no upstream" : "commits to push",
                          symbol: "arrow.up", tint: status.ahead > 0 ? Color.statusWarning : .textSecondary)
            Rectangle().fill(Color.outline).frame(width: 1, height: 40)
            summaryMetric(title: "INCOMING", value: "\(status.behind)",
                          detail: status.upstream == nil ? "no upstream" : "commits to pull",
                          symbol: "arrow.down", tint: status.behind > 0 ? Color.statusInfo : .textSecondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.outline, lineWidth: 1)
                .allowsHitTesting(false)
        }
        .rbwmSurfaceMotion()
    }

    private func branchSwitcher(_ status: GitStatus) -> some View {
        Menu {
            ForEach(branches.filter { !$0.isRemote }, id: \.id) { branch in
                Button {
                    guard branch.name != status.branch else { return }
                    Task {
                        _ = await perform {
                            try await service.checkoutBranch(
                                branch.name,
                                in: status.root,
                                overridePath: gitOverridePath
                            )
                        }
                    }
                } label: {
                    if branch.name == status.branch {
                        Label(branch.name, systemImage: "checkmark")
                    } else {
                        Text(branch.name)
                    }
                }
                .disabled(isBusy || branch.name == status.branch)
            }
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                Text("CURRENT BRANCH")
                    .rbwmFont(size: 9, weight: .bold)
                    .tracking(0.9)
                    .foregroundStyle(Color.textSecondary)
                HStack(spacing: 7) {
                    Image(systemName: "arrow.triangle.branch")
                        .foregroundStyle(Color.themeAccent)
                    Text(status.branch ?? status.shortHead ?? "Detached HEAD")
                        .rbwmFont(size: 13, weight: .semibold)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Color.textSecondary)
                }
            }
            .contentShape(Rectangle())
            .padding(.vertical, 2)
        }
        .menuIndicator(.hidden)
        .menuStyle(.borderlessButton)
        .accessibilityLabel("Local branches")
        .accessibilityIdentifier("git.branch.selector")
        .disabled(isBusy)
    }

    private func summaryMetric(title: String, value: String, detail: String, symbol: String, tint: Color) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 30, height: 30)
                .background(tint.opacity(0.11), in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(title).rbwmFont(size: 9, weight: .bold).tracking(0.8).foregroundStyle(Color.textSecondary)
                    Text(value).rbwmFont(size: 16, weight: .bold).monospacedDigit().foregroundStyle(Color.textPrimary)
                }
                Text(detail).rbwmFont(size: 10).foregroundStyle(Color.textSecondary).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.horizontal, 10)
    }

    private func workspaceOverview(_ status: GitStatus) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        NorthPoleEyebrow(title: "Workspace overview")
                        Text(overviewHeadline(status))
                            .rbwmFont(size: 20, weight: .bold)
                        Text("A focused view of your working tree, branch health, and next Git actions.")
                            .rbwmFont(size: 12)
                            .foregroundStyle(Color.textSecondary)
                    }
                    Spacer(minLength: 8)
                    Button {
                        selectedSection = status.entries.isEmpty ? .sync : .changes
                    } label: {
                        Label(status.entries.isEmpty ? "Review sync" : "Review changes", systemImage: "arrow.right")
                    }
                    .buttonStyle(NorthPoleActionStyle(prominent: true))
                    .disabled(status.entries.isEmpty && status.ahead == 0 && status.behind == 0)
                }
                .padding(.vertical, 4)

                if status.snapshotIsStale {
                    Label(
                        status.snapshotError ?? "This is the last known repository snapshot. Refresh before relying on its status.",
                        systemImage: "clock.badge.exclamationmark"
                    )
                    .rbwmFont(size: 11, weight: .medium)
                    .foregroundStyle(Color.statusWarning)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(Color.statusWarning.opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
                }

                LazyVGrid(
                    columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12),
                              GridItem(.flexible(), spacing: 12)],
                    alignment: .leading,
                    spacing: 12
                ) {
                    overviewCard(
                        title: "Working tree",
                        value: status.entries.isEmpty ? "Clean" : "\(status.entries.count) files",
                        detail: status.entries.isEmpty
                            ? "No staged, modified, or untracked files."
                            : "\(status.entries.filter { $0.index != nil }.count) staged · \(status.entries.filter { $0.worktree != nil || $0.isUntracked }.count) unstaged",
                        symbol: status.entries.isEmpty ? "checkmark.circle.fill" : "square.stack.3d.up",
                        tint: status.entries.isEmpty ? Color.statusSuccess : Color.statusWarning
                    ) {
                        selectedSection = .changes
                    }
                    overviewCard(
                        title: "Branch health",
                        value: status.branch ?? "Detached HEAD",
                        detail: status.upstream.map { "Tracking \($0)" } ?? "No upstream configured",
                        symbol: "arrow.triangle.branch",
                        tint: Color.themeAccent
                    ) {
                        selectedSection = .branches
                    }
                    overviewCard(
                        title: "Remote sync",
                        value: status.upstream == nil
                            ? (remotes.isEmpty ? "Not connected" : "Not tracking")
                            : status.ahead == 0 && status.behind == 0 ? "In sync" : "Review updates",
                        detail: status.upstream == nil
                            ? "Configure a remote and upstream."
                            : "↑ \(status.ahead) outgoing · ↓ \(status.behind) incoming",
                        symbol: "arrow.triangle.2.circlepath",
                        tint: status.upstream == nil ? .textSecondary
                            : status.ahead + status.behind == 0 ? Color.statusSuccess : Color.statusWarning
                    ) {
                        selectedSection = .sync
                    }
                }

                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Needs attention")
                                .rbwmFont(size: 15, weight: .semibold)
                            Text(status.entries.isEmpty
                                ? "No pending file changes in this repository."
                                : "Select a file to inspect its diff or resolve a conflict.")
                                .rbwmFont(size: 11)
                                .foregroundStyle(Color.textSecondary)
                        }
                        Spacer()
                        if !status.entries.isEmpty {
                            Button("View all \(status.entries.count)") { selectedSection = .changes }
                                .buttonStyle(.borderless)
                                .rbwmFont(size: 11, weight: .semibold)
                        }
                    }
                    if status.entries.isEmpty {
                        Label("Working tree clean", systemImage: "checkmark.circle")
                            .rbwmFont(size: 12, weight: .medium)
                            .foregroundStyle(Color.statusSuccess)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(14)
                            .background(Color.statusSuccess.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                    } else {
                        VStack(spacing: 0) {
                            ForEach(status.entries.prefix(6)) { entry in
                                HStack(spacing: 10) {
                                    Button {
                                        if entry.isConflicted {
                                            activeSheet = .conflict(entry: entry, root: status.root)
                                        } else {
                                            showDiff(for: entry, in: status.root)
                                        }
                                    } label: {
                                        changedFileDescription(entry)
                                    }
                                    .buttonStyle(.plain)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .accessibilityLabel(entry.isConflicted
                                        ? "Resolve conflict in \(entry.path)"
                                        : "Show diff for \(entry.path)")
                                    .popover(
                                        isPresented: diffPopoverBinding(for: entry, root: status.root),
                                        arrowEdge: .trailing
                                    ) {
                                        if let request = selectedDiffRequest {
                                            inlineDiffPopover(request)
                                        }
                                    }
                                    Spacer(minLength: 8)
                                    Text(entryStatusTitle(entry))
                                        .rbwmFont(size: 9, weight: .bold)
                                        .foregroundStyle(entry.isConflicted ? Color.statusDanger : Color.textSecondary)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 4)
                                        .background(
                                            entry.isConflicted ? Color.statusDanger.opacity(0.09) : Color.searchAddressBackground,
                                            in: Capsule()
                                        )
                                }
                                .padding(.vertical, 7)
                                if entry.id != status.entries.prefix(6).last?.id {
                                    Divider()
                                }
                            }
                            if status.entries.count > 6 {
                                Button {
                                    selectedSection = .changes
                                } label: {
                                    Text("Show \(status.entries.count - 6) more files")
                                        .rbwmFont(size: 11, weight: .semibold)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.top, 9)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 2)
                        .modifier(NorthPoleSurface(radius: 14))
                    }
                }

                HStack(spacing: 6) {
                    Image(systemName: "clock")
                    Text("Status updated")
                    Text(status.snapshotUpdatedAt, style: .relative)
                        .fontWeight(.medium)
                }
                .rbwmFont(size: 10)
                .foregroundStyle(Color.textSecondary)
            }
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityIdentifier("git.workspace.overview")
    }

    private func overviewHeadline(_ status: GitStatus) -> String {
        if status.entries.contains(where: \.isConflicted) { return "Resolve merge conflicts" }
        if !status.entries.isEmpty { return "Here's what needs your attention" }
        if status.ahead > 0 && status.behind > 0 { return "Your branch has diverged" }
        if status.ahead > 0 { return "Commits are ready to push" }
        if status.behind > 0 { return "Updates are ready to review" }
        return "You're all caught up"
    }

    private func entryStatusTitle(_ entry: GitEntry) -> String {
        if entry.isConflicted { return "CONFLICT" }
        if entry.isUntracked { return "UNTRACKED" }
        if entry.index != nil && entry.worktree != nil { return "STAGED + EDITED" }
        if entry.index != nil { return "STAGED" }
        if entry.worktree == .deleted { return "DELETED" }
        return "MODIFIED"
    }

    private func overviewCard(
        title: String,
        value: String,
        detail: String,
        symbol: String,
        tint: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: symbol)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(tint)
                        .frame(width: 30, height: 30)
                        .background(tint.opacity(0.11), in: RoundedRectangle(cornerRadius: 10))
                    Spacer()
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.textSecondary)
                }
                Text(value)
                    .rbwmFont(size: 16, weight: .bold)
                    .foregroundStyle(Color.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .rbwmFont(size: 11, weight: .semibold)
                        .foregroundStyle(Color.textPrimary)
                    Text(detail)
                        .rbwmFont(size: 10)
                        .foregroundStyle(Color.textSecondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 128, alignment: .topLeading)
            .padding(14)
            .modifier(NorthPoleSurface(radius: 15))
            .contentShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }

    private func showDiff(for entry: GitEntry, in root: URL) {
        if GitDiffPresentation(rawValue: diffPresentationRaw) == .window {
            selectedDiffRequest = nil
            let scope: GitDiffScope = entry.worktree == nil && entry.index != nil ? .staged : .unstaged
            openWindow(value: GitDiffWindow(
                entry: entry,
                root: root,
                entries: status?.entries ?? [entry],
                scope: scope
            ))
        } else {
            selectedDiffRequest = GitFileDiffRequest(entry: entry, root: root)
        }
    }

    private func diffPopoverBinding(for entry: GitEntry, root: URL) -> Binding<Bool> {
        Binding(
            get: {
                selectedDiffRequest?.id == GitFileDiffRequest(entry: entry, root: root).id
            },
            set: { isPresented in
                if !isPresented, selectedDiffRequest?.id == GitFileDiffRequest(entry: entry, root: root).id {
                    selectedDiffRequest = nil
                }
            }
        )
    }

    private func inlineDiffPopover(_ request: GitFileDiffRequest) -> some View {
        GitInlineDiffPanel(
            entry: request.entry,
            root: request.root,
            gitOverridePath: gitOverridePath,
            scope: request.scope,
            onClose: { selectedDiffRequest = nil }
        )
    }

    private func hunkPopoverBinding(
        entry: GitEntry,
        root: URL,
        scope: GitDiffScope
    ) -> Binding<Bool> {
        let id = GitHunkReviewRequest(entry: entry, root: root, scope: scope).id
        return Binding(
            get: { selectedHunkRequest?.id == id },
            set: { isPresented in
                if !isPresented, selectedHunkRequest?.id == id {
                    selectedHunkRequest = nil
                }
            }
        )
    }

    private func changedFileDescription(_ entry: GitEntry) -> some View {
        let (symbol, tint): (String, Color)
        if entry.isConflicted {
            (symbol, tint) = ("exclamationmark.triangle.fill", Color.statusDanger)
        } else if entry.isUntracked {
            (symbol, tint) = ("plus.circle.fill", Color.statusSuccess)
        } else if entry.index != nil && entry.worktree != nil {
            (symbol, tint) = ("arrow.triangle.2.circlepath", Color.statusWarning)
        } else if entry.index != nil {
            (symbol, tint) = ("checkmark.circle.fill", Color.statusInfo)
        } else if entry.worktree == .deleted {
            (symbol, tint) = ("minus.circle.fill", Color.statusDanger)
        } else {
            (symbol, tint) = ("pencil.circle.fill", Color.statusWarning)
        }
        return HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 28, height: 28)
                .background(tint.opacity(0.1), in: RoundedRectangle(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 2) {
                Text(URL(fileURLWithPath: entry.path).lastPathComponent)
                    .rbwmFont(size: 13, weight: .medium)
                    .lineLimit(1)
                Text(entry.path)
                    .rbwmFont(size: 10)
                    .foregroundStyle(Color.textSecondary)
                    .lineLimit(1)
            }
        }
        .contentShape(Rectangle())
    }

    @MainActor
    private func refresh() async {
        refreshGitHubConnection()
        refreshGeneration &+= 1
        let requestGeneration = refreshGeneration
        guard let requestedFolder = folderURL?.standardizedFileURL else {
            clearGitState()
            lastLoadedFolderPath = nil
            isRefreshing = false
            return
        }

        resetForFolderTransition(to: requestedFolder)
        isRefreshing = true
        defer { finishRefresh(generation: requestGeneration) }

        do {
            let snapshot = try await loadGitSnapshot(for: requestedFolder)
            guard isCurrentRefresh(requestGeneration) else { return }
            publish(snapshot)
        } catch {
            guard isCurrentRefresh(requestGeneration) else { return }
            clearGitSnapshot(error: error.localizedDescription)
        }
    }

    private func resetForFolderTransition(to folder: URL) {
        guard lastLoadedFolderPath != folder.path else { return }
        // Never leave actions for the previous folder active while a new repository is resolving.
        lastLoadedFolderPath = folder.path
        clearGitSnapshot(error: nil)
        selectedDiffRequest = nil
        pendingTrackedDiscard = nil
        pendingUntrackedTrash = nil
    }

    private func clearGitState() {
        clearGitSnapshot(error: nil)
        selectedDiffRequest = nil
        pendingTrackedDiscard = nil
        pendingUntrackedTrash = nil
    }

    private func clearGitSnapshot(error: String?) {
        status = nil
        branches = []
        remotes = []
        errorMessage = error
    }

    private func finishRefresh(generation: Int) {
        if generation == refreshGeneration {
            isRefreshing = false
        }
    }

    @MainActor
    private func isCurrentRefresh(_ generation: Int) -> Bool {
        generation == refreshGeneration && !Task.isCancelled
    }

    private func loadGitSnapshot(for folder: URL) async throws -> GitPanelSnapshot {
        guard let updatedStatus = try await service.status(
            for: folder,
            overridePath: gitOverridePath
        ) else {
            return GitPanelSnapshot(status: nil, branches: [], remotes: [])
        }

        async let fetchedBranches = service.branches(
            in: updatedStatus.root,
            overridePath: gitOverridePath
        )
        async let fetchedRemotes = service.remotes(
            in: updatedStatus.root,
            overridePath: gitOverridePath
        )
        let (branches, remotes) = try await (fetchedBranches, fetchedRemotes)
        return GitPanelSnapshot(status: updatedStatus, branches: branches, remotes: remotes)
    }

    private func publish(_ snapshot: GitPanelSnapshot) {
        status = snapshot.status
        branches = snapshot.branches
        remotes = snapshot.remotes
        // A nil status is a normal folder, not a Git status failure.
        errorMessage = nil
        NotificationCenter.default.post(name: .rbwmGitStatusChanged, object: nil)
    }

    private func refreshGitHubConnection() {
        do {
            githubConnection = try GitHubCredentialStore.currentConnection()
            githubConnectionError = nil
        } catch {
            githubConnection = nil
            githubConnectionError = error.localizedDescription
        }
    }

    @discardableResult
    private func perform(_ operation: () async throws -> Void) async -> Bool {
        guard !isBusy else { return false }
        isBusy = true
        defer { isBusy = false }
        do {
            try await operation()
            await refresh()
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }
}

private enum GitPanelSection: String, CaseIterable, Hashable, Identifiable {
    case overview
    case changes
    case branches
    case sync
    case history
    case myRepo
    case moreOperations

    var id: Self { self }

    var title: String {
        switch self {
        case .overview: "Overview"
        case .changes: "Changes"
        case .branches: "Branches"
        case .sync: "Sync"
        case .history: "History"
        case .myRepo: "My Repo"
        case .moreOperations: "More operations"
        }
    }

    var workspaceTitle: String {
        switch self {
        case .overview: "Overview"
        case .sync: "Remote sync"
        case .moreOperations: "More tools"
        default: title
        }
    }

    var symbol: String {
        switch self {
        case .overview: "square.grid.2x2.fill"
        case .changes: "square.stack.3d.up"
        case .branches: "arrow.triangle.branch"
        case .sync: "arrow.triangle.2.circlepath"
        case .history: "clock.arrow.circlepath"
        case .myRepo: "person.crop.circle"
        case .moreOperations: "ellipsis.circle"
        }
    }
}

private struct GitFileDiffRequest: Identifiable {
    let entry: GitEntry
    let root: URL

    var id: String { entry.id }
    var scope: GitDiffScope {
        entry.worktree == nil && entry.index != nil ? .staged : .unstaged
    }
}

private struct GitHunkReviewRequest: Identifiable {
    let entry: GitEntry
    let root: URL
    let scope: GitDiffScope

    var id: String { "\(root.standardizedFileURL.path):\(entry.path):\(scope.rawValue)" }
}

private struct GitPanelSnapshot {
    let status: GitStatus?
    let branches: [GitBranch]
    let remotes: [String]
}



private enum GitPanelSheetRequest: Identifiable {
    case commit(root: URL, branch: String?, entries: [GitEntry])
    case conflict(entry: GitEntry, root: URL)

    var id: String {
        switch self {
        case .commit(let root, _, _):
            "commit:\(root.standardizedFileURL.path)"
        case .conflict(let entry, let root):
            "conflict:\(root.standardizedFileURL.path):\(entry.path)"
        }
    }
}

#if DEBUG
#Preview {
    GitPanel(folderURL: PreviewFixtures.folderURL).frame(width: 340, height: 520)
}
#endif
