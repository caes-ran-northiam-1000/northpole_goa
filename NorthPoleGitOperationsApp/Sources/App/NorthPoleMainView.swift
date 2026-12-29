import AppKit
import SwiftUI

@MainActor
struct NorthPoleMainView: View {
    @AppStorage("northpole.repositories.v1") private var savedRepositoryPaths = "[]"
    @AppStorage("northpole.selectedRepositoryPath") private var savedSelectedRepositoryPath = ""
    @State private var repositories: [URL] = []
    @State private var nonGitRepositoryPaths = Set<String>()
    @State private var selectedRepositoryPath: String?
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

    private var selectedRepository: URL? {
        guard let selectedRepositoryPath else { return nil }
        return repositories.first { $0.path == selectedRepositoryPath }
    }

    var body: some View {
        NavigationSplitView {
            repositorySidebar
                .navigationSplitViewColumnWidth(min: 260, ideal: 310, max: 380)
        } detail: {
            repositoryDetail
        }
        .navigationSplitViewStyle(.balanced)
        .background(Color.canvasBackground.ignoresSafeArea())
        .rbwmAppearance()
        .onAppear(perform: restoreRepositories)
        .onChange(of: selectedRepositoryPath) { _, newPath in
            savedSelectedRepositoryPath = newPath ?? ""
        }
        .onReceive(NotificationCenter.default.publisher(for: .northPoleRepositoryInitialized)) { notification in
            guard let path = notification.object as? String else { return }
            Task { await refreshRepositoryKind(at: URL(fileURLWithPath: path, isDirectory: true)) }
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
                VStack(alignment: .leading, spacing: 2) {
                    Text("NorthPole")
                        .rbwmFont(size: 16, weight: .bold)
                    Text("Git Operations")
                        .rbwmFont(size: 11)
                        .foregroundStyle(Color.textSecondary)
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
                Text(repositories.count.formatted())
                    .rbwmFont(size: 11, weight: .medium)
                    .monospacedDigit()
                    .foregroundStyle(Color.textSecondary)
            }
            .padding(.horizontal, 14)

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
                List(selection: $selectedRepositoryPath) {
                    ForEach(visibleRepositories, id: \.path) { repository in
                        repositoryRow(repository, isNonGit: nonGitRepositoryPaths.contains(repository.path))
                            .tag(repository.path)
                            .contextMenu {
                                repositoryActions(repository)
                            }
                    }
                }
                .listStyle(.sidebar)
            }

            dropTarget
                .padding(.horizontal, 12)
                .padding(.bottom, 8)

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
        .frame(minWidth: 700, maxWidth: .infinity, minHeight: 560, maxHeight: .infinity)
        .background(Color.canvasBackground.ignoresSafeArea())
    }

    private func repositoryRow(_ repository: URL, isNonGit: Bool) -> some View {
        HStack(spacing: 10) {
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

    @ViewBuilder
    private func repositoryActions(_ repository: URL) -> some View {
        if nonGitRepositoryPaths.contains(repository.path) {
            Button("Initialize Git", systemImage: "arrow.triangle.branch") {
                openWindow(value: GitInitializationWindow(root: repository))
            }
            Divider()
        }
        Button("Open in Finder", systemImage: "folder") {
            NSWorkspace.shared.open(repository)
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
        Button("Remove from NorthPole", systemImage: "minus.circle", role: .destructive) {
            removeRepository(repository)
        }
    }

    private static var visualStudioCodeApplicationURL: URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.microsoft.VSCode")
            ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.microsoft.VSCodeInsiders")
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

    private func restoreRepositories() {
        guard let data = savedRepositoryPaths.data(using: .utf8) else {
            errorMessage = "The saved repository list could not be decoded."
            return
        }
        do {
            let paths = try JSONDecoder().decode([String].self, from: data)
            repositories = paths.map { URL(fileURLWithPath: $0).standardizedFileURL }
            let savedSelectionIsAvailable = repositories.contains {
                $0.path == savedSelectedRepositoryPath
            }
            selectedRepositoryPath = savedSelectionIsAvailable
                ? savedSelectedRepositoryPath
                : repositories.first?.path
            Task { await refreshRepositoryKinds() }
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
        if selectedRepositoryPath == repository.path {
            selectedRepositoryPath = repositories.first?.path
        }
        persistRepositories()
    }

    private func persistRepositories() {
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

