import SwiftUI

private struct RepositoryCollection: Codable, Equatable, Identifiable {
    let id: UUID
    var name: String
    var repositoryPaths: [String]
    init(id: UUID = UUID(), name: String, repositoryPaths: [String] = []) {
        self.id = id
        self.name = name
        self.repositoryPaths = Array(Set(repositoryPaths)).sorted()
    }
}

struct RepositoryCollectionsView: View {
    let repositories: [URL]
    let onOpenRepository: (URL) -> Void
    @AppStorage("northpole.repositoryCollections.v1") private var collectionsJSON = "[]"
    @State private var newCollectionName = ""
    @State private var validationMessage: String?
    @State private var pendingCollectionFetch: RepositoryCollection?
    @State private var fetchingCollectionID: UUID?
    @State private var collectionFetchTask: Task<Void, Never>?
    @State private var fetchSummaries: [UUID: String] = [:]

    private var collections: [RepositoryCollection] {
        guard let data = collectionsJSON.data(using: .utf8),
              let value = try? JSONDecoder().decode([RepositoryCollection].self, from: data) else { return [] }
        return value
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Repository collections").font(.system(size: 17, weight: .semibold))
                    Text("Organize repositories into overlapping groups without duplicating repository records.")
                        .font(.caption).foregroundStyle(Color.textSecondary)
                }
                Spacer()
                Text("\(collections.count)").font(.caption.monospacedDigit()).foregroundStyle(Color.textSecondary)
            }
            HStack(spacing: 8) {
                TextField("Create a collection", text: $newCollectionName)
                    .textFieldStyle(.roundedBorder).onSubmit(addCollection)
                Button(action: addCollection) { Label("Add", systemImage: "plus") }
                    .buttonStyle(.borderedProminent)
                    .disabled(newCollectionName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if let validationMessage { Text(validationMessage).font(.caption).foregroundStyle(Color.statusWarning) }
            if collections.isEmpty {
                Text("Create groups such as Product, Infrastructure, Client work or Active projects.")
                    .font(.callout).foregroundStyle(Color.textSecondary).padding(.vertical, 4)
            } else {
                LazyVStack(spacing: 9) {
                    ForEach(collections) { collection in collectionCard(collection) }
                }
            }
        }
        .padding(15)
        .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .strokeBorder(Color.outline.opacity(0.75)).allowsHitTesting(false)
        }
        .accessibilityIdentifier("northpole.repository.collections")
        .confirmationDialog(
            "Fetch collection remotes?",
            isPresented: Binding(
                get: { pendingCollectionFetch != nil },
                set: { if !$0 { pendingCollectionFetch = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingCollectionFetch
        ) { collection in
            Button("Fetch \(collection.name)") {
                pendingCollectionFetch = nil
                fetchCollection(collection)
            }
            Button("Cancel", role: .cancel) { pendingCollectionFetch = nil }
        } message: { collection in
            Text("Fetch and prune configured remotes for its \(collection.repositoryPaths.count) member(s). This updates tracking refs only, not checked-out files.")
        }
    }

    private func collectionCard(_ collection: RepositoryCollection) -> some View {
        let members = collection.repositoryPaths.compactMap { path in
            repositories.first { $0.standardizedFileURL.path == path }
        }
        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Image(systemName: "square.stack.3d.up").foregroundStyle(Color.themeAccent)
                Text(collection.name).font(.callout.weight(.semibold))
                Text("\(collection.repositoryPaths.count)").font(.caption.monospacedDigit()).foregroundStyle(Color.textSecondary)
                Spacer()
                if fetchingCollectionID == collection.id {
                    Button("Cancel") { collectionFetchTask?.cancel() }
                        .buttonStyle(.borderless)
                } else {
                    Button {
                        pendingCollectionFetch = collection
                    } label: {
                        Label("Fetch group", systemImage: "arrow.down.circle").font(.caption)
                    }
                    .buttonStyle(.borderless)
                    .disabled(members.isEmpty || fetchingCollectionID != nil)
                }
                Menu {
                    ForEach(repositories, id: \.path) { repository in
                        let selected = collection.repositoryPaths.contains(repository.standardizedFileURL.path)
                        Button { toggle(repository, in: collection) } label: {
                            if selected { Label(repository.lastPathComponent, systemImage: "checkmark") }
                            else { Text(repository.lastPathComponent) }
                        }
                    }
                } label: { Label("Manage members", systemImage: "person.2").font(.caption) }
                .disabled(repositories.isEmpty)
                Button(role: .destructive) { deleteCollection(collection) } label: {
                    Image(systemName: "trash").font(.caption)
                }
                .buttonStyle(.borderless)
                .help("Delete collection only; repositories remain in the workspace.")
                .accessibilityLabel("Delete \(collection.name) collection")
            }
            if members.isEmpty {
                Text(collection.repositoryPaths.isEmpty ? "No repositories assigned." : "Assigned repositories are not currently in this workspace.")
                    .font(.caption).foregroundStyle(Color.textSecondary)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), spacing: 7)], alignment: .leading, spacing: 7) {
                    ForEach(members, id: \.path) { repository in
                        HStack(spacing: 5) {
                            Button { onOpenRepository(repository) } label: {
                                Label(repository.lastPathComponent, systemImage: "folder").lineLimit(1)
                                    .font(.caption).frame(maxWidth: .infinity, alignment: .leading)
                            }.buttonStyle(.plain)
                            Button { toggle(repository, in: collection) } label: {
                                Image(systemName: "xmark").font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(Color.textSecondary)
                            }.buttonStyle(.plain).help("Remove from this collection")
                                .accessibilityLabel("Remove \(repository.lastPathComponent) from \(collection.name)")
                        }
                        .padding(.horizontal, 8).padding(.vertical, 6)
                        .background(Color.searchAddressBackground, in: RoundedRectangle(cornerRadius: 8))
                    }
                }
                if let summary = fetchSummaries[collection.id] {
                    Text(summary)
                        .font(.caption)
                        .foregroundStyle(Color.textSecondary)
                        .textSelection(.enabled)
                }
            }
        }
        .padding(11)
        .background(Color.searchAddressBackground.opacity(0.55), in: RoundedRectangle(cornerRadius: 11))
    }

    private func addCollection() {
        let name = newCollectionName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 64 else {
            validationMessage = "Use a collection name between 1 and 64 characters."
            return
        }
        let key = name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        guard !collections.contains(where: {
            $0.name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current) == key
        }) else {
            validationMessage = "A collection with that name already exists."
            return
        }
        persist([RepositoryCollection(name: name)] + collections)
        newCollectionName = ""
        validationMessage = nil
    }

    private func toggle(_ repository: URL, in collection: RepositoryCollection) {
        let path = repository.standardizedFileURL.path
        let updated = collections.map { current -> RepositoryCollection in
            guard current.id == collection.id else { return current }
            var paths = current.repositoryPaths
            if paths.contains(path) { paths.removeAll { $0 == path } } else { paths.append(path) }
            return RepositoryCollection(id: current.id, name: current.name, repositoryPaths: paths)
        }
        persist(updated)
    }

    private func deleteCollection(_ collection: RepositoryCollection) {
        persist(collections.filter { $0.id != collection.id })
    }

    private func persist(_ updated: [RepositoryCollection]) {
        guard let data = try? JSONEncoder().encode(updated),
              let json = String(data: data, encoding: .utf8) else {
            validationMessage = "The collection changes could not be saved."
            return
        }
        collectionsJSON = json
    }

    private func fetchCollection(_ collection: RepositoryCollection) {
        guard fetchingCollectionID == nil else { return }
        let members = collection.repositoryPaths.compactMap { path in
            repositories.first { $0.standardizedFileURL.path == path }
        }
        guard !members.isEmpty else { return }
        fetchingCollectionID = collection.id
        fetchSummaries[collection.id] = "Fetching \(members.count) repositories…"
        collectionFetchTask = Task {
            let git = GitService()
            var fetched = 0
            var failures: [String] = []
            for repository in members {
                guard !Task.isCancelled else { break }
                do {
                    try await git.fetchAll(
                        in: repository,
                        overridePath: UserDefaults.standard.string(forKey: "rbwm.gitPathOverride")
                    )
                    fetched += 1
                    try await ActivityLog.shared.record(
                        .gitFetch,
                        "Fetched collection repository",
                        location: repository
                    )
                } catch {
                    failures.append("\(repository.lastPathComponent): \(error.localizedDescription)")
                }
            }
            let cancelled = Task.isCancelled
            fetchingCollectionID = nil
            collectionFetchTask = nil
            let result = cancelled
                ? "Stopped after \(fetched) of \(members.count) fetches."
                : "Fetched \(fetched) of \(members.count) repositories."
            fetchSummaries[collection.id] = result
                + (failures.isEmpty ? "" : " \(failures.count) issues: \(failures.joined(separator: " · "))")
        }
    }
}
