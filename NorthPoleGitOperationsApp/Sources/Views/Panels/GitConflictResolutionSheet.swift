import AppKit
import SwiftUI

struct GitConflictResolutionSheet: View {
    let entry: GitEntry
    let root: URL
    let gitOverridePath: String?
    let onResolved: () async -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var baseContent: String?
    @State private var oursContent: String?
    @State private var theirsContent: String?
    @State private var workingContent: String?
    @State private var loading = true
    @State private var working = false
    @State private var pendingSide: GitConflictSide?
    @State private var showingAbortConfirmation = false
    @State private var showingUnresolvedMarkersConfirmation = false
    @State private var errorMessage: String?
    private let service = GitService()

    private var hasConflictMarkers: Bool {
        guard let workingContent else { return false }
        return workingContent.components(separatedBy: .newlines).contains {
            $0.hasPrefix("<<<<<<< ") || $0 == "=======" || $0.hasPrefix(">>>>>>> ")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Resolve merge conflict")
                    .font(.system(size: 22, weight: .bold))
                Text(entry.path)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(Color.textSecondary)
                    .textSelection(.enabled)
                    .lineLimit(2)
                Text("Compare Git's common-ancestor, ours and theirs stages. Choosing a side replaces the working file and stages that resolution.")
                    .font(.callout)
                    .foregroundStyle(Color.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if loading {
                ProgressView("Reading merge stages…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        contentCard("Common ancestor · stage 1", content: baseContent)
                        contentCard("Ours · stage 2", content: oursContent)
                        contentCard("Theirs · stage 3", content: theirsContent)
                        contentCard("Working file with conflict markers", content: workingContent)
                    }
                }
            }

            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(Color.statusDanger)
                    .textSelection(.enabled)
            }

            HStack {
                Button("Open working file") {
                    NSWorkspace.shared.open(root.appendingPathComponent(entry.path))
                }
                .buttonStyle(.borderless)
                Spacer()
                Button("Abort operation…", role: .destructive) {
                    showingAbortConfirmation = true
                }
                .buttonStyle(.borderless)
                .disabled(working)
                Button("Mark resolved & stage") {
                    if hasConflictMarkers {
                        showingUnresolvedMarkersConfirmation = true
                    } else {
                        Task { await markResolved() }
                    }
                }
                .disabled(working || loading)
                Button("Use current") {
                    pendingSide = .ours
                }
                .disabled(working || loading || oursContent == nil)
                Button("Use incoming") {
                    pendingSide = .theirs
                }
                .buttonStyle(.borderedProminent)
                .disabled(working || loading || theirsContent == nil)
            }
        }
        .padding(20)
        .frame(width: 760, height: 700)
        .background(Color.canvasBackground)
        .task(id: "\(root.path):\(entry.path)") { await loadStages() }
        .confirmationDialog(
            "Replace this file with the \(pendingSide?.title.lowercased() ?? "selected") version?",
            isPresented: Binding(
                get: { pendingSide != nil },
                set: { if !$0 { pendingSide = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Replace and stage", role: .destructive) {
                guard let side = pendingSide else { return }
                pendingSide = nil
                Task { await resolve(using: side) }
            }
            Button("Cancel", role: .cancel) { pendingSide = nil }
        } message: {
            Text("The current working-file contents will be replaced. You can still inspect and edit the chosen result afterwards.")
        }
        .confirmationDialog(
            "Conflict markers remain in the working file. Stage it anyway?",
            isPresented: $showingUnresolvedMarkersConfirmation,
            titleVisibility: .visible
        ) {
            Button("Stage anyway", role: .destructive) {
                Task { await markResolved() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Git will consider this file resolved even though marker lines remain. Use this only when those markers are intentional text.")
        }
        .confirmationDialog("Abort the current Git operation?", isPresented: $showingAbortConfirmation) {
            Button("Abort merge", role: .destructive) {
                Task { await abortOperation() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Git will abort the active merge, rebase, cherry-pick or revert sequence. Uncommitted changes may prevent the operation from being aborted.")
        }
        .interactiveDismissDisabled(working)
    }

    private func contentCard(_ title: String, content: String?) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.subheadline.weight(.semibold))
            if let content {
                Text(displayable(content))
                    .font(.system(size: 10, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(9)
                    .background(Color.searchAddressBackground, in: RoundedRectangle(cornerRadius: 8))
            } else {
                Text("No stage entry is available for this side.")
                    .font(.caption)
                    .foregroundStyle(Color.textSecondary)
                    .padding(9)
            }
        }
        .padding(10)
        .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: 11))
    }

    private func displayable(_ content: String) -> String {
        let maximum = 9_000
        guard content.count > maximum else { return content }
        return String(content.prefix(maximum)) + "\n\n… preview truncated …"
    }

    private func loadStages() async {
        loading = true
        errorMessage = nil
        defer { loading = false }
        async let base = service.conflictStageContent(1, relativePath: entry.path, in: root, overridePath: gitOverridePath)
        async let ours = service.conflictStageContent(2, relativePath: entry.path, in: root, overridePath: gitOverridePath)
        async let theirs = service.conflictStageContent(3, relativePath: entry.path, in: root, overridePath: gitOverridePath)
        baseContent = await base
        oursContent = await ours
        theirsContent = await theirs
        workingContent = try? String(contentsOf: root.appendingPathComponent(entry.path), encoding: .utf8)
    }

    private func resolve(using side: GitConflictSide) async {
        guard !working else { return }
        working = true
        errorMessage = nil
        defer { working = false }
        do {
            try await service.resolveConflict(entry.path, using: side, in: root, overridePath: gitOverridePath)
            await onResolved()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func markResolved() async {
        guard !working else { return }
        working = true
        errorMessage = nil
        defer { working = false }
        do {
            try await service.markConflictResolved(entry.path, in: root, overridePath: gitOverridePath)
            await onResolved()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func abortOperation() async {
        guard !working else { return }
        working = true
        errorMessage = nil
        defer { working = false }
        do {
            try await service.abortConflictedOperation(in: root, overridePath: gitOverridePath)
            await onResolved()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
