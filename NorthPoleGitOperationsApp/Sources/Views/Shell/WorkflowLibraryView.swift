import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct WorkflowLibraryView: View {
    let repositories: [URL]
    let statuses: [String: GitStatus]
    let onRefresh: () async -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var recipes = WorkflowRecipeCatalog.builtIns + WorkflowRecipeLibraryStore.loadCustom()
    @State private var selectedRecipeID: UUID? = WorkflowRecipeCatalog.workspaceAuditID
    @State private var editingRecipe: WorkflowRecipe?
    @State private var pendingPlan: WorkflowPlan?
    @State private var notice: String?
    @State private var errorMessage: String?
    @State private var recentRuns: [WorkflowRunHistoryRecord] = []

    private var customRecipes: [WorkflowRecipe] {
        recipes.filter { !WorkflowRecipeCatalog.builtInIDs.contains($0.id) }
    }

    private var selectedRecipe: WorkflowRecipe? {
        recipes.first { $0.id == selectedRecipeID }
    }

    var body: some View {
        HStack(spacing: 0) {
            librarySidebar
                .frame(width: 278)
            Divider()
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color.canvasBackground)
        .frame(minWidth: 900, minHeight: 650)
        .task { await reloadHistory() }
        .sheet(item: $pendingPlan) { plan in
            WorkflowPlanReviewSheet(plan: plan, onRefresh: onRefresh, onRunFinished: reloadHistory)
        }
        .alert("Workflow library", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private var librarySidebar: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Workflows")
                    .font(.system(size: 19, weight: .semibold))
                Spacer()
                Button {
                    addRecipe()
                } label: {
                    Image(systemName: "plus")
                }
                .buttonStyle(.borderless)
                .help("Create a workflow recipe")
                .accessibilityLabel("Create workflow recipe")
            }
            HStack(spacing: 8) {
                Button("Import") { importRecipes() }
                    .buttonStyle(.borderless)
                Button("Export") { exportSelectedRecipe() }
                    .buttonStyle(.borderless)
                    .disabled(selectedRecipe == nil)
            }
            .font(.caption.weight(.medium))
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 5) {
                    sectionLabel("BUILT IN")
                    ForEach(WorkflowRecipeCatalog.builtIns) { recipe in
                        recipeRow(recipe)
                    }
                    if !customRecipes.isEmpty {
                        sectionLabel("YOUR RECIPES")
                        ForEach(customRecipes) { recipe in
                            recipeRow(recipe)
                        }
                    }
                }
            }
            Spacer(minLength: 0)
            Text("\(customRecipes.count) saved recipes · stored on this Mac")
                .font(.caption2)
                .foregroundStyle(Color.textSecondary)
        }
        .padding(17)
        .background(Color.cardBackground)
        .sheet(item: $editingRecipe) { recipe in
            WorkflowRecipeEditorSheet(recipe: recipe, onSave: saveRecipe)
        }
    }

    private var detail: some View {
        Group {
            if let recipe = selectedRecipe {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: recipe.containsShellCommands ? "terminal" : "checklist")
                                .font(.system(size: 25, weight: .semibold))
                                .foregroundStyle(Color.themeAccent)
                                .frame(width: 48, height: 48)
                                .background(Color.searchAddressBackground, in: RoundedRectangle(cornerRadius: 13))
                            VStack(alignment: .leading, spacing: 4) {
                                Text(recipe.name)
                                    .font(.system(size: 23, weight: .bold))
                                Text(recipe.summary.isEmpty ? "No description supplied." : recipe.summary)
                                    .font(.callout)
                                    .foregroundStyle(Color.textSecondary)
                            }
                            Spacer()
                            impactLabel(recipe.impact)
                        }
                        Divider()
                        sectionHeading("Execution scope", subtitle: "Every target is listed in the review before any command runs.")
                        detailRow("Target filter", recipe.targetFilter.title, icon: "line.3.horizontal.decrease.circle")
                        detailRow("Repository concurrency", "\(min(4, max(1, recipe.maxConcurrency))) at a time", icon: "arrow.left.arrow.right")
                        detailRow("Steps", "\(recipe.steps.count) ordered steps", icon: "list.number")
                        if !recipe.preconditions.isEmpty {
                            sectionHeading("Preconditions", subtitle: "A repository that does not satisfy every requirement is blocked before its first step.")
                            ForEach(recipe.preconditions, id: \.self) { requirement in
                                Label(requirement.title, systemImage: "checkmark.circle")
                                    .font(.callout)
                                    .foregroundStyle(Color.textPrimary)
                            }
                        }
                        sectionHeading("Recipe steps", subtitle: "Steps run in order within each repository.")
                        ForEach(Array(recipe.steps.enumerated()), id: \.element.id) { index, step in
                            stepCard(step, index: index)
                        }
                        if recipe.containsShellCommands {
                            Label("Shell commands are powerful. Their actual effects depend on the script and may include local writes or network activity.", systemImage: "exclamationmark.triangle")
                                .font(.caption)
                                .foregroundStyle(Color.orange)
                                .padding(11)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.searchAddressBackground, in: RoundedRectangle(cornerRadius: 10))
                        }
                        if let notice {
                            Label(notice, systemImage: "checkmark.circle")
                                .font(.caption)
                                .foregroundStyle(Color.textSecondary)
                        }
                        HStack {
                            sectionHeading("Recent runs", subtitle: "Stored locally. Command text, output and absolute paths are not retained.")
                            Spacer()
                            Button("Clear") {
                                Task {
                                    do {
                                        try await WorkflowRunHistoryStore.shared.clear()
                                        await reloadHistory()
                                    } catch {
                                        errorMessage = "Could not clear workflow history: \(error.localizedDescription)"
                                    }
                                }
                            }
                            .buttonStyle(.borderless)
                            .disabled(recentRuns.isEmpty)
                        }
                        if recentRuns.isEmpty {
                            Label("No workflow runs recorded yet.", systemImage: "clock")
                                .font(.caption)
                                .foregroundStyle(Color.textSecondary)
                        } else {
                            ForEach(recentRuns.prefix(8)) { run in
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack {
                                        Text(run.recipeName).font(.callout.weight(.semibold))
                                        Spacer()
                                        Text(run.finishedAt, style: .relative)
                                            .font(.caption2).foregroundStyle(Color.textSecondary)
                                    }
                                    HStack(spacing: 12) {
                                        Label("\(run.completedCount) completed", systemImage: "checkmark.circle")
                                        Label("\(run.failedCount) failed", systemImage: "xmark.circle")
                                        Label("\(run.blockedCount) blocked", systemImage: "exclamationmark.circle")
                                        if run.cancelledCount > 0 {
                                            Label("\(run.cancelledCount) cancelled", systemImage: "stop.circle")
                                        }
                                    }
                                    .font(.caption2)
                                    .foregroundStyle(Color.textSecondary)
                                    ForEach(run.targets.prefix(6)) { target in
                                        HStack(spacing: 7) {
                                            Image(systemName: target.state == .completed ? "checkmark.circle.fill" :
                                                    target.state == .failed ? "xmark.circle.fill" :
                                                    target.state == .cancelled ? "stop.circle" : "exclamationmark.circle")
                                                .foregroundStyle(target.state == .completed ? Color.green : Color.orange)
                                            Text(target.repositoryName).font(.caption.weight(.medium))
                                            Spacer()
                                            Text(target.state.rawValue.capitalized)
                                                .font(.caption2).foregroundStyle(Color.textSecondary)
                                        }
                                        .help(target.message)
                                    }
                                    if run.targets.count > 6 {
                                        Text("+\(run.targets.count - 6) more repositories")
                                            .font(.caption2).foregroundStyle(Color.textSecondary)
                                    }
                                }
                                .padding(11)
                                .background(Color.searchAddressBackground, in: RoundedRectangle(cornerRadius: 9))
                            }
                        }
                        HStack(spacing: 9) {
                            Button {
                                preview(recipe)
                            } label: {
                                Label("Preview targets", systemImage: "list.bullet.rectangle")
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(repositories.isEmpty)
                            if WorkflowRecipeCatalog.builtInIDs.contains(recipe.id) {
                                Button("Duplicate to customize") { duplicate(recipe) }
                                    .buttonStyle(.bordered)
                            } else {
                                Button("Edit recipe") { editingRecipe = recipe }
                                    .buttonStyle(.bordered)
                                Button("Duplicate") { duplicate(recipe) }
                                    .buttonStyle(.bordered)
                                Button(role: .destructive) { delete(recipe) } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.bordered)
                                .help("Delete recipe")
                            }
                        }
                        .padding(.top, 4)
                    }
                    .padding(26)
                    .frame(maxWidth: 820, alignment: .leading)
                }
            } else {
                ContentUnavailableView("Select a workflow", systemImage: "checklist", description: Text("Choose a built-in recipe or create one of your own."))
            }
        }
    }

    private func recipeRow(_ recipe: WorkflowRecipe) -> some View {
        let selected = selectedRecipeID == recipe.id
        return Button {
            selectedRecipeID = recipe.id
            notice = nil
        } label: {
            HStack(spacing: 9) {
                Image(systemName: recipe.containsShellCommands ? "terminal" : "checklist")
                    .foregroundStyle(selected ? Color.themeAccent : Color.textSecondary)
                    .frame(width: 19)
                VStack(alignment: .leading, spacing: 3) {
                    Text(recipe.name)
                        .font(.callout.weight(selected ? .semibold : .medium))
                        .foregroundStyle(Color.textPrimary)
                        .lineLimit(1)
                    Text("\(recipe.targetFilter.title) · \(recipe.impact.title)")
                        .font(.caption2)
                        .foregroundStyle(Color.textSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 9)
            .background(selected ? Color.cardSelected : Color.clear, in: RoundedRectangle(cornerRadius: 9))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func sectionLabel(_ title: String) -> some View {
        Text(title)
            .font(.caption2.weight(.bold))
            .tracking(0.7)
            .foregroundStyle(Color.textSecondary)
            .padding(.top, 9)
            .padding(.bottom, 3)
    }

    private func sectionHeading(_ title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 15, weight: .semibold))
            Text(subtitle).font(.caption).foregroundStyle(Color.textSecondary)
        }
    }

    private func detailRow(_ title: String, _ value: String, icon: String) -> some View {
        HStack(spacing: 9) {
            Image(systemName: icon).foregroundStyle(Color.textSecondary).frame(width: 18)
            Text(title).font(.callout).foregroundStyle(Color.textSecondary)
            Spacer()
            Text(value).font(.callout.weight(.medium)).foregroundStyle(Color.textPrimary)
        }
    }

    private func stepCard(_ step: WorkflowStep, index: Int) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("\(index + 1). \(step.title)")
                    .font(.callout.weight(.semibold))
                Spacer()
                Text(step.kind.title)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(Color.textSecondary)
            }
            if step.kind == .shellCommand {
                Text(step.command)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(Color.searchAddressBackground, in: RoundedRectangle(cornerRadius: 8))
                HStack(spacing: 12) {
                    Label("Timeout \(step.timeoutSeconds)s", systemImage: "timer")
                    Label(step.idempotent ? "Marked idempotent" : "Not retry-safe", systemImage: "arrow.clockwise")
                }
                .font(.caption2)
                .foregroundStyle(Color.textSecondary)
            }
        }
        .padding(12)
        .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.outline.opacity(0.75)))
    }

    private func impactLabel(_ impact: WorkflowImpact) -> some View {
        Text(impact.title.uppercased())
            .font(.caption2.weight(.bold))
            .tracking(0.5)
            .foregroundStyle(impact == .readOnly ? Color.green : Color.orange)
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(Color.searchAddressBackground, in: Capsule())
    }

    private func reloadHistory() async {
        do {
            recentRuns = try await WorkflowRunHistoryStore.shared.recentRecords()
            errorMessage = nil
        } catch {
            errorMessage = "Could not load workflow history: \(error.localizedDescription)"
        }
    }

    private func addRecipe() {
        let recipe = WorkflowRecipe(
            name: "New workflow",
            summary: "Describe what this workflow checks or changes.",
            targetFilter: .all,
            impact: .localMutation,
            steps: [
                WorkflowStep(kind: .inspectStatus, title: "Inspect repository state", idempotent: true),
                WorkflowStep(kind: .shellCommand, title: "Run reviewed command", command: "", timeoutSeconds: 120),
                WorkflowStep(kind: .summary, title: "Summarize result", idempotent: true)
            ]
        )
        editingRecipe = recipe
    }

    private func duplicate(_ recipe: WorkflowRecipe) {
        var copy = recipe
        copy.id = UUID()
        copy.name = recipe.name + " copy"
        copy.steps = recipe.steps.map { step in
            var updated = step
            updated.id = UUID()
            return updated
        }
        editingRecipe = copy
    }

    private func saveRecipe(_ recipe: WorkflowRecipe) {
        var updated = recipes.filter { $0.id != recipe.id }
        updated.append(recipe)
        persist(updated)
        selectedRecipeID = recipe.id
        notice = "Recipe saved locally."
    }

    private func delete(_ recipe: WorkflowRecipe) {
        persist(recipes.filter { $0.id != recipe.id })
        selectedRecipeID = WorkflowRecipeCatalog.workspaceAuditID
        notice = "Recipe deleted."
    }

    private func persist(_ updated: [WorkflowRecipe]) {
        let custom = updated.filter { !WorkflowRecipeCatalog.builtInIDs.contains($0.id) }
        do {
            try WorkflowRecipeLibraryStore.saveCustom(custom)
            recipes = WorkflowRecipeCatalog.builtIns + custom
            notice = nil
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func preview(_ recipe: WorkflowRecipe) {
        do {
            pendingPlan = try WorkflowPlanner.makePlan(
                recipe: recipe,
                repositories: repositories,
                statuses: statuses
            )
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func importRecipes() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.title = "Import NorthPole workflow recipes"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let imported = try WorkflowRecipeLibraryStore.importRecipes(from: url)
            let merged = customRecipes + imported
            try WorkflowRecipeLibraryStore.saveCustom(merged)
            recipes = WorkflowRecipeCatalog.builtIns + merged
            selectedRecipeID = imported.first?.id
            notice = "Imported \(imported.count) recipe(s)."
            errorMessage = nil
        } catch {
            errorMessage = "Import failed: \(error.localizedDescription)"
        }
    }

    private func exportSelectedRecipe() {
        guard let recipe = selectedRecipe else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = recipe.name.replacingOccurrences(of: "/", with: "-") + ".northpole-workflow.json"
        panel.title = "Export workflow recipe"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try WorkflowRecipeLibraryStore.exportRecipes([recipe], to: url)
            notice = "Recipe exported. The file contains its steps and commands, but no repository contents or credentials."
            errorMessage = nil
        } catch {
            errorMessage = "Export failed: \(error.localizedDescription)"
        }
    }
}

@MainActor
private struct WorkflowRecipeEditorSheet: View {
    let recipe: WorkflowRecipe
    let onSave: (WorkflowRecipe) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var summary: String
    @State private var targetFilter: WorkflowTargetFilter
    @State private var impact: WorkflowImpact
    @State private var preconditions: Set<WorkflowPrecondition>
    @State private var command: String
    @State private var timeoutSeconds: Int
    @State private var continueOnFailure: Bool
    @State private var idempotent: Bool
    @State private var maxConcurrency: Int
    @State private var validationError: String?

    init(recipe: WorkflowRecipe, onSave: @escaping (WorkflowRecipe) -> Void) {
        self.recipe = recipe
        self.onSave = onSave
        _name = State(initialValue: recipe.name)
        _summary = State(initialValue: recipe.summary)
        _targetFilter = State(initialValue: recipe.targetFilter)
        _impact = State(initialValue: recipe.impact)
        _preconditions = State(initialValue: Set(recipe.preconditions))
        let shell = recipe.steps.first { $0.kind == .shellCommand }
        _command = State(initialValue: shell?.command ?? "")
        _timeoutSeconds = State(initialValue: shell?.timeoutSeconds ?? 120)
        _continueOnFailure = State(initialValue: shell?.continueOnFailure ?? false)
        _idempotent = State(initialValue: shell?.idempotent ?? false)
        _maxConcurrency = State(initialValue: recipe.maxConcurrency)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Text("Edit workflow recipe").font(.system(size: 20, weight: .semibold))
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save recipe", action: save).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
            Form {
                TextField("Name", text: $name)
                TextField("Description", text: $summary, axis: .vertical)
                    .lineLimit(2...4)
                Picker("Target repositories", selection: $targetFilter) {
                    ForEach(WorkflowTargetFilter.allCases) { filter in
                        Text(filter.title).tag(filter)
                    }
                }
                Picker("Impact", selection: $impact) {
                    ForEach(WorkflowImpact.allCases) { level in
                        Text(level.title).tag(level)
                    }
                }
                Stepper("Repository concurrency: \(maxConcurrency)", value: $maxConcurrency, in: 1...4)
            }
            Divider()
            Text("Preconditions").font(.headline)
            Text("Every selected requirement is checked again immediately before the workflow runs.")
                .font(.caption).foregroundStyle(Color.textSecondary)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 8) {
                ForEach(WorkflowPrecondition.allCases) { requirement in
                    Toggle(requirement.title, isOn: Binding(
                        get: { preconditions.contains(requirement) },
                        set: { enabled in
                            if enabled { preconditions.insert(requirement) }
                            else { preconditions.remove(requirement) }
                        }
                    ))
                    .font(.caption)
                }
            }
            Divider()
            HStack {
                Text("Shell command").font(.headline)
                Spacer()
                Text("Optional · runs from each repository root")
                    .font(.caption).foregroundStyle(Color.textSecondary)
            }
            TextEditor(text: $command)
                .font(.system(.body, design: .monospaced))
                .frame(minHeight: 130)
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.outline))
            HStack {
                Stepper("Timeout: \(timeoutSeconds)s", value: $timeoutSeconds, in: 5...900, step: 15)
                Spacer()
                Toggle("Continue after failure", isOn: $continueOnFailure)
                Toggle("Idempotent step", isOn: $idempotent)
            }
            .font(.caption)
            Label("Shell commands can modify files or contact remotes. The impact level is a declaration, not a sandbox; inspect the command and target list before every run.", systemImage: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(Color.orange)
            if let validationError {
                Text(validationError).font(.caption).foregroundStyle(Color.red)
            }
        }
        .padding(22)
        .frame(width: 760, height: 690)
    }

    private func save() {
        let trimmedCommand = command.trimmingCharacters(in: .whitespacesAndNewlines)
        var steps = [
            WorkflowStep(kind: .inspectStatus, title: "Inspect repository state", idempotent: true)
        ]
        if !trimmedCommand.isEmpty {
            steps.append(WorkflowStep(
                kind: .shellCommand,
                title: "Run reviewed command",
                command: trimmedCommand,
                timeoutSeconds: timeoutSeconds,
                continueOnFailure: continueOnFailure,
                idempotent: idempotent
            ))
        }
        steps.append(WorkflowStep(kind: .summary, title: "Summarize result", idempotent: true))

        var updated = recipe
        updated.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.summary = summary
        updated.targetFilter = targetFilter
        updated.impact = trimmedCommand.isEmpty ? .readOnly : (impact == .readOnly ? .localMutation : impact)
        updated.preconditions = WorkflowPrecondition.allCases.filter { preconditions.contains($0) }
        updated.steps = steps
        updated.maxConcurrency = maxConcurrency

        do {
            try WorkflowRecipeValidator.validate(updated)
            onSave(updated)
            dismiss()
        } catch {
            validationError = error.localizedDescription
        }
    }
}

@MainActor
@MainActor
private struct WorkflowPlanReviewSheet: View {
    let plan: WorkflowPlan
    let onRefresh: () async -> Void
    let onRunFinished: () async -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var isRunning = false
    @State private var executionTask: Task<Void, Never>?
    @State private var progress: WorkflowProgressEvent?
    @State private var report: WorkflowExecutionReport?
    @State private var historyWarning: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "list.bullet.rectangle")
                    .font(.system(size: 25))
                    .foregroundStyle(Color.themeAccent)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Review workflow plan").font(.system(size: 21, weight: .semibold))
                    Text(plan.recipe.name).font(.callout).foregroundStyle(Color.textSecondary)
                }
                Spacer()
                impactBadge
            }
            .padding(.bottom, 16)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    planSummary
                    sectionTitle("Targets · \(plan.targets.count)")
                    if plan.targets.isEmpty {
                        Label("No repositories match this recipe and have a status snapshot.", systemImage: "info.circle")
                            .foregroundStyle(Color.textSecondary)
                    }
                    ForEach(plan.targets) { target in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(target.name).font(.callout.weight(.semibold))
                            Text(target.displayPath).font(.caption2).foregroundStyle(Color.textSecondary).textSelection(.enabled)
                            Text(target.snapshotSummary).font(.caption).foregroundStyle(Color.textSecondary)
                            if !target.preconditionIssues.isEmpty {
                                Label("Potential blockers: " + target.preconditionIssues.joined(separator: ", "), systemImage: "exclamationmark.triangle")
                                    .font(.caption)
                                    .foregroundStyle(Color.orange)
                            }
                            Text("Snapshot updated \(target.snapshotUpdatedAt, style: .relative) ago")
                                .font(.caption2).foregroundStyle(Color.textSecondary)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.searchAddressBackground, in: RoundedRectangle(cornerRadius: 9))
                    }
                    if !plan.excludedRepositories.isEmpty {
                        sectionTitle("Not included · \(plan.excludedRepositories.count)")
                        ForEach(Array(plan.excludedRepositories.enumerated()), id: \.offset) { _, reason in
                            Label(reason, systemImage: "minus.circle")
                                .font(.caption)
                                .foregroundStyle(Color.textSecondary)
                        }
                    }
                    sectionTitle("Ordered steps")
                    ForEach(Array(plan.recipe.steps.enumerated()), id: \.element.id) { index, step in
                        VStack(alignment: .leading, spacing: 5) {
                            Text("\(index + 1). \(step.title)").font(.callout.weight(.medium))
                            Text(step.kind.title).font(.caption2).foregroundStyle(Color.textSecondary)
                            if step.kind == .shellCommand {
                                Text(step.command)
                                    .font(.system(.caption, design: .monospaced))
                                    .textSelection(.enabled)
                                    .padding(9)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: 7))
                            }
                        }
                        .padding(10)
                        .background(Color.searchAddressBackground, in: RoundedRectangle(cornerRadius: 9))
                    }
                    if let progress {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("Finished \(progress.completedTargets) of \(progress.totalTargets) · last: \(progress.repositoryName)")
                                .font(.caption).foregroundStyle(Color.textSecondary)
                        }
                    }
                    if let report { reportView(report) }
                    if let historyWarning {
                        Text(historyWarning).font(.caption).foregroundStyle(Color.orange)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider().padding(.top, 12)
            HStack {
                Button("Close") { dismiss() }
                    .disabled(isRunning)
                Spacer()
                if isRunning {
                    Button("Stop after active steps", role: .cancel) {
                        executionTask?.cancel()
                    }
                    .disabled(executionTask == nil)
                } else if report == nil {
                    Button("Run reviewed plan", action: start)
                        .buttonStyle(.borderedProminent)
                        .disabled(plan.targets.isEmpty)
                } else {
                    Button("Run another preview") {
                        Task { await onRefresh(); dismiss() }
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .padding(.top, 12)
        }
        .padding(22)
        .frame(minWidth: 820, minHeight: 700)
        .interactiveDismissDisabled(isRunning)
    }

    private var impactBadge: some View {
        Text(plan.recipe.impact.title.uppercased())
            .font(.caption2.weight(.bold))
            .foregroundStyle(plan.recipe.impact == .readOnly ? Color.green : Color.orange)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.searchAddressBackground, in: Capsule())
    }

    private var planSummary: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(plan.recipe.impact.warning)
                .font(.callout.weight(.medium))
            Text(plan.recipe.impact.explanation)
                .font(.caption).foregroundStyle(Color.textSecondary)
            Text("Repositories execute with at most \(plan.maxConcurrency) running at once. Each target's Git state is refreshed and compared with this preview immediately before its first step.")
                .font(.caption).foregroundStyle(Color.textSecondary)
            if plan.recipe.containsShellCommands {
                Label("Commands run locally with the repository root as their working directory. NorthPole does not sandbox shell commands.", systemImage: "terminal")
                    .font(.caption)
                    .foregroundStyle(Color.orange)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.searchAddressBackground, in: RoundedRectangle(cornerRadius: 10))
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title).font(.headline).padding(.top, 3)
    }

    @ViewBuilder
    private func reportView(_ report: WorkflowExecutionReport) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle(report.wasCancelled ? "Stopped results" : "Execution results")
            HStack(spacing: 14) {
                resultCount("Completed", report.completedCount)
                resultCount("Failed", report.failedCount)
                resultCount("Blocked", report.blockedCount)
                resultCount("Cancelled", report.cancelledCount)
            }
            ForEach(report.outcomes) { outcome in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Image(systemName: outcome.state == .completed ? "checkmark.circle.fill" :
                                outcome.state == .failed ? "xmark.circle.fill" :
                                outcome.state == .stale ? "arrow.clockwise.circle" :
                                outcome.state == .cancelled ? "stop.circle" : "exclamationmark.circle")
                            .foregroundStyle(outcome.state == .completed ? Color.green : Color.orange)
                        Text(outcome.repositoryName).font(.callout.weight(.semibold))
                        Spacer()
                        Text(outcome.state.rawValue.capitalized)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color.textSecondary)
                    }
                    Text(outcome.message).font(.caption).foregroundStyle(Color.textSecondary)
                    ForEach(outcome.steps) { step in
                        VStack(alignment: .leading, spacing: 3) {
                            Label(step.title, systemImage: step.succeeded ? "checkmark" : "xmark")
                                .font(.caption.weight(.medium))
                            if !step.output.isEmpty {
                                Text(step.output)
                                    .font(.system(.caption2, design: .monospaced))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(7)
                                    .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: 6))
                            }
                        }
                    }
                    if outcome.isRetryCandidate {
                        Text("Failed steps are marked idempotent. Refresh and create a new preview before retrying; no mutation is replayed automatically.")
                            .font(.caption2).foregroundStyle(Color.textSecondary)
                    }
                }
                .padding(10)
                .background(Color.searchAddressBackground, in: RoundedRectangle(cornerRadius: 9))
            }
        }
    }

    private func resultCount(_ title: String, _ count: Int) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(count.formatted()).font(.system(size: 18, weight: .semibold)).monospacedDigit()
            Text(title).font(.caption2).foregroundStyle(Color.textSecondary)
        }
    }

    private func start() {
        guard !isRunning, !plan.targets.isEmpty else { return }
        isRunning = true
        progress = nil
        executionTask = Task {
            let startedAt = Date()
            let service = WorkflowExecutionService()
            let result = await service.run(
                plan: plan,
                overridePath: UserDefaults.standard.string(forKey: "rbwm.gitPathOverride"),
                onProgress: { event in
                    Task { @MainActor in self.progress = event }
                }
            )
            report = result
            isRunning = false
            executionTask = nil

            do {
                try await WorkflowRunHistoryStore.shared.record(
                    recipe: plan.recipe,
                    report: result,
                    startedAt: startedAt
                )
            } catch {
                historyWarning = "The workflow finished, but its detailed local run history could not be saved."
            }
            do {
                try await ActivityLog.shared.record(
                    .gitWorkflow,
                    "Ran structured repository workflow",
                    details: "\(result.completedCount) completed · \(result.failedCount) failed · \(result.blockedCount) blocked · \(result.cancelledCount) cancelled"
                )
            } catch {
                historyWarning = "The workflow finished, but its local activity entry could not be saved."
            }
            await onRunFinished()
            await onRefresh()
        }
    }
}
