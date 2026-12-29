import AppKit
import SwiftUI

private struct ConfiguredGitRemote: Identifiable {
    let name: String
    let url: String

    var id: String { name }
}

@MainActor
struct GitMoreOperationsPanel: View {
    let folderURL: URL
    let gitOverridePath: String?
    let onRefresh: () async -> Void

    @State private var remotes: [ConfiguredGitRemote] = []
    @State private var remoteName = ""
    @State private var remoteURL = ""
    @State private var isLoading = true
    @State private var isWorking = false
    @State private var errorMessage: String?
    @State private var remoteToRemove: ConfiguredGitRemote?
    @State private var copiedRemoteName: String?

    private let service = GitService()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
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
                    ContentUnavailableView(
                        "No remotes configured",
                        systemImage: "point.3.connected.trianglepath.dotted",
                        description: Text("Add a remote URL below to connect this repository to a server.")
                    )
                    .frame(maxWidth: .infinity, minHeight: 150)
                } else {
                    LazyVStack(spacing: 8) {
                        ForEach(remotes) { remote in
                            remoteCard(remote)
                        }
                    }
                }

                addRemoteForm

                if let errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .rbwmFont(size: 12)
                        .foregroundStyle(Color.red)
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
        .task(id: folderURL.path) { await loadRemotes() }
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
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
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
