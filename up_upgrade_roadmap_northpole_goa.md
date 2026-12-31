# NorthPole Go — Upgrade Roadmap

## Product direction

Evolve NorthPole from a capable local Git and file-workspace manager into a dependable **repository operations cockpit**: one place to understand what needs attention, make deliberate changes, coordinate work across repositories, and recover confidently when an operation fails.

The strongest next step is not simply adding more Git buttons. It is connecting existing capabilities—workspace status, collections, readiness checks, Quick Actions, activity history, worktrees, pull requests, and releases—into workflows that explain what will happen, keep the user in control, and leave a useful record.

## Current foundation

The app already has a meaningful base to extend:

- Multi-repository workspace, discovery, collections, bounded refresh, and a workspace command center.
- Shared Git status snapshots with coalesced refreshes, invalidation after mutations, and visible stale-state information.
- Staging, partial text-hunk staging, commit composition, branch comparison, history, and conflict resolution.
- Push previews, reviewed fast-forward updates, GitHub pull-request creation, task worktrees, and a guarded tag/release flow.
- Readiness checks, saved Quick Actions, local activity history, file operations, durable recovery, search, and workspace persistence.

These are proposed upgrades, not commitments. Priorities below assume the product should remain local-first, work with ordinary Git repositories, and make consequential actions explicit.

## Guiding principles

1. **Preview before mutation.** Show the target repositories, exact refs/files, and consequences before a batch operation starts.
2. **No silent Git rewriting.** Reset, force-push, rebase, merge, and cleanup operations should always be explicit and reviewable.
3. **Local-first by default.** Keep repository contents and operation history on the user's machine unless they deliberately use a remote integration.
4. **Make partial success legible.** Report per-repository results, preserve successful outcomes, and explain what remains when a workflow stops or fails.
5. **Build workflow primitives, not one-off screens.** Reuse operation planning, progress, cancellation, validation, and recovery across features.
6. **Keep the everyday path fast.** Put advanced capabilities behind focused panels or progressive disclosure rather than adding permanent UI clutter.

## Roadmap at a glance

| Horizon | Theme | Outcome |
|---|---|---|
| 1 | Confidence and foundations | Safer operations, better diagnostics, and a reliable test baseline |
| 2 | Workflow orchestration | Reusable, parameterized, observable multi-repository workflows |
| 3 | Change intelligence | Better review context, PR readiness, and conflict forecasting |
| 4 | Workspace operations | Dependency-aware batches, policies, and operational dashboards |
| 5 | Optional integrations | Carefully scoped hosting, CI, and team coordination |

## Horizon 1 — Confidence and foundations

### 1. Add a focused automated test and fixture strategy

**Why:** Git workflows now span multiple services and views, and their safety depends on exact repository states. A small suite of disposable-repository tests would catch regressions before they reach a destructive boundary.

**Build:**
- Create temporary Git repositories in tests for clean, dirty, ahead, behind, diverged, untracked, detached-HEAD, and conflicted states.
- Cover push-preview revalidation, safe fast-forward checks, release preflight, worktree protections, and collection-level partial failures.
- Introduce injectable process runners and GitHub API clients where tests currently depend on real processes or credentials.
- Add UI-level tests for confirmation gates and representative empty, loading, stale, and failure states.

**Acceptance signals:** Safety-critical service tests run without network access or a real user repository; test failures clearly identify the invariant that broke.

### 2. Unify operation previews, progress, cancellation, and recovery

**Why:** Fetching collections, running Quick Actions, publishing releases, and editing files have different progress and failure UX. A common operation model would make their behavior easier to understand and their edge cases easier to test.

**Build:**
- Define operation records with an ID, kind, scope, planned steps, current step, start/end times, cancellation state, and per-target outcomes.
- Add a consistent preview and confirmation surface for multi-target or irreversible actions.
- Standardize cancellation semantics: stop scheduling new work, let or cancel the active step according to its capability, and state which targets completed.
- Offer retry only for failed, idempotent steps; never replay a partially completed mutation without checking current state.
- Link operation results to Activity History and preserve actionable recovery details.

**Acceptance signals:** A user can answer “what ran, where, what changed, what failed, and what can I safely retry?” from the result and history.

### 3. Add an operation safety center

**Why:** The app increasingly handles remote refs and repository-wide commands. Users should be able to see the app's safety boundaries without discovering them only after an error.

**Build:**
- Show clear impact levels for read-only, local mutation, remote mutation, and potentially destructive actions.
- Display exact repositories, branches, tags, files, and destinations in previews.
- Revalidate the relevant state immediately before mutation and explain when the preview has gone stale.
- Add a concise “why blocked” explanation for dirty trees, changed refs, missing upstreams, conflicts, and missing permissions.
- Provide a Settings page for workflow defaults and guardrail preferences without weakening safe defaults silently.

**Acceptance signals:** All remote writes and destructive Git operations have an understandable preview, explicit confirmation, and stale-state check.

### 4. Improve local diagnostics and support bundles

**Why:** Complex Git, filesystem, permissions, and provider failures are hard to resolve from a generic error message.

**Build:**
- Add structured, local-only diagnostic events for operation start, validation, command outcome, and recovery guidance.
- Include app/build version, OS, operation type, redacted remote host, and relevant Git state in an exportable support bundle.
- Redact tokens, credential-helper output, URL userinfo, and sensitive path segments; preview what will be exported.
- Add copyable troubleshooting details and a “copy diagnostic summary” action.

**Acceptance signals:** Support bundles are useful without exposing credentials or uploading data automatically.

## Horizon 2 — Workflow orchestration

### 5. Turn Quick Actions into reusable workflow recipes

**Why:** Saved shell commands are powerful, but opaque commands are difficult to review, parameterize, share, and safely run across a workspace.

**Build:**
- Add structured steps such as Git checks, shell command, confirmation, file selection, wait-for-user, and result summary.
- Support named inputs, repository filters, preconditions, timeout, and explicit working-directory selection.
- Offer dry-run mode where possible and show the command, environment, and target repositories before execution.
- Keep raw shell actions available as an advanced step with clear warnings and bounded output.
- Add import/export of versioned recipe files; sharing is opt-in and never includes credentials or repository contents by default.

**Acceptance signals:** Users can create a repeatable pre-PR workflow from existing checks and commands without copying or editing hidden scripts.

### 6. Add workflow dependencies and repository profiles

**Why:** Workspace-wide commands should respect the way repositories relate to one another.

**Build:**
- Let users label repositories with roles such as app, library, service, documentation, or tool.
- Allow optional dependency edges and execution groups; run independent repositories concurrently with a bounded limit.
- Permit workflows to select targets by collection, role, path, status, or explicit selection.
- Show the planned order and dependency rationale before a batch begins.
- Keep dependency metadata advisory and local until users explicitly choose to export it.

**Acceptance signals:** A multi-repository workflow runs in a predictable order, does not start dependents after prerequisite failure unless configured, and reports skipped work.

### 7. Build a first-class workflow library

**Why:** Once workflows have structure, users need a discoverable place to manage and reuse them.

**Build:**
- Add a library with built-in recipes (workspace health, pre-PR, release preparation, stale-branch review) and user recipes.
- Support duplicate, edit, disable, and version history.
- Show scope, required permissions, side effects, and last-run result for every recipe.
- Add a guided recipe builder before introducing a complex visual editor.

**Acceptance signals:** A user can inspect and understand a recipe before running it, and changes to a recipe are traceable.

### 8. Add scheduling and event-triggered workflows (opt-in)

**Why:** Some checks are useful routinely, but automatic mutations should not surprise users.

**Build:**
- Start with scheduled, read-only checks and local notifications.
- Add triggers for app launch, repository added, or branch changed only after trigger behavior is visible and configurable.
- Require a separate, explicit opt-in for any scheduled workflow that writes locally or remotely.
- Provide pause, run history, next-run time, and a clear “this Mac must be awake” explanation for local schedules.

**Acceptance signals:** Schedules are visible, reversible, and default to read-only behavior.

## Horizon 3 — Change intelligence

### 9. Create a unified Change Inbox

**Why:** Users currently navigate repository by repository to discover dirty trees, conflicts, divergence, and stale status.

**Build:**
- Combine workspace status, conflicts, ahead/behind state, untracked files, stale snapshots, and workflow failures into a prioritized inbox.
- Group by repository and urgency, with filters for collections, status, branch, and last activity.
- Provide “inspect” and “prepare” actions that navigate to existing panels rather than hiding their detailed review.
- Support dismiss/snooze for informational items while keeping unresolved safety blockers visible.

**Acceptance signals:** A user can identify the repositories needing attention and reach the relevant detail in one interaction.

### 10. Add a Pull Request preparation workspace

**Why:** PR creation exists, but readiness, change review, metadata, and publication are spread across separate steps.

**Build:**
- Assemble branch status, commits, diff summary, changed files, readiness findings, and remote branch state in one review.
- Support editable title/body templates, reviewers/labels only if the available GitHub API scope supports them, and a final payload preview.
- Distinguish “not pushed,” “push differs from local,” and “ready to create PR.”
- After creation, show the returned PR URL and refresh linked status without implying that CI or review has passed.

**Acceptance signals:** The user can verify exactly what code and metadata the PR will represent before creating it.

### 11. Add conflict forecasting and branch comparison improvements

**Why:** Conflict resolution is strongest when users can detect risky overlap before a merge or update is attempted.

**Build:**
- Enrich branch comparison with changed-file overlap, commits on each side, and file-level diff navigation.
- Flag likely conflict candidates based on changed paths and merge-base changes; label forecasts as hints, not guarantees.
- Offer a merge simulation using a temporary disposable worktree and never change the user's active checkout during the preview.
- Preserve current explicit conflict-stage review and manual resolution flow.

**Acceptance signals:** Users can inspect likely overlap safely and the app never presents a heuristic as a guaranteed merge result.

### 12. Add richer commit and change review

**Why:** Hunk staging and commit composition provide a foundation for a more coherent review-to-commit path.

**Build:**
- Add a staged-versus-unstaged summary with clear file and hunk counts.
- Improve large-diff navigation, whitespace controls, rename detection, and binary-file summaries.
- Offer commit-message suggestions from the actual staged diff, with an editable preview and no automatic commit.
- Add pre-commit checks as workflow steps with explicit behavior when a check fails.

**Acceptance signals:** Users can understand the exact staged change and retain final control over commit content and timing.

## Horizon 4 — Workspace operations

### 13. Add a workspace operations dashboard

**Why:** The command center can become the place to see operational health rather than a collection of one-off batch buttons.

**Build:**
- Summarize clean/dirty/conflicted repositories, branch divergence, recent operations, pending workflow failures, and status freshness.
- Add time-range and collection filters with accessible visual summaries.
- Keep metrics local and explain whether each count is current, cached, or unavailable.
- Let users drill through every summary to the underlying repositories and status evidence.

**Acceptance signals:** Dashboard totals reconcile with the repository-level views and never disguise stale or partial data as current.

### 14. Add repository health policies

**Why:** Teams and individual maintainers benefit from consistent checks, but policy should be configurable and non-destructive.

**Build:**
- Define optional per-repository or per-collection rules: required clean tree, configured upstream, protected release branch, required checks, and tag conventions.
- Use policies to inform readiness checks and workflow plans.
- Start advisory-only; make enforcement configurable only for operations NorthPole controls.
- Keep policy files reviewable, versionable, and exportable.

**Acceptance signals:** A readiness result lists each policy, its evidence, and an actionable explanation; missing configuration is not reported as success.

### 15. Expand safe batch operations

**Why:** Fetching all repositories is useful groundwork, but other repetitive maintenance actions need a consistent, review-first flow.

**Build:**
- Add batch branch inventory and stale-branch review with protected/current/upstream checks.
- Offer reviewed local cleanup candidates only after displaying merged status, worktree references, and last activity.
- Add bulk status refresh, open-selected, and readiness checks with bounded concurrency.
- Defer batch deletion, reset, or force-push unless a later design includes exceptionally strong safeguards.

**Acceptance signals:** Every batch presents a target list, a preview, per-repository results, and safe cancellation behavior.

### 16. Improve task worktree lifecycle

**Why:** Creating task worktrees is useful, but a complete lifecycle should help users understand where work lives and when cleanup is safe.

**Build:**
- Show task/worktree purpose, branch, path, creation time, linked remote/PR when available, and dirty status.
- Add a “finish task” checklist: inspect status, commit or preserve changes, verify remote state, then review cleanup.
- Support opening multiple selected worktrees and detecting missing paths.
- Never auto-delete a worktree because a PR merged or a branch disappeared.

**Acceptance signals:** Users can identify abandoned worktrees and make an informed cleanup decision without risking uncommitted work.

## Horizon 5 — Optional integrations

### 17. Add provider capability discovery and consistent GitHub status

**Why:** Hosting features differ by provider and repository permissions. The UI should communicate capabilities instead of assuming every remote is GitHub.

**Build:**
- Expand provider capability detection for GitHub.com, enterprise hosts, and generic Git remotes.
- Separate Git transport capabilities from API capabilities and show which account/permission is needed for each action.
- Provide graceful Git-only behavior when API access is unavailable.
- Add compact PR/check/review metadata only where permissions and APIs support it.

**Acceptance signals:** A missing provider feature is explained as unsupported or unauthorized, never silently hidden as a generic failure.

### 18. Add CI and review visibility without becoming a CI runner

**Why:** Knowing whether a PR is passing can improve workflow decisions without making NorthPole responsible for executing arbitrary hosted builds.

**Build:**
- Display check summaries and review state with explicit timestamps and links to the source provider.
- Refresh on demand and optionally at a low-frequency, user-configurable interval.
- Keep hosted check output remote; do not mirror sensitive logs into local history unless the user explicitly exports them.
- Use CI state as evidence in readiness, but do not equate “no checks found” with “passed.”

**Acceptance signals:** Status freshness and missing data are clearly distinguished from successful checks.

### 19. Add optional team handoff and recipe sharing

**Why:** Shared workflows and handoffs could help teams, but should follow stable local workflow formats and a clear privacy model.

**Build:**
- Export/import recipes and policy files before adding account-backed sharing.
- Add handoff summaries containing selected repository, branch, status, recent operation results, and explicit next steps.
- Exclude source contents, tokens, local paths, and private remote details by default.
- Make any cloud sync a separately enabled capability with a clear data inventory and deletion controls.

**Acceptance signals:** A user can inspect exactly what is included before export or sharing.

## Suggested delivery sequence

### Release A — Trustworthy workflow core

1. Establish temporary-repository test fixtures and service-level coverage.
2. Standardize operation previews, progress, cancellation, and per-target outcomes.
3. Add safety explanations and structured diagnostics.

### Release B — Reusable orchestration

1. Introduce structured workflow recipes while preserving raw Quick Actions.
2. Add repository profiles, target filters, and bounded dependency-aware execution.
3. Create the workflow library with built-in read-only recipes.

### Release C — Review and inbox

1. Ship the Change Inbox.
2. Build the PR preparation workspace.
3. Improve branch comparisons and add disposable-worktree conflict simulation.

### Release D — Operational maturity

1. Add dashboard freshness and workflow health.
2. Add advisory policies and selected safe batch operations.
3. Complete worktree lifecycle and recovery affordances.

### Release E — Integrations by demand

1. Improve provider capability detection.
2. Add opt-in PR checks/review visibility.
3. Evaluate scheduling and team sharing after privacy and trust boundaries are documented.

## Cross-cutting quality bar

Every major workflow should:

- Have tests for success, stale-state rejection, cancellation, and partial failure.
- Avoid blocking the main UI during Git, filesystem, or network operations.
- Bound concurrency, output, and resource use for workspace-wide work.
- Show progress and per-target outcomes; preserve successful work when a later target fails.
- Provide accessible labels, keyboard navigation, and clear empty/loading/error states.
- Keep credentials in the existing secure credential store and never place secrets in logs or recipe exports.
- Identify local-only versus network behavior before the user confirms.
- Avoid claiming a check passed when it was skipped, stale, unavailable, or not configured.

## What to defer

- Automatic force-push, reset, branch deletion, or release publication without an explicit review.
- A full embedded terminal or arbitrary always-on background agent as the default workflow model.
- Automatic code edits or merge conflict resolution without a user-reviewed diff.
- Cloud synchronization of repository metadata before a clear opt-in privacy model exists.
- A large visual workflow designer before structured recipes prove useful.
- Analytics that transmit repository names, paths, code, or activity outside the device by default.

## Measures of success

Track product outcomes locally or through opt-in feedback, not by collecting source content:

- Time from opening the app to identifying the next repository action.
- Share of multi-repository workflows completed without unexplained partial failure.
- Rate of stale previews correctly rejected before a write.
- Workflow retry success after transient failures without duplicate mutations.
- Reduction in unreviewed or abandoned task worktrees.
- User-reported confidence in understanding what an operation will change.
- Crash-free operation and regression rate for Git and file safety invariants.

## Recommended next major upgrade

Start with **the trustworthy workflow core**: establish disposable-repository tests, then unify operation previews/results/cancellation, and finally make Quick Actions structured recipes. This sequence turns the current collection of useful capabilities into a dependable platform for the larger roadmap while preserving the app's strongest quality—users stay in control of their local repositories.

|  |  |  |
| --- | --- | --- |
|  |  |  |
|  |  |  |
