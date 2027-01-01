import AppKit
import SwiftUI

struct GitInitializationWindow: Codable, Hashable, Identifiable {
    let id: UUID
    let root: URL

    init(id: UUID = UUID(), root: URL) {
        self.id = id
        self.root = root.standardizedFileURL
    }
}

extension Notification.Name {
    static let northPoleRepositoryInitialized = Notification.Name("northpole.repository.initialized")
}

private struct InitializationFile: Identifiable, Hashable {
    let relativePath: String
    let url: URL
    let isDirectory: Bool
    let fileSize: Int64?

    var id: String { relativePath }
}

private enum InitializationSortMode: String, CaseIterable, Identifiable {
    case name
    case size

    var id: String { rawValue }

    var title: String {
        switch self {
        case .name: "Name"
        case .size: "Size"
        }
    }
}

private struct InitializationRemote: Identifiable {
    let name: String
    let url: String

    var id: String { name }
}

@MainActor
struct GitInitializationFlow: View {
    let root: URL

    @State private var currentDirectory: URL
    @State private var files: [InitializationFile] = []
    @State private var sortMode = InitializationSortMode.name
    @State private var showSize = false
    @State private var folderSizes: [String: Int64] = [:]
    @State private var folderSizeErrors: [String: String] = [:]
    @State private var folderSizeTask: Task<Void, Never>?
    @State private var ignoredPaths = Set<String>()
    @State private var remotes: [InitializationRemote] = []
    @State private var isInitialized = false
    @State private var isWorking = false
    @State private var isInitializationConfirmationPresented = false
    @State private var repositoryName: String
    @State private var repositoryDescription = ""
    @State private var firstCommitMessage = "Initial commit"
    @State private var selectedPublishRemote: String?
    @State private var message: String?
    @State private var isError = false

    private let git = GitService()
    private let github = GitHubRepositoryService()

    init(root: URL) {
        self.root = root.standardizedFileURL
        _currentDirectory = State(initialValue: root.standardizedFileURL)
        _repositoryName = State(initialValue: root.lastPathComponent)
    }

    private var relativeDirectory: String {
        let rootPath = root.path.hasSuffix("/") ? root.path : root.path + "/"
        guard currentDirectory.path != root.path else { return "" }
        return String(currentDirectory.path.dropFirst(rootPath.count))
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            HStack(alignment: .top, spacing: 0) {
                ignoreBrowser
                    .frame(minWidth: 380, idealWidth: 460, maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                gitSetup
                    .frame(minWidth: 400, idealWidth: 500, maxWidth: .infinity, maxHeight: .infinity)
            }
            if let message {
                Label(message, systemImage: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .rbwmFont(size: 12)
                    .foregroundStyle(isError ? Color.statusDanger : Color.secondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
        }
        .background(Color.canvasBackground)
        .rbwmAppearance()
        .onAppear {
            loadFiles()
            Task { await refreshRepositoryState() }
        }
        .onChange(of: currentDirectory) { _, _ in loadFiles() }
        .onChange(of: sortMode) { _, _ in updateFolderSizes() }
        .onChange(of: showSize) { _, _ in updateFolderSizes() }
        .onDisappear { folderSizeTask?.cancel() }
        .alert("Git initialized", isPresented: $isInitializationConfirmationPresented) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Git has been initialized for \(root.lastPathComponent). Your files have not been committed.")
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "arrow.triangle.branch")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Color.themeAccent)
                .frame(width: 40, height: 40)
                .background(Color.themeAccent.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 3) {
                Text(isInitialized ? "Git repository setup" : "Initialize Git")
                    .rbwmFont(size: 18, weight: .bold)
                Text(root.path)
                    .rbwmFont(size: 11)
                    .foregroundStyle(Color.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            if isInitialized {
                Label("Git initialized", systemImage: "checkmark.circle.fill")
                    .rbwmFont(size: 12, weight: .semibold)
                    .foregroundStyle(Color.statusSuccess)
            }
        }
        .padding(18)
    }

    private var ignoreBrowser: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Choose files to ignore")
                    .rbwmFont(size: 15, weight: .semibold)
                Text("Ignored items are added to .gitignore and won't be staged by Git.")
                    .rbwmFont(size: 11)
                    .foregroundStyle(Color.textSecondary)
            }

            HStack(spacing: 8) {
                Button {
                    currentDirectory = root
                } label: {
                    Image(systemName: "house")
                }
                .buttonStyle(.bordered)
                .help("Browse from the repository root")
                .disabled(currentDirectory == root)

                Button {
                    currentDirectory = currentDirectory.deletingLastPathComponent()
                } label: {
                    Label("Up", systemImage: "arrow.up")
                }
                .buttonStyle(.bordered)
                .disabled(currentDirectory == root)

                Text(relativeDirectory.isEmpty ? root.lastPathComponent : relativeDirectory)
                    .rbwmFont(size: 11, weight: .medium)
                    .foregroundStyle(Color.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            HStack(spacing: 12) {
                Menu {
                    Picker("Sort by", selection: $sortMode) {
                        ForEach(InitializationSortMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                } label: {
                    Label("Sort: \(sortMode.title)", systemImage: "arrow.up.arrow.down")
                        .rbwmFont(size: 11, weight: .medium)
                }
                .menuIndicator(.hidden)
                .menuStyle(.borderlessButton)
                .help("Sort folders and files")

                Toggle("Show size", isOn: $showSize)
                    .toggleStyle(.checkbox)
                    .rbwmFont(size: 11)
            }

            if files.isEmpty {
                ContentUnavailableView(
                    "This folder is empty",
                    systemImage: "folder",
                    description: Text("Browse another folder or initialize Git.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(sortedFiles) { file in
                    HStack(spacing: 8) {
                        Image(systemName: file.isDirectory ? "folder" : "doc")
                            .foregroundStyle(file.isDirectory ? Color.themeAccent : Color.textSecondary)
                            .frame(width: 18)
                        Button {
                            guard file.isDirectory else { return }
                            currentDirectory = file.url
                        } label: {
                            Text(file.url.lastPathComponent)
                                .rbwmFont(size: 12)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                        .disabled(!file.isDirectory)
                        if showSize {
                            Text(sizeDescription(for: file))
                                .rbwmFont(size: 10)
                                .foregroundStyle(Color.textSecondary)
                                .lineLimit(1)
                                .frame(minWidth: 72, alignment: .trailing)
                                .help(folderSizeErrors[file.url.standardizedFileURL.path] ?? "")
                        }
                        Toggle(
                            "Ignore",
                            isOn: Binding(
                                get: { ignoredPaths.contains(file.relativePath) },
                                set: { shouldIgnore in
                                    if shouldIgnore {
                                        ignoredPaths.insert(file.relativePath)
                                    } else {
                                        ignoredPaths.remove(file.relativePath)
                                    }
                                }
                            )
                        )
                        .labelsHidden()
                        .help("Add \(file.relativePath) to .gitignore")
                    }
                    .padding(.vertical, 2)
                }
                .listStyle(.inset)
            }

            HStack {
                Label("\(ignoredPaths.count) selected to ignore", systemImage: "eye.slash")
                    .rbwmFont(size: 11)
                    .foregroundStyle(Color.textSecondary)
                Spacer()
                if !ignoredPaths.isEmpty {
                    Button("Clear") { ignoredPaths.removeAll() }
                        .buttonStyle(.borderless)
                        .rbwmFont(size: 11)
                }
            }

            if !isInitialized {
                Button {
                    Task { await initializeRepository() }
                } label: {
                    if isWorking {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("Initialize Git", systemImage: "arrow.triangle.branch")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isWorking)
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .padding(18)
    }

    private var gitSetup: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("GitHub remote")
                        .rbwmFont(size: 15, weight: .semibold)
                    Text(isInitialized
                         ? "Review existing remotes or create a new public GitHub repository."
                         : "Initialize Git first to connect this folder to a remote.")
                        .rbwmFont(size: 11)
                        .foregroundStyle(Color.textSecondary)

                    if !remotes.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(remotes) { remote in
                                VStack(alignment: .leading, spacing: 3) {
                                    Label(remote.name, systemImage: "point.3.connected.trianglepath.dotted")
                                        .rbwmFont(size: 12, weight: .semibold)
                                    Text(Self.safeRemoteDisplay(remote.url))
                                        .rbwmFont(size: 10)
                                        .foregroundStyle(Color.textSecondary)
                                        .textSelection(.enabled)
                                        .lineLimit(2)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(10)
                                .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: 10))
                            }
                        }
                    } else if isInitialized {
                        Label("No remote connected", systemImage: "link")
                            .rbwmFont(size: 12)
                            .foregroundStyle(Color.textSecondary)
                    }
                }

                if isInitialized {
                    GitHubConnectionSettings()

                    VStack(alignment: .leading, spacing: 10) {
                        Text("Create a GitHub repository")
                            .rbwmFont(size: 14, weight: .semibold)
                        TextField("Repository name", text: $repositoryName)
                            .textFieldStyle(.roundedBorder)
                        TextField("Description (optional)", text: $repositoryDescription)
                            .textFieldStyle(.roundedBorder)
                        Button {
                            Task { await createGitHubRemote() }
                        } label: {
                            if isWorking {
                                ProgressView().controlSize(.small)
                            } else {
                                Label("Create public repository and connect", systemImage: "link.badge.plus")
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(isWorking || repositoryName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Text("Uses your existing GitHub connection. This creates an empty public repository; it does not commit or upload local files.")
                            .rbwmFont(size: 10)
                            .foregroundStyle(Color.textSecondary)
                    }
                    .padding(12)
                    .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: 12))

                    firstCommitSection
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
        }
        .disabled(!isInitialized)
    }

    @ViewBuilder
    private var firstCommitSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("First commit and publish")
                .rbwmFont(size: 14, weight: .semibold)
            Text("Review ignored files, then stage and publish your project to the configured remote.")
                .rbwmFont(size: 11)
                .foregroundStyle(Color.textSecondary)

            if remotes.isEmpty {
                Label("Configure a remote above to publish this repository.", systemImage: "link")
                    .rbwmFont(size: 11)
                    .foregroundStyle(Color.textSecondary)
            } else {
                Picker("Remote", selection: $selectedPublishRemote) {
                    Text("Choose a remote").tag(Optional<String>.none)
                    ForEach(remotes) { remote in
                        Text(remote.name).tag(Optional(remote.name))
                    }
                }
                .disabled(isWorking)

                TextField("Commit message", text: $firstCommitMessage)
                    .textFieldStyle(.roundedBorder)
                    .disabled(isWorking)

                Button {
                    Task { await stageAllFiles() }
                } label: {
                    if isWorking {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("Stage all", systemImage: "plus.square.on.square")
                    }
                }
                .buttonStyle(.bordered)
                .disabled(isWorking)
                .frame(maxWidth: .infinity, alignment: .leading)

                Button {
                    Task { await makeFirstCommitAndPublish() }
                } label: {
                    if isWorking {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("Make first commit and publish", systemImage: "arrow.up.circle.fill")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(
                    isWorking
                        || selectedPublishRemote == nil
                        || firstCommitMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                )
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(12)
        .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: 12))
    }

    private func loadFiles() {
        do {
            let urls = try FileManager.default.contentsOfDirectory(
                at: currentDirectory,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey],
                options: []
            )
            let rootPath = root.path.hasSuffix("/") ? root.path : root.path + "/"
            files = try urls.compactMap { url in
                guard url.lastPathComponent != ".git" else { return nil }
                let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey])
                let isDirectory = values.isDirectory == true && values.isSymbolicLink != true
                let relativePath = String(url.standardizedFileURL.path.dropFirst(rootPath.count))
                return InitializationFile(
                    relativePath: relativePath,
                    url: url,
                    isDirectory: isDirectory,
                    fileSize: isDirectory ? nil : values.fileSize.map(Int64.init)
                )
            }
            updateFolderSizes()
        } catch {
            files = []
            setMessage(error.localizedDescription, isError: true)
        }
    }

    private var sortedFiles: [InitializationFile] {
        files.sorted { first, second in
            if first.isDirectory != second.isDirectory { return first.isDirectory }
            if sortMode == .size {
                let firstSize = first.isDirectory
                    ? folderSizes[first.url.standardizedFileURL.path]
                    : first.fileSize
                let secondSize = second.isDirectory
                    ? folderSizes[second.url.standardizedFileURL.path]
                    : second.fileSize
                if firstSize != secondSize {
                    return (firstSize ?? -1) > (secondSize ?? -1)
                }
            }
            return first.url.lastPathComponent.localizedStandardCompare(second.url.lastPathComponent) == .orderedAscending
        }
    }

    private func sizeDescription(for file: InitializationFile) -> String {
        if !file.isDirectory {
            return ByteFormat.string(from: file.fileSize)
        }
        let path = file.url.standardizedFileURL.path
        if let size = folderSizes[path] {
            return ByteFormat.string(from: size)
        }
        if folderSizeErrors[path] != nil {
            return "Unavailable"
        }
        return "Calculating…"
    }

    private func updateFolderSizes() {
        folderSizeTask?.cancel()
        guard showSize || sortMode == .size else { return }
        let folders = files.filter(\.isDirectory)
        folderSizeTask = Task {
            for folder in folders {
                guard !Task.isCancelled else { return }
                let path = folder.url.standardizedFileURL.path
                guard folderSizes[path] == nil else { continue }
                do {
                    let result = try await FolderSizeService().calculate(folder.url)
                    folderSizes[path] = result.logicalBytes
                    if result.unreadableEntries > 0 {
                        folderSizeErrors[path] = "\(result.unreadableEntries) entries could not be read; size may be incomplete."
                    }
                } catch is CancellationError {
                    return
                } catch {
                    folderSizeErrors[path] = error.localizedDescription
                }
            }
        }
    }

    private func initializeRepository() async {
        guard !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            guard try await git.status(for: root) == nil else {
                isInitialized = true
                setMessage("This folder is already inside a Git repository.", isError: false)
                await loadRemotes()
                return
            }
            try await git.runGit(["init", "--initial-branch=main"], in: root)
            try appendIgnoreRules()
            isInitialized = true
            setMessage("Git initialized on the main branch. Local files have not been committed.", isError: false)
            isInitializationConfirmationPresented = true
            await loadRemotes()
            NotificationCenter.default.post(
                name: .northPoleRepositoryInitialized,
                object: root.standardizedFileURL.path
            )
        } catch {
            setMessage(error.localizedDescription, isError: true)
            await refreshRepositoryState()
        }
    }

    private func appendIgnoreRules() throws {
        guard !ignoredPaths.isEmpty else { return }
        let ignoreURL = root.appendingPathComponent(".gitignore")
        let existing: String
        if FileManager.default.fileExists(atPath: ignoreURL.path) {
            existing = try String(contentsOf: ignoreURL, encoding: .utf8)
        } else {
            existing = ""
        }
        let rules = ignoredPaths.sorted().map(gitIgnorePattern)
        let separator = existing.isEmpty || existing.hasSuffix("\n") ? "" : "\n"
        let section = existing.isEmpty ? "" : "\(separator)\n# Added during Git initialization\n"
        let updated = existing + section + rules.joined(separator: "\n") + "\n"
        try updated.write(to: ignoreURL, atomically: true, encoding: .utf8)
    }

    private func gitIgnorePattern(_ path: String) -> String {
        let url = root.appendingPathComponent(path)
        let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])).map {
            $0.isDirectory == true && $0.isSymbolicLink != true
        } ?? false
        let escaped = path
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: " ", with: "\\ ")
            .replacingOccurrences(of: "#", with: "\\#")
            .replacingOccurrences(of: "!", with: "\\!")
        return "/\(escaped)\(isDirectory ? "/" : "")"
    }

    private func refreshRepositoryState() async {
        do {
            isInitialized = try await git.status(for: root) != nil
            if isInitialized { await loadRemotes() }
        } catch {
            setMessage(error.localizedDescription, isError: true)
        }
    }

    private func loadRemotes() async {
        do {
            let names = try await git.remotes(in: root)
            var loaded: [InitializationRemote] = []
            for name in names {
                let url = try await git.runGitOutput(["remote", "get-url", name], in: root)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                loaded.append(InitializationRemote(name: name, url: url))
            }
            remotes = loaded
            if let selectedPublishRemote, loaded.contains(where: { $0.name == selectedPublishRemote }) {
                self.selectedPublishRemote = selectedPublishRemote
            } else {
                selectedPublishRemote = loaded.count == 1 ? loaded.first?.name : nil
            }
        } catch {
            setMessage(error.localizedDescription, isError: true)
        }
    }

    private func stageAllFiles() async {
        guard !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            try await git.stageAll(in: root)
            setMessage("All non-ignored files are staged. Review the staged changes before committing.", isError: false)
        } catch {
            setMessage("Could not stage all files: \(error.localizedDescription)", isError: true)
        }
    }

    private func makeFirstCommitAndPublish() async {
        guard !isWorking, let selectedPublishRemote else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            try await git.stageAll(in: root)
            try await git.commit(firstCommitMessage, in: root)
        } catch {
            setMessage("Could not create the commit: \(error.localizedDescription)", isError: true)
            return
        }

        do {
            try await git.publishBranch(to: selectedPublishRemote, in: root)
            firstCommitMessage = "Initial commit"
            setMessage("Initial commit created and published to '\(selectedPublishRemote)'.", isError: false)
            await loadRemotes()
        } catch {
            setMessage(
                "The commit was created, but publishing to '\(selectedPublishRemote)' failed: \(error.localizedDescription)",
                isError: true
            )
        }
    }

    private func createGitHubRemote() async {
        guard !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            guard try GitHubCredentialStore.currentConnection() != nil else {
                setMessage("Connect your GitHub account above before creating a remote.", isError: true)
                return
            }
            let draft = GitHubRepositoryDraft(
                name: repositoryName,
                summary: repositoryDescription,
                homepage: "",
                hasIssues: true,
                hasWiki: true,
                initializeWithReadme: false
            )
            let repository = try await github.createPublicRepository(draft)
            let remoteName = try await availableRemoteName()
            do {
                try await git.runGit(["remote", "add", remoteName, repository.cloneURL.absoluteString], in: root)
            } catch {
                setMessage(
                    "GitHub created \(repository.fullName), but the local remote could not be added: \(error.localizedDescription)",
                    isError: true
                )
                return
            }
            await loadRemotes()
            setMessage("Created \(repository.fullName) and connected it as '\(remoteName)'. No files were uploaded.", isError: false)
        } catch {
            setMessage(error.localizedDescription, isError: true)
        }
    }

    private func availableRemoteName() async throws -> String {
        let names = Set(try await git.remotes(in: root))
        if !names.contains("origin") { return "origin" }
        if !names.contains("github") { return "github" }
        var suffix = 2
        while names.contains("github-\(suffix)") { suffix += 1 }
        return "github-\(suffix)"
    }

    private func setMessage(_ text: String, isError: Bool) {
        message = text
        self.isError = isError
    }

    private static func safeRemoteDisplay(_ value: String) -> String {
        guard var components = URLComponents(string: value),
              components.scheme?.lowercased() == "https" else { return value }
        components.user = nil
        components.password = nil
        return components.string ?? value
    }
}
