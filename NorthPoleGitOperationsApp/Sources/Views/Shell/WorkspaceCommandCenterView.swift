import SwiftUI

private struct CommandCenterRepository: Identifiable {
    let root: URL
    let status: GitStatus
    var id: String { root.standardizedFileURL.path }
    var changedCount: Int { status.entries.count }
    var conflictCount: Int { status.entries.filter(\.isConflicted).count }
    var isActionable: Bool {
        changedCount > 0 || status.ahead > 0 || status.behind > 0 || status.snapshotIsStale
    }
}

struct WorkspaceCommandCenterView: View {
    let repositories: [URL]
    let statuses: [String: GitStatus]
    let onOpenRepository: (URL) -> Void
    let onOpenInsights: () -> Void

    private var snapshots: [CommandCenterRepository] {
        repositories.compactMap { root in
            statuses[root.standardizedFileURL.path].map { CommandCenterRepository(root: root, status: $0) }
        }
    }
    private var changedCount: Int { snapshots.filter { $0.changedCount > 0 }.count }
    private var conflictCount: Int { snapshots.filter { $0.conflictCount > 0 }.count }
    private var divergedCount: Int { snapshots.filter { $0.status.ahead > 0 || $0.status.behind > 0 }.count }
    private var staleCount: Int { snapshots.filter { $0.status.snapshotIsStale }.count }
    private var attention: [CommandCenterRepository] {
        snapshots.filter(\.isActionable).sorted {
            if ($0.conflictCount > 0) != ($1.conflictCount > 0) { return $0.conflictCount > 0 }
            if $0.status.snapshotIsStale != $1.status.snapshotIsStale { return $0.status.snapshotIsStale }
            return $0.changedCount > $1.changedCount
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Command center").font(.system(size: 17, weight: .semibold))
                    Text("\(snapshots.count) of \(repositories.count) repositories have a current or last-known snapshot")
                        .font(.caption).foregroundStyle(Color.textSecondary)
                }
                Spacer()
                Button("Open insights", action: onOpenInsights).buttonStyle(.borderless)
                    .font(.caption.weight(.semibold))
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 124), spacing: 9)], spacing: 9) {
                metric("With changes", changedCount, "doc.text", Color.primary)
                metric("Conflicts", conflictCount, "exclamationmark.triangle", conflictCount > 0 ? Color.red : Color.secondary)
                metric("Branch sync", divergedCount, "arrow.triangle.branch", divergedCount > 0 ? Color.orange : Color.secondary)
                metric("Stale snapshots", staleCount, "clock.badge.exclamationmark", staleCount > 0 ? Color.orange : Color.secondary)
            }
            if attention.isEmpty {
                Label(repositories.isEmpty ? "Add a repository to begin." : "No repositories need attention.", systemImage: "checkmark.circle")
                    .font(.callout).foregroundStyle(Color.textSecondary).padding(.vertical, 3)
            } else {
                VStack(alignment: .leading, spacing: 7) {
                    Text("Needs attention").font(.subheadline.weight(.semibold))
                    ForEach(Array(attention.prefix(6))) { item in
                        Button { onOpenRepository(item.root) } label: {
                            HStack(spacing: 9) {
                                Image(systemName: item.conflictCount > 0 ? "exclamationmark.triangle.fill" : "arrow.triangle.branch")
                                    .foregroundStyle(item.conflictCount > 0 ? Color.red : Color.themeAccent)
                                    .frame(width: 18)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.root.lastPathComponent).font(.callout.weight(.medium))
                                        .foregroundStyle(Color.textPrimary).lineLimit(1)
                                    Text(detail(for: item)).font(.caption).foregroundStyle(Color.textSecondary).lineLimit(1)
                                }
                                Spacer(minLength: 6)
                                if item.status.snapshotIsStale {
                                    Text("Stale").font(.caption2.weight(.semibold)).foregroundStyle(Color.orange)
                                }
                                Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(Color.textSecondary)
                            }
                            .padding(.horizontal, 10).padding(.vertical, 8)
                            .background(Color.searchAddressBackground, in: RoundedRectangle(cornerRadius: 9))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Open \(item.root.lastPathComponent), \(detail(for: item))")
                    }
                }
            }
        }
        .padding(15)
        .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .strokeBorder(Color.outline.opacity(0.75)).allowsHitTesting(false)
        }
        .accessibilityIdentifier("northpole.workspace.commandCenter")
    }

    private func metric(_ title: String, _ value: Int, _ symbol: String, _ tint: Color) -> some View {
        Button(action: onOpenInsights) {
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: symbol).font(.system(size: 13, weight: .semibold)).foregroundStyle(tint)
                Text(value.formatted()).font(.system(size: 23, weight: .bold))
                    .monospacedDigit().foregroundStyle(Color.textPrimary)
                Text(title).font(.caption).foregroundStyle(Color.textSecondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(11)
            .background(Color.searchAddressBackground, in: RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
    }

    private func detail(for item: CommandCenterRepository) -> String {
        var parts: [String] = []
        if item.conflictCount > 0 { parts.append("\(item.conflictCount) conflicts") }
        if item.changedCount > 0 { parts.append("\(item.changedCount) changed files") }
        if item.status.ahead > 0 || item.status.behind > 0 { parts.append("↑\(item.status.ahead) ↓\(item.status.behind)") }
        if item.status.snapshotIsStale { parts.append("last known data") }
        return parts.isEmpty ? (item.status.branch ?? "Detached HEAD") : parts.joined(separator: " · ")
    }
}
