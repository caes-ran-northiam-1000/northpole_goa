import SwiftUI
import UniformTypeIdentifiers

private struct RepositoryDiscoveryReport: Sendable {
    let repositories: [URL]
    let scannedDirectories: Int
    let issues: [String]
}

private struct RepositoryDiscoveryService {
    func makeTask(in root: URL, maximumDepth: Int) -> Task<RepositoryDiscoveryReport, Error> {
        Task.detached(priority: .utility) {
            let accessed = root.startAccessingSecurityScopedResource()
            defer { if accessed { root.stopAccessingSecurityScopedResource() } }
            let normalizedRoot = root.standardizedFileURL
            var found: [URL] = []
            var issues: [String] = []
            var scanned = 0

            do {
                if let rootStatus = try await GitService().status(for: normalizedRoot, forceRefresh: true) {
                    return RepositoryDiscoveryReport(repositories: [rootStatus.root], scannedDirectories: 1, issues: [])
                }
            } catch {
                issues.append("Could not inspect the selected root directly: \(error.localizedDescription)")
            }

            guard let enumerator = FileManager.default.enumerator(
                at: normalizedRoot,
                includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            ) else {
                throw CocoaError(.fileReadNoPermission, userInfo: [NSURLErrorKey: normalizedRoot])
            }

            while let candidate = enumerator.nextObject() as? URL {
                try Task.checkCancellation()
                let depth = max(0, candidate.pathComponents.count - normalizedRoot.pathComponents.count)
                if depth > maximumDepth { enumerator.skipDescendants(); continue }
                let values = try? candidate.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey])
                guard values?.isDirectory == true, values?.isSymbolicLink != true else {
                    enumerator.skipDescendants()
                    continue
                }
                if values?.isPackage == true || candidate.lastPathComponent == ".git" {
                    enumerator.skipDescendants()
                    continue
                }

                scanned += 1
                let marker = candidate.appendingPathComponent(".git", isDirectory: true)
                if FileManager.default.fileExists(atPath: marker.path) {
                    do {
                        if let status = try await GitService().status(for: candidate, forceRefresh: true) {
                            found.append(status.root.standardizedFileURL)
                        } else {
                            issues.append("\(candidate.lastPathComponent): Git metadata was found but the folder could not be resolved.")
                        }
                    } catch {
                        issues.append("\(candidate.lastPathComponent): \(error.localizedDescription)")
                    }
                    enumerator.skipDescendants()
                } else if depth >= maximumDepth {
                    enumerator.skipDescendants()
                }
            }

            let unique = Dictionary(found.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
            return RepositoryDiscoveryReport(
                repositories: unique.values.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending },
                scannedDirectories: scanned,
                issues: issues
            )
        }
    }
}

@MainActor
struct RepositoryDiscoverySheet: View {
    let existingRepositoryPaths: Set<String>
    let onImport: ([URL]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var choosingFolder = false
    @State private var root: URL?
    @State private var maximumDepth = 5
    @State private var candidates: [URL] = []
    @State private var selectedPaths = Set<String>()
    @State private var scannedDirectories = 0
    @State private var issues: [String] = []
    @State private var isScanning = false
    @State private var errorMessage: String?
    @State private var discoveryTask: Task<RepositoryDiscoveryReport, Error>?
    @State private var scanGeneration = UUID()

    private var newCandidates: [URL] {
        candidates.filter { !existingRepositoryPaths.contains($0.standardizedFileURL.path) }
    }
    private var selectedCandidates: [URL] {
        newCandidates.filter { selectedPaths.contains($0.standardizedFileURL.path) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Discover repositories").font(.system(size: 22, weight: .bold))
                Text("Scan a folder tree for Git repositories and linked worktrees. Discovery reads metadata only and never changes the folders.")
                    .font(.callout).foregroundStyle(Color.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 9) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Search root").font(.caption.weight(.semibold)).foregroundStyle(Color.textSecondary)
                    Text(root?.path ?? "Choose a folder to scan").font(.callout).lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                Button("Choose folder…") { choosingFolder = true }.disabled(isScanning)
            }
            HStack(spacing: 12) {
                Text("Maximum depth").font(.callout)
                Stepper("\(maximumDepth) levels", value: $maximumDepth, in: 1...12).frame(maxWidth: 180).disabled(isScanning)
                Spacer()
                Button { Task { await scan() } } label: { Label("Scan", systemImage: "magnifyingglass") }
                    .buttonStyle(.borderedProminent).disabled(root == nil || isScanning)
            }
            Divider()
            HStack {
                Text("Discovered repositories").font(.headline)
                Spacer()
                Text("\(selectedCandidates.count) selected · \(newCandidates.count) available")
                    .font(.caption).foregroundStyle(Color.textSecondary)
            }
            if isScanning {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Scanning repository metadata…").font(.callout).foregroundStyle(Color.textSecondary)
                    Spacer()
                    Button("Stop") { discoveryTask?.cancel() }.buttonStyle(.borderless)
                }
            } else if candidates.isEmpty {
                ContentUnavailableView(
                    "No scan results yet",
                    systemImage: "folder.badge.questionmark",
                    description: Text("Choose a root folder and scan to preview repositories before importing them.")
                ).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 7) {
                        ForEach(newCandidates, id: \.path) { candidate in
                            Toggle(isOn: Binding(
                                get: { selectedPaths.contains(candidate.standardizedFileURL.path) },
                                set: { selected in
                                    let path = candidate.standardizedFileURL.path
                                    if selected { selectedPaths.insert(path) } else { selectedPaths.remove(path) }
                                }
                            )) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(candidate.lastPathComponent).font(.callout.weight(.medium))
                                    Text(candidate.path).font(.caption).foregroundStyle(Color.textSecondary)
                                        .lineLimit(1).truncationMode(.middle)
                                }
                            }
                            .toggleStyle(.checkbox).padding(9)
                            .background(Color.searchAddressBackground, in: RoundedRectangle(cornerRadius: 9))
                        }
                        if candidates.contains(where: { existingRepositoryPaths.contains($0.standardizedFileURL.path) }) {
                            Label("Already registered repositories were excluded from the import selection.", systemImage: "checkmark.circle")
                                .font(.caption).foregroundStyle(Color.textSecondary)
                        }
                    }
                }
            }
            if scannedDirectories > 0 {
                Text("Scanned \(scannedDirectories.formatted()) directories.").font(.caption).foregroundStyle(Color.textSecondary)
            }
            if let errorMessage { Text(errorMessage).font(.caption).foregroundStyle(Color.statusDanger).textSelection(.enabled) }
            if !issues.isEmpty {
                Text("\(issues.count) folder(s) could not be resolved; details are retained below.")
                    .font(.caption).foregroundStyle(Color.statusWarning)
                ScrollView {
                    Text(issues.joined(separator: "\n")).font(.caption.monospaced()).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 70)
            }
            HStack {
                Spacer()
                Button("Close", role: .cancel) { discoveryTask?.cancel(); dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Add \(selectedCandidates.count) repositories") {
                    onImport(selectedCandidates)
                    dismiss()
                }
                .buttonStyle(.borderedProminent).disabled(selectedCandidates.isEmpty || isScanning)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22).frame(width: 680, height: 620).background(Color.canvasBackground)
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder], allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls):
                root = urls.first
                candidates = []
                selectedPaths = []
                scannedDirectories = 0
                issues = []
                errorMessage = nil
            case .failure(let error): errorMessage = error.localizedDescription
            }
        }
        .interactiveDismissDisabled(isScanning)
        .onDisappear { discoveryTask?.cancel() }
    }

    private func scan() async {
        guard let root else { return }
        isScanning = true
        errorMessage = nil
        candidates = []
        selectedPaths = []
        issues = []
        scannedDirectories = 0
        let generation = UUID()
        scanGeneration = generation
        let task = RepositoryDiscoveryService().makeTask(in: root, maximumDepth: maximumDepth)
        discoveryTask = task
        defer {
            if scanGeneration == generation {
                discoveryTask = nil
                isScanning = false
            }
        }
        do {
            let report = try await task.value
            guard scanGeneration == generation, !Task.isCancelled else { return }
            candidates = report.repositories
            scannedDirectories = report.scannedDirectories
            issues = report.issues
            selectedPaths = Set(newCandidates.map { $0.standardizedFileURL.path })
        } catch is CancellationError {
            errorMessage = "Discovery was cancelled. No folders were changed."
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
