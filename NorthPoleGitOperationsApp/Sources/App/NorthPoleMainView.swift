import AppKit
import SwiftUI

private struct FolderRenameTarget: Identifiable {
    let id = UUID()
    let url: URL
}

private enum FolderRenameError: LocalizedError {
    case invalidName
    case destinationExists
    case sourceUnavailable

    var errorDescription: String? {
        switch self {
        case .invalidName:
            "Enter a valid folder name without a slash."
        case .destinationExists:
            "A file or folder with that name already exists here."
        case .sourceUnavailable:
            "The folder is no longer available."
        }
    }
}

@MainActor
struct NorthPoleMainView: View {
    @AppStorage("northpole.repositories.v1") private var savedRepositoryPaths = "[]"
    @AppStorage("northpole.selectedRepositoryPath") private var savedSelectedRepositoryPath = ""
    @AppStorage("northpole.dropTargetBannerDismissed") private var dropTargetBannerDismissed = false
    @AppStorage("northpole.workspaces.v1") private var savedWorkspacesJSON = "[]"
    @AppStorage("northpole.activeWorkspaceID") private var activeWorkspaceID = ""
    @State private var repositories: [URL] = []
    @State private var workspaces: [NorthPoleWorkspace] = []
    @State private var isWorkspacePickerPresented = false
    @State private var newWorkspaceName = ""
    @State private var nonGitRepositoryPaths = Set<String>()
    @State private var selectedRepositoryPath: String?
    @State private var selectedRepositoryPaths = Set<String>()
    @State private var pinnedRepositoryPaths = Set<String>()
    @State private var folderRenameTarget: FolderRenameTarget?
    @State private var filterText = ""
    @State private var isDropTargeted = false
    @State private var isImporting = false
    @State private var errorMessage: String?
    @Environment(\.openWindow) private var openWindow

    private var visibleRepositories: [URL] {
        let query = filterText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return repositories }
        return repositories.filter {
            $0.lastPathComponent.localizedCaseInsensitiveContains(query)
                || $0.path.localizedCaseInsensitiveContains(query)
        }
    }

    private var pinnedVisibleRepositories: [URL] {
        visibleRepositories.filter { pinnedRepositoryPaths.contains($0.path) }
    }

    private var otherVisibleRepositories: [URL] {
        visibleRepositories.filter { !pinnedRepositoryPaths.contains($0.path) }
    }

    private var selectedRepository: URL? {
        guard let selectedRepositoryPath else { return nil }
        return repositories.first { $0.path == selectedRepositoryPath }
    }

    private var activeWorkspace: NorthPoleWorkspace? {
        workspaces.first { $0.id.uuidString == activeWorkspaceID }
    }

    var body: some View {
        NavigationSplitView {
            repositorySidebar
                .navigationSplitViewColumnWidth(min: 200, ideal: 280, max: 380)
        } detail: {
            repositoryDetail
        }
        .navigationSplitViewStyle(.balanced)
        .background(Color.canvasBackground.ignoresSafeArea())
        .rbwmAppearance()
        .onAppear(perform: restoreRepositories)
        .onChange(of: selectedRepositoryPath) { _, newPath in
            savedSelectedRepositoryPath = newPath ?? ""
            updateActiveWorkspaceSelection(newPath)
        }
        .onReceive(NotificationCenter.default.publisher(for: .northPoleRepositoryInitialized)) { notification in
            guard let path = notification.object as? String else { return }
            Task { await refreshRepositoryKind(at: URL(fileURLWithPath: path, isDirectory: true)) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .rbwmStorePinnedItemsChanged)) { _ in
            Task { await refreshPinnedRepositories() }
        }
        .sheet(item: $folderRenameTarget) { target in
            FolderRenameSheet(url: target.url) { newName in
                try await renameRepositoryFolder(at: target.url, to: newName)
            }
        }
    }

    private var repositorySidebar: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "snowflake")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Color.themeAccent)
                    .frame(width: 36, height: 36)
                    .background(Color.themeAccent.opacity(0.12), in: RoundedRectangle(cornerRadius: 11))
                VStack(alignment: .leading, spacing: 3) {
                    Button {
                        isWorkspacePickerPresented.toggle()
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "folder")
                                .font(.system(size: 13, weight: .medium))
                            Text(activeWorkspace?.name ?? "Default")
                                .rbwmFont(size: 13, weight: .semibold)
                                .lineLimit(1)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 9, weight: .semibold))
                        }
                        .foregroundStyle(Color.themeAccent)
                        .padding(.horizontal, 11)
                        .frame(height: 34)
                        .background(Color.themeAccent.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
                        .overlay {
                            RoundedRectangle(cornerRadius: 10)
                                .strokeBorder(Color.themeAccent.opacity(0.45), lineWidth: 1)
                        }
                    }
                    .buttonStyle(.plain)
                    .help("Switch or create a workspace")
                    .popover(isPresented: $isWorkspacePickerPresented, arrowEdge: .bottom) {
                        workspacePicker
                    }
                    Text("Git Operations")
                        .rbwmFont(size: 10)
                        .foregroundStyle(Color.textSecondary)
                        .padding(.leading, 4)
                }
                Spacer(minLength: 0)
                Button(action: chooseRepositories) {
                    Image(systemName: "plus")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.bordered)
                .help("Add folders")
                .disabled(isImporting)
            }
            .padding(.horizontal, 14)
            .padding(.top, 14)

            HStack {
                Text("Folders")
                    .rbwmFont(size: 13, weight: .semibold)
                Spacer()
                if selectedRepositoryPaths.isEmpty {
                    Text(repositories.count.formatted())
                        .rbwmFont(size: 11, weight: .medium)
                        .monospacedDigit()
                        .foregroundStyle(Color.textSecondary)
                } else {
                    Text("\(selectedRepositoryPaths.count) selected")
                        .rbwmFont(size: 11, weight: .medium)
                        .foregroundStyle(Color.themeAccent)
                    Menu {
                        batchRepositoryActions
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Color.textSecondary)
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .help("Batch folder actions")
                }
            }
            .padding(.horizontal, 14)

            Button("Select All Folders") {
                selectAllVisibleRepositories()
            }
            .keyboardShortcut("a", modifiers: .command)
            .opacity(0)
            .frame(width: 0, height: 0)

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(Color.textSecondary)
                TextField("Filter repositories", text: $filterText)
                    .rbwmTextInputShortcutScope()
                    .textFieldStyle(.plain)
                    .accessibilityLabel("Filter repositories")
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(Color.searchAddressBackground, in: RoundedRectangle(cornerRadius: 9))
            .padding(.horizontal, 12)

            if repositories.isEmpty {
                ContentUnavailableView(
                    "No folders yet",
                    systemImage: "externaldrive.badge.plus",
                    description: Text("Add one or several local folders. Git repositories are detected automatically.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if visibleRepositories.isEmpty {
                ContentUnavailableView.search(text: filterText)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    if !pinnedVisibleRepositories.isEmpty {
                        Section("Pinned") {
                            ForEach(pinnedVisibleRepositories, id: \.path) { repository in
                                repositoryListRow(repository)
                            }
                        }
                    }
                    if !otherVisibleRepositories.isEmpty {
                        Section("Folders") {
                            ForEach(otherVisibleRepositories, id: \.path) { repository in
                                repositoryListRow(repository)
                            }
                        }
                    }
                }
                .listStyle(.sidebar)
            }

            if !dropTargetBannerDismissed {
                dropTarget
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
            }

            if isImporting {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Checking repositories…")
                        .rbwmFont(size: 11)
                        .foregroundStyle(Color.textSecondary)
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 8)
            }

            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .rbwmFont(size: 11)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 12)
            }
        }
        .frame(minWidth: 260, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.sidePanelBackground)
        .dropDestination(
            for: URL.self,
            action: { droppedURLs, _ in
                addRepositories(droppedURLs)
                return true
            },
            isTargeted: { isDropTargeted = $0 }
        )
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(action: chooseRepositories) {
                    Label("Add Folders", systemImage: "plus")
                }
                .disabled(isImporting)
            }
        }
    }

    private var workspacePicker: some View {
        VStack(spacing: 8) {
            ForEach(workspaces) { workspace in
                HStack(spacing: 6) {
                    Button {
                        activateWorkspace(workspace)
                    } label: {
                        HStack {
                            Text(workspace.name)
                                .rbwmFont(size: 13, weight: workspace.id.uuidString == activeWorkspaceID ? .semibold : .regular)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                            if workspace.id.uuidString == activeWorkspaceID {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 11, weight: .semibold))
                            }
                        }
                        .foregroundStyle(workspace.id.uuidString == activeWorkspaceID ? Color.themeAccent : Color.primary)
                        .padding(.horizontal, 10)
                        .frame(height: 36)
                        .background(
                            workspace.id.uuidString == activeWorkspaceID ? Color.themeAccent.opacity(0.1) : .clear,
                            in: RoundedRectangle(cornerRadius: 9)
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Switch to \(workspace.name) workspace")

                    if workspace.name != "Default" {
                        Button {
                            deleteWorkspace(workspace)
                        } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 11))
                                .foregroundStyle(.red)
                                .frame(width: 28, height: 30)
                        }
                        .buttonStyle(.plain)
                        .help("Delete \(workspace.name) workspace")
                        .accessibilityLabel("Delete \(workspace.name) workspace")
                    }
                }
            }

            Divider()

            HStack(spacing: 6) {
                TextField("New workspace…", text: $newWorkspaceName)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(createWorkspace)
                Button(action: createWorkspace) {
                    Label("Create", systemImage: "folder.badge.plus")
                        .labelStyle(.titleAndIcon)
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 9)
                        .frame(height: 30)
                        .background(Color.themeAccent.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
                .disabled(newWorkspaceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(12)
        .frame(width: 320)
    }

    private var dropTarget: some View {
        VStack(spacing: 6) {
            Image(systemName: isDropTargeted ? "arrow.down.to.line" : "folder.badge.plus")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Color.themeAccent)
            Text(isDropTargeted ? "Release to add folders" : "Drop folders anywhere in this sidebar")
                .rbwmFont(size: 11, weight: .semibold)
                .multilineTextAlignment(.center)
            Text("Git repositories and regular folders")
                .rbwmFont(size: 10)
                .foregroundStyle(Color.textSecondary)
            Button("Choose Folders…", action: chooseRepositories)
                .buttonStyle(.link)
                .rbwmFont(size: 11, weight: .medium)
                .disabled(isImporting)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .background(
            isDropTargeted ? Color.themeAccent.opacity(0.1) : Color.cardBackground,
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    isDropTargeted ? Color.themeAccent.opacity(0.7) : Color.primary.opacity(0.12),
                    style: StrokeStyle(lineWidth: 1, dash: [5, 4])
                )
        }
        .overlay(alignment: .topTrailing) {
            Button {
                dropTargetBannerDismissed = true
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Color.textSecondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Dismiss")
            .accessibilityLabel("Dismiss drop folders banner")
            .padding(4)
        }
        .accessibilityLabel("Drop one or more folders here")
    }

    private var repositoryDetail: some View {
        Group {
            if let selectedRepository {
                if nonGitRepositoryPaths.contains(selectedRepository.path) {
                    VStack(spacing: 12) {
                        Image(systemName: "arrow.triangle.branch")
                            .font(.system(size: 36))
                            .foregroundStyle(Color.themeAccent)
                        Text("Git is not initialized")
                            .rbwmFont(size: 18, weight: .semibold)
                        Text("Initialize Git for this folder to open its Git workspace.")
                            .rbwmFont(size: 12)
                            .foregroundStyle(Color.textSecondary)
                        Button("Initialize Git") {
                            openWindow(value: GitInitializationWindow(root: selectedRepository))
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    GitPanel(folderURL: selectedRepository, isStandalone: true)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .padding(20)
                }
            } else {
                ContentUnavailableView(
                    "Select a folder",
                    systemImage: "arrow.triangle.branch",
                    description: Text("Choose a folder from the sidebar, or drop folders there to add more.")
                )
            }
        }
        .frame(minWidth: 320, maxWidth: .infinity, minHeight: 420, maxHeight: .infinity)
        .background(Color.canvasBackground.ignoresSafeArea())
    }

    private func repositoryRow(_ repository: URL, isNonGit: Bool) -> some View {
        HStack(spacing: 10) {
            Toggle("", isOn: Binding(
                get: { selectedRepositoryPaths.contains(repository.path) },
                set: { isSelected in
                    if isSelected {
                        selectedRepositoryPaths.insert(repository.path)
                    } else {
                        selectedRepositoryPaths.remove(repository.path)
                    }
                }
            ))
            .toggleStyle(.checkbox)
            .labelsHidden()
            .fixedSize()
            .accessibilityLabel("Select \(repository.lastPathComponent) for batch actions")
            Button {
                selectedRepositoryPath = repository.path
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "folder.fill")
                        .foregroundStyle(Color.themeAccent)
                        .frame(width: 20)
                    if isNonGit {
                        Circle()
                            .fill(Color.red)
                            .frame(width: 8, height: 8)
                            .help("Git is not initialized for this folder")
                            .accessibilityLabel("Not a Git repository")
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(repository.lastPathComponent)
                            .rbwmFont(size: 12, weight: .semibold)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text((repository.path as NSString).abbreviatingWithTildeInPath)
                            .rbwmFont(size: 10)
                            .foregroundStyle(Color.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            .help("Activate \(repository.lastPathComponent)")
            .accessibilityLabel("Activate \(repository.lastPathComponent)")
            Menu {
                repositoryActions(repository)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.textSecondary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .help("Repository actions")
            .accessibilityLabel("Actions for \(repository.lastPathComponent)")
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
    }

    private func repositoryListRow(_ repository: URL) -> some View {
        repositoryRow(repository, isNonGit: nonGitRepositoryPaths.contains(repository.path))
            .listRowBackground(
                selectedRepositoryPath == repository.path ? Color.cardSelected : Color.clear
            )
            .contextMenu {
                repositoryActions(repository)
            }
    }

    @ViewBuilder
    private func repositoryActions(_ repository: URL) -> some View {
        if nonGitRepositoryPaths.contains(repository.path) {
            Button("Initialize Git", systemImage: "arrow.triangle.branch") {
                openWindow(value: GitInitializationWindow(root: repository))
            }
            Divider()
        }
        Button("Reveal in Finder", systemImage: "folder") {
            NSWorkspace.shared.activateFileViewerSelecting([repository])
        }
        Button("Open in Finder", systemImage: "folder") {
            NSWorkspace.shared.open(repository)
        }
        Button("Rename Folder…", systemImage: "pencil") {
            folderRenameTarget = FolderRenameTarget(url: repository)
        }
        Button("Open in Terminal", systemImage: "terminal") {
            openRepositoryInTerminal(repository)
        }
        if let applicationURL = Self.visualStudioCodeApplicationURL {
            Button("Open in Visual Studio Code", systemImage: "curlybraces") {
                openRepository(repository, with: applicationURL)
            }
        }
        Divider()
        let isPinned = pinnedRepositoryPaths.contains(repository.path)
        Button(isPinned ? "Unpin" : "Pin", systemImage: isPinned ? "pin.slash" : "pin") {
            pinRepositories([repository], isPinned: !isPinned)
        }
        Divider()
        Button("Remove from NorthPole", systemImage: "minus.circle", role: .destructive) {
            removeRepository(repository)
        }
    }

    private static var visualStudioCodeApplicationURL: URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.microsoft.VSCode")
            ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.microsoft.VSCodeInsiders")
    }

    @ViewBuilder
    private var batchRepositoryActions: some View {
        let repositories = selectedRepositoryURLs
        Button("Reveal in Finder", systemImage: "folder") {
            NSWorkspace.shared.activateFileViewerSelecting(repositories)
        }
        Button("Open in Finder", systemImage: "folder") {
            repositories.forEach { NSWorkspace.shared.open($0) }
        }
        Button("Open in Terminal", systemImage: "terminal") {
            repositories.forEach(openRepositoryInTerminal)
        }
        if let applicationURL = Self.visualStudioCodeApplicationURL {
            Button("Open in Visual Studio Code", systemImage: "curlybraces") {
                repositories.forEach { openRepository($0, with: applicationURL) }
            }
        }
        Divider()
        let allPinned = !repositories.isEmpty && repositories.allSatisfy {
            pinnedRepositoryPaths.contains($0.path)
        }
        Button(allPinned ? "Unpin" : "Pin", systemImage: allPinned ? "pin.slash" : "pin") {
            pinRepositories(repositories, isPinned: !allPinned)
        }
        Divider()
        Button("Remove from NorthPole", systemImage: "minus.circle", role: .destructive) {
            removeRepositories(repositories)
        }
    }

    private var selectedRepositoryURLs: [URL] {
        repositories.filter { selectedRepositoryPaths.contains($0.path) }
    }

    private func selectAllVisibleRepositories() {
        selectedRepositoryPaths = Set(visibleRepositories.map(\.path))
    }

    private func openRepositoryInTerminal(_ repository: URL) {
        Task {
            do {
                try await TerminalFolderLauncher().openFolder(at: repository)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func openRepository(_ repository: URL, with applicationURL: URL) {
        NSWorkspace.shared.open(
            [repository],
            withApplicationAt: applicationURL,
            configuration: NSWorkspace.OpenConfiguration()
        ) { _, error in
            guard let error else { return }
            Task { @MainActor in errorMessage = error.localizedDescription }
        }
    }

    private func createWorkspace() {
        let name = newWorkspaceName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 64 else {
            errorMessage = "Workspace names must contain between 1 and 64 characters."
            return
        }
        let normalizedName = name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        guard !workspaces.contains(where: {
            $0.name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current) == normalizedName
        }) else {
            errorMessage = "A workspace with that name already exists."
            return
        }

        saveActiveWorkspaceSnapshot()
        let workspace = NorthPoleWorkspace(name: name)
        workspaces.append(workspace)
        activeWorkspaceID = workspace.id.uuidString
        loadWorkspace(workspace)
        persistWorkspaces()
        newWorkspaceName = ""
        errorMessage = nil
        isWorkspacePickerPresented = false
    }

    private func activateWorkspace(_ workspace: NorthPoleWorkspace) {
        guard workspace.id.uuidString != activeWorkspaceID else {
            isWorkspacePickerPresented = false
            return
        }
        saveActiveWorkspaceSnapshot()
        activeWorkspaceID = workspace.id.uuidString
        loadWorkspace(workspace)
        isWorkspacePickerPresented = false
    }

    private func deleteWorkspace(_ workspace: NorthPoleWorkspace) {
        guard workspace.name != "Default", workspaces.count > 1 else { return }
        workspaces.removeAll { $0.id == workspace.id }
        persistWorkspaces()
        if workspace.id.uuidString == activeWorkspaceID, let fallback = workspaces.first {
            activeWorkspaceID = fallback.id.uuidString
            loadWorkspace(fallback)
        }
    }

    private func saveActiveWorkspaceSnapshot() {
        guard let index = workspaces.firstIndex(where: { $0.id.uuidString == activeWorkspaceID }) else { return }
        workspaces[index].folderPaths = repositories.map(\.path)
        workspaces[index].selectedFolderPath = selectedRepositoryPath
        persistWorkspaces()
    }

    private func updateActiveWorkspaceSelection(_ path: String?) {
        guard let index = workspaces.firstIndex(where: { $0.id.uuidString == activeWorkspaceID }) else { return }
        workspaces[index].selectedFolderPath = path
        persistWorkspaces()
    }

    private func loadWorkspace(_ workspace: NorthPoleWorkspace) {
        repositories = workspace.folderPaths.map { URL(fileURLWithPath: $0).standardizedFileURL }
        selectedRepositoryPaths.removeAll()
        filterText = ""
        selectedRepositoryPath = repositories.contains(where: { $0.path == workspace.selectedFolderPath })
            ? workspace.selectedFolderPath
            : repositories.first?.path
        savedSelectedRepositoryPath = selectedRepositoryPath ?? ""
        Task { await refreshRepositoryKinds() }
    }

    private func persistWorkspaces() {
        do {
            let data = try JSONEncoder().encode(workspaces)
            guard let json = String(data: data, encoding: .utf8) else {
                errorMessage = "Workspaces could not be saved as UTF-8."
                return
            }
            savedWorkspacesJSON = json
        } catch {
            errorMessage = "Workspaces could not be saved: \(error.localizedDescription)"
        }
    }

    private func restoreRepositories() {
        if let data = savedWorkspacesJSON.data(using: .utf8),
           let savedWorkspaces = try? JSONDecoder().decode([NorthPoleWorkspace].self, from: data),
           !savedWorkspaces.isEmpty {
            workspaces = savedWorkspaces
            let workspace = workspaces.first(where: { $0.id.uuidString == activeWorkspaceID }) ?? workspaces[0]
            activeWorkspaceID = workspace.id.uuidString
            loadWorkspace(workspace)
            Task { await refreshPinnedRepositories() }
            return
        }

        guard let data = savedRepositoryPaths.data(using: .utf8) else {
            errorMessage = "The saved repository list could not be decoded."
            return
        }
        do {
            let paths = try JSONDecoder().decode([String].self, from: data)
            repositories = paths.map { URL(fileURLWithPath: $0).standardizedFileURL }
            selectedRepositoryPath = repositories.contains { $0.path == savedSelectedRepositoryPath }
                ? savedSelectedRepositoryPath
                : repositories.first?.path
            let workspace = NorthPoleWorkspace(
                name: "Default",
                folderPaths: repositories.map(\.path),
                selectedFolderPath: selectedRepositoryPath
            )
            workspaces = [workspace]
            activeWorkspaceID = workspace.id.uuidString
            persistWorkspaces()
            Task { await refreshRepositoryKinds() }
            Task { await refreshPinnedRepositories() }
        } catch {
            errorMessage = "The saved repository list could not be loaded: \(error.localizedDescription)"
        }
    }

    private func chooseRepositories() {
        let panel = NSOpenPanel()
        panel.title = "Add Folders"
        panel.message = "Choose one or several local folders. Git repositories are detected automatically."
        panel.prompt = "Add Folders"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.canCreateDirectories = false
        guard panel.runModal() == .OK else { return }
        addRepositories(panel.urls)
    }

    private func addRepositories(_ candidates: [URL]) {
        guard !candidates.isEmpty else { return }
        isImporting = true
        errorMessage = nil

        Task {
            var accepted: [URL] = []
            var nonGitPaths = Set<String>()
            var failures: [String] = []
            for candidate in candidates {
                let folder = candidate.standardizedFileURL
                do {
                    let values = try folder.resourceValues(forKeys: [.isDirectoryKey])
                    guard values.isDirectory == true else {
                        failures.append("\(folder.lastPathComponent) is not a folder.")
                        continue
                    }
                    let status = try? await GitService().status(for: folder)
                    let repository = status?.root.standardizedFileURL ?? folder
                    accepted.append(repository)
                    if status == nil {
                        nonGitPaths.insert(repository.path)
                    }
                } catch {
                    failures.append("\(folder.lastPathComponent): \(error.localizedDescription)")
                }
            }

            var merged = repositories
            var knownPaths = Set(merged.map(\.path))
            for repository in accepted where knownPaths.insert(repository.path).inserted {
                merged.append(repository)
            }
            repositories = merged
            nonGitRepositoryPaths.formUnion(nonGitPaths)
            for repository in accepted where !nonGitPaths.contains(repository.path) {
                nonGitRepositoryPaths.remove(repository.path)
            }
            if selectedRepositoryPath == nil, let first = accepted.first {
                selectedRepositoryPath = first.path
            }
            persistRepositories()
            errorMessage = failures.isEmpty ? nil : failures.joined(separator: "\n")
            isImporting = false
        }
    }

    private func refreshRepositoryKinds() async {
        for repository in repositories {
            await refreshRepositoryKind(at: repository)
        }
    }

    private func refreshRepositoryKind(at folder: URL) async {
        do {
            if try await GitService().status(for: folder) == nil {
                nonGitRepositoryPaths.insert(folder.standardizedFileURL.path)
            } else {
                nonGitRepositoryPaths.remove(folder.standardizedFileURL.path)
            }
        } catch {
            nonGitRepositoryPaths.insert(folder.standardizedFileURL.path)
        }
    }

    private func removeRepository(_ repository: URL) {
        repositories.removeAll { $0.path == repository.path }
        selectedRepositoryPaths.remove(repository.path)
        if selectedRepositoryPath == repository.path {
            selectedRepositoryPath = repositories.first?.path
        }
        persistRepositories()
    }

    private func removeRepositories(_ selectedRepositories: [URL]) {
        let paths = Set(selectedRepositories.map(\.path))
        repositories.removeAll { paths.contains($0.path) }
        selectedRepositoryPaths.subtract(paths)
        if let selected = selectedRepositoryPath, paths.contains(selected) {
            selectedRepositoryPath = repositories.first?.path
        }
        persistRepositories()
    }

    private func renameRepositoryFolder(at source: URL, to proposedName: String) async throws {
        let name = proposedName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty,
              name != ".",
              name != "..",
              !name.contains("/"),
              !name.contains(where: \.isNewline) else {
            throw FolderRenameError.invalidName
        }
        let oldRoot = source.standardizedFileURL
        let newRoot = oldRoot.deletingLastPathComponent()
            .appendingPathComponent(name, isDirectory: true)
            .standardizedFileURL
        guard oldRoot != newRoot else { return }

        try await Task.detached(priority: .userInitiated) {
            guard try oldRoot.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
                throw FolderRenameError.sourceUnavailable
            }
            guard !FileManager.default.fileExists(atPath: newRoot.path) else {
                throw FolderRenameError.destinationExists
            }
            try FileManager.default.moveItem(at: oldRoot, to: newRoot)
        }.value

        let oldPath = oldRoot.path
        let newPath = newRoot.path
        repositories = repositories.map { repository in
            let path = Self.renamedPath(repository.path, from: oldPath, to: newPath)
            return path.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? repository
        }
        if let selectedRepositoryPath {
            self.selectedRepositoryPath = Self.renamedPath(selectedRepositoryPath, from: oldPath, to: newPath)
                ?? selectedRepositoryPath
        }
        selectedRepositoryPaths = Set(selectedRepositoryPaths.map {
            Self.renamedPath($0, from: oldPath, to: newPath) ?? $0
        })
        nonGitRepositoryPaths = Set(nonGitRepositoryPaths.map {
            Self.renamedPath($0, from: oldPath, to: newPath) ?? $0
        })
        pinnedRepositoryPaths = Set(pinnedRepositoryPaths.map {
            Self.renamedPath($0, from: oldPath, to: newPath) ?? $0
        })
        for index in workspaces.indices {
            workspaces[index].folderPaths = workspaces[index].folderPaths.map {
                Self.renamedPath($0, from: oldPath, to: newPath) ?? $0
            }
            if let selectedPath = workspaces[index].selectedFolderPath {
                workspaces[index].selectedFolderPath = Self.renamedPath(selectedPath, from: oldPath, to: newPath)
                    ?? selectedPath
            }
        }

        persistRepositories()

        do {
            try await PinnedStore.shared.updatePaths(renaming: oldRoot, to: newRoot)
            await refreshPinnedRepositories()
        } catch {
            errorMessage = "Folder renamed, but pinned items could not be updated: \(error.localizedDescription)"
        }
    }

    private static func renamedPath(_ path: String, from oldRoot: String, to newRoot: String) -> String? {
        guard path == oldRoot || path.hasPrefix(oldRoot + "/") else { return nil }
        return newRoot + String(path.dropFirst(oldRoot.count))
    }

    private func pinRepositories(_ repositories: [URL], isPinned: Bool) {
        Task {
            do {
                for repository in repositories {
                    try await PinnedStore.shared.setPinned(repository, isPinned: isPinned)
                }
                await refreshPinnedRepositories()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func refreshPinnedRepositories() async {
        do {
            let pinned = try await PinnedStore.shared.pinnedURLs()
            pinnedRepositoryPaths = Set(pinned.map { $0.standardizedFileURL.path })
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func persistRepositories() {
        if let index = workspaces.firstIndex(where: { $0.id.uuidString == activeWorkspaceID }) {
            workspaces[index].folderPaths = repositories.map(\.path)
            workspaces[index].selectedFolderPath = selectedRepositoryPath
            persistWorkspaces()
        }
        do {
            let data = try JSONEncoder().encode(repositories.map(\.path))
            guard let json = String(data: data, encoding: .utf8) else {
                errorMessage = "The repository list could not be saved as UTF-8."
                return
            }
            savedRepositoryPaths = json
        } catch {
            errorMessage = "The repository list could not be saved: \(error.localizedDescription)"
        }
    }
}

private struct FolderRenameSheet: View {
    let url: URL
    let onRename: (String) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var isRenaming = false
    @State private var errorMessage: String?

    init(url: URL, onRename: @escaping (String) async throws -> Void) {
        self.url = url
        self.onRename = onRename
        _name = State(initialValue: url.lastPathComponent)
    }

    private var normalizedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var validationMessage: String? {
        guard !normalizedName.isEmpty,
              normalizedName != ".",
              normalizedName != "..",
              !normalizedName.contains("/"),
              !normalizedName.contains(where: \.isNewline) else {
            return "Enter a valid folder name without a slash."
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Rename Folder")
                    .rbwmFont(size: 19, weight: .bold)
                Text("This changes the folder’s name on this device and updates its saved NorthPole workspace paths.")
                    .rbwmFont(size: 12)
                    .foregroundStyle(Color.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            TextField("Folder name", text: $name)
                .textFieldStyle(.roundedBorder)
                .disabled(isRenaming)
                .accessibilityIdentifier("northpole.renameFolder.name")
            if let validationMessage {
                Text(validationMessage)
                    .rbwmFont(size: 11)
                    .foregroundStyle(.orange)
            }
            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .rbwmFont(size: 12)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(isRenaming)
                Button {
                    Task {
                        isRenaming = true
                        errorMessage = nil
                        defer { isRenaming = false }
                        do {
                            try await onRename(normalizedName)
                            dismiss()
                        } catch {
                            errorMessage = error.localizedDescription
                        }
                    }
                } label: {
                    if isRenaming {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("Rename Folder", systemImage: "pencil")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isRenaming || validationMessage != nil || normalizedName == url.lastPathComponent)
                .accessibilityIdentifier("northpole.renameFolder.confirm")
            }
        }
        .padding(22)
        .frame(width: 440)
    }
}

