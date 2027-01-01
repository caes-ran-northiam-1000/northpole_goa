import AppKit
import SwiftUI

@MainActor
struct GitCreatePullRequestSheet: View {
    let remoteURL: String
    let headBranch: String
    let onCreated: (GitHubPullRequestStatus) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var baseBranch = ""
    @State private var bodyText = ""
    @State private var errorMessage: String?
    @State private var createdPullRequest: GitHubPullRequestStatus?
    @State private var isLoadingBase = true
    @State private var isCreating = false

    init(remoteURL: String, headBranch: String, onCreated: @escaping (GitHubPullRequestStatus) -> Void) {
        self.remoteURL = remoteURL
        self.headBranch = headBranch
        self.onCreated = onCreated
        _title = State(initialValue: headBranch)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(createdPullRequest == nil ? "Create pull request" : "Pull request created")
                    .font(.system(size: 22, weight: .semibold))
                Text("\(headBranch) → \(baseBranch.isEmpty ? "base branch" : baseBranch)")
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(Color.textSecondary)
                    .textSelection(.enabled)
                Text(GitHubStatusService.parseGitHubRemote(remoteURL).map { "\($0.owner)/\($0.repository)" } ?? remoteURL)
                    .font(.caption)
                    .foregroundStyle(Color.textSecondary)
            }

            if let createdPullRequest {
                Label("#\(createdPullRequest.number) · \(createdPullRequest.title)", systemImage: "checkmark.circle.fill")
                    .font(.headline)
                    .foregroundStyle(Color.statusSuccess)
                    .textSelection(.enabled)
                Button {
                    NSWorkspace.shared.open(createdPullRequest.htmlURL)
                } label: {
                    Label("Open pull request", systemImage: "arrow.up.right.square")
                }
                .buttonStyle(.borderedProminent)
                Spacer()
                HStack {
                    Spacer()
                    Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
                }
            } else {
                TextField("Title", text: $title)
                    .textFieldStyle(.roundedBorder)
                    .disabled(isCreating)
                HStack(spacing: 8) {
                    TextField("Base branch", text: $baseBranch)
                        .textFieldStyle(.roundedBorder)
                        .disabled(isCreating)
                    if isLoadingBase {
                        ProgressView().controlSize(.small)
                    }
                }
                Text("Default branch is loaded from GitHub; review or change it before creating the PR.")
                    .font(.caption)
                    .foregroundStyle(Color.textSecondary)
                TextEditor(text: $bodyText)
                    .font(.system(size: 12))
                    .scrollContentBackground(.hidden)
                    .padding(7)
                    .frame(minHeight: 150)
                    .background(Color.searchAddressBackground, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(alignment: .topLeading) {
                        if bodyText.isEmpty {
                            Text("Describe the change (optional)")
                                .font(.system(size: 12))
                                .foregroundStyle(Color.textSecondary.opacity(0.7))
                                .padding(.leading, 12)
                                .padding(.top, 15)
                                .allowsHitTesting(false)
                        }
                    }
                    .disabled(isCreating)

                if let errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(Color.statusDanger)
                        .textSelection(.enabled)
                }

                Spacer(minLength: 4)
                HStack {
                    Button("Cancel", role: .cancel) { dismiss() }
                        .keyboardShortcut(.cancelAction)
                        .disabled(isCreating)
                    Spacer()
                    Button {
                        Task { await createPullRequest() }
                    } label: {
                        if isCreating {
                            ProgressView().controlSize(.small)
                        } else {
                            Label("Create pull request", systemImage: "arrow.up.right.square")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isLoadingBase || isCreating || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || baseBranch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || baseBranch == headBranch)
                    .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(22)
        .frame(width: 560, height: 520)
        .background(Color.canvasBackground)
        .task { await loadDefaultBranch() }
    }

    private func loadDefaultBranch() async {
        isLoadingBase = true
        defer { isLoadingBase = false }
        do {
            baseBranch = try await GitHubRepositoryService().defaultBranch(remoteURL: remoteURL)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func createPullRequest() async {
        guard !isCreating else { return }
        isCreating = true
        errorMessage = nil
        defer { isCreating = false }
        do {
            let pullRequest = try await GitHubRepositoryService().createPullRequest(
                remoteURL: remoteURL,
                head: headBranch,
                base: baseBranch,
                title: title,
                body: bodyText
            )
            createdPullRequest = pullRequest
            onCreated(pullRequest)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
