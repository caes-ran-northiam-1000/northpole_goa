import Foundation
import Dispatch

enum WorkflowImpact: String, CaseIterable, Codable, Sendable, Identifiable {
    case readOnly
    case localMutation
    case remoteMutation
    case destructive

    var id: Self { self }

    var title: String {
        switch self {
        case .readOnly: "Read only"
        case .localMutation: "Local changes"
        case .remoteMutation: "Remote changes"
        case .destructive: "Destructive"
        }
    }

    var explanation: String {
        switch self {
        case .readOnly: "Inspects repository state without changing files or remote refs."
        case .localMutation: "Runs commands that may change files, the index, or local Git state."
        case .remoteMutation: "May contact or change a hosting provider or remote repository."
        case .destructive: "May remove or irreversibly replace local or remote data."
        }
    }

    var warning: String {
        switch self {
        case .readOnly: "No writes are planned."
        case .localMutation: "Review every command and working directory before running."
        case .remoteMutation: "This recipe may send data or update remote state."
        case .destructive: "This recipe may cause irreversible changes. Verify every target and command."
        }
    }

    var rank: Int {
        switch self {
        case .readOnly: 0
        case .localMutation: 1
        case .remoteMutation: 2
        case .destructive: 3
        }
    }
}

enum WorkflowTargetFilter: String, CaseIterable, Codable, Sendable, Identifiable {
    case all
    case changes
    case conflicts
    case divergence
    case stale

    var id: Self { self }

    var title: String {
        switch self {
        case .all: "All repositories"
        case .changes: "Working tree changes"
        case .conflicts: "Conflicts"
        case .divergence: "Branch divergence"
        case .stale: "Stale snapshots"
        }
    }
}

enum WorkflowPrecondition: String, CaseIterable, Codable, Sendable, Identifiable {
    case currentBranch
    case upstream
    case cleanWorkingTree
    case noConflicts
    case outgoingCommits
    case synchronized

    var id: Self { self }

    var title: String {
        switch self {
        case .currentBranch: "A named branch is checked out"
        case .upstream: "An upstream branch is configured"
        case .cleanWorkingTree: "The working tree is clean"
        case .noConflicts: "No unresolved conflicts remain"
        case .outgoingCommits: "At least one commit is ahead of upstream"
        case .synchronized: "The branch is synchronized with upstream"
        }
    }
}

enum WorkflowStepKind: String, CaseIterable, Codable, Sendable, Identifiable {
    case inspectStatus
    case shellCommand
    case summary

    var id: Self { self }

    var title: String {
        switch self {
        case .inspectStatus: "Inspect Git status"
        case .shellCommand: "Run shell command"
        case .summary: "Summarize result"
        }
    }
}

struct WorkflowStep: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var kind: WorkflowStepKind
    var title: String
    var command: String
    var timeoutSeconds: Int
    var continueOnFailure: Bool
    var idempotent: Bool

    init(
        id: UUID = UUID(),
        kind: WorkflowStepKind,
        title: String,
        command: String = "",
        timeoutSeconds: Int = 120,
        continueOnFailure: Bool = false,
        idempotent: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.command = command
        self.timeoutSeconds = timeoutSeconds
        self.continueOnFailure = continueOnFailure
        self.idempotent = idempotent
    }
}

struct WorkflowInputDefinition: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var key: String
    var label: String
    var defaultValue: String
    var isRequired: Bool

    init(
        id: UUID = UUID(),
        key: String,
        label: String,
        defaultValue: String = "",
        isRequired: Bool = false
    ) {
        self.id = id
        self.key = key
        self.label = label
        self.defaultValue = defaultValue
        self.isRequired = isRequired
    }

    var environmentKey: String {
        "NORTHPOLE_INPUT_\(key.uppercased())"
    }
}

struct WorkflowRecipe: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var schemaVersion: Int
    var name: String
    var summary: String
    var targetFilter: WorkflowTargetFilter
    var impact: WorkflowImpact
    var preconditions: [WorkflowPrecondition]
    var inputs: [WorkflowInputDefinition]
    var steps: [WorkflowStep]
    var maxConcurrency: Int

    init(
        id: UUID = UUID(),
        schemaVersion: Int = 1,
        name: String,
        summary: String,
        targetFilter: WorkflowTargetFilter = .all,
        impact: WorkflowImpact = .readOnly,
        preconditions: [WorkflowPrecondition] = [],
        inputs: [WorkflowInputDefinition] = [],
        steps: [WorkflowStep],
        maxConcurrency: Int = 2
    ) {
        self.id = id
        self.schemaVersion = schemaVersion
        self.name = name
        self.summary = summary
        self.targetFilter = targetFilter
        self.impact = impact
        self.preconditions = preconditions
        self.inputs = inputs
        self.steps = steps
        self.maxConcurrency = maxConcurrency
    }

    var containsShellCommands: Bool {
        steps.contains { $0.kind == .shellCommand }
    }

    private enum CodingKeys: String, CodingKey {
        case id, schemaVersion, name, summary, targetFilter, impact, preconditions, inputs, steps, maxConcurrency
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        schemaVersion = try values.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        name = try values.decode(String.self, forKey: .name)
        summary = try values.decodeIfPresent(String.self, forKey: .summary) ?? ""
        targetFilter = try values.decodeIfPresent(WorkflowTargetFilter.self, forKey: .targetFilter) ?? .all
        impact = try values.decodeIfPresent(WorkflowImpact.self, forKey: .impact) ?? .readOnly
        preconditions = try values.decodeIfPresent([WorkflowPrecondition].self, forKey: .preconditions) ?? []
        inputs = try values.decodeIfPresent([WorkflowInputDefinition].self, forKey: .inputs) ?? []
        steps = try values.decode([WorkflowStep].self, forKey: .steps)
        maxConcurrency = try values.decodeIfPresent(Int.self, forKey: .maxConcurrency) ?? 2
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encode(schemaVersion, forKey: .schemaVersion)
        try values.encode(name, forKey: .name)
        try values.encode(summary, forKey: .summary)
        try values.encode(targetFilter, forKey: .targetFilter)
        try values.encode(impact, forKey: .impact)
        try values.encode(preconditions, forKey: .preconditions)
        try values.encode(inputs, forKey: .inputs)
        try values.encode(steps, forKey: .steps)
        try values.encode(maxConcurrency, forKey: .maxConcurrency)
    }
}

enum WorkflowRecipeValidationError: Error, LocalizedError, Equatable {
    case unsupportedSchema
    case emptyName
    case nameTooLong
    case summaryTooLong
    case invalidStepCount
    case emptyStepTitle
    case emptyCommand
    case commandTooLong
    case invalidTimeout
    case duplicateStepID
    case invalidConcurrency
    case tooManyRecipes
    case shellStepRequiresMutationImpact
    case tooManyInputs
    case invalidInputKey(String)
    case duplicateInputKey(String)
    case emptyInputLabel
    case inputLabelTooLong
    case inputDefaultTooLong(String)
    case importFileTooLarge
    case recipeLibraryTooLarge
    case versionHistoryTooLarge

    var errorDescription: String? {
        switch self {
        case .unsupportedSchema: "This recipe version is not supported."
        case .emptyName: "Give the workflow a name."
        case .nameTooLong: "Workflow names must be 64 characters or fewer."
        case .summaryTooLong: "Workflow descriptions must be 500 characters or fewer."
        case .invalidStepCount: "A workflow must contain between 1 and 22 steps."
        case .emptyStepTitle: "Every workflow step needs a title."
        case .emptyCommand: "A shell step needs a command."
        case .commandTooLong: "Shell commands must be 20,000 characters or fewer."
        case .invalidTimeout: "Step timeouts must be between 5 and 900 seconds."
        case .duplicateStepID: "Workflow step identifiers must be unique."
        case .invalidConcurrency: "Repository concurrency must be between 1 and 4."
        case .tooManyRecipes: "A workflow library can contain at most 100 custom recipes."
        case .shellStepRequiresMutationImpact: "A recipe with shell commands cannot be labeled read-only."
        case .tooManyInputs: "A workflow can define at most 12 named inputs."
        case .invalidInputKey(let key): "Input key ‘\(key)’ must start with a letter and contain only letters, numbers or underscores."
        case .duplicateInputKey(let key): "Input key ‘\(key)’ is duplicated."
        case .emptyInputLabel: "Every workflow input needs a display label."
        case .inputLabelTooLong: "Workflow input labels must be 80 characters or fewer."
        case .inputDefaultTooLong(let key): "The default value for ‘\(key)’ exceeds 2,000 characters."
        case .importFileTooLarge: "Workflow imports must be 2 MB or smaller."
        case .recipeLibraryTooLarge: "The local workflow library exceeds its 10 MB storage limit. Remove unused recipes or shorten their commands."
        case .versionHistoryTooLarge: "This recipe version could not be added because the local version history is full. Remove older versions or shorten the recipe."
        }
    }
}

enum WorkflowRecipeValidator {
    static func validate(_ recipe: WorkflowRecipe) throws {
        guard recipe.schemaVersion == 1 else { throw WorkflowRecipeValidationError.unsupportedSchema }
        let name = recipe.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw WorkflowRecipeValidationError.emptyName }
        guard name.count <= 64 else { throw WorkflowRecipeValidationError.nameTooLong }
        guard recipe.summary.count <= 500 else { throw WorkflowRecipeValidationError.summaryTooLong }
        guard (1...22).contains(recipe.steps.count) else { throw WorkflowRecipeValidationError.invalidStepCount }
        guard Set(recipe.steps.map(\.id)).count == recipe.steps.count else {
            throw WorkflowRecipeValidationError.duplicateStepID
        }
        guard (1...4).contains(recipe.maxConcurrency) else {
            throw WorkflowRecipeValidationError.invalidConcurrency
        }
        guard !recipe.containsShellCommands || recipe.impact != .readOnly else {
            throw WorkflowRecipeValidationError.shellStepRequiresMutationImpact
        }

        guard recipe.inputs.count <= 12 else {
            throw WorkflowRecipeValidationError.tooManyInputs
        }
        var inputKeys = Set<String>()
        for input in recipe.inputs {
            guard input.key.range(of: "^[A-Za-z][A-Za-z0-9_]{0,31}$", options: .regularExpression) != nil else {
                throw WorkflowRecipeValidationError.invalidInputKey(input.key)
            }
            let normalizedKey = input.key.lowercased()
            guard inputKeys.insert(normalizedKey).inserted else {
                throw WorkflowRecipeValidationError.duplicateInputKey(input.key)
            }
            guard !input.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw WorkflowRecipeValidationError.emptyInputLabel
            }
            guard input.label.count <= 80 else {
                throw WorkflowRecipeValidationError.inputLabelTooLong
            }
            guard input.defaultValue.count <= 2_000 else {
                throw WorkflowRecipeValidationError.inputDefaultTooLong(input.key)
            }
        }

        for step in recipe.steps {
            guard !step.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw WorkflowRecipeValidationError.emptyStepTitle
            }
            if step.kind == .shellCommand {
                guard !step.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw WorkflowRecipeValidationError.emptyCommand
                }
                guard step.command.count <= 20_000 else {
                    throw WorkflowRecipeValidationError.commandTooLong
                }
                guard (5...900).contains(step.timeoutSeconds) else {
                    throw WorkflowRecipeValidationError.invalidTimeout
                }
            }
        }
    }
}

enum WorkflowRecipeCatalog {
    static let workspaceAuditID = UUID(uuidString: "9d06cc4e-6a5c-4c85-b859-01ad21d17901") ?? UUID()
    static let prePRID = UUID(uuidString: "9d06cc4e-6a5c-4c85-b859-01ad21d17902") ?? UUID()
    static let releaseID = UUID(uuidString: "9d06cc4e-6a5c-4c85-b859-01ad21d17903") ?? UUID()
    static let divergenceID = UUID(uuidString: "9d06cc4e-6a5c-4c85-b859-01ad21d17904") ?? UUID()

    static let builtIns: [WorkflowRecipe] = [
        WorkflowRecipe(
            id: workspaceAuditID,
            name: "Workspace health",
            summary: "Inspect the current state of every repository without changing it.",
            targetFilter: .all,
            impact: .readOnly,
            steps: [
                WorkflowStep(kind: .inspectStatus, title: "Inspect repository state", idempotent: true),
                WorkflowStep(kind: .summary, title: "Summarize findings", idempotent: true)
            ]
        ),
        WorkflowRecipe(
            id: prePRID,
            name: "Pre-PR readiness",
            summary: "Find repositories with a named branch, upstream, clean tree, no conflicts, and outgoing commits.",
            targetFilter: .all,
            impact: .readOnly,
            preconditions: [.currentBranch, .upstream, .cleanWorkingTree, .noConflicts, .outgoingCommits],
            steps: [
                WorkflowStep(kind: .inspectStatus, title: "Inspect pull-request readiness", idempotent: true),
                WorkflowStep(kind: .summary, title: "Summarize readiness", idempotent: true)
            ]
        ),
        WorkflowRecipe(
            id: releaseID,
            name: "Release preparation",
            summary: "Check for a clean, conflict-free, synchronized branch before release work.",
            targetFilter: .all,
            impact: .readOnly,
            preconditions: [.currentBranch, .upstream, .cleanWorkingTree, .noConflicts, .synchronized],
            steps: [
                WorkflowStep(kind: .inspectStatus, title: "Inspect release readiness", idempotent: true),
                WorkflowStep(kind: .summary, title: "Summarize release blockers", idempotent: true)
            ]
        ),
        WorkflowRecipe(
            id: divergenceID,
            name: "Divergence review",
            summary: "Review repositories whose local branch differs from its upstream.",
            targetFilter: .divergence,
            impact: .readOnly,
            preconditions: [.upstream],
            steps: [
                WorkflowStep(kind: .inspectStatus, title: "Inspect branch divergence", idempotent: true),
                WorkflowStep(kind: .summary, title: "Summarize branch state", idempotent: true)
            ]
        )
    ]

    static let builtInIDs = Set(builtIns.map(\.id))
}

enum WorkflowRecipeLibraryStore {
    static let storageKey = "northpole.workflowRecipes.v1"
    static let disabledStorageKey = "northpole.workflowDisabledRecipeIDs.v1"
    static let maximumRecipes = 100
    static let maximumImportBytes = 2_000_000
    static let maximumLibraryBytes = 10_000_000

    static func loadCustom() -> [WorkflowRecipe] {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let recipes = try? JSONDecoder().decode([WorkflowRecipe].self, from: data) else {
            return []
        }
        return Array(recipes.filter { !WorkflowRecipeCatalog.builtInIDs.contains($0.id) }.prefix(maximumRecipes))
    }

    static func saveCustom(_ recipes: [WorkflowRecipe]) throws {
        guard recipes.count <= maximumRecipes else {
            throw WorkflowRecipeValidationError.tooManyRecipes
        }
        for recipe in recipes { try WorkflowRecipeValidator.validate(recipe) }
        let data = try JSONEncoder().encode(recipes)
        guard data.count <= maximumLibraryBytes else {
            throw WorkflowRecipeValidationError.recipeLibraryTooLarge
        }
        UserDefaults.standard.set(data, forKey: storageKey)
    }

    static func importRecipes(from url: URL) throws -> [WorkflowRecipe] {
        if let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
           let size = attributes[.size] as? NSNumber,
           size.intValue > maximumImportBytes {
            throw WorkflowRecipeValidationError.importFileTooLarge
        }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count <= maximumImportBytes else {
            throw WorkflowRecipeValidationError.importFileTooLarge
        }
        let decoded = try JSONDecoder().decode([WorkflowRecipe].self, from: data)
        guard !decoded.isEmpty else {
            throw WorkflowRecipeValidationError.invalidStepCount
        }
        guard decoded.count <= maximumRecipes else {
            throw WorkflowRecipeValidationError.tooManyRecipes
        }
        return try decoded.map { imported in
            try WorkflowRecipeValidator.validate(imported)
            var copy = imported
            copy.id = UUID()
            copy.steps = imported.steps.map { step in
                var newStep = step
                newStep.id = UUID()
                return newStep
            }
            return copy
        }
    }

    static func exportRecipes(_ recipes: [WorkflowRecipe], to url: URL) throws {
        for recipe in recipes { try WorkflowRecipeValidator.validate(recipe) }
        let data = try JSONEncoder().encode(recipes)
        try data.write(to: url, options: .atomic)
    }

    static func disabledRecipeIDs() -> Set<UUID> {
        guard let data = UserDefaults.standard.data(forKey: disabledStorageKey),
              let ids = try? JSONDecoder().decode([UUID].self, from: data) else {
            return []
        }
        return Set(ids)
    }

    static func setEnabled(_ enabled: Bool, recipeID: UUID) {
        var ids = disabledRecipeIDs()
        if enabled { ids.remove(recipeID) }
        else { ids.insert(recipeID) }
        if let data = try? JSONEncoder().encode(Array(ids)) {
            UserDefaults.standard.set(data, forKey: disabledStorageKey)
        }
    }
}

struct WorkflowRecipeRevision: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let recipeID: UUID
    let version: Int
    let savedAt: Date
    let recipe: WorkflowRecipe
}

enum WorkflowRecipeVersionStore {
    static let storageKey = "northpole.workflowRecipeVersions.v1"
    static let maximumPerRecipe = 20
    static let maximumTotal = 500
    static let maximumEncodedBytes = 5_000_000

    static func allRevisions() -> [WorkflowRecipeRevision] {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let revisions = try? JSONDecoder().decode([WorkflowRecipeRevision].self, from: data) else {
            return []
        }
        return revisions.sorted { $0.savedAt > $1.savedAt }
    }

    @discardableResult
    static func recordPrevious(_ recipe: WorkflowRecipe) throws -> WorkflowRecipeRevision {
        var revisions = allRevisions()
        let nextVersion = (revisions.filter { $0.recipeID == recipe.id }.map(\.version).max() ?? 0) + 1
        let revision = WorkflowRecipeRevision(
            id: UUID(),
            recipeID: recipe.id,
            version: nextVersion,
            savedAt: Date(),
            recipe: recipe
        )
        revisions.append(revision)
        let perRecipe = revisions
            .filter { $0.recipeID == recipe.id }
            .sorted { $0.version > $1.version }
        let keepIDs = Set(perRecipe.prefix(maximumPerRecipe).map(\.id))
        revisions = revisions.filter { $0.recipeID != recipe.id || keepIDs.contains($0.id) }
        revisions.sort { $0.savedAt > $1.savedAt }
        if revisions.count > maximumTotal {
            revisions.removeLast(revisions.count - maximumTotal)
        }
        var data = try JSONEncoder().encode(revisions)
        while data.count > maximumEncodedBytes, revisions.count > 1 {
            revisions.removeLast()
            data = try JSONEncoder().encode(revisions)
        }
        guard data.count <= maximumEncodedBytes else {
            throw WorkflowRecipeValidationError.versionHistoryTooLarge
        }
        UserDefaults.standard.set(data, forKey: storageKey)
        return revision
    }

    static func remove(recipeID: UUID) throws {
        let updated = allRevisions().filter { $0.recipeID != recipeID }
        let data = try JSONEncoder().encode(updated)
        UserDefaults.standard.set(data, forKey: storageKey)
    }
}

enum WorkflowSnapshotFingerprint {
    static func make(_ status: GitStatus) -> String {
        let rootPath = status.root.standardizedFileURL.path
        let rootPrefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        let entries = status.entries.map { entry in
            let candidate = status.root.appendingPathComponent(entry.path).standardizedFileURL
            let isInsideRepository = candidate.path.hasPrefix(rootPrefix)
            let metadata: String
            if isInsideRepository,
               let attributes = try? FileManager.default.attributesOfItem(atPath: candidate.path) {
                let modified = (attributes[.modificationDate] as? Date)
                    .map { String($0.timeIntervalSince1970.bitPattern) } ?? "-"
                let size = (attributes[.size] as? NSNumber)?.stringValue ?? "-"
                let inode = (attributes[.systemFileNumber] as? NSNumber)?.stringValue ?? "-"
                metadata = [modified, size, inode].joined(separator: ":")
            } else {
                metadata = isInsideRepository ? "missing-or-unreadable" : "invalid-path"
            }
            return [
                entry.path,
                entry.index?.rawValue ?? "-",
                entry.worktree?.rawValue ?? "-",
                entry.isUntracked ? "u" : "-",
                entry.isConflicted ? "c" : "-",
                metadata
            ].joined(separator: "|")
        }.sorted().joined(separator: "\n")
        let source = [
            status.branch ?? "<detached>",
            status.shortHead ?? "",
            status.upstream ?? "",
            String(status.ahead),
            String(status.behind),
            entries
        ].joined(separator: "\u{0}")

        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in source.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1_099_511_628_211
        }
        return String(hash, radix: 16)
    }
}

struct WorkflowPlanTarget: Identifiable, Sendable, Equatable {
    let root: URL
    let name: String
    let snapshotFingerprint: String
    let snapshotSummary: String
    let snapshotUpdatedAt: Date
    let snapshotWasStale: Bool
    let preconditionIssues: [String]

    var id: String { root.standardizedFileURL.path }
    var displayPath: String { root.standardizedFileURL.path }
}

struct WorkflowPlan: Identifiable, Sendable {
    let id: UUID
    let recipe: WorkflowRecipe
    let targets: [WorkflowPlanTarget]
    let excludedRepositories: [String]
    let createdAt: Date
    let maxConcurrency: Int

    init(
        id: UUID = UUID(),
        recipe: WorkflowRecipe,
        targets: [WorkflowPlanTarget],
        excludedRepositories: [String],
        createdAt: Date = Date()
    ) {
        self.id = id
        self.recipe = recipe
        self.targets = targets
        self.excludedRepositories = excludedRepositories
        self.createdAt = createdAt
        self.maxConcurrency = min(4, max(1, recipe.maxConcurrency))
    }
}

enum WorkflowPlanner {
    static func makePlan(
        recipe: WorkflowRecipe,
        repositories: [URL],
        statuses: [String: GitStatus]
    ) throws -> WorkflowPlan {
        try WorkflowRecipeValidator.validate(recipe)
        var targets: [WorkflowPlanTarget] = []
        var excluded: [String] = []
        var seen = Set<String>()

        for root in repositories {
            let key = root.standardizedFileURL.path
            guard seen.insert(key).inserted else { continue }
            guard let status = statuses[key] else {
                excluded.append("\(root.lastPathComponent) — status is unavailable; refresh this repository first.")
                continue
            }
            guard matches(recipe.targetFilter, status: status) else { continue }

            let conflictCount = status.entries.filter(\.isConflicted).count
            let changeCount = status.entries.count
            var summary: [String] = []
            if conflictCount > 0 { summary.append("\(conflictCount) conflicts") }
            if changeCount > 0 { summary.append("\(changeCount) changed files") }
            if status.ahead > 0 || status.behind > 0 {
                summary.append("↑\(status.ahead) ↓\(status.behind)")
            }
            if status.snapshotIsStale { summary.append("stale snapshot") }
            if summary.isEmpty { summary.append(status.branch ?? "Detached HEAD · clean") }

            targets.append(WorkflowPlanTarget(
                root: root.standardizedFileURL,
                name: root.lastPathComponent,
                snapshotFingerprint: WorkflowSnapshotFingerprint.make(status),
                snapshotSummary: summary.joined(separator: " · "),
                snapshotUpdatedAt: status.snapshotUpdatedAt,
                snapshotWasStale: status.snapshotIsStale,
                preconditionIssues: preconditionFailures(recipe.preconditions, status: status)
            ))
        }

        return WorkflowPlan(
            recipe: recipe,
            targets: targets,
            excludedRepositories: excluded
        )
    }

    static func preconditionFailures(
        _ requirements: [WorkflowPrecondition],
        status: GitStatus
    ) -> [String] {
        requirements.compactMap { requirement in
            let satisfied: Bool
            switch requirement {
            case .currentBranch: satisfied = status.branch != nil
            case .upstream: satisfied = status.upstream != nil
            case .cleanWorkingTree: satisfied = status.entries.isEmpty
            case .noConflicts: satisfied = !status.entries.contains(where: \.isConflicted)
            case .outgoingCommits: satisfied = status.upstream != nil && status.ahead > 0
            case .synchronized: satisfied = status.upstream != nil && status.ahead == 0 && status.behind == 0
            }
            return satisfied ? nil : requirement.title
        }
    }

    private static func matches(_ filter: WorkflowTargetFilter, status: GitStatus) -> Bool {
        switch filter {
        case .all: true
        case .changes: !status.entries.isEmpty
        case .conflicts: status.entries.contains(where: \.isConflicted)
        case .divergence: status.ahead > 0 || status.behind > 0
        case .stale: status.snapshotIsStale
        }
    }
}

protocol WorkflowStatusProviding: Sendable {
    func status(for root: URL, overridePath: String?) async throws -> GitStatus?
}

struct GitWorkflowStatusProvider: WorkflowStatusProviding {
    func status(for root: URL, overridePath: String?) async throws -> GitStatus? {
        try await GitService().status(for: root, overridePath: overridePath, forceRefresh: true)
    }
}

struct WorkflowCommandResult: Sendable {
    let output: String
    let exitCode: Int32
    let duration: TimeInterval
    let timedOut: Bool
}

protocol WorkflowCommandExecuting: Sendable {
    func execute(command: String, in root: URL, timeoutSeconds: Int, inputs: [String: String]) async throws -> WorkflowCommandResult
}

private final class WorkflowTimeoutFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var storedValue = false

    func mark() {
        lock.lock()
        storedValue = true
        lock.unlock()
    }

    var value: Bool {
        lock.lock()
        defer { lock.unlock() }
        return storedValue
    }
}

struct ShellWorkflowCommandExecutor: WorkflowCommandExecuting {
    static let maximumOutputBytes = 32_000

    func execute(command: String, in root: URL, timeoutSeconds: Int, inputs: [String: String] = [:]) async throws -> WorkflowCommandResult {
        try await Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/zsh")
            process.arguments = ["-lc", command]
            process.currentDirectoryURL = root
            var environment = ProcessInfo.processInfo.environment
            environment["GIT_TERMINAL_PROMPT"] = "0"
            environment["NORTHPOLE_WORKFLOW_ROOT"] = root.standardizedFileURL.path
            for key in Array(environment.keys) where key.hasPrefix("NORTHPOLE_INPUT_") {
                environment.removeValue(forKey: key)
            }
            for (key, value) in inputs where key.range(of: "^[A-Za-z][A-Za-z0-9_]{0,31}$", options: .regularExpression) != nil {
                environment["NORTHPOLE_INPUT_\(key.uppercased())"] = String(value.filter { $0 != "\0" }.prefix(2_000))
            }
            process.environment = environment

            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            let startedAt = Date()
            try process.run()

            let timeoutFlag = WorkflowTimeoutFlag()
            let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
            timer.schedule(deadline: .now() + .seconds(max(5, timeoutSeconds)))
            timer.setEventHandler {
                if process.isRunning {
                    timeoutFlag.mark()
                    process.terminate()
                }
            }
            timer.resume()

            let data = Self.readTail(pipe.fileHandleForReading, maximumBytes: Self.maximumOutputBytes)
            process.waitUntilExit()
            timer.cancel()

            return WorkflowCommandResult(
                output: String(bytes: data, encoding: .utf8) ?? "Command output was not valid UTF-8.",
                exitCode: process.terminationStatus,
                duration: Date().timeIntervalSince(startedAt),
                timedOut: timeoutFlag.value
            )
        }.value
    }

    private static func readTail(_ handle: FileHandle, maximumBytes: Int) -> Data {
        var retained = Data()
        while true {
            let chunk = handle.availableData
            if chunk.isEmpty { return retained }
            retained.append(chunk)
            if retained.count > maximumBytes {
                retained.removeFirst(retained.count - maximumBytes)
            }
        }
    }
}

enum WorkflowTargetExecutionState: String, Codable, Sendable, Equatable {
    case completed
    case failed
    case blocked
    case stale
    case cancelled
}

struct WorkflowStepResult: Identifiable, Sendable {
    let id: UUID
    let title: String
    let succeeded: Bool
    let idempotent: Bool
    let duration: TimeInterval
    let output: String
}

struct WorkflowTargetOutcome: Identifiable, Sendable {
    let repositoryName: String
    let repositoryPath: String
    let state: WorkflowTargetExecutionState
    let message: String
    let steps: [WorkflowStepResult]
    let allPlannedStepsIdempotent: Bool

    init(
        repositoryName: String,
        repositoryPath: String,
        state: WorkflowTargetExecutionState,
        message: String,
        steps: [WorkflowStepResult],
        allPlannedStepsIdempotent: Bool = false
    ) {
        self.repositoryName = repositoryName
        self.repositoryPath = repositoryPath
        self.state = state
        self.message = message
        self.steps = steps
        self.allPlannedStepsIdempotent = allPlannedStepsIdempotent
    }

    var id: String { repositoryPath }
    var isRetryCandidate: Bool {
        state == .failed
            && !steps.isEmpty
            && steps.contains(where: { !$0.succeeded })
            && allPlannedStepsIdempotent
            && steps.allSatisfy(\.idempotent)
    }
}

struct WorkflowProgressEvent: Sendable {
    let completedTargets: Int
    let totalTargets: Int
    let repositoryName: String
}

struct WorkflowExecutionReport: Sendable {
    let outcomes: [WorkflowTargetOutcome]
    let wasCancelled: Bool

    var completedCount: Int { outcomes.filter { $0.state == .completed }.count }
    var failedCount: Int { outcomes.filter { $0.state == .failed }.count }
    var blockedCount: Int { outcomes.filter { $0.state == .blocked || $0.state == .stale }.count }
    var cancelledCount: Int { outcomes.filter { $0.state == .cancelled }.count }
    var retryCandidateCount: Int { outcomes.filter(\.isRetryCandidate).count }
}

struct WorkflowExecutionService: Sendable {
    private let statusProvider: any WorkflowStatusProviding
    private let commandExecutor: any WorkflowCommandExecuting

    init(
        statusProvider: any WorkflowStatusProviding = GitWorkflowStatusProvider(),
        commandExecutor: any WorkflowCommandExecuting = ShellWorkflowCommandExecutor()
    ) {
        self.statusProvider = statusProvider
        self.commandExecutor = commandExecutor
    }

    func run(
        plan: WorkflowPlan,
        overridePath: String?,
        inputs: [String: String] = [:],
        onProgress: @escaping @Sendable (WorkflowProgressEvent) -> Void = { _ in }
    ) async -> WorkflowExecutionReport {
        let resolvedInputs = Dictionary(uniqueKeysWithValues: plan.recipe.inputs.map { definition in
            (definition.key, String((inputs[definition.key] ?? definition.defaultValue).filter { $0 != "\0" }.prefix(2_000)))
        })
        let missingInputs = plan.recipe.inputs
            .filter { $0.isRequired && (resolvedInputs[$0.key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .map(\.label)
        if !missingInputs.isEmpty {
            let blocked = plan.targets.map { target in
                WorkflowTargetOutcome(
                    repositoryName: target.name,
                    repositoryPath: target.id,
                    state: .blocked,
                    message: "Required inputs are missing: \(missingInputs.joined(separator: ", ")).",
                    steps: []
                )
            }
            return WorkflowExecutionReport(outcomes: blocked, wasCancelled: false)
        }
        var outcomes: [WorkflowTargetOutcome] = []
        await withTaskGroup(of: WorkflowTargetOutcome.self) { group in
            let initialCount = min(plan.maxConcurrency, plan.targets.count)
            if initialCount > 0 {
                for index in 0..<initialCount {
                    let target = plan.targets[index]
                    group.addTask {
                        await Self.executeTarget(
                            target,
                            recipe: plan.recipe,
                            overridePath: overridePath,
                            statusProvider: statusProvider,
                            commandExecutor: commandExecutor,
                            inputs: resolvedInputs
                        )
                    }
                }
            }

            var nextIndex = initialCount
            while let outcome = await group.next() {
                outcomes.append(outcome)
                onProgress(WorkflowProgressEvent(
                    completedTargets: outcomes.count,
                    totalTargets: plan.targets.count,
                    repositoryName: outcome.repositoryName
                ))
                if !Task.isCancelled, nextIndex < plan.targets.count {
                    let target = plan.targets[nextIndex]
                    nextIndex += 1
                    group.addTask {
                        await Self.executeTarget(
                            target,
                            recipe: plan.recipe,
                            overridePath: overridePath,
                            statusProvider: statusProvider,
                            commandExecutor: commandExecutor,
                            inputs: resolvedInputs
                        )
                    }
                }
            }
        }
        if Task.isCancelled {
            let completedIDs = Set(outcomes.map(\.id))
            for target in plan.targets where !completedIDs.contains(target.id) {
                outcomes.append(WorkflowTargetOutcome(
                    repositoryName: target.name,
                    repositoryPath: target.id,
                    state: .cancelled,
                    message: "Not started because the workflow was cancelled.",
                    steps: []
                ))
            }
        }
        let order = Dictionary(uniqueKeysWithValues: plan.targets.enumerated().map { ($0.element.id, $0.offset) })
        outcomes.sort { (order[$0.id] ?? .max) < (order[$1.id] ?? .max) }
        return WorkflowExecutionReport(outcomes: outcomes, wasCancelled: Task.isCancelled)
    }

    private static func executeTarget(
        _ target: WorkflowPlanTarget,
        recipe: WorkflowRecipe,
        overridePath: String?,
        statusProvider: any WorkflowStatusProviding,
        commandExecutor: any WorkflowCommandExecuting,
        inputs: [String: String]
    ) async -> WorkflowTargetOutcome {
        let path = target.root.standardizedFileURL.path
        if Task.isCancelled {
            return WorkflowTargetOutcome(
                repositoryName: target.name, repositoryPath: path, state: .cancelled,
                message: "Not started because the workflow was cancelled.", steps: []
            )
        }
        let status: GitStatus
        do {
            guard let current = try await statusProvider.status(for: target.root, overridePath: overridePath) else {
                return WorkflowTargetOutcome(
                    repositoryName: target.name, repositoryPath: path, state: .blocked,
                    message: "This folder is no longer a Git worktree.", steps: []
                )
            }
            status = current
        } catch {
            return WorkflowTargetOutcome(
                repositoryName: target.name, repositoryPath: path, state: .blocked,
                message: "Could not refresh Git status: \(error.localizedDescription)", steps: []
            )
        }

        guard !target.snapshotWasStale else {
            return WorkflowTargetOutcome(
                repositoryName: target.name, repositoryPath: path, state: .stale,
                message: "The reviewed preview used a stale snapshot. Refresh and create a new plan before running.", steps: []
            )
        }
        guard !status.snapshotIsStale else {
            return WorkflowTargetOutcome(
                repositoryName: target.name, repositoryPath: path, state: .blocked,
                message: "Fresh Git status is unavailable. The recipe was not run.", steps: []
            )
        }
        guard WorkflowSnapshotFingerprint.make(status) == target.snapshotFingerprint else {
            return WorkflowTargetOutcome(
                repositoryName: target.name, repositoryPath: path, state: .stale,
                message: "Repository state changed after preview. Review a new plan before running.", steps: []
            )
        }

        let failedPreconditions = WorkflowPlanner.preconditionFailures(recipe.preconditions, status: status)
        guard failedPreconditions.isEmpty else {
            return WorkflowTargetOutcome(
                repositoryName: target.name, repositoryPath: path, state: .blocked,
                message: "Preconditions not met: \(failedPreconditions.joined(separator: ", ")).",
                steps: []
            )
        }

        var results: [WorkflowStepResult] = []
        var hasFailure = false
        for step in recipe.steps {
            if Task.isCancelled {
                return WorkflowTargetOutcome(
                    repositoryName: target.name, repositoryPath: path, state: .cancelled,
                    message: "Stopped at a step boundary.", steps: results
                )
            }

            let started = Date()
            var output = ""
            var succeeded = true
            var duration: TimeInterval = 0

            switch step.kind {
            case .inspectStatus:
                output = Self.statusSummary(status)
            case .summary:
                output = Self.statusSummary(status)
            case .shellCommand:
                do {
                    let result = try await commandExecutor.execute(
                        command: step.command,
                        in: target.root,
                        timeoutSeconds: step.timeoutSeconds,
                        inputs: inputs
                    )
                    output = result.output
                    duration = result.duration
                    if result.timedOut {
                        succeeded = false
                        output = "Timed out after \(step.timeoutSeconds) seconds.\n" + output
                    } else if result.exitCode != 0 {
                        succeeded = false
                        output = "Exited with status \(result.exitCode).\n" + output
                    }
                } catch {
                    succeeded = false
                    output = error.localizedDescription
                    duration = Date().timeIntervalSince(started)
                }
            }

            if duration == 0 { duration = Date().timeIntervalSince(started) }
            results.append(WorkflowStepResult(
                id: step.id,
                title: step.title,
                succeeded: succeeded,
                idempotent: step.idempotent,
                duration: duration,
                output: String(output.suffix(ShellWorkflowCommandExecutor.maximumOutputBytes))
            ))
            if !succeeded {
                hasFailure = true
                if !step.continueOnFailure { break }
            }
        }

        if Task.isCancelled {
            return WorkflowTargetOutcome(
                repositoryName: target.name, repositoryPath: path, state: .cancelled,
                message: "Active step finished; remaining steps were not scheduled.", steps: results
            )
        }
        return WorkflowTargetOutcome(
            repositoryName: target.name,
            repositoryPath: path,
            state: hasFailure ? .failed : .completed,
            message: hasFailure ? "One or more steps failed." : "All planned steps completed.",
            steps: results,
            allPlannedStepsIdempotent: recipe.steps.allSatisfy(\.idempotent)
        )
    }

    private static func statusSummary(_ status: GitStatus) -> String {
        let conflicts = status.entries.filter(\.isConflicted).count
        return [
            "Branch: \(status.branch ?? "detached HEAD")",
            "Upstream: \(status.upstream ?? "not configured")",
            "Ahead: \(status.ahead) · Behind: \(status.behind)",
            "Changed files: \(status.entries.count) · Conflicts: \(conflicts)",
            "Snapshot: \(status.snapshotIsStale ? "stale" : "fresh")"
        ].joined(separator: "\n")
    }
}


/// Local workflow history intentionally stores outcomes and repository labels, never shell
/// command text, command output, absolute paths, file contents or credentials.
struct WorkflowRunHistoryTarget: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let repositoryName: String
    let state: WorkflowTargetExecutionState
    let message: String
}

struct WorkflowRunHistoryRecord: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let recipeID: UUID
    let recipeName: String
    let startedAt: Date
    let finishedAt: Date
    let totalTargets: Int
    let wasCancelled: Bool
    let completedCount: Int
    let failedCount: Int
    let blockedCount: Int
    let cancelledCount: Int
    let targets: [WorkflowRunHistoryTarget]
}

actor WorkflowRunHistoryStore {
    static let shared = WorkflowRunHistoryStore(store: PersistenceStore.shared)
    static let limit = 100
    private static let fileName = "workflow-run-history.json"

    private let store: PersistenceStore
    private var records: [WorkflowRunHistoryRecord] = []
    private var hasLoaded = false

    init(store: PersistenceStore) {
        self.store = store
    }

    func recentRecords() async throws -> [WorkflowRunHistoryRecord] {
        try await load()
        return records.sorted { $0.finishedAt > $1.finishedAt }
    }

    func record(
        recipe: WorkflowRecipe,
        report: WorkflowExecutionReport,
        startedAt: Date
    ) async throws {
        try await load()
        let targets = report.outcomes.map { outcome in
            WorkflowRunHistoryTarget(
                id: UUID(),
                repositoryName: String(outcome.repositoryName.prefix(100)),
                state: outcome.state,
                message: Self.historyMessage(for: outcome)
            )
        }
        let entry = WorkflowRunHistoryRecord(
            id: UUID(),
            recipeID: recipe.id,
            recipeName: String(recipe.name.prefix(100)),
            startedAt: startedAt,
            finishedAt: Date(),
            totalTargets: report.outcomes.count,
            wasCancelled: report.wasCancelled,
            completedCount: report.completedCount,
            failedCount: report.failedCount,
            blockedCount: report.blockedCount,
            cancelledCount: report.cancelledCount,
            targets: targets
        )
        let previousRecords = records
        records.insert(entry, at: 0)
        if records.count > Self.limit {
            records.removeLast(records.count - Self.limit)
        }
        do {
            try await store.save(records, to: Self.fileName)
        } catch {
            records = previousRecords
            throw error
        }
    }

    func clear() async throws {
        try await load()
        let previous = records
        records.removeAll()
        do {
            try await store.save(records, to: Self.fileName)
        } catch {
            records = previous
            throw error
        }
    }

    private static func historyMessage(for outcome: WorkflowTargetOutcome) -> String {
        switch outcome.state {
        case .completed:
            return "All planned steps completed."
        case .failed:
            return "One or more steps failed. Review the live execution result; no automatic retry was performed."
        case .blocked:
            if outcome.message.hasPrefix("Preconditions not met:") {
                return String(outcome.message.prefix(240))
            }
            return "Blocked before execution. Refresh status and review the current repository state."
        case .stale:
            return "Repository state changed after preview. Refresh and create a new plan."
        case .cancelled:
            return "Stopped before all planned work completed."
        }
    }

    private func load() async throws {
        guard !hasLoaded else { return }
        let loaded = try await store.loadOrDefault(
            [WorkflowRunHistoryRecord].self,
            from: Self.fileName,
            default: []
        )
        records = Array(loaded.value.sorted { $0.finishedAt > $1.finishedAt }.prefix(Self.limit))
        hasLoaded = true
    }
}
