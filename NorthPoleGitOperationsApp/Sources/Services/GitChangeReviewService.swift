import Foundation

struct GitPatchHunk: Identifiable, Hashable, Sendable {
    let index: Int
    let header: String
    let patch: String
    let addedCount: Int
    let removedCount: Int

    var id: Int { index }
}

struct GitPatchDocument: Sendable {
    let fileHeader: String
    let hunks: [GitPatchHunk]

    static func parse(_ diff: String) -> GitPatchDocument? {
        guard diff.contains("diff --git ") else { return nil }
        var lines = diff.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }

        let starts = lines.indices.filter { lines[$0].hasPrefix("@@ ") }
        guard let firstStart = starts.first else { return nil }
        let header = lines[..<firstStart].joined(separator: "\n") + "\n"

        var hunks: [GitPatchHunk] = []
        for (offset, start) in starts.enumerated() {
            let end = offset + 1 < starts.count ? starts[offset + 1] : lines.endIndex
            let section = Array(lines[start..<end])
            guard let title = section.first else { continue }
            let added = section.filter { $0.hasPrefix("+") && !$0.hasPrefix("+++") }.count
            let removed = section.filter { $0.hasPrefix("-") && !$0.hasPrefix("---") }.count
            let patch = section.joined(separator: "\n") + "\n"
            hunks.append(
                GitPatchHunk(
                    index: offset,
                    header: title,
                    patch: patch,
                    addedCount: added,
                    removedCount: removed
                )
            )
        }
        return hunks.isEmpty ? nil : GitPatchDocument(fileHeader: header, hunks: hunks)
    }

    func patch(for selectedIDs: Set<Int>) throws -> String {
        let selected = hunks.filter { selectedIDs.contains($0.id) }
        guard !selected.isEmpty else {
            throw GitServiceError.commandFailed("Select at least one diff hunk.")
        }
        return fileHeader + selected.map(\.patch).joined()
    }
}
