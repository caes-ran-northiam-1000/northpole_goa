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

    var id: String { relativePath }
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
    @State private var ignoredPaths = Set<String>()
    @State private var remotes: [InitializationRemote] = []
    @State private var isInitialized = false
    @State private var isWorking = false
    @State private var isInitializationConfirmationPresented = false
    @State private var repositoryName: String
    @State private var repositoryDescription = ""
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
                    .foregroundStyle(isError ? Color.red : Color.secondary)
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
                    .foregroundStyle(.green)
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

            if files.isEmpty {
                ContentUnavailableView(
                    "This folder is empty",
                    systemImage: "folder",
                    description: Text("Browse another folder or initialize Git.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(files) { file in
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
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
        }
        .disabled(!isInitialized)
    }

    private func loadFiles() {
        do {
            let urls = try FileManager.default.contentsOfDirectory(
                at: currentDirectory,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: []
            )
            let rootPath = root.path.hasSuffix("/") ? root.path : root.path + "/"
            files = try urls.compactMap { url in
                guard url.lastPathComponent != ".git" else { return nil }
                let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                let isDirectory = values.isDirectory == true && values.isSymbolicLink != true
                let relativePath = String(url.standardizedFileURL.path.dropFirst(rootPath.count))
                return InitializationFile(relativePath: relativePath, url: url, isDirectory: isDirectory)
            }
            .sorted {
                if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
                return $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending
            }
        } catch {
            files = []
            setMessage(error.localizedDescription, isError: true)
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
        } catch {
            setMessage(error.localizedDescription, isError: true)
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
