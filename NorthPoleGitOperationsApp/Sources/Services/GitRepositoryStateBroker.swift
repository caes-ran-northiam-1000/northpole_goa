import Foundation

/// Shared repository status authority for every window and workspace surface.
actor GitRepositoryStateBroker {
    static let shared = GitRepositoryStateBroker()

    private struct CachedStatus {
        let value: GitStatus?
        var storedAt: Date
        var isInvalidated: Bool
    }
    private struct InFlightStatus {
        let generation: Int
        let task: Task<GitStatus?, Error>
    }

    private var cache: [String: CachedStatus] = [:]
    private var inFlight: [String: InFlightStatus] = [:]
    private var generations: [String: Int] = [:]
    private let cacheLifetime: TimeInterval
    private let maximumEntries: Int

    init(cacheLifetime: TimeInterval = 1.5, maximumEntries: Int = 256) {
        self.cacheLifetime = max(0, cacheLifetime)
        self.maximumEntries = max(16, maximumEntries)
    }

    func status(for folder: URL, overridePath: String? = nil, forceRefresh: Bool = false) async throws -> GitStatus? {
        let key = folder.standardizedFileURL.path + "|" + (overridePath ?? "")
        let generation = generations[key, default: 0]

        if !forceRefresh,
           let cached = cache[key],
           !cached.isInvalidated,
           Date().timeIntervalSince(cached.storedAt) <= cacheLifetime {
            return cached.value
        }

        if let current = inFlight[key], current.generation == generation {
            do {
                let value = try await current.task.value
                guard generations[key, default: 0] == generation else {
                    return value?.markingStale("The repository changed while this status check was running. Refresh to verify the latest state.")
                }
                return value
            } catch {
                if let previous = cache[key]?.value { return previous.markingStale(error.localizedDescription) }
                throw error
            }
        }

        inFlight.removeValue(forKey: key)?.task.cancel()
        let task = Task.detached(priority: .utility) {
            try await GitService().uncachedStatus(for: folder, overridePath: overridePath)
        }
        inFlight[key] = InFlightStatus(generation: generation, task: task)

        do {
            let value = try await task.value
            if inFlight[key]?.generation == generation { inFlight.removeValue(forKey: key) }
            guard generations[key, default: 0] == generation else {
                return value?.markingStale("The repository changed while this status check was running. Refresh to verify the latest state.")
            }
            let fresh = value?.markingFresh()
            cache[key] = CachedStatus(value: fresh, storedAt: Date(), isInvalidated: false)
            pruneCacheIfNeeded()
            return fresh
        } catch {
            if inFlight[key]?.generation == generation { inFlight.removeValue(forKey: key) }
            if let previous = cache[key]?.value { return previous.markingStale(error.localizedDescription) }
            throw error
        }
    }

    /// Invalidation retains the last known value as a stale fallback.
    func invalidate(folder: URL? = nil) {
        let keys: [String]
        if let folder {
            let prefix = folder.standardizedFileURL.path + "|"
            keys = Array(Set(cache.keys.filter { $0.hasPrefix(prefix) } + inFlight.keys.filter { $0.hasPrefix(prefix) }))
        } else {
            keys = Array(Set(cache.keys).union(inFlight.keys))
        }
        for key in keys {
            generations[key, default: 0] += 1
            if var cached = cache[key] {
                cached.isInvalidated = true
                cache[key] = cached
            }
            inFlight.removeValue(forKey: key)?.task.cancel()
        }
    }

    private func pruneCacheIfNeeded() {
        guard cache.count > maximumEntries else { return }
        let excess = cache.count - maximumEntries
        for key in cache.sorted(by: { $0.value.storedAt < $1.value.storedAt }).prefix(excess).map(\.key) {
            cache.removeValue(forKey: key)
            generations.removeValue(forKey: key)
        }
    }
}
