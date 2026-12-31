import XCTest
@testable import NorthPoleGitOperationsApp

final class WorkflowOrchestrationTests: XCTestCase {
    func testPlannerAppliesChangeFilterAndReportsRepositoriesWithoutStatus() throws {
        let changedRoot = URL(fileURLWithPath: "/tmp/northpole-changed", isDirectory: true)
        let cleanRoot = URL(fileURLWithPath: "/tmp/northpole-clean", isDirectory: true)
        let missingRoot = URL(fileURLWithPath: "/tmp/northpole-not-refreshed", isDirectory: true)
        let changedStatus = makeStatus(root: changedRoot, entries: [makeEntry("Sources/App.swift")])
        let cleanStatus = makeStatus(root: cleanRoot)

        let recipe = WorkflowRecipe(
            name: "Dirty repositories",
            summary: "Only inspect repositories with changes.",
            targetFilter: .changes,
            steps: [WorkflowStep(kind: .inspectStatus, title: "Inspect", idempotent: true)]
        )
        let plan = try WorkflowPlanner.makePlan(
            recipe: recipe,
            repositories: [changedRoot, cleanRoot, missingRoot],
            statuses: [
                changedRoot.standardizedFileURL.path: changedStatus,
                cleanRoot.standardizedFileURL.path: cleanStatus
            ]
        )

        XCTAssertEqual(plan.targets.map(\.id), [changedRoot.standardizedFileURL.path])
        XCTAssertEqual(plan.excludedRepositories.count, 1)
        XCTAssertTrue(plan.excludedRepositories[0].contains("status is unavailable"))
    }

    func testPlannerDeduplicatesRepositoryPaths() throws {
        let root = URL(fileURLWithPath: "/tmp/northpole-repeat", isDirectory: true)
        let status = makeStatus(root: root)
        let recipe = WorkflowRecipe(
            name: "Audit",
            summary: "Inspect one repository once.",
            steps: [WorkflowStep(kind: .inspectStatus, title: "Inspect", idempotent: true)]
        )

        let plan = try WorkflowPlanner.makePlan(
            recipe: recipe,
            repositories: [root, root.appendingPathComponent(".")],
            statuses: [root.standardizedFileURL.path: status]
        )

        XCTAssertEqual(plan.targets.count, 1)
    }

    func testPreconditionFailuresExplainEveryMissingRequirement() {
        let root = URL(fileURLWithPath: "/tmp/northpole-detached", isDirectory: true)
        let status = makeStatus(
            root: root,
            branch: nil,
            upstream: nil,
            entries: [makeEntry("README.md")]
        )

        let failures = WorkflowPlanner.preconditionFailures(
            [.currentBranch, .upstream, .cleanWorkingTree, .noConflicts],
            status: status
        )

        XCTAssertEqual(failures, [
            WorkflowPrecondition.currentBranch.title,
            WorkflowPrecondition.upstream.title,
            WorkflowPrecondition.cleanWorkingTree.title
        ])
    }

    func testPrePRReadinessRequiresOutgoingCommits() {
        let root = URL(fileURLWithPath: "/tmp/northpole-no-ahead", isDirectory: true)
        let status = makeStatus(root: root, upstream: "origin/main", ahead: 0, behind: 0)
        let failures = WorkflowPlanner.preconditionFailures([.outgoingCommits], status: status)

        XCTAssertEqual(failures, [WorkflowPrecondition.outgoingCommits.title])
    }

    func testFingerprintChangesWhenHeadOrWorkingTreeChanges() {
        let root = URL(fileURLWithPath: "/tmp/northpole-fingerprint", isDirectory: true)
        let baseline = makeStatus(root: root, head: "abc123")
        let newHead = makeStatus(root: root, head: "def456")
        let changedTree = makeStatus(root: root, entries: [makeEntry("Sources/Changed.swift")])

        XCTAssertNotEqual(
            WorkflowSnapshotFingerprint.make(baseline),
            WorkflowSnapshotFingerprint.make(newHead)
        )
        XCTAssertNotEqual(
            WorkflowSnapshotFingerprint.make(baseline),
            WorkflowSnapshotFingerprint.make(changedTree)
        )
    }

    func testFingerprintIgnoresFreshnessTimestampAndStaleMarker() {
        let root = URL(fileURLWithPath: "/tmp/northpole-freshness", isDirectory: true)
        let fresh = makeStatus(root: root, stale: false)
        let stale = makeStatus(root: root, stale: true)

        XCTAssertEqual(
            WorkflowSnapshotFingerprint.make(fresh),
            WorkflowSnapshotFingerprint.make(stale)
        )
    }

    func testFingerprintDetectsSameStatusClassWithChangedWorkingFileMetadata() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("northpole-fingerprint-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let file = root.appendingPathComponent("tracked.txt")
        try Data("alpha".utf8).write(to: file)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)],
            ofItemAtPath: file.path
        )
        let entry = makeEntry("tracked.txt")
        let before = WorkflowSnapshotFingerprint.make(makeStatus(root: root, entries: [entry]))

        try Data("bravo".utf8).write(to: file)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 1_700_000_010)],
            ofItemAtPath: file.path
        )
        let after = WorkflowSnapshotFingerprint.make(makeStatus(root: root, entries: [entry]))

        XCTAssertNotEqual(before, after)
    }

    func testPlannerRetainsStaleSnapshotMarkerForExplicitReview() throws {
        let root = URL(fileURLWithPath: "/tmp/northpole-stale", isDirectory: true)
        let status = makeStatus(root: root, stale: true)
        let recipe = WorkflowRecipe(
            name: "Inspect stale",
            summary: "Refresh and validate a stale snapshot.",
            targetFilter: .stale,
            steps: [WorkflowStep(kind: .inspectStatus, title: "Inspect", idempotent: true)]
        )

        let plan = try WorkflowPlanner.makePlan(
            recipe: recipe,
            repositories: [root],
            statuses: [root.standardizedFileURL.path: status]
        )

        XCTAssertEqual(plan.targets.count, 1)
        XCTAssertTrue(plan.targets[0].snapshotWasStale)
    }

    func testPlanSurfacesPotentialPreconditionBlockers() throws {
        let root = URL(fileURLWithPath: "/tmp/northpole-preview-blocker", isDirectory: true)
        let status = makeStatus(root: root, upstream: "origin/main", ahead: 0)
        let recipe = WorkflowRecipe(
            name: "Pre-PR",
            summary: "Requires an outgoing commit.",
            preconditions: [.outgoingCommits],
            steps: [WorkflowStep(kind: .inspectStatus, title: "Inspect", idempotent: true)]
        )

        let plan = try WorkflowPlanner.makePlan(
            recipe: recipe,
            repositories: [root],
            statuses: [root.standardizedFileURL.path: status]
        )

        XCTAssertEqual(plan.targets.first?.preconditionIssues, [
            WorkflowPrecondition.outgoingCommits.title
        ])
    }

    func testChangedRepositoryIsRejectedBeforeAnyShellStepRuns() async throws {
        let root = URL(fileURLWithPath: "/tmp/northpole-stale-preview", isDirectory: true)
        let previewStatus = makeStatus(root: root, head: "before")
        let changedStatus = makeStatus(root: root, head: "after")
        let recipe = shellRecipe()
        let plan = try WorkflowPlanner.makePlan(
            recipe: recipe,
            repositories: [root],
            statuses: [root.standardizedFileURL.path: previewStatus]
        )
        let counter = ExecutionCallCounter()
        let service = WorkflowExecutionService(
            statusProvider: FixedStatusProvider(statuses: [root.standardizedFileURL.path: changedStatus]),
            commandExecutor: CountingCommandExecutor(counter: counter)
        )

        let report = await service.run(plan: plan, overridePath: nil)

        XCTAssertEqual(report.outcomes.first?.state, .stale)
        let commandCount = await counter.count()
        XCTAssertEqual(commandCount, 0)
    }

    func testFailedPreconditionBlocksShellStep() async throws {
        let root = URL(fileURLWithPath: "/tmp/northpole-blocked", isDirectory: true)
        let status = makeStatus(root: root, upstream: "origin/main", ahead: 0)
        var recipe = shellRecipe()
        recipe.preconditions = [.outgoingCommits]
        let plan = try WorkflowPlanner.makePlan(
            recipe: recipe,
            repositories: [root],
            statuses: [root.standardizedFileURL.path: status]
        )
        let counter = ExecutionCallCounter()
        let service = WorkflowExecutionService(
            statusProvider: FixedStatusProvider(statuses: [root.standardizedFileURL.path: status]),
            commandExecutor: CountingCommandExecutor(counter: counter)
        )

        let report = await service.run(plan: plan, overridePath: nil)

        XCTAssertEqual(report.outcomes.first?.state, .blocked)
        XCTAssertTrue(report.outcomes.first?.message.contains("Preconditions not met") == true)
        let commandCount = await counter.count()
        XCTAssertEqual(commandCount, 0)
    }

    func testBatchExecutionPreservesPartialSuccess() async throws {
        let first = URL(fileURLWithPath: "/tmp/northpole-first", isDirectory: true)
        let second = URL(fileURLWithPath: "/tmp/northpole-second", isDirectory: true)
        let firstStatus = makeStatus(root: first)
        let secondStatus = makeStatus(root: second)
        var recipe = shellRecipe()
        recipe.maxConcurrency = 2
        let plan = try WorkflowPlanner.makePlan(
            recipe: recipe,
            repositories: [first, second],
            statuses: [
                first.standardizedFileURL.path: firstStatus,
                second.standardizedFileURL.path: secondStatus
            ]
        )
        let service = WorkflowExecutionService(
            statusProvider: FixedStatusProvider(statuses: [
                first.standardizedFileURL.path: firstStatus,
                second.standardizedFileURL.path: secondStatus
            ]),
            commandExecutor: PathSelectiveCommandExecutor(failingPaths: [first.standardizedFileURL.path])
        )

        let report = await service.run(plan: plan, overridePath: nil)

        XCTAssertEqual(report.completedCount, 1)
        XCTAssertEqual(report.failedCount, 1)
        XCTAssertEqual(report.outcomes.map(\.state), [.failed, .completed])
    }

    func testValidatorRejectsAnEmptyShellCommand() {
        let recipe = WorkflowRecipe(
            name: "Invalid shell workflow",
            summary: "A shell command cannot be blank.",
            impact: .localMutation,
            steps: [WorkflowStep(kind: .shellCommand, title: "Run command", command: "   ")]
        )

        XCTAssertThrowsError(try WorkflowRecipeValidator.validate(recipe)) { error in
            XCTAssertEqual(error as? WorkflowRecipeValidationError, .emptyCommand)
        }
    }

    func testValidatorRejectsUnsafeTimeoutRange() {
        let recipe = WorkflowRecipe(
            name: "Unbounded workflow",
            summary: "A command needs a bounded timeout.",
            impact: .localMutation,
            steps: [WorkflowStep(
                kind: .shellCommand,
                title: "Run command",
                command: "swift test",
                timeoutSeconds: 3
            )]
        )

        XCTAssertThrowsError(try WorkflowRecipeValidator.validate(recipe)) { error in
            XCTAssertEqual(error as? WorkflowRecipeValidationError, .invalidTimeout)
        }
    }

    func testBuiltInRecipesAreValidAndReadOnly() throws {
        XCTAssertEqual(WorkflowRecipeCatalog.builtIns.count, 4)
        for recipe in WorkflowRecipeCatalog.builtIns {
            try WorkflowRecipeValidator.validate(recipe)
            XCTAssertEqual(recipe.impact, .readOnly)
            XCTAssertFalse(recipe.containsShellCommands)
        }
    }

    func testCancellationReportsUnscheduledTargetsAsCancelled() async throws {
        let first = URL(fileURLWithPath: "/tmp/northpole-cancel-first", isDirectory: true)
        let second = URL(fileURLWithPath: "/tmp/northpole-cancel-second", isDirectory: true)
        let firstStatus = makeStatus(root: first)
        let secondStatus = makeStatus(root: second)
        var recipe = shellRecipe()
        recipe.maxConcurrency = 1
        let plan = try WorkflowPlanner.makePlan(
            recipe: recipe,
            repositories: [first, second],
            statuses: [
                first.standardizedFileURL.path: firstStatus,
                second.standardizedFileURL.path: secondStatus
            ]
        )
        let gate = ExecutionGate()
        let service = WorkflowExecutionService(
            statusProvider: FixedStatusProvider(statuses: [
                first.standardizedFileURL.path: firstStatus,
                second.standardizedFileURL.path: secondStatus
            ]),
            commandExecutor: SlowCommandExecutor(gate: gate)
        )

        let task = Task { await service.run(plan: plan, overridePath: nil) }
        await gate.waitUntilStarted()
        task.cancel()
        let report = await task.value

        XCTAssertTrue(report.wasCancelled)
        XCTAssertEqual(report.outcomes.count, 2)
        XCTAssertEqual(report.cancelledCount, 2)
    }

    func testValidatorRequiresMutationImpactForShellSteps() {
        let recipe = WorkflowRecipe(
            name: "Mislabelled shell workflow",
            summary: "A shell command cannot claim to be read-only.",
            impact: .readOnly,
            steps: [WorkflowStep(kind: .shellCommand, title: "Run", command: "touch marker")]
        )

        XCTAssertThrowsError(try WorkflowRecipeValidator.validate(recipe)) { error in
            XCTAssertEqual(error as? WorkflowRecipeValidationError, .shellStepRequiresMutationImpact)
        }
    }

    func testValidatorBoundsRepositoryConcurrency() {
        let recipe = WorkflowRecipe(
            name: "Unbounded workflow",
            summary: "A recipe cannot exceed the concurrency cap.",
            steps: [WorkflowStep(kind: .inspectStatus, title: "Inspect", idempotent: true)],
            maxConcurrency: 5
        )

        XCTAssertThrowsError(try WorkflowRecipeValidator.validate(recipe)) { error in
            XCTAssertEqual(error as? WorkflowRecipeValidationError, .invalidConcurrency)
        }
    }

    private func shellRecipe() -> WorkflowRecipe {
        WorkflowRecipe(
            name: "Test recipe",
            summary: "Runs a controlled test command.",
            impact: .localMutation,
            steps: [
                WorkflowStep(
                    kind: .shellCommand,
                    title: "Run test command",
                    command: "printf test",
                    timeoutSeconds: 30
                )
            ]
        )
    }

    private func makeStatus(
        root: URL,
        branch: String? = "main",
        head: String = "abc123",
        upstream: String? = "origin/main",
        ahead: Int = 0,
        behind: Int = 0,
        entries: [GitEntry] = [],
        stale: Bool = false
    ) -> GitStatus {
        GitStatus(
            root: root,
            repoName: root.lastPathComponent,
            branch: branch,
            shortHead: head,
            upstream: upstream,
            ahead: ahead,
            behind: behind,
            entries: entries,
            snapshotUpdatedAt: Date(),
            snapshotIsStale: stale,
            snapshotError: stale ? "Test fixture stale snapshot" : nil
        )
    }

    private func makeEntry(_ path: String, conflicted: Bool = false) -> GitEntry {
        GitEntry(
            path: path,
            index: .modified,
            worktree: nil,
            isUntracked: false,
            isConflicted: conflicted,
            isUnpushed: false,
            modifiedDate: nil
        )
    }
}

private struct FixedStatusProvider: WorkflowStatusProviding {
    let statuses: [String: GitStatus]

    func status(for root: URL, overridePath: String?) async throws -> GitStatus? {
        statuses[root.standardizedFileURL.path]
    }
}

private actor ExecutionCallCounter {
    private var value = 0

    func increment() {
        value += 1
    }

    func count() -> Int {
        value
    }
}

private struct CountingCommandExecutor: WorkflowCommandExecuting {
    let counter: ExecutionCallCounter

    func execute(command: String, in root: URL, timeoutSeconds: Int) async throws -> WorkflowCommandResult {
        await counter.increment()
        return WorkflowCommandResult(output: "executed", exitCode: 0, duration: 0.01, timedOut: false)
    }
}

private struct PathSelectiveCommandExecutor: WorkflowCommandExecuting {
    let failingPaths: Set<String>

    func execute(command: String, in root: URL, timeoutSeconds: Int) async throws -> WorkflowCommandResult {
        let failed = failingPaths.contains(root.standardizedFileURL.path)
        return WorkflowCommandResult(
            output: failed ? "controlled failure" : "success",
            exitCode: failed ? 1 : 0,
            duration: 0.01,
            timedOut: false
        )
    }
}


private actor ExecutionGate {
    private var hasStarted = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func markStarted() {
        hasStarted = true
        let pending = waiters
        waiters.removeAll()
        pending.forEach { $0.resume() }
    }

    func waitUntilStarted() async {
        if hasStarted { return }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }
}

private struct SlowCommandExecutor: WorkflowCommandExecuting {
    let gate: ExecutionGate

    func execute(command: String, in root: URL, timeoutSeconds: Int) async throws -> WorkflowCommandResult {
        await gate.markStarted()
        try await Task.sleep(nanoseconds: 60_000_000_000)
        return WorkflowCommandResult(output: "unexpected finish", exitCode: 0, duration: 60, timedOut: false)
    }
}
