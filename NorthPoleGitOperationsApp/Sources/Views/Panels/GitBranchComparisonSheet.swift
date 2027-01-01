import SwiftUI

struct GitBranchComparisonSheet: View {
    let base: GitBranch
    let compare: GitBranch
    let root: URL
    let gitOverridePath: String?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @State private var details: GitBranchComparisonDetails?
    @State private var selectedFile: String?
    @State private var selectedDiff: String?
    @State private var loading = true
    @State private var loadingDiff = false
    @State private var errorMessage: String?
    @State private var comparisonGeneration = UUID()
    @State private var diffGeneration = UUID()
    private let service = GitService()

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Branch comparison")
                    .font(.system(size: 22, weight: .bold))
                Text("\(base.name)  ↔  \(compare.name)")
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(Color.textSecondary)
                    .textSelection(.enabled)
            }

            if loading {
                ProgressView("Comparing branch histories…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let details {
                HStack(spacing: 10) {
                    metric("Only in \(base.name)", details.baseOnlyCommitCount)
                    metric("Only in \(compare.name)", details.compareOnlyCommitCount)
                    metric("Changed files", details.changedFiles.count)
                }
                if !details.summary.isEmpty {
                    Text(details.summary)
                        .font(.caption)
                        .foregroundStyle(Color.textSecondary)
                }
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Files changed").font(.headline)
                        if details.changedFiles.isEmpty {
                            ContentUnavailableView("No file differences", systemImage: "checkmark.circle")
                        } else {
                            List(details.changedFiles, id: \.self, selection: Binding(
                                get: { selectedFile },
                                set: { selectedFile = $0 }
                            )) { path in
                                Text(path)
                                    .font(.system(.caption, design: .monospaced))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            .listStyle(.sidebar)
                        }
                        Divider()
                        Text("Commits unique to \(compare.name)")
                            .font(.headline)
                        ForEach(details.compareCommits) { commit in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(commit.subject).font(.caption.weight(.medium)).lineLimit(2)
                                Text("\(commit.shortHash) · \(commit.authorName)")
                                    .font(.caption2).foregroundStyle(Color.textSecondary)
                            }
                        }
                    }
                    .frame(width: 260)
                    Divider()
                    VStack(alignment: .leading, spacing: 7) {
                        HStack {
                            Text(selectedFile ?? "Select a file to inspect its diff")
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            if loadingDiff { ProgressView().controlSize(.small) }
                        }
                        if let selectedDiff, !selectedDiff.isEmpty {
                            GitHighlightedDiffView(diff: selectedDiff, filePath: selectedFile, colorScheme: colorScheme)
                                .clipShape(RoundedRectangle(cornerRadius: 9))
                        } else if selectedFile != nil, !loadingDiff {
                            ContentUnavailableView(
                                "No textual diff",
                                systemImage: "doc.text",
                                description: Text(errorMessage ?? "The file may be binary or unchanged since the comparison was loaded.")
                            )
                        } else {
                            ContentUnavailableView("Choose a changed file", systemImage: "arrow.left")
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(maxHeight: .infinity)
            } else {
                ContentUnavailableView("Comparison unavailable", systemImage: "exclamationmark.triangle",
                                       description: Text(errorMessage ?? "Git could not compare these branches."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            if let errorMessage, details != nil {
                Text(errorMessage).font(.caption).foregroundStyle(Color.statusDanger).textSelection(.enabled)
            }
            HStack {
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 1040, height: 720)
        .background(Color.canvasBackground)
        .task(id: "\(root.path):\(base.fullName):\(compare.fullName)") { await loadComparison() }
        .onChange(of: selectedFile) { _, next in
            guard let next else { selectedDiff = nil; return }
            Task { await loadDiff(for: next) }
        }
    }

    private func metric(_ title: String, _ count: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(count.formatted()).font(.system(size: 22, weight: .bold)).monospacedDigit()
            Text(title).font(.caption).foregroundStyle(Color.textSecondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(11)
        .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: 10))
    }

    private func loadComparison() async {
        let generation = UUID()
        comparisonGeneration = generation
        loading = true
        details = nil
        selectedFile = nil
        selectedDiff = nil
        errorMessage = nil
        defer { if comparisonGeneration == generation { loading = false } }
        do {
            let result = try await service.compareBranchDetails(base, to: compare, in: root, overridePath: gitOverridePath)
            guard comparisonGeneration == generation, !Task.isCancelled else { return }
            details = result
            selectedFile = result.changedFiles.first
        } catch {
            guard comparisonGeneration == generation else { return }
            errorMessage = error.localizedDescription
        }
    }

    private func loadDiff(for path: String) async {
        let generation = UUID()
        diffGeneration = generation
        loadingDiff = true
        selectedDiff = nil
        errorMessage = nil
        defer { if diffGeneration == generation { loadingDiff = false } }
        do {
            let result = try await service.branchComparisonDiff(
                base: base, compare: compare, filePath: path, in: root, overridePath: gitOverridePath
            )
            guard diffGeneration == generation, !Task.isCancelled else { return }
            selectedDiff = result
        } catch {
            guard diffGeneration == generation else { return }
            errorMessage = error.localizedDescription
        }
    }
}
