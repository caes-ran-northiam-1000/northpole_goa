import SwiftUI

private enum GitReleaseConfirmation: String, Identifiable {
    case createTag
    case publish

    var id: String { rawValue }
    var title: String {
        switch self {
        case .createTag: "Create annotated release tag?"
        case .publish: "Publish release?"
        }
    }
    var message: String {
        switch self {
        case .createTag:
            "This creates a local annotated tag at the reviewed commit. No remote data changes until you review and publish the tag."
        case .publish:
            "NorthPole will recheck the branch and tag preview, push the tag without force, then create a GitHub release."
        }
    }
}

@MainActor
struct GitReleasePreparationSheet: View {
    let root: URL
    let remoteURL: String
    let remote: String
    let gitOverridePath: String?

    @Environment(\.dismiss) private var dismiss
    @State private var readiness: GitReleaseReadiness?
    @State private var tagPreview: GitReleasePushPreview?
    @State private var release: GitHubRelease?
    @State private var tagIsPublished = false
    @State private var tagName = ""
    @State private var title = ""
    @State private var notes = ""
    @State private var isPrerelease = false
    @State private var isChecking = false
    @State private var isCreatingTag = false
    @State private var isPublishing = false
    @State private var pendingConfirmation: GitReleaseConfirmation?
    @State private var errorMessage: String?
    @State private var statusMessage: String?

    private let workflow = GitReleaseWorkflowService()
    private var isBusy: Bool { isChecking || isCreatingTag || isPublishing }

    private var githubReleaseDraftURL: URL? {
        guard let repository = GitHubStatusService.parseGitHubRemote(remoteURL) else { return nil }
        var components = URLComponents()
        components.scheme = "https"
        components.host = "github.com"
        components.path = "/\(repository.owner)/\(repository.repository)/releases/new"
        components.queryItems = [
            URLQueryItem(name: "tag_name", value: tagName),
            URLQueryItem(name: "title", value: title)
        ]
        return components.url
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            header
            readinessCard
            releaseForm
            if let tagPreview { tagPreviewCard(tagPreview) }
            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(Color.statusDanger).textSelection(.enabled)
            }
            if let statusMessage {
                Label(statusMessage, systemImage: "checkmark.circle.fill")
                    .font(.caption).foregroundStyle(Color.statusSuccess).textSelection(.enabled)
            }
            Spacer(minLength: 2)
            footer
        }
        .padding(20)
        .frame(width: 640, height: 720)
        .background(Color.canvasBackground)
        .confirmationDialog(
            pendingConfirmation?.title ?? "Confirm release action",
            isPresented: Binding(
                get: { pendingConfirmation != nil },
                set: { if !$0 { pendingConfirmation = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingConfirmation
        ) { action in
            switch action {
            case .createTag:
                Button("Create local tag") {
                    pendingConfirmation = nil
                    Task { await createTagAndPreview() }
                }
            case .publish:
                Button("Push tag and create release") {
                    pendingConfirmation = nil
                    Task { await publishRelease() }
                }
            }
            Button("Cancel", role: .cancel) { pendingConfirmation = nil }
        } message: { action in
            Text(action.message)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(release == nil ? "Prepare release" : "Release published")
                .font(.system(size: 22, weight: .semibold))
            Text(GitHubStatusService.parseGitHubRemote(remoteURL).map { "\($0.owner)/\($0.repository)" } ?? remoteURL)
                .font(.caption).foregroundStyle(Color.textSecondary).textSelection(.enabled)
            Text("Safe sequence: synchronize and verify → create an annotated local tag → review push → publish tag and GitHub release.")
                .font(.caption).foregroundStyle(Color.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var readinessCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Release preflight", systemImage: "checklist")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button {
                    Task { await checkReadiness() }
                } label: {
                    if isChecking { ProgressView().controlSize(.small) }
                    else { Label("Fetch & check", systemImage: "arrow.clockwise") }
                }
                .buttonStyle(.bordered)
                .disabled(isBusy || release != nil)
            }
            if let readiness {
                Text("\(readiness.branch) · tracks \(readiness.upstream)")
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                Text("Reviewed commit \(String(readiness.objectID.prefix(12))) · clean · synchronized")
                    .font(.caption).foregroundStyle(Color.statusSuccess).textSelection(.enabled)
            } else {
                Text("Fetches remotes, then requires a named branch, configured upstream, clean working tree, and no ahead/behind commits.")
                    .font(.caption).foregroundStyle(Color.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: 11))
    }

    private var releaseForm: some View {
        VStack(alignment: .leading, spacing: 9) {
            TextField("Tag name (for example, v2.4.0)", text: $tagName)
                .textFieldStyle(.roundedBorder)
                .disabled(isBusy || release != nil)
            TextField("Release title", text: $title)
                .textFieldStyle(.roundedBorder)
                .disabled(isBusy || release != nil)
            TextEditor(text: $notes)
                .font(.system(size: 12))
                .scrollContentBackground(.hidden)
                .padding(7)
                .frame(minHeight: 150)
                .background(Color.searchAddressBackground, in: RoundedRectangle(cornerRadius: 9))
                .overlay(alignment: .topLeading) {
                    if notes.isEmpty {
                        Text("Release notes")
                            .font(.system(size: 12))
                            .foregroundStyle(Color.textSecondary.opacity(0.7))
                            .padding(.leading, 12)
                            .padding(.top, 15)
                            .allowsHitTesting(false)
                    }
                }
                .disabled(isBusy || release != nil)
            Toggle("Mark as prerelease", isOn: $isPrerelease)
                .toggleStyle(.checkbox)
                .font(.caption)
                .disabled(isBusy || release != nil)
            Button {
                pendingConfirmation = .createTag
            } label: {
                if isCreatingTag { ProgressView().controlSize(.small) }
                else { Label("Create local tag & preview push", systemImage: "tag") }
            }
            .buttonStyle(.bordered)
            .disabled(isBusy || readiness == nil || tagPreview != nil || release != nil
                || tagName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private func tagPreviewCard(_ preview: GitReleasePushPreview) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Label("Tag push review · dry run", systemImage: "arrow.up.doc")
                .font(.subheadline.weight(.semibold))
            Text("\(preview.tag) → \(preview.remote) · commit \(String(preview.objectID.prefix(12)))")
                .font(.system(size: 11, design: .monospaced))
                .textSelection(.enabled)
            Text(preview.output.isEmpty ? "Git returned no additional output." : preview.output)
                .font(.system(size: 10, design: .monospaced))
                .textSelection(.enabled)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.searchAddressBackground, in: RoundedRectangle(cornerRadius: 8))
            if let release {
                Link("Open release \(release.tagName)", destination: release.htmlURL)
                    .font(.callout.weight(.semibold))
            } else {
                Button {
                    pendingConfirmation = .publish
                } label: {
                    if isPublishing { ProgressView().controlSize(.small) }
                    else { Label("Publish tag & GitHub release…", systemImage: "paperplane") }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isBusy)
                if tagIsPublished, let githubReleaseDraftURL {
                    Link("Finish release on GitHub", destination: githubReleaseDraftURL)
                        .font(.caption.weight(.semibold))
                }
            }
        }
        .padding(12)
        .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: 11))
    }

    private var footer: some View {
        HStack {
            Button("Close", role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
                .disabled(isBusy)
            Spacer()
            if release != nil {
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
    }

    private func checkReadiness() async {
        guard !isBusy else { return }
        isChecking = true
        readiness = nil
        tagPreview = nil
        errorMessage = nil
        statusMessage = nil
        defer { isChecking = false }
        do {
            readiness = try await workflow.checkReadiness(in: root, overridePath: gitOverridePath)
            statusMessage = "Remote refs refreshed. The branch is clean and synchronized."
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func createTagAndPreview() async {
        guard !isBusy, let readiness else { return }
        isCreatingTag = true
        errorMessage = nil
        statusMessage = nil
        defer { isCreatingTag = false }
        do {
            let latest = try await workflow.checkReadiness(in: root, overridePath: gitOverridePath)
            guard latest == readiness else {
                self.readiness = latest
                throw GitReleaseWorkflowError.previewStale
            }
            try await workflow.createOrReuseTag(
                tagName.trimmingCharacters(in: .whitespacesAndNewlines),
                title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                reviewedBranch: readiness.branch,
                reviewedUpstream: readiness.upstream,
                reviewedObjectID: readiness.objectID,
                in: root,
                overridePath: gitOverridePath
            )
            tagPreview = try await workflow.previewTagPush(
                tagName.trimmingCharacters(in: .whitespacesAndNewlines),
                to: remote,
                reviewedObjectID: readiness.objectID,
                in: root,
                overridePath: gitOverridePath
            )
            statusMessage = "Annotated tag is ready locally. Review the dry run before publishing it."
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func publishRelease() async {
        guard !isBusy, let readiness, let tagPreview else { return }
        isPublishing = true
        errorMessage = nil
        statusMessage = nil
        defer { isPublishing = false }
        do {
            let latest = try await workflow.checkReadiness(in: root, overridePath: gitOverridePath)
            guard latest == readiness else {
                self.readiness = latest
                self.tagPreview = nil
                throw GitReleaseWorkflowError.previewStale
            }
            try await workflow.publishTag(
                tagPreview,
                reviewedObjectID: readiness.objectID,
                in: root,
                overridePath: gitOverridePath
            )
            tagIsPublished = true
        } catch {
            errorMessage = error.localizedDescription
            return
        }

        do {
            let published = try await GitHubRepositoryService().createRelease(
                remoteURL: remoteURL,
                tagName: tagPreview.tag,
                title: title,
                notes: notes,
                isPrerelease: isPrerelease
            )
            release = published
            statusMessage = "Tag pushed and GitHub release published."
            do {
                try await ActivityLog.shared.record(
                    .release,
                    "Published GitHub release",
                    location: root,
                    details: tagPreview.tag
                )
            } catch {
                statusMessage = "Release published, but its activity entry could not be saved: \(error.localizedDescription)"
            }
        } catch {
            errorMessage = "Tag \(tagPreview.tag) was pushed, but GitHub could not create the release: \(error.localizedDescription)"
        }
    }
}
