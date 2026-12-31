import AppKit
import SwiftUI

private struct GitRemotePushPlan {
    let remote: String
    let sourceBranch: String
    let destinationBranch: String
    let configureUpstream: Bool
}

private enum GitRemoteSyncConfirmation: Identifiable {
    case fetch(String)
    case push(GitRemotePushPlan)

    var id: String {
        switch self {
        case .fetch(let remote): "fetch-\(remote)"
        case .push(let plan): "push-\(plan.remote)-\(plan.sourceBranch)-\(plan.destinationBranch)"
        }
    }

    var title: String {
        switch self {
        case .fetch(let remote): "Fetch from \(remote)?"
        case .push(let plan): "Push \(plan.sourceBranch) to \(plan.remote)/\(plan.destinationBranch)?"
        }
    }

    var message: String {
        switch self {
        case .fetch:
            "Fetch updates the selected remote-tracking references and prunes stale remote-tracking branches. It does not merge or modify your checked-out files."
        case .push:
            "Only commits reachable from the selected local branch are sent. Uncommitted working-tree changes are not included. The dry run cannot guarantee that branch protection or server-side hooks will accept the real push."
        }
    }
}

@MainActor
struct GitRemoteSyncPanel: View {
    let status: GitStatus
    let branches: [GitBranch]
    let remotes: [String]
    let githubConnection: GitHubConnection?
    let githubConnectionError: String?
    let gitOverridePath: String?
    let onRefresh: () async -> Void

    @State private var selectedRemote = ""
    @State private var selectedRemoteURL: String?
    @State private var sourceBranch = ""
    @State private var destinationBranch = ""
    @State private var remoteHeads: [GitRemoteHead] = []
    @State private var fetchPreview: String?
    @State private var pushPreview: GitRemotePushPreview?
    @State private var errorMessage: String?
    @State private var statusMessage: String?
    @State private var isInspecting = false
    @State private var isPreviewingFetch = false
    @State private var isFetching = false
    @State private var isPreviewingPush = false
    @State private var isPushing = false
    @State private var configureUpstreamAfterPush = true
    @State private var pendingConfirmation: GitRemoteSyncConfirmation?

    private let service = GitService()

    private var localBranches: [GitBranch] {
        branches.filter { !$0.isRemote }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private var isGitHubHTTPSRemote: Bool {
        guard let selectedRemoteURL,
              let components = URLComponents(string: selectedRemoteURL) else { return false }
        return components.scheme?.lowercased() == "https"
            && components.host?.lowercased() == "github.com"
    }

    private var isBusy: Bool {
        isInspecting || isPreviewingFetch || isFetching || isPreviewingPush || isPushing
    }

    private var previewMatchesCurrentSelection: Bool {
        guard let pushPreview else { return false }
        guard pushPreview.remote == selectedRemote,
              pushPreview.sourceBranch == sourceBranch,
              pushPreview.destinationBranch == destinationBranch,
              let localBranch = localBranches.first(where: { $0.name == sourceBranch }) else {
            return false
        }
        return pushPreview.sourceObjectID.hasPrefix(localBranch.objectID)
    }

    private var canPreviewPush: Bool {
        !isBusy && !selectedRemote.isEmpty && !sourceBranch.isEmpty
            && !destinationBranch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && remotes.contains(selectedRemote)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Remote sync").rbwmFont(size: 18, weight: .bold)
                    Text("Inspect remote access, preview incoming updates, and review a push before publishing it.")
                        .rbwmFont(size: 12)
                        .foregroundStyle(Color.textSecondary)
                }

                authenticationCard
                targetCard
                actionsCard

                if let fetchPreview {
                    outputCard(
                        title: "Fetch preview",
                        subtitle: "Dry run · remote-tracking references were not changed",
                        output: fetchPreview.isEmpty ? "No incoming reference updates were reported." : fetchPreview,
                        symbol: "arrow.down.circle"
                    )
                }

                if let pushPreview, previewMatchesCurrentSelection {
                    pushPreviewCard(pushPreview)
                }

                remoteBranchesCard

                if let errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .rbwmFont(size: 12)
                        .foregroundStyle(Color.red)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if let statusMessage {
                    Label(statusMessage, systemImage: "checkmark.circle.fill")
                        .rbwmFont(size: 12)
                        .foregroundStyle(Color.green)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: "\(status.root.standardizedFileURL.path)|\(status.branch ?? "")|\(localBranches.map { "\($0.id):\($0.objectID)" }.joined(separator: "|"))|\(remotes.joined(separator: "|"))") {
            if !remotes.contains(selectedRemote) {
                selectedRemote = remotes.first ?? ""
            }
            let names = localBranches.map(\.name)
            if !names.contains(sourceBranch) {
                sourceBranch = status.branch.flatMap { names.contains($0) ? $0 : nil }
                    ?? names.first
                    ?? ""
            }
            if destinationBranch.isEmpty {
                destinationBranch = sourceBranch
            }
            if let pushPreview,
               let branch = localBranches.first(where: { $0.name == pushPreview.sourceBranch }),
               !pushPreview.sourceObjectID.hasPrefix(branch.objectID) {
                self.pushPreview = nil
                statusMessage = "The selected local branch changed. Preview the push again."
            }
        }
        .task(id: selectedRemote) {
            await inspectSelectedRemote()
        }
        .onChange(of: selectedRemote) { _, _ in
            remoteHeads = []
            selectedRemoteURL = nil
            fetchPreview = nil
            pushPreview = nil
            statusMessage = nil
            errorMessage = nil
        }
        .onChange(of: sourceBranch) { _, newValue in
            destinationBranch = newValue
            pushPreview = nil
            errorMessage = nil
        }
        .onChange(of: destinationBranch) { _, _ in
            pushPreview = nil
        }
        .confirmationDialog(
            pendingConfirmation?.title ?? "Confirm remote operation",
            isPresented: Binding(
                get: { pendingConfirmation != nil },
                set: { if !$0 { pendingConfirmation = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingConfirmation
        ) { action in
            switch action {
            case .fetch(let remote):
                Button("Fetch remote") {
                    pendingConfirmation = nil
                    Task { await executeFetch(remote) }
                }
            case .push(let plan):
                Button("Push branch") {
                    pendingConfirmation = nil
                    Task { await executePush(plan) }
                }
            }
            Button("Cancel", role: .cancel) { pendingConfirmation = nil }
        } message: { action in
            Text(action.message)
        }
    }

    private var authenticationCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Authentication", systemImage: "lock.shield")
                .rbwmFont(size: 13, weight: .semibold)

            if selectedRemoteURL == nil {
                Text("Choose a configured remote to inspect its authentication path.")
                    .rbwmFont(size: 11)
                    .foregroundStyle(Color.textSecondary)
            } else if isGitHubHTTPSRemote {
                if let githubConnectionError {
                    Label("Saved GitHub connection unavailable", systemImage: "exclamationmark.triangle.fill")
                        .rbwmFont(size: 12, weight: .semibold)
                        .foregroundStyle(Color.orange)
                    Text(githubConnectionError)
                        .rbwmFont(size: 11)
                        .foregroundStyle(Color.textSecondary)
                        .textSelection(.enabled)
                } else if let githubConnection, githubConnection.needsPermissionRefresh {
                    Label("Reconnect required for current GitHub permissions", systemImage: "exclamationmark.lock.fill")
                        .rbwmFont(size: 12, weight: .semibold)
                        .foregroundStyle(Color.orange)
                    Text(githubConnection.permissionRefreshReason ?? "Reconnect in Settings → Git & GitHub.")
                        .rbwmFont(size: 11)
                        .foregroundStyle(Color.textSecondary)
                    Text("The previous token may continue to work with public repositories, but its repo-scope grant is not recorded. Private pushes may be rejected until you reconnect and approve the updated grant.")
                        .rbwmFont(size: 11)
                        .foregroundStyle(Color.textSecondary)
                } else if let githubConnection {
                    Label(
                        "GitHub Device Flow ready\(githubConnection.accountLogin.map { " · @\($0)" } ?? "")",
                        systemImage: "checkmark.seal.fill"
                    )
                    .rbwmFont(size: 12, weight: .semibold)
                    .foregroundStyle(Color.green)
                    Text("The Keychain grant records repo, read:user, and workflow. HTTPS Git operations use this credential; repo is a broad grant and the account must still have access to the target repository.")
                        .rbwmFont(size: 11)
                        .foregroundStyle(Color.textSecondary)
                } else {
                    Label("No app-managed GitHub credential", systemImage: "person.crop.circle.badge.questionmark")
                        .rbwmFont(size: 12, weight: .semibold)
                        .foregroundStyle(Color.orange)
                    Text("Connect GitHub in Settings → Git & GitHub for app-managed HTTPS authentication. Another configured Git credential helper may still authenticate this remote.")
                        .rbwmFont(size: 11)
                        .foregroundStyle(Color.textSecondary)
                }
            } else {
                Label("Git uses this remote's configured authentication", systemImage: "key.horizontal")
                    .rbwmFont(size: 12, weight: .semibold)
                    .foregroundStyle(Color.textSecondary)
                Text("The app-managed Device Flow token is injected only for GitHub HTTPS requests. SSH remotes continue to use your SSH agent and key configuration.")
                    .rbwmFont(size: 11)
                    .foregroundStyle(Color.textSecondary)
            }

            if let selectedRemoteURL {
                Text(Self.safeRemoteDisplay(selectedRemoteURL))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(Color.textSecondary)
                    .textSelection(.enabled)
                    .lineLimit(2)
            }
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var targetCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Sync target", systemImage: "point.3.connected.trianglepath.dotted")
                .rbwmFont(size: 13, weight: .semibold)

            if remotes.isEmpty {
                ContentUnavailableView(
                    "No remote configured",
                    systemImage: "network.slash",
                    description: Text("Add a remote in More operations before using remote sync.")
                )
            } else {
                Picker("Remote", selection: $selectedRemote) {
                    ForEach(remotes, id: \.self) { remote in
                        Text(remote).tag(remote)
                    }
                }
                .pickerStyle(.menu)

                if localBranches.isEmpty {
                    Text("Create a local branch before previewing a push.")
                        .rbwmFont(size: 11)
                        .foregroundStyle(Color.textSecondary)
                } else {
                    Picker("Local branch", selection: $sourceBranch) {
                        ForEach(localBranches) { branch in
                            Text(branch.name).tag(branch.name)
                        }
                    }
                    .pickerStyle(.menu)
                    TextField("Remote branch name", text: $destinationBranch)
                        .textFieldStyle(.roundedBorder)
                    Text("The destination can differ from the local branch name. Git validates both refs before any push.")
                        .rbwmFont(size: 10)
                        .foregroundStyle(Color.textSecondary)
                }
            }
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var actionsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Review before syncing", systemImage: "checklist")
                .rbwmFont(size: 13, weight: .semibold)
            HStack(spacing: 8) {
                Button {
                    Task { await createFetchPreview() }
                } label: {
                    if isPreviewingFetch {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("Preview fetch", systemImage: "arrow.down.doc")
                    }
                }
                .buttonStyle(.bordered)
                .disabled(isBusy || selectedRemote.isEmpty)
                .frame(maxWidth: .infinity, alignment: .leading)

                Button {
                    pendingConfirmation = .fetch(selectedRemote)
                } label: {
                    Label("Fetch…", systemImage: "arrow.down.circle")
                }
                .buttonStyle(.bordered)
                .disabled(isBusy || selectedRemote.isEmpty)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            Button {
                Task { await createPushPreview() }
            } label: {
                if isPreviewingPush {
                    ProgressView().controlSize(.small)
                } else {
                    Label("Preview push", systemImage: "arrow.up.doc")
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(!canPreviewPush)
            .frame(maxWidth: .infinity, alignment: .leading)

            Text("Fetch updates remote-tracking references only. Push sends committed history; the working copy and uncommitted changes are never uploaded by this action.")
                .rbwmFont(size: 10)
                .foregroundStyle(Color.textSecondary)
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func pushPreviewCard(_ preview: GitRemotePushPreview) -> some View {
        let localRevision = String(preview.sourceObjectID.prefix(8))
        let remoteRevision = preview.destinationObjectID.map { String($0.prefix(8)) } ?? "new branch"
        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label("Push review", systemImage: "arrow.up.circle.fill")
                    .rbwmFont(size: 13, weight: .semibold)
                Spacer()
                Text("DRY RUN")
                    .rbwmFont(size: 9, weight: .bold)
                    .foregroundStyle(Color.textSecondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(Color.searchAddressBackground, in: Capsule())
            }
            Text("\(preview.sourceBranch) → \(preview.remote)/\(preview.destinationBranch)")
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .textSelection(.enabled)
            Text("Local \(localRevision) · Remote \(remoteRevision)")
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(Color.textSecondary)
            Text("The preview is bound to these commit IDs and is rechecked immediately before pushing.")
                .rbwmFont(size: 10)
                .foregroundStyle(Color.textSecondary)
            Text(preview.summary)
                .rbwmFont(size: 11)
                .foregroundStyle(Color.textSecondary)
            Text(preview.output.isEmpty ? "Git returned no additional dry-run output." : preview.output)
                .font(.system(size: 10, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(9)
                .background(Color.searchAddressBackground, in: RoundedRectangle(cornerRadius: 8))
            Toggle("Set this remote branch as the local upstream after pushing", isOn: $configureUpstreamAfterPush)
                .rbwmFont(size: 11)
                .toggleStyle(.checkbox)
            Button {
                pendingConfirmation = .push(
                    GitRemotePushPlan(
                        remote: preview.remote,
                        sourceBranch: preview.sourceBranch,
                        destinationBranch: preview.destinationBranch,
                        configureUpstream: configureUpstreamAfterPush
                    )
                )
            } label: {
                Label("Review complete · Push…", systemImage: "arrow.up.circle.fill")
            }
            .buttonStyle(.borderedProminent)
            .disabled(isBusy || !previewMatchesCurrentSelection)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var remoteBranchesCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label("Remote branches", systemImage: "arrow.triangle.branch")
                    .rbwmFont(size: 13, weight: .semibold)
                Spacer()
                Text("\(remoteHeads.count)")
                    .rbwmFont(size: 11, weight: .semibold)
                    .foregroundStyle(Color.textSecondary)
            }

            if isInspecting && remoteHeads.isEmpty {
                ProgressView("Inspecting remote…").controlSize(.small)
            } else if remoteHeads.isEmpty {
                Text("No remote branch heads were found. Run Fetch or check the remote's access.")
                    .rbwmFont(size: 11)
                    .foregroundStyle(Color.textSecondary)
            } else {
                ForEach(remoteHeads.prefix(60)) { head in
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(head.name).rbwmFont(size: 11, weight: .medium).lineLimit(1)
                            Text(head.shortObjectID)
                                .font(.system(size: 9, design: .monospaced))
                                .foregroundStyle(Color.textSecondary)
                        }
                        Spacer()
                        Button("Use name") {
                            destinationBranch = head.name
                            pushPreview = nil
                        }
                        .buttonStyle(.borderless)
                        .rbwmFont(size: 10)
                        .disabled(isBusy)
                    }
                    .padding(.vertical, 3)
                    .overlay(alignment: .bottom) { Divider() }
                }
                if remoteHeads.count > 60 {
                    Text("Showing 60 of \(remoteHeads.count) remote branches.")
                        .rbwmFont(size: 10)
                        .foregroundStyle(Color.textSecondary)
                }
            }
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func outputCard(title: String, subtitle: String, output: String, symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: symbol).rbwmFont(size: 12, weight: .semibold)
            Text(subtitle).rbwmFont(size: 10).foregroundStyle(Color.textSecondary)
            Text(output)
                .font(.system(size: 10, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(9)
                .background(Color.searchAddressBackground, in: RoundedRectangle(cornerRadius: 8))
        }
        .padding(13)
        .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func inspectSelectedRemote() async {
        guard !selectedRemote.isEmpty, remotes.contains(selectedRemote) else {
            selectedRemoteURL = nil
            remoteHeads = []
            return
        }
        isInspecting = true
        errorMessage = nil
        defer { isInspecting = false }
        do {
            async let url = service.remoteURL(named: selectedRemote, in: status.root, overridePath: gitOverridePath)
            async let heads = service.remoteHeads(named: selectedRemote, in: status.root, overridePath: gitOverridePath)
            let (resolvedURL, resolvedHeads) = try await (url, heads)
            selectedRemoteURL = resolvedURL
            remoteHeads = resolvedHeads
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func createFetchPreview() async {
        guard !isBusy, !selectedRemote.isEmpty else { return }
        isPreviewingFetch = true
        errorMessage = nil
        fetchPreview = nil
        defer { isPreviewingFetch = false }
        do {
            fetchPreview = try await service.previewFetch(from: selectedRemote, in: status.root, overridePath: gitOverridePath)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func createPushPreview() async {
        guard canPreviewPush else { return }
        isPreviewingPush = true
        errorMessage = nil
        statusMessage = nil
        pushPreview = nil
        defer { isPreviewingPush = false }
        do {
            pushPreview = try await service.previewPush(
                sourceBranch,
                to: selectedRemote,
                as: destinationBranch,
                in: status.root,
                overridePath: gitOverridePath
            )
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func executeFetch(_ remote: String) async {
        guard !isBusy, remotes.contains(remote) else { return }
        isFetching = true
        errorMessage = nil
        statusMessage = nil
        do {
            try await service.fetchRemote(named: remote, in: status.root, overridePath: gitOverridePath)
            isFetching = false
            await onRefresh()
            await inspectSelectedRemote()
            statusMessage = "Fetched \(remote). Remote-tracking branches and repository status were refreshed."
        } catch {
            isFetching = false
            errorMessage = error.localizedDescription
        }
    }

    private func executePush(_ plan: GitRemotePushPlan) async {
        guard !isBusy,
              remotes.contains(plan.remote),
              plan.remote == selectedRemote,
              plan.sourceBranch == sourceBranch,
              plan.destinationBranch == destinationBranch,
              let preview = pushPreview,
              preview.remote == plan.remote,
              preview.sourceBranch == plan.sourceBranch,
              preview.destinationBranch == plan.destinationBranch else {
            errorMessage = "The push preview no longer matches the current selection. Preview the push again."
            return
        }

        isPushing = true
        errorMessage = nil
        statusMessage = nil
        do {
            let refreshedPreview = try await service.previewPush(
                plan.sourceBranch,
                to: plan.remote,
                as: plan.destinationBranch,
                in: status.root,
                overridePath: gitOverridePath
            )
            guard refreshedPreview == preview else {
                isPushing = false
                pushPreview = refreshedPreview
                errorMessage = "The local or remote branch changed after the preview. Review the refreshed dry run and confirm again."
                return
            }

            if plan.configureUpstream {
                try await service.pushBranchAndSetUpstream(
                    plan.sourceBranch,
                    to: plan.remote,
                    as: plan.destinationBranch,
                    in: status.root,
                    overridePath: gitOverridePath
                )
            } else {
                try await service.pushBranch(
                    plan.sourceBranch,
                    to: plan.remote,
                    as: plan.destinationBranch,
                    in: status.root,
                    overridePath: gitOverridePath
                )
            }
        } catch {
            isPushing = false
            errorMessage = error.localizedDescription
            return
        }

        isPushing = false
        pushPreview = nil
        await onRefresh()
        await inspectSelectedRemote()
        statusMessage = "Pushed \(plan.sourceBranch) to \(plan.remote)/\(plan.destinationBranch)."
    }

    private static func safeRemoteDisplay(_ value: String) -> String {
        guard var components = URLComponents(string: value),
              ["http", "https"].contains(components.scheme?.lowercased() ?? "") else {
            return value
        }
        components.user = nil
        components.password = nil
        return components.string ?? value
    }
}
