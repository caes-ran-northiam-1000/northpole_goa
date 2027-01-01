import SwiftUI

struct GitHunkReviewSheet: View {
    let entry: GitEntry
    let root: URL
    let scope: GitDiffScope
    let gitOverridePath: String?
    let onApplied: () -> Void
    var isPopover = false

    @Environment(\.dismiss) private var dismiss
    @State private var document: GitPatchDocument?
    @State private var selectedHunks = Set<Int>()
    @State private var isLoading = true
    @State private var isApplying = false
    @State private var errorMessage: String?
    @State private var loadGeneration = UUID()
    private let service = GitService()

    private var isUnstaging: Bool { scope == .staged }
    private var selectedCount: Int { selectedHunks.count }
    private var selectedAdded: Int {
        document?.hunks.filter { selectedHunks.contains($0.id) }.reduce(0) { $0 + $1.addedCount } ?? 0
    }
    private var selectedRemoved: Int {
        document?.hunks.filter { selectedHunks.contains($0.id) }.reduce(0) { $0 + $1.removedCount } ?? 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(isUnstaging ? "Unstage selected hunks" : "Stage selected hunks")
                    .font(.system(size: 21, weight: .bold))
                Text(entry.path)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(Color.textSecondary)
                    .lineLimit(2)
                    .textSelection(.enabled)
                Text(isUnstaging
                    ? "Only the selected parts are removed from the index. Your working file is left untouched."
                    : "Only the selected parts are added to the index. Unselected edits remain in your working file.")
                    .font(.callout)
                    .foregroundStyle(Color.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 10) {
                Label("\(document?.hunks.count ?? 0) hunks", systemImage: "text.alignleft")
                Label("+\(selectedAdded)", systemImage: "plus")
                    .foregroundStyle(Color.statusSuccess)
                Label("−\(selectedRemoved)", systemImage: "minus")
                    .foregroundStyle(Color.statusDanger)
                Spacer()
                Button("Select all") {
                    selectedHunks = Set(document?.hunks.map(\.id) ?? [])
                }
                .buttonStyle(.borderless)
                Button("Clear") { selectedHunks.removeAll() }
                    .buttonStyle(.borderless)
                    .disabled(selectedHunks.isEmpty)
            }
            .font(.caption)

            Divider()

            if isLoading {
                ProgressView("Preparing file patch…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let document {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(document.hunks) { hunk in
                            hunkCard(hunk)
                        }
                    }
                    .padding(.bottom, 4)
                }
            } else {
                ContentUnavailableView(
                    "No selectable text hunks",
                    systemImage: "doc.text.magnifyingglass",
                    description: Text(errorMessage ?? "This change may be binary, too large, or no longer match the current file.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            if let errorMessage, document != nil {
                Label(errorMessage, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(Color.statusDanger)
                    .textSelection(.enabled)
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(isApplying)
                Button {
                    Task { await applySelectedHunks() }
                } label: {
                    if isApplying {
                        ProgressView().controlSize(.small)
                    } else {
                        Label(
                            "\(isUnstaging ? "Unstage" : "Stage") \(selectedCount) hunk\(selectedCount == 1 ? "" : "s")",
                            systemImage: isUnstaging ? "minus.square" : "plus.square"
                        )
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isLoading || isApplying || selectedHunks.isEmpty || document == nil)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: isPopover ? 880 : 780, height: isPopover ? 620 : 680)
        .background(
            Color.canvasBackground,
            in: RoundedRectangle(cornerRadius: isPopover ? 16 : 0, style: .continuous)
        )
        .clipShape(RoundedRectangle(cornerRadius: isPopover ? 16 : 0, style: .continuous))
        .task(id: "\(root.path):\(entry.path):\(scope.rawValue)") { await loadDiff() }
        .interactiveDismissDisabled(isApplying)
    }

    private func hunkCard(_ hunk: GitPatchHunk) -> some View {
        let isSelected = selectedHunks.contains(hunk.id)
        return VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: Binding(
                get: { selectedHunks.contains(hunk.id) },
                set: { selected in
                    if selected { selectedHunks.insert(hunk.id) }
                    else { selectedHunks.remove(hunk.id) }
                }
            )) {
                HStack(spacing: 8) {
                    Text(hunk.header)
                        .font(.system(.caption, design: .monospaced).weight(.semibold))
                        .lineLimit(2)
                    Spacer()
                    Text("+\(hunk.addedCount) −\(hunk.removedCount)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(Color.textSecondary)
                }
            }
            .toggleStyle(.checkbox)

            Text(hunk.patch)
                .font(.system(size: 11, weight: .regular, design: .monospaced))
                .foregroundStyle(Color.textPrimary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(Color.searchAddressBackground, in: RoundedRectangle(cornerRadius: 8))
                .lineLimit(45)
        }
        .padding(12)
        .background(isSelected ? Color.themeAccent.opacity(0.075) : Color.cardBackground,
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(isSelected ? Color.themeAccent.opacity(0.45) : Color.outline)
        }
    }

    private func loadDiff() async {
        let generation = UUID()
        loadGeneration = generation
        isLoading = true
        errorMessage = nil
        document = nil
        selectedHunks = []
        defer {
            if loadGeneration == generation { isLoading = false }
        }
        do {
            let diff: String
            if scope == .staged {
                diff = try await service.stagedDiff(for: entry, in: root, overridePath: gitOverridePath)
            } else {
                diff = try await service.unstagedDiff(for: entry, in: root, overridePath: gitOverridePath)
            }
            guard !Task.isCancelled, loadGeneration == generation else { return }
            guard GitDiffPolicy.assess(diff) == .displayable,
                  let parsed = GitPatchDocument.parse(diff) else {
                errorMessage = GitDiffPolicy.assess(diff).notice ?? "No selectable hunks were found."
                return
            }
            document = parsed
            selectedHunks = Set(parsed.hunks.map(\.id))
        } catch {
            guard loadGeneration == generation else { return }
            errorMessage = error.localizedDescription
        }
    }

    private func applySelectedHunks() async {
        guard let document, !selectedHunks.isEmpty, !isApplying else { return }
        isApplying = true
        errorMessage = nil
        defer { isApplying = false }
        do {
            let patch = try document.patch(for: selectedHunks)
            try await service.applyPatchToIndex(
                patch,
                reverse: isUnstaging,
                in: root,
                overridePath: gitOverridePath
            )
            onApplied()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
