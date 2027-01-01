import AppKit
import SwiftUI

private struct ConfiguredGitRemote: Identifiable {
    let name: String
    let url: String

    var id: String { name }
}

private struct GitHubRemoteAddress {
    let owner: String
    let repository: String
    private let transport: Transport
    private let gitSuffix: String

    private enum Transport {
        case url(URLComponents)
        case scp(prefix: String)
    }

    init?(url: String) {
        if var components = URLComponents(string: url),
           ["https", "http", "ssh"].contains(components.scheme?.lowercased() ?? ""),
           components.host?.lowercased() == "github.com" {
            let parts = components.path.split(separator: "/").map(String.init)
            guard parts.count == 2, Self.validOwner(parts[0]) else { return nil }
            let (repository, suffix) = Self.repositoryName(from: parts[1])
            guard Self.validRepository(repository) else { return nil }
            self.owner = parts[0]
            self.repository = repository
            self.gitSuffix = suffix
            components.path = "/\(parts[0])/\(repository)\(suffix)"
            self.transport = .url(components)
            return
        }

        guard url.hasPrefix("git@github.com:") else { return nil }
        let path = String(url.dropFirst("git@github.com:".count))
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let parts = path.split(separator: "/").map(String.init)
        guard parts.count == 2, Self.validOwner(parts[0]) else { return nil }
        let (repository, suffix) = Self.repositoryName(from: parts[1])
        guard Self.validRepository(repository) else { return nil }
        owner = parts[0]
        self.repository = repository
        gitSuffix = suffix
        transport = .scp(prefix: "git@github.com:")
    }

    func url(renamedTo name: String) -> String? {
        guard Self.validRepository(name) else { return nil }
        switch transport {
        case .url(var components):
            components.path = "/\(owner)/\(name)\(gitSuffix)"
            return components.string
        case .scp(let prefix):
            return "\(prefix)\(owner)/\(name)\(gitSuffix)"
        }
    }

    private static func repositoryName(from pathComponent: String) -> (String, String) {
        pathComponent.hasSuffix(".git")
            ? (String(pathComponent.dropLast(4)), ".git")
            : (pathComponent, "")
    }

    private static func validOwner(_ owner: String) -> Bool {
        owner.range(of: #"^[A-Za-z0-9][A-Za-z0-9-]*$"#, options: .regularExpression) != nil
    }

    private static func validRepository(_ repository: String) -> Bool {
        GitHubRepositoryDraft(
            name: repository,
            summary: "",
            homepage: "",
            hasIssues: true,
            hasWiki: true,
            initializeWithReadme: false
        ).validationMessage == nil
    }
}

private struct GitRemoteRenameTarget: Identifiable {
    let id = UUID()
    let remote: ConfiguredGitRemote
    let address: GitHubRemoteAddress
}

private struct PendingGitRemoteRename: Equatable {
    let remoteName: String
    let repositoryName: String
    let repositoryFullName: String
    let remoteURL: String
}

@MainActor
struct GitMoreOperationsPanel: View {
    let folderURL: URL
    let gitOverridePath: String?
    let onRefresh: () async -> Void
    var publishOnly = false

    @State private var remotes: [ConfiguredGitRemote] = []
    @State private var remoteName = ""
    @State private var remoteURL = ""
    @State private var isLoading = true
    @State private var isWorking = false
    @State private var errorMessage: String?
    @State private var remoteToRemove: ConfiguredGitRemote?
    @State private var copiedRemoteName: String?
    @State private var localBranches: [String] = []
    @State private var selectedBranches: Set<String> = []
    @State private var newRemoteName = "origin"
    @State private var newRepositoryName = ""
    @State private var allowPublicRepository = false
    @State private var publishPublic = false
    @State private var createResult: String?
    @State private var createResultIsError = false
    @State private var createdRepositoryURL: URL?
    @State private var repositoryCreatedForSetup: GitHubAccountRepository?
    @State private var publishedBranches = Set<String>()
    @State private var publishComplete = false
    @State private var remoteRenameTarget: GitRemoteRenameTarget?
    @State private var pendingGitRemoteRename: PendingGitRemoteRename?
    @State private var renameResult: String?
    @State private var renameResultIsError = false

    private let service = GitService()
    @State private var githubService = GitHubRepositoryService()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if publishOnly {
                    createRemoteRepositoryCard
                } else {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Configured remotes")
                        .rbwmFont(size: 17, weight: .bold)
                    Text("View and manage the Git remote destinations configured for this repository.")
                        .rbwmFont(size: 12)
                        .foregroundStyle(Color.textSecondary)
                }

                if isLoading {
                    ProgressView("Loading remotes…")
                        .frame(maxWidth: .infinity, minHeight: 100)
                } else if remotes.isEmpty {
                    createRemoteRepositoryCard
                } else {
                    LazyVStack(spacing: 8) {
                        ForEach(remotes) { remote in
                            remoteCard(remote)
                        }
                    }
                }

                addRemoteForm
                }

                if let createResult {
                    VStack(alignment: .leading, spacing: 7) {
                        Label(
                            createResult,
                            systemImage: createResultIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"
                        )
                        .rbwmFont(size: 12)
                        .foregroundStyle(createResultIsError ? Color.statusWarning : Color.statusSuccess)
                        .textSelection(.enabled)
                        if let createdRepositoryURL {
                            Link("Open GitHub repository", destination: createdRepositoryURL)
                                .rbwmFont(size: 12, weight: .semibold)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                if let errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .rbwmFont(size: 12)
                        .foregroundStyle(Color.statusDanger)
                        .textSelection(.enabled)
                }

                if let renameResult {
                    Label(
                        renameResult,
                        systemImage: renameResultIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"
                    )
                    .rbwmFont(size: 12)
                    .foregroundStyle(renameResultIsError ? Color.statusWarning : Color.statusSuccess)
                    .textSelection(.enabled)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
        }
        .confirmationDialog(
            "Remove remote '\(remoteToRemove?.name ?? "")'?",
            isPresented: Binding(
                get: { remoteToRemove != nil },
                set: { if !$0 { remoteToRemove = nil } }
            ),
            titleVisibility: .visible,
            presenting: remoteToRemove
        ) { remote in
            Button("Remove Remote", role: .destructive) {
                Task { await remove(remote) }
            }
            Button("Cancel", role: .cancel) { remoteToRemove = nil }
        } message: { remote in
            Text("This removes '\(remote.name)' from this repository's Git configuration. It does not delete the remote repository or its data.")
        }
        .sheet(item: $remoteRenameTarget) { target in
            GitHubRepositoryRenameSheet(
                owner: target.address.owner,
                repositoryName: target.address.repository
            ) { newName in
                try await renameRepository(target, to: newName)
            }
        }
        .task(id: folderURL.path) { await loadRemotes() }
        .onReceive(NotificationCenter.default.publisher(for: .rbwmGitHubConnectionChanged)) { _ in
            createResult = nil
        }
    }

    private var createRemoteRepositoryCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Create a remote repo", systemImage: "arrow.up.forward.app")
                .rbwmFont(size: 15, weight: .semibold)
            Text("Create a GitHub repository, connect it as a Git remote, and publish the branches you select.")
                .rbwmFont(size: 11)
                .foregroundStyle(Color.textSecondary)

            TextField("Remote name (for example, origin)", text: $newRemoteName)
                .textFieldStyle(.roundedBorder)
                .disabled(repositoryCreatedForSetup != nil)
                .accessibilityIdentifier("git.moreOperations.createRemoteName")
            TextField("GitHub repository name", text: $newRepositoryName)
                .textFieldStyle(.roundedBorder)
                .disabled(repositoryCreatedForSetup != nil)
                .accessibilityIdentifier("git.moreOperations.repositoryName")
            if let remoteNameValidationMessage {
                Text(remoteNameValidationMessage)
                    .rbwmFont(size: 10)
                    .foregroundStyle(Color.statusWarning)
            }

            if localBranches.isEmpty {
                Label("No local branches found. The repository and remote can still be created, but nothing will be pushed.", systemImage: "info.circle")
                    .rbwmFont(size: 11)
                    .foregroundStyle(Color.textSecondary)
            } else if localBranches.count == 1 {
                Toggle(isOn: branchSelection(localBranches[0])) {
                    Label(localBranches[0], systemImage: "arrow.triangle.branch")
                        .rbwmFont(size: 12, weight: .medium)
                }
                .toggleStyle(.checkbox)
            } else {
                HStack {
                    Text("Local branches")
                        .rbwmFont(size: 12, weight: .semibold)
                    Spacer()
                    Button(selectedBranches.count == localBranches.count ? "Deselect all" : "Select all") {
                        selectedBranches = selectedBranches.count == localBranches.count
                            ? []
                            : Set(localBranches)
                    }
                    .buttonStyle(.borderless)
                    .rbwmFont(size: 11)
                }
                ForEach(localBranches, id: \.self) { branch in
                    Toggle(isOn: branchSelection(branch)) {
                        Label(branch, systemImage: "arrow.triangle.branch")
                            .rbwmFont(size: 12)
                    }
                    .toggleStyle(.checkbox)
                }
                Text("Selected branches are pushed under the same branch names on GitHub.")
                    .rbwmFont(size: 10)
                    .foregroundStyle(Color.textSecondary)
            }

            if publishOnly {
                Picker("Visibility", selection: $publishPublic) {
                    Text("Private").tag(false)
                    Text("Public").tag(true)
                }
                .pickerStyle(.segmented)
                .onChange(of: publishPublic) { _, _ in allowPublicRepository = false }
            }

            Toggle(isOn: $allowPublicRepository) {
                Text(publishOnly && !publishPublic
                     ? "I understand this creates a private GitHub repository and uploads selected branch history."
                     : "I understand this creates a public GitHub repository, and selected branch history will be uploaded.")
                    .rbwmFont(size: 11)
            }
            .toggleStyle(.checkbox)

            HStack(alignment: .center) {
                Text(publishOnly && !publishPublic ? "Private repository" : "Public repository")
                    .rbwmFont(size: 10)
                    .foregroundStyle(Color.textSecondary)
                Spacer(minLength: 8)
                Button {
                    Task { await createAndPublishRepository() }
                } label: {
                    if isWorking {
                        ProgressView().controlSize(.small)
                    } else {
                        Label(
                            repositoryCreatedForSetup == nil ? "Create & Publish" : "Retry Remote Setup",
                            systemImage: "arrow.up.to.line"
                        )
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(
                    isWorking
                        || publishComplete
                        || !allowPublicRepository
                        || remoteNameValidationMessage != nil
                        || (repositoryCreatedForSetup == nil && newRemoteName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        || GitHubRepositoryDraft(
                            name: newRepositoryName,
                            summary: "",
                            homepage: "",
                            hasIssues: true,
                            hasWiki: true,
                            initializeWithReadme: false
                        ).validationMessage != nil
                )
                .accessibilityIdentifier("git.moreOperations.createAndPublish")
            }
        }
        .padding(14)
        .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func branchSelection(_ branch: String) -> Binding<Bool> {
        Binding(
            get: { selectedBranches.contains(branch) },
            set: { selected in
                if selected { selectedBranches.insert(branch) }
                else { selectedBranches.remove(branch) }
            }
        )
    }

    private var remoteNameValidationMessage: String? {
        let name = newRemoteName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return "Enter a remote name." }
        guard name.range(of: #"^[A-Za-z0-9][A-Za-z0-9._-]*$"#, options: .regularExpression) != nil,
              !name.hasSuffix(".") else {
            return "Use letters, numbers, periods, hyphens or underscores; start with a letter or number."
        }
        return nil
    }

    private func remoteCard(_ remote: ConfiguredGitRemote) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(remote.name, systemImage: "point.3.connected.trianglepath.dotted")
                    .rbwmFont(size: 13, weight: .semibold)
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(remote.url, forType: .string)
                    copiedRemoteName = remote.name
                } label: {
                    Label(
                        copiedRemoteName == remote.name ? "Copied" : "Copy URL",
                        systemImage: copiedRemoteName == remote.name ? "checkmark" : "doc.on.doc"
                    )
                }
                .buttonStyle(.borderless)
                .help("Copy remote URL")

                if pendingGitRemoteRename?.remoteName == remote.name {
                    Button {
                        Task { await finishPendingRemoteRename() }
                    } label: {
                        Label("Retry Remote Update", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.borderless)
                    .disabled(isWorking)
                } else if let address = GitHubRemoteAddress(url: remote.url) {
                    Button {
                        remoteRenameTarget = GitRemoteRenameTarget(remote: remote, address: address)
                    } label: {
                        Label("Rename GitHub Repository", systemImage: "pencil")
                    }
                    .buttonStyle(.borderless)
                    .disabled(isWorking)
                }

                Button(role: .destructive) {
                    remoteToRemove = remote
                } label: {
                    Label("Remove", systemImage: "trash")
                }
                .buttonStyle(.borderless)
                .disabled(isWorking)
            }

            Text(Self.safeDisplay(remote.url))
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Color.textSecondary)
                .textSelection(.enabled)
                .lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var addRemoteForm: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Add a remote")
                .rbwmFont(size: 14, weight: .semibold)
            TextField("Remote name (for example, origin)", text: $remoteName)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("git.moreOperations.remoteName")
            TextField("Remote URL (HTTPS, SSH, or local path)", text: $remoteURL)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("git.moreOperations.remoteURL")
            HStack {
                Text("Adding a remote only updates local Git configuration; it does not push files.")
                    .rbwmFont(size: 10)
                    .foregroundStyle(Color.textSecondary)
                Spacer(minLength: 8)
                Button {
                    Task { await addRemote() }
                } label: {
                    if isWorking {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("Add Remote", systemImage: "plus")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(
                    isWorking
                        || remoteName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || remoteURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                )
            }
        }
        .padding(14)
        .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func loadRemotes() async {
        isLoading = true
        defer { isLoading = false }
        do {
            let names = try await service.remotes(in: folderURL, overridePath: gitOverridePath)
            var loaded: [ConfiguredGitRemote] = []
            for name in names {
                let url = try await service.remoteURL(named: name, in: folderURL, overridePath: gitOverridePath)
                loaded.append(ConfiguredGitRemote(name: name, url: url))
            }
            remotes = loaded
            if loaded.isEmpty || publishOnly {
                if publishOnly && repositoryCreatedForSetup == nil && loaded.contains(where: { $0.name == newRemoteName }) {
                    var suffix = 2
                    while loaded.contains(where: { $0.name == "github-\(suffix)" }) { suffix += 1 }
                    newRemoteName = "github-\(suffix)"
                }
                let branches = try await service.localBranches(in: folderURL, overridePath: gitOverridePath)
                localBranches = branches.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
                let current = try await service.status(for: folderURL, overridePath: gitOverridePath)?.branch
                if repositoryCreatedForSetup == nil {
                    selectedBranches = Set([current].compactMap { $0 }.filter { localBranches.contains($0) })
                    if selectedBranches.isEmpty, let first = localBranches.first {
                        selectedBranches.insert(first)
                    }
                }
                if newRepositoryName.isEmpty {
                    newRepositoryName = folderURL.lastPathComponent
                }
            }
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func createAndPublishRepository() async {
        guard !isWorking else { return }
        isWorking = true
        createResult = nil
        createResultIsError = false
        createdRepositoryURL = nil
        defer { isWorking = false }

        do {
            guard try GitHubCredentialStore.currentConnection() != nil else {
                throw GitHubRepositoryAPIError.missingCredential
            }
            let normalizedRemoteName = newRemoteName.trimmingCharacters(in: .whitespacesAndNewlines)
            let existingRemotes = try await service.remotes(in: folderURL, overridePath: gitOverridePath)
            if repositoryCreatedForSetup == nil, existingRemotes.contains(normalizedRemoteName) {
                throw GitHubRepositoryAPIError.validation("Remote '\(normalizedRemoteName)' is already configured. Choose another remote name.")
            }

            let repository: GitHubAccountRepository
            if let repositoryCreatedForSetup {
                repository = repositoryCreatedForSetup
            } else {
                let draft = GitHubRepositoryDraft(
                    name: newRepositoryName,
                    summary: "",
                    homepage: "",
                    hasIssues: true,
                    hasWiki: true,
                    initializeWithReadme: false
                )
                guard draft.validationMessage == nil else {
                    throw GitHubRepositoryAPIError.validation(draft.validationMessage ?? "Enter a valid repository name.")
                }
                repository = try await githubService.createRepository(draft, isPrivate: publishOnly && !publishPublic)
                repositoryCreatedForSetup = repository
            }
            createdRepositoryURL = repository.htmlURL

            if existingRemotes.contains(normalizedRemoteName) {
                let existingURL = try await service.remoteURL(
                    named: normalizedRemoteName,
                    in: folderURL,
                    overridePath: gitOverridePath
                )
                guard existingURL == repository.cloneURL.absoluteString else {
                    throw GitHubRepositoryAPIError.validation("Remote '\(normalizedRemoteName)' already points somewhere else. Choose another remote name.")
                }
            } else {
                do {
                    try await service.addRemote(
                        named: normalizedRemoteName,
                        url: repository.cloneURL.absoluteString,
                        in: folderURL,
                        overridePath: gitOverridePath
                    )
                } catch {
                    createResultIsError = true
                    createResult = "GitHub created \(repository.fullName), but the local remote could not be added: \(error.localizedDescription) The repository remains on GitHub. Retry setup after correcting the local issue."
                    return
                }
            }
            let branchesToPublish = localBranches.filter { selectedBranches.contains($0) }
            var published: [String] = []
            for branch in branchesToPublish where !publishedBranches.contains(branch) {
                do {
                    try await service.publishBranch(
                        branch, to: normalizedRemoteName, in: folderURL, overridePath: gitOverridePath
                    )
                    published.append(branch)
                    publishedBranches.insert(branch)
                } catch {
                    createResultIsError = true
                    let pushedList = published.isEmpty
                        ? "No branches were published."
                        : "Published: \(published.joined(separator: ", "))."
                    createResult = "Created \(repository.fullName) and added remote '\(normalizedRemoteName)', but publishing '\(branch)' failed: \(error.localizedDescription) \(pushedList) The repository and remote remain in place."
                    await loadRemotes()
                    await onRefresh()
                    return
                }
            }

            repositoryCreatedForSetup = nil
            publishComplete = true
            if branchesToPublish.isEmpty {
                createResult = "Created \(repository.fullName) and added remote '\(normalizedRemoteName)'. No branches were selected, so nothing was uploaded."
            } else {
                createResult = "Created \(repository.fullName), added remote '\(normalizedRemoteName)', and published \(published.count == 1 ? "branch" : "branches"): \(published.joined(separator: ", "))."
            }
            await loadRemotes()
            await onRefresh()
        } catch {
            createResultIsError = true
            createResult = error.localizedDescription
        }
    }

    private func addRemote() async {
        guard !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            try await service.addRemote(
                named: remoteName,
                url: remoteURL,
                in: folderURL,
                overridePath: gitOverridePath
            )
            remoteName = ""
            remoteURL = ""
            await loadRemotes()
            await onRefresh()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func remove(_ remote: ConfiguredGitRemote) async {
        guard !isWorking else { return }
        isWorking = true
        defer {
            isWorking = false
            remoteToRemove = nil
        }
        do {
            try await service.removeRemote(named: remote.name, in: folderURL, overridePath: gitOverridePath)
            await loadRemotes()
            await onRefresh()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func renameRepository(_ target: GitRemoteRenameTarget, to newName: String) async throws {
        guard !isWorking else { return }
        let normalizedName = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        if let pendingGitRemoteRename {
            guard pendingGitRemoteRename.remoteName == target.remote.name,
                  pendingGitRemoteRename.repositoryName == normalizedName else {
                throw GitHubRepositoryAPIError.validation(
                    "GitHub has already been renamed. Finish updating remote '\(pendingGitRemoteRename.remoteName)' before starting another rename."
                )
            }
            await finishPendingRemoteRename()
            if self.pendingGitRemoteRename != nil {
                throw GitHubRepositoryAPIError.validation(renameResult ?? "Could not update the local Git remote.")
            }
            return
        }

        guard target.address.url(renamedTo: normalizedName) != nil else {
            throw GitHubRepositoryAPIError.validation("Enter a valid GitHub repository name.")
        }
        isWorking = true
        renameResult = nil
        defer { isWorking = false }

        let repository = try await githubService.renameRepository(
            owner: target.address.owner,
            currentName: target.address.repository,
            to: normalizedName
        )
        guard let updatedRemoteURL = target.address.url(renamedTo: repository.name) else {
            throw GitHubRepositoryAPIError.invalidResponse
        }
        pendingGitRemoteRename = PendingGitRemoteRename(
            remoteName: target.remote.name,
            repositoryName: repository.name,
            repositoryFullName: repository.fullName,
            remoteURL: updatedRemoteURL
        )
        do {
            try await service.setRemoteURL(
                named: target.remote.name,
                url: updatedRemoteURL,
                in: folderURL,
                overridePath: gitOverridePath
            )
        } catch {
            renameResultIsError = true
            renameResult = "GitHub renamed the repository to \(repository.fullName), but updating remote '\(target.remote.name)' failed: \(error.localizedDescription). Use Retry Remote Update to finish."
            throw GitHubRepositoryAPIError.validation(renameResult ?? "The GitHub repository was renamed, but the local remote update failed.")
        }

        pendingGitRemoteRename = nil
        renameResultIsError = false
        renameResult = "Renamed GitHub repository to \(repository.fullName) and updated remote '\(target.remote.name)'."
        await loadRemotes()
        await onRefresh()
    }

    private func finishPendingRemoteRename() async {
        guard let pendingGitRemoteRename, !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            try await service.setRemoteURL(
                named: pendingGitRemoteRename.remoteName,
                url: pendingGitRemoteRename.remoteURL,
                in: folderURL,
                overridePath: gitOverridePath
            )
            self.pendingGitRemoteRename = nil
            renameResultIsError = false
            renameResult = "Updated remote '\(pendingGitRemoteRename.remoteName)' to \(pendingGitRemoteRename.repositoryFullName)."
            await loadRemotes()
            await onRefresh()
        } catch {
            renameResultIsError = true
            renameResult = "The GitHub repository was renamed, but updating remote '\(pendingGitRemoteRename.remoteName)' failed: \(error.localizedDescription). Retry the remote update."
        }
    }

    private static func safeDisplay(_ value: String) -> String {
        guard var components = URLComponents(string: value),
              ["http", "https"].contains(components.scheme?.lowercased() ?? "") else {
            return value
        }
        components.user = nil
        components.password = nil
        return components.string ?? value
    }
}

private struct GitHubRepositoryRenameSheet: View {
    let owner: String
    let repositoryName: String
    let onRename: (String) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var newName: String
    @State private var isRenaming = false
    @State private var errorMessage: String?

    init(
        owner: String,
        repositoryName: String,
        onRename: @escaping (String) async throws -> Void
    ) {
        self.owner = owner
        self.repositoryName = repositoryName
        self.onRename = onRename
        _newName = State(initialValue: repositoryName)
    }

    private var validationMessage: String? {
        GitHubRepositoryDraft(
            name: newName,
            summary: "",
            homepage: "",
            hasIssues: true,
            hasWiki: true,
            initializeWithReadme: false
        ).validationMessage
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Rename GitHub repository")
                    .rbwmFont(size: 19, weight: .bold)
                Text("Rename \(owner)/\(repositoryName) and update this remote URL. GitHub redirects the old repository URL.")
                    .rbwmFont(size: 12)
                    .foregroundStyle(Color.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            TextField("New repository name", text: $newName)
                .textFieldStyle(.roundedBorder)
                .disabled(isRenaming)
                .accessibilityIdentifier("git.moreOperations.renameRepositoryName")
            if let validationMessage {
                Text(validationMessage)
                    .rbwmFont(size: 11)
                    .foregroundStyle(Color.statusWarning)
            }
            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .rbwmFont(size: 12)
                    .foregroundStyle(Color.statusDanger)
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
                            try await onRename(newName)
                            dismiss()
                        } catch {
                            errorMessage = error.localizedDescription
                        }
                    }
                } label: {
                    if isRenaming {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("Rename & Update Remote", systemImage: "pencil")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isRenaming || validationMessage != nil || newName == repositoryName)
                .accessibilityIdentifier("git.moreOperations.renameRepository")
            }
        }
        .padding(22)
        .frame(width: 440)
    }
}
