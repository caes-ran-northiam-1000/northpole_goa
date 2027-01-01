import SwiftUI

private enum GitCommitType: String, CaseIterable, Identifiable {
    case feature = "feat"
    case fix
    case refactor
    case performance = "perf"
    case documentation = "docs"
    case test
    case chore
    case raw = "none"

    var id: Self { self }
    var title: String {
        switch self {
        case .feature: "Feature"
        case .fix: "Fix"
        case .refactor: "Refactor"
        case .performance: "Performance"
        case .documentation: "Documentation"
        case .test: "Test"
        case .chore: "Chore"
        case .raw: "No prefix"
        }
    }
}

struct GitCommitComposerSheet: View {
    let root: URL
    let branch: String?
    let stagedEntries: [GitEntry]
    let gitOverridePath: String?
    let onCommitted: () async -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var kind: GitCommitType = .feature
    @State private var subject = ""
    @State private var bodyText = ""
    @State private var isCommitting = false
    @State private var errorMessage: String?
    private let service = GitService()

    private var normalizedSubject: String {
        let trimmed = subject.trimmingCharacters(in: .whitespacesAndNewlines)
        return kind == .raw ? trimmed : "\(kind.rawValue): \(trimmed)"
    }
    private var subjectCount: Int { normalizedSubject.count }
    private var overRecommendedLength: Bool { subjectCount > 72 }
    private var changedKinds: String {
        let staged = stagedEntries.count
        let additions = stagedEntries.filter { $0.index == .added }.count
        let deletions = stagedEntries.filter { $0.index == .deleted }.count
        return "\(staged) staged files · \(additions) added · \(deletions) deleted"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Compose commit")
                    .font(.system(size: 22, weight: .bold))
                Text("\(root.lastPathComponent) · \(branch ?? "Detached HEAD")")
                    .font(.caption)
                    .foregroundStyle(Color.textSecondary)
                    .textSelection(.enabled)
            }

            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Text("Included in this commit").font(.headline)
                    Spacer()
                    Text(changedKinds).font(.caption).foregroundStyle(Color.textSecondary)
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(stagedEntries) { entry in
                            HStack(spacing: 8) {
                                Image(systemName: entry.isConflicted ? "exclamationmark.triangle.fill" : "doc.text")
                                    .foregroundStyle(entry.isConflicted ? Color.statusDanger : Color.themeAccent)
                                Text(entry.path)
                                    .font(.system(.caption, design: .monospaced))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer()
                                Text(entry.index?.rawValue ?? "staged")
                                    .font(.caption2)
                                    .foregroundStyle(Color.textSecondary)
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6)
                            .background(Color.searchAddressBackground, in: RoundedRectangle(cornerRadius: 7))
                        }
                    }
                }
                .frame(maxHeight: 170)
            }

            Divider()

            HStack(spacing: 12) {
                Picker("Type", selection: $kind) {
                    ForEach(GitCommitType.allCases) { value in
                        Text(value.title).tag(value)
                    }
                }
                .frame(width: 170)
                Spacer()
                Text("\(subjectCount)/72")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(overRecommendedLength ? Color.statusWarning : Color.textSecondary)
            }
            TextField("Short summary", text: $subject)
                .textFieldStyle(.roundedBorder)
                .onChange(of: subject) { _, _ in errorMessage = nil }
            TextEditor(text: $bodyText)
                .font(.system(size: 12))
                .scrollContentBackground(.hidden)
                .padding(7)
                .frame(minHeight: 110, maxHeight: 150)
                .background(Color.searchAddressBackground, in: RoundedRectangle(cornerRadius: 10))
                .overlay(alignment: .topLeading) {
                    if bodyText.isEmpty {
                        Text("Optional details: what changed and why?")
                            .font(.system(size: 12))
                            .foregroundStyle(Color.textSecondary.opacity(0.7))
                            .padding(.leading, 12)
                            .padding(.top, 15)
                            .allowsHitTesting(false)
                    }
                }

            HStack(spacing: 8) {
                Label("Only staged changes are committed", systemImage: "checkmark.shield")
                    .font(.caption)
                    .foregroundStyle(Color.textSecondary)
                Spacer()
                if overRecommendedLength {
                    Text("Long subject")
                        .font(.caption)
                        .foregroundStyle(Color.statusWarning)
                }
            }
            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(Color.statusDanger)
                    .textSelection(.enabled)
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(isCommitting)
                Button {
                    Task { await commit() }
                } label: {
                    if isCommitting {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("Create Commit", systemImage: "checkmark.circle")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(normalizedSubject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || stagedEntries.isEmpty || stagedEntries.contains(where: \.isConflicted) || isCommitting)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 620, height: 650)
        .background(Color.canvasBackground)
    }

    private func commit() async {
        guard !isCommitting else { return }
        isCommitting = true
        errorMessage = nil
        defer { isCommitting = false }
        do {
            try await service.commit(
                subject: normalizedSubject,
                body: bodyText,
                in: root,
                overridePath: gitOverridePath
            )
            await onCommitted()
            do {
                try await ActivityLog.shared.record(
                    .commit,
                    "Created Git commit",
                    location: root,
                    details: "\(stagedEntries.count) staged file(s) on \(branch ?? "detached HEAD")"
                )
            } catch {
                errorMessage = "The commit succeeded, but its activity entry could not be saved: \(error.localizedDescription)"
                return
            }
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
