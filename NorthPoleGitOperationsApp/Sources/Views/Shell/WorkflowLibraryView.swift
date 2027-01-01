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
    @State private var recipeRevisions = WorkflowRecipeVersionStore.allRevisions()
    @State private var disabledRecipeIDs = WorkflowRecipeLibraryStore.disabledRecipeIDs()
    @State private var selectedHistoryRun: WorkflowRunHistoryRecord?
    @State private var searchText = ""

    private var customRecipes: [WorkflowRecipe] {
        recipes.filter { !WorkflowRecipeCatalog.builtInIDs.contains($0.id) }
    }

    private var filteredBuiltInRecipes: [WorkflowRecipe] {
        WorkflowRecipeCatalog.builtIns.filter(matchesSearch)
    }

    private var filteredCustomRecipes: [WorkflowRecipe] {
        customRecipes.filter(matchesSearch)
    }

    private func matchesSearch(_ recipe: WorkflowRecipe) -> Bool {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return true }
        let searchable = [
            recipe.name,
            recipe.summary,
            recipe.impact.title,
            recipe.targetFilter.title,
            recipe.steps.map(\.command).joined(separator: " "),
            recipe.inputs.map { "\($0.key) \($0.label)" }.joined(separator: " ")
        ].joined(separator: " ")
        return searchable.localizedCaseInsensitiveContains(query)
    }

    private var selectedRecipe: WorkflowRecipe? {
        recipes.first { $0.id == selectedRecipeID }
    }

    private var selectedRecipeRevisions: [WorkflowRecipeRevision] {
        recipeRevisions
            .filter { $0.recipeID == selectedRecipeID }
            .sorted { $0.version > $1.version }
    }

    private var selectedRecipeLatestRun: WorkflowRunHistoryRecord? {
        recentRuns.first { $0.recipeID == selectedRecipeID }
    }

    private func isEnabled(_ recipe: WorkflowRecipe) -> Bool {
        !disabledRecipeIDs.contains(recipe.id)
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
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(Color.textSecondary)
                TextField("Search workflows", text: $searchText)
                    .textFieldStyle(.plain)
                    .accessibilityIdentifier("northpole.workflowLibrary.search")
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(Color.textSecondary)
                    }
                    .buttonStyle(.plain)
                    .help("Clear workflow search")
                }
            }
            .padding(9)
            .background(Color.searchAddressBackground, in: RoundedRectangle(cornerRadius: 9))
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 5) {
                    if !filteredBuiltInRecipes.isEmpty {
                        sectionLabel("BUILT IN")
                        ForEach(filteredBuiltInRecipes) { recipe in
                            recipeRow(recipe)
                        }
                    }
                    if !filteredCustomRecipes.isEmpty {
                        sectionLabel("YOUR RECIPES")
                        ForEach(filteredCustomRecipes) { recipe in
                            recipeRow(recipe)
                        }
                    }
                    if filteredBuiltInRecipes.isEmpty && filteredCustomRecipes.isEmpty {
                        ContentUnavailableView.search(text: searchText)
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
                            VStack(alignment: .trailing, spacing: 6) {
                                impactLabel(recipe.impact)
                                Text(isEnabled(recipe) ? "ENABLED" : "DISABLED")
                                    .font(.caption2.weight(.bold))
                                    .tracking(0.5)
                                    .foregroundStyle(isEnabled(recipe) ? Color.statusSuccess : Color.secondary)
                            }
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
                        if !recipe.inputs.isEmpty {
                            sectionHeading("Named inputs", subtitle: "Values are passed to scripts as environment variables, never inserted into command text.")
                            ForEach(recipe.inputs) { input in
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack {
                                        Text(input.label).font(.callout.weight(.medium))
                                        Spacer()
                                        Text(input.isRequired ? "Required" : "Optional")
                                            .font(.caption2).foregroundStyle(Color.textSecondary)
                                    }
                                    Text(input.environmentKey)
                                        .font(.system(.caption, design: .monospaced))
                                        .foregroundStyle(Color.themeAccent)
                                    if !input.defaultValue.isEmpty {
                                        Text("Default: " + input.defaultValue)
                                            .font(.caption).foregroundStyle(Color.textSecondary)
                                    }
                                }
                                .padding(9)
                                .background(Color.searchAddressBackground, in: RoundedRectangle(cornerRadius: 8))
                            }
                        }
                        sectionHeading("Recipe steps", subtitle: "Steps run in order within each repository.")
                        ForEach(Array(recipe.steps.enumerated()), id: \.element.id) { index, step in
                            stepCard(step, index: index)
                        }
                        if !WorkflowRecipeCatalog.builtInIDs.contains(recipe.id) {
                            sectionHeading("Version history", subtitle: "Previous saved definitions stay on this Mac. Restoring creates another version rather than erasing history.")
                            if selectedRecipeRevisions.isEmpty {
                                Text("A previous version will appear here after the next edit.")
                                    .font(.caption).foregroundStyle(Color.textSecondary)
                            } else {
                                ForEach(selectedRecipeRevisions) { revision in
                                    HStack(spacing: 10) {
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text("Version \(revision.version)")
                                                .font(.callout.weight(.semibold))
                                            Text(revision.savedAt, style: .date)
                                                .font(.caption2).foregroundStyle(Color.textSecondary)
                                            Text(revision.recipe.summary)
                                                .font(.caption).foregroundStyle(Color.textSecondary).lineLimit(2)
                                        }
                                        Spacer()
                                        Button("Restore") { restore(revision) }
                                            .buttonStyle(.bordered)
                                    }
                                    .padding(10)
                                    .background(Color.searchAddressBackground, in: RoundedRectangle(cornerRadius: 9))
                                }
                            }
                        }
                        if let latestRun = selectedRecipeLatestRun {
                            sectionHeading("Latest run", subtitle: latestRun.finishedAt.formatted(date: .abbreviated, time: .shortened))
                            HStack(spacing: 12) {
                                Label("\(latestRun.completedCount) completed", systemImage: "checkmark.circle")
                                Label("\(latestRun.failedCount) failed", systemImage: "xmark.circle")
                                Label("\(latestRun.blockedCount) blocked", systemImage: "exclamationmark.circle")
                                Spacer()
                                Button("Inspect") { selectedHistoryRun = latestRun }
                                    .buttonStyle(.borderless)
                            }
                            .font(.caption)
                        }
                        if recipe.containsShellCommands {
                            Label("Shell commands are powerful. Their actual effects depend on the script and may include local writes or network activity.", systemImage: "exclamationmark.triangle")
                                .font(.caption)
                                .foregroundStyle(Color.statusWarning)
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
                                Button {
                                    selectedHistoryRun = run
                                } label: {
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
                                                .foregroundStyle(target.state == .completed ? Color.statusSuccess : Color.statusWarning)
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
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        HStack(spacing: 9) {
                            Button {
                                preview(recipe)
                            } label: {
                                Label("Preview targets", systemImage: "list.bullet.rectangle")
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(repositories.isEmpty || !isEnabled(recipe))
                            Button(isEnabled(recipe) ? "Disable recipe" : "Enable recipe") {
                                setEnabled(!isEnabled(recipe), for: recipe)
                            }
                            .buttonStyle(.bordered)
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
        .sheet(item: $selectedHistoryRun) { run in
            WorkflowRunHistoryDetailSheet(run: run)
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
                    Text("\(recipe.targetFilter.title) · \(recipe.impact.title)\(isEnabled(recipe) ? "" : " · Disabled")")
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
            .foregroundStyle(impact == .readOnly ? Color.statusSuccess : Color.statusWarning)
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

    private func setEnabled(_ enabled: Bool, for recipe: WorkflowRecipe) {
        WorkflowRecipeLibraryStore.setEnabled(enabled, recipeID: recipe.id)
        disabledRecipeIDs = WorkflowRecipeLibraryStore.disabledRecipeIDs()
        notice = enabled ? "Recipe enabled." : "Recipe disabled. Disabled recipes cannot be previewed or run."
    }

    private func restore(_ revision: WorkflowRecipeRevision) {
        saveRecipe(revision.recipe)
        notice = "Restored version \(revision.version) as the current recipe. The version history remains intact."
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
        let previous = recipes.first(where: { $0.id == recipe.id })
        var updated = recipes.filter { $0.id != recipe.id }
        updated.append(recipe)
        guard persist(updated) else { return }

        if let previous, previous != recipe,
           !WorkflowRecipeCatalog.builtInIDs.contains(previous.id) {
            do {
                try WorkflowRecipeVersionStore.recordPrevious(previous)
                recipeRevisions = WorkflowRecipeVersionStore.allRevisions()
            } catch {
                errorMessage = "The recipe was saved, but its previous version could not be archived: \(error.localizedDescription)"
            }
        }
        selectedRecipeID = recipe.id
        notice = "Recipe saved locally."
    }

    private func delete(_ recipe: WorkflowRecipe) {
        guard persist(recipes.filter { $0.id != recipe.id }) else { return }
        try? WorkflowRecipeVersionStore.remove(recipeID: recipe.id)
        WorkflowRecipeLibraryStore.setEnabled(true, recipeID: recipe.id)
        recipeRevisions = WorkflowRecipeVersionStore.allRevisions()
        disabledRecipeIDs = WorkflowRecipeLibraryStore.disabledRecipeIDs()
        selectedRecipeID = WorkflowRecipeCatalog.workspaceAuditID
        notice = "Recipe and its local version history deleted."
    }

    @discardableResult
    private func persist(_ updated: [WorkflowRecipe]) -> Bool {
        let custom = updated.filter { !WorkflowRecipeCatalog.builtInIDs.contains($0.id) }
        do {
            try WorkflowRecipeLibraryStore.saveCustom(custom)
            recipes = WorkflowRecipeCatalog.builtIns + custom
            notice = nil
            errorMessage = nil
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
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
    @State private var inputDefinitions: [WorkflowInputDefinition]
    @State private var shellSteps: [WorkflowStep]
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
        _inputDefinitions = State(initialValue: recipe.inputs)
        _shellSteps = State(initialValue: recipe.steps.filter { $0.kind == .shellCommand })
        _maxConcurrency = State(initialValue: recipe.maxConcurrency)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Edit workflow recipe").font(.system(size: 20, weight: .semibold))
                    Text("Build a reusable sequence. Each repository runs the ordered steps independently.")
                        .font(.caption).foregroundStyle(Color.textSecondary)
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save recipe", action: save)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    GroupBox("Recipe") {
                        VStack(spacing: 10) {
                            TextField("Name", text: $name)
                            TextField("Description", text: $summary, axis: .vertical)
                                .lineLimit(2...4)
                            Picker("Target repositories", selection: $targetFilter) {
                                ForEach(WorkflowTargetFilter.allCases) { filter in
                                    Text(filter.title).tag(filter)
                                }
                            }
                            Picker("Declared impact", selection: $impact) {
                                ForEach(WorkflowImpact.allCases) { level in
                                    Text(level.title).tag(level)
                                }
                            }
                            Stepper("Repository concurrency: \(maxConcurrency)", value: $maxConcurrency, in: 1...4)
                        }
                        .padding(.vertical, 5)
                    }

                    GroupBox("Preconditions") {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Every selected requirement is checked again immediately before the first step.")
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
                        }
                        .padding(.vertical, 5)
                    }

                    GroupBox {
                        VStack(alignment: .leading, spacing: 9) {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("Named inputs").font(.headline)
                                    Text("Scripts receive values as NORTHPOLE_INPUT_<KEY> environment variables.")
                                        .font(.caption).foregroundStyle(Color.textSecondary)
                                }
                                Spacer()
                                Button {
                                    let number = inputDefinitions.count + 1
                                    inputDefinitions.append(
                                        WorkflowInputDefinition(key: "INPUT_\(number)", label: "Input \(number)")
                                    )
                                } label: {
                                    Label("Add input", systemImage: "plus")
                                }
                                .buttonStyle(.borderless)
                                .disabled(inputDefinitions.count >= 12)
                            }
                            if inputDefinitions.isEmpty {
                                Text("No parameters defined. Add inputs to reuse the same recipe with different values.")
                                    .font(.caption).foregroundStyle(Color.textSecondary)
                            }
                            ForEach(Array(inputDefinitions.enumerated()), id: \.element.id) { index, input in
                                VStack(alignment: .leading, spacing: 7) {
                                    HStack(spacing: 8) {
                                        TextField("KEY", text: $inputDefinitions[index].key)
                                            .textFieldStyle(.roundedBorder)
                                            .frame(width: 145)
                                        TextField("Display label", text: $inputDefinitions[index].label)
                                            .textFieldStyle(.roundedBorder)
                                        Toggle("Required", isOn: $inputDefinitions[index].isRequired)
                                            .fixedSize()
                                        Button(role: .destructive) {
                                            inputDefinitions.remove(at: index)
                                        } label: {
                                            Image(systemName: "xmark.circle")
                                        }
                                        .buttonStyle(.borderless)
                                        .help("Remove input")
                                    }
                                    TextField("Default value (optional)", text: $inputDefinitions[index].defaultValue)
                                        .textFieldStyle(.roundedBorder)
                                    Text("NORTHPOLE_INPUT_\(input.key.uppercased())")
                                        .font(.system(.caption2, design: .monospaced))
                                        .foregroundStyle(Color.themeAccent)
                                }
                                .padding(9)
                                .background(Color.searchAddressBackground, in: RoundedRectangle(cornerRadius: 9))
                            }
                            Label("Do not store passwords or tokens as defaults. Per-run values are passed to the local process and can be exposed by the command itself.", systemImage: "exclamationmark.triangle")
                                .font(.caption).foregroundStyle(Color.statusWarning)
                        }
                        .padding(.vertical, 5)
                    } label: {
                        Text("Inputs")
                    }

                    GroupBox {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("Ordered shell steps").font(.headline)
                                    Text("Status inspection runs first and the result summary runs last.")
                                        .font(.caption).foregroundStyle(Color.textSecondary)
                                }
                                Spacer()
                                Button {
                                    addShellStep()
                                } label: {
                                    Label("Add step", systemImage: "plus")
                                }
                                .buttonStyle(.borderless)
                                .disabled(shellSteps.count >= 20)
                            }
                            if shellSteps.isEmpty {
                                Label("No shell steps. This recipe will perform the built-in status and summary steps only.", systemImage: "checklist")
                                    .font(.caption).foregroundStyle(Color.textSecondary)
                            }
                            ForEach(Array(shellSteps.enumerated()), id: \.element.id) { index, step in
                                VStack(alignment: .leading, spacing: 8) {
                                    HStack(spacing: 8) {
                                        Text("STEP \(index + 1)")
                                            .font(.caption2.weight(.bold))
                                            .tracking(0.6)
                                            .foregroundStyle(Color.textSecondary)
                                        TextField("Step title", text: $shellSteps[index].title)
                                            .textFieldStyle(.roundedBorder)
                                        Spacer(minLength: 0)
                                        Button {
                                            moveStep(from: index, offset: -1)
                                        } label: {
                                            Image(systemName: "arrow.up")
                                        }
                                        .buttonStyle(.borderless)
                                        .disabled(index == 0)
                                        .help("Move step up")
                                        Button {
                                            moveStep(from: index, offset: 1)
                                        } label: {
                                            Image(systemName: "arrow.down")
                                        }
                                        .buttonStyle(.borderless)
                                        .disabled(index == shellSteps.count - 1)
                                        .help("Move step down")
                                        Button(role: .destructive) {
                                            shellSteps.remove(at: index)
                                        } label: {
                                            Image(systemName: "trash")
                                        }
                                        .buttonStyle(.borderless)
                                        .help("Remove step")
                                    }
                                    TextEditor(text: $shellSteps[index].command)
                                        .font(.system(.body, design: .monospaced))
                                        .frame(minHeight: 100)
                                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.outline))
                                    HStack(spacing: 12) {
                                        Stepper(
                                            "Timeout: \(shellSteps[index].timeoutSeconds)s",
                                            value: $shellSteps[index].timeoutSeconds,
                                            in: 5...900,
                                            step: 15
                                        )
                                        Spacer()
                                        Toggle("Continue after failure", isOn: $shellSteps[index].continueOnFailure)
                                        Toggle("Idempotent", isOn: $shellSteps[index].idempotent)
                                    }
                                    .font(.caption)
                                    Text("A failed step may have partially changed repository state. Mark idempotent only when safely repeatable.")
                                        .font(.caption2).foregroundStyle(Color.textSecondary)
                                }
                                .padding(11)
                                .background(Color.searchAddressBackground, in: RoundedRectangle(cornerRadius: 10))
                            }
                        }
                        .padding(.vertical, 5)
                    } label: {
                        Text("Execution steps")
                    }

                    Label("Shell commands are not sandboxed. Impact levels are declarations, not enforcement boundaries. Review commands and targets before every run.", systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(Color.statusWarning)
                    if let validationError {
                        Text(validationError).font(.caption).foregroundStyle(Color.statusDanger)
                    }
                }
                .padding(.bottom, 12)
            }
        }
        .padding(22)
        .frame(width: 920, height: 820)
    }

    private func addShellStep() {
        guard shellSteps.count < 20 else { return }
        shellSteps.append(WorkflowStep(
            kind: .shellCommand,
            title: "Run command \(shellSteps.count + 1)",
            command: "",
            timeoutSeconds: 120
        ))
    }

    private func moveStep(from index: Int, offset: Int) {
        let destination = index + offset
        guard shellSteps.indices.contains(index), shellSteps.indices.contains(destination) else { return }
        shellSteps.swapAt(index, destination)
    }

    private func save() {
        var steps = [
            WorkflowStep(kind: .inspectStatus, title: "Inspect repository state", idempotent: true)
        ]
        steps.append(contentsOf: shellSteps)
        steps.append(WorkflowStep(kind: .summary, title: "Summarize result", idempotent: true))

        var updated = recipe
        updated.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.summary = summary
        updated.targetFilter = targetFilter
        updated.impact = shellSteps.isEmpty ? .readOnly : (impact == .readOnly ? .localMutation : impact)
        updated.preconditions = WorkflowPrecondition.allCases.filter { preconditions.contains($0) }
        updated.inputs = inputDefinitions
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
    @State private var inputValues: [String: String] = [:]

    private var missingRequiredInputs: [WorkflowInputDefinition] {
        plan.recipe.inputs.filter { input in
            input.isRequired &&
                (inputValues[input.key] ?? input.defaultValue)
                    .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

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
                    if !plan.recipe.inputs.isEmpty {
                        sectionTitle("Run inputs")
                        Text("These values are passed as environment variables to the local shell command. They are not saved in the recipe or run history.")
                            .font(.caption).foregroundStyle(Color.textSecondary)
                        ForEach(plan.recipe.inputs) { input in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(input.label).font(.callout.weight(.medium))
                                    Spacer()
                                    Text(input.isRequired ? "Required" : "Optional")
                                        .font(.caption2).foregroundStyle(Color.textSecondary)
                                }
                                TextField(input.label, text: Binding(
                                    get: { inputValues[input.key] ?? input.defaultValue },
                                    set: { inputValues[input.key] = $0 }
                                ))
                                .textFieldStyle(.roundedBorder)
                                .disabled(isRunning || report != nil)
                                Text(input.environmentKey)
                                    .font(.system(.caption2, design: .monospaced))
                                    .foregroundStyle(Color.themeAccent)
                            }
                            .padding(10)
                            .background(Color.searchAddressBackground, in: RoundedRectangle(cornerRadius: 9))
                        }
                        if !missingRequiredInputs.isEmpty {
                            Label(
                                "Enter required values: " + missingRequiredInputs.map(\.label).joined(separator: ", "),
                                systemImage: "exclamationmark.triangle"
                            )
                            .font(.caption)
                            .foregroundStyle(Color.statusWarning)
                        }
                        Label("Do not enter passwords or access tokens. Shell commands can expose input values in their own output or process environment.", systemImage: "info.circle")
                            .font(.caption2).foregroundStyle(Color.textSecondary)
                    }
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
                                    .foregroundStyle(Color.statusWarning)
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
                                HStack(spacing: 12) {
                                    Label("\(step.timeoutSeconds)s limit", systemImage: "timer")
                                    Label(step.continueOnFailure ? "Continue on failure" : "Stop on failure",
                                          systemImage: step.continueOnFailure ? "arrow.turn.down.right" : "stop.circle")
                                    Label(step.idempotent ? "Idempotent" : "Not retry-safe",
                                          systemImage: step.idempotent ? "arrow.clockwise.circle" : "exclamationmark.circle")
                                }
                                .font(.caption2)
                                .foregroundStyle(Color.textSecondary)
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
                        Text(historyWarning).font(.caption).foregroundStyle(Color.statusWarning)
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
                        .disabled(plan.targets.isEmpty || !missingRequiredInputs.isEmpty)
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
        .onAppear(perform: loadInputDefaults)
    }

    private func loadInputDefaults() {
        inputValues = Dictionary(uniqueKeysWithValues: plan.recipe.inputs.map { ($0.key, $0.defaultValue) })
    }

    private var impactBadge: some View {
        Text(plan.recipe.impact.title.uppercased())
            .font(.caption2.weight(.bold))
            .foregroundStyle(plan.recipe.impact == .readOnly ? Color.statusSuccess : Color.statusWarning)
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
                    .foregroundStyle(Color.statusWarning)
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
                            .foregroundStyle(outcome.state == .completed ? Color.statusSuccess : Color.statusWarning)
                        Text(outcome.repositoryName).font(.callout.weight(.semibold))
                        Spacer()
                        Text(outcome.state.rawValue.capitalized)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color.textSecondary)
                    }
                    Text(outcome.message).font(.caption).foregroundStyle(Color.textSecondary)
                    ForEach(outcome.steps) { step in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Label(step.title, systemImage: step.succeeded ? "checkmark.circle.fill" : "xmark.circle.fill")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(step.succeeded ? Color.statusSuccess : Color.statusDanger)
                                Spacer()
                                Text(String(format: "%.2fs", step.duration))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(Color.textSecondary)
                            }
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
                        Text("Every step in this recipe was marked idempotent. Recheck repository state and create a fresh preview before retrying; NorthPole never replays automatically.")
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
        guard !isRunning, !plan.targets.isEmpty, missingRequiredInputs.isEmpty else { return }
        isRunning = true
        progress = nil
        executionTask = Task {
            let startedAt = Date()
            let service = WorkflowExecutionService()
            let result = await service.run(
                plan: plan,
                overridePath: UserDefaults.standard.string(forKey: "rbwm.gitPathOverride"),
                inputs: inputValues,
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


@MainActor
private struct WorkflowRunHistoryDetailSheet: View {
    let run: WorkflowRunHistoryRecord

    @Environment(\.dismiss) private var dismiss
    @State private var exportError: String?

    private var summary: String {
        [
            run.recipeName,
            run.finishedAt.formatted(date: .complete, time: .shortened),
            "\(run.completedCount) completed · \(run.failedCount) failed · \(run.blockedCount) blocked · \(run.cancelledCount) cancelled",
            "",
            run.targets.map { "\($0.repositoryName) — \($0.state.rawValue): \($0.message)" }.joined(separator: "\n")
        ].joined(separator: "\n")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 25))
                    .foregroundStyle(Color.themeAccent)
                VStack(alignment: .leading, spacing: 3) {
                    Text(run.recipeName).font(.system(size: 21, weight: .semibold))
                    Text(run.finishedAt.formatted(date: .complete, time: .shortened))
                        .font(.caption).foregroundStyle(Color.textSecondary)
                }
                Spacer()
                Button("Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            HStack(spacing: 16) {
                metric("Completed", run.completedCount, "checkmark.circle")
                metric("Failed", run.failedCount, "xmark.circle")
                metric("Blocked", run.blockedCount, "exclamationmark.circle")
                metric("Cancelled", run.cancelledCount, "stop.circle")
            }
            Divider()
            Text("Repository outcomes").font(.headline)
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(run.targets) { target in
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: target.state == .completed ? "checkmark.circle.fill" :
                                    target.state == .failed ? "xmark.circle.fill" :
                                    target.state == .cancelled ? "stop.circle" : "exclamationmark.circle")
                                .foregroundStyle(target.state == .completed ? Color.statusSuccess : Color.statusWarning)
                                .font(.system(size: 16))
                                .frame(width: 20)
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(target.repositoryName).font(.callout.weight(.semibold))
                                    Spacer()
                                    Text(target.state.rawValue.capitalized)
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(Color.textSecondary)
                                }
                                Text(target.message)
                                    .font(.caption)
                                    .foregroundStyle(Color.textSecondary)
                                    .textSelection(.enabled)
                            }
                        }
                        .padding(11)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.searchAddressBackground, in: RoundedRectangle(cornerRadius: 9))
                    }
                }
            }
            if let exportError {
                Text(exportError).font(.caption).foregroundStyle(Color.statusDanger)
            }
            HStack {
                Button("Copy summary") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(summary, forType: .string)
                }
                .buttonStyle(.bordered)
                Spacer()
                Button("Export report") { exportReport() }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(22)
        .frame(minWidth: 640, minHeight: 560)
    }

    private func metric(_ title: String, _ value: Int, _ symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Image(systemName: symbol).foregroundStyle(Color.themeAccent)
            Text(value.formatted()).font(.system(size: 20, weight: .semibold)).monospacedDigit()
            Text(title).font(.caption2).foregroundStyle(Color.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func exportReport() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "northpole-workflow-run-\(Int(run.finishedAt.timeIntervalSince1970)).json"
        panel.title = "Export workflow report"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(run)
            try data.write(to: url, options: .atomic)
            exportError = nil
        } catch {
            exportError = "Could not export report: \(error.localizedDescription)"
        }
    }
}
