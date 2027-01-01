# NorthPole Git Operations App

NorthPole Git is a native macOS workspace for managing multiple local repositories from discovery and daily inspection through change review, branch coordination, remote synchronization, and GitHub workflows.

## Workspace capabilities

- Add local repositories directly, or discover nested repositories and linked worktrees from a user-selected folder.
- Review discovery results before import. Discovery is depth-bounded, cancellable, and read-only; it does not modify discovered folders.
- Organize repositories into persistent collections. A repository can belong to multiple collections, and deleting a collection never removes a repository.
- Use the workspace command center to identify working-tree changes, conflicts, branch divergence, and stale status snapshots.
- Open Workspace Insights as an inline, closable workspace tab to review changes, branch sync, recent activity, and attention items across the active workspace.
- Open Repository Information in a repository-specific inline tab for its overview, staged changes, branches, worktrees, history, remotes, and tags/stashes.
- Refresh a workspace with bounded concurrency rather than serially waiting on every repository.

## Shared Git state

Repository status is served by a shared, coalescing snapshot broker. Simultaneous reads for the same worktree reuse one in-flight request; successful local Git mutations invalidate the relevant snapshot and notify other open views. When a refresh fails, the last known status remains available with a visible stale indicator and the reason for the failed refresh.

Repository operations continue to use each repository's existing Git configuration. Repositories without remotes, upstreams, or a clean working tree remain valid workspace members.

## Existing Git tools

The repository detail workspace includes changes and staging, commit workflows, branches, history, highlighted diffs, remote operations, worktree tools, and GitHub integration. The standalone Git workspace opens to a task-oriented overview of working-tree changes, branch health, and remote sync, then offers icon-led navigation with live section counts. Stale status snapshots are called out explicitly, and the branch switcher stays available across sections. Git actions operate on the selected repository; workspace-level refresh does not push or pull.

## Change composition and review

- Selectively stage or unstage individual unified-diff hunks. The selected patch is checked against the current index before it is applied; the working file is not rewritten by partial staging.
- Compose commits from the staged file set with a conventional commit type, a concise subject and an optional body. The composer makes the staged-only commit boundary visible.
- Compare two local branches with ahead/behind counts, a changed-file list, the commits unique to the comparison branch and an on-demand file diff.
- Review merge conflict stages (common ancestor, ours, theirs and working file). Accepting either side is an explicit replace-and-stage action; manual resolutions can be opened in an editor and staged separately. Staging with unresolved conflict markers requires an additional confirmation. The abort action detects whether the active sequence is a merge, rebase, cherry-pick or revert.
- Existing ordinary Stage/Unstage shortcuts are disabled for conflicted entries so conflicts flow through the dedicated resolver.

Partial staging is limited to text diffs that can be represented as unified hunks. Binary changes and oversized diffs remain available through the normal file-level operations.

## GitHub authentication and remote sync

- Device Flow requests `repo read:user workflow`. The `repo` scope is a broad grant: it enables HTTPS Git authentication for repositories the connected account can access, including private repositories, but does not itself grant repository access to the account.
- A saved credential records granted scopes in this Mac's Keychain. Credentials created before scope tracking are treated as needing a permission refresh; reconnect in Settings → Git & GitHub and explicitly approve the updated grant.
- My Repo's API browsing, creation, and supported metadata operations remain limited to public repositories. The broader OAuth grant is used for Git HTTPS transport, not to silently expand My Repo's API feature set.
- The Remote Sync workspace lists remote branch heads, previews fetches, and requires a successful push dry run plus explicit confirmation before a real push. A push preview records the exact local commit and current destination commit (or the fact that the destination is a new branch), then rechecks both immediately before publishing; changed refs require a fresh review. Fetch updates remote-tracking references; push sends committed branch history, not uncommitted working-tree changes. SSH remotes continue to use the local SSH configuration.
- After a pushed GitHub branch matches the local commit, create a pull request in-app. The base branch is read from GitHub and remains editable; PR creation uses the existing credential and does not request new permissions.
- Safe branch updates fetch remote-tracking refs first, show the local/upstream commit IDs and ahead/behind counts, and apply only a reviewed fast-forward. Dirty trees, changed refs and diverged branches are rejected; no rebase or implicit merge is performed.
- Fetch all workspace repositories from the command center or only the members of a repository collection. Both actions show progress, allow stopping before the next repository, report per-repository failures, and never update checked-out files.
- Run repeatable Pre-PR and Release readiness checks across the workspace. Checks refresh Git status and call out uncommitted changes, conflicts, missing upstreams and divergence. Existing user-defined Quick Actions can also be run as repository workflows across the workspace, with per-repository results and bounded command output. Runs are recorded in Activity History; cancellation stops before the next repository after the active command finishes.
- Create task worktrees with a suggested sibling path, then open the new worktree in the browser. Existing worktrees remain protected from forced removal and dirty worktrees cannot be removed.
- The GitHub release workflow fetches and verifies a clean, synchronized branch, creates or reuses a reviewed annotated tag, previews a non-forced tag push, and then publishes the tag and a GitHub release after confirmation. If GitHub release creation fails after the tag push, the tag remains published and the app links to GitHub to finish the release.
- Git fetches, pushes, fast-forward updates, commits, pull requests, task worktrees, readiness workflows and releases are recorded in the local Activity History.

## Structured workflow recipes

The workspace command center now includes a local Workflow Library and a filterable Change Inbox.

- Built-in recipes cover workspace health, Pre-PR readiness, release preparation and branch divergence review. They are read-only by default.
- Custom recipes are stored locally in this Mac's user defaults. Recipes have a versioned JSON format, an explicit impact declaration, repository filters, preconditions, ordered steps, bounded command timeouts and a concurrency limit. A guided editor supports up to 20 ordered shell steps, add/remove/reorder, independent timeouts, continue-on-failure and per-step idempotency declarations. Every saved recipe also includes built-in status-inspection and result-summary stages.
- The Workflow Library searches recipe names, descriptions, target filters, command text and named inputs; disabled recipes stay visible and can be re-enabled without recreating them.
- Recipes can be duplicated, edited, enabled/disabled, deleted, imported and exported. Previous saved definitions are retained in a bounded local version history (up to 20 versions per recipe and a 5 MB encoded store) and can be restored as a new current version. Imports are capped at 2 MB; the local recipe library and version-history stores also have encoded-size limits. An export contains recipe metadata, declared inputs and command text only; it does not include repository contents, repository paths, credentials or activity history.
- Every run begins with a target preview. The preview shows the exact repository paths, current status summary, snapshot age, excluded repositories, declared impact and ordered steps.
- The preview evaluates recipe preconditions against each visible snapshot and lists likely blockers per repository. Immediately before a repository begins, NorthPole refreshes Git status and compares the current branch, HEAD, upstream, ahead/behind counts, changed-file states and working-file metadata (modification time, size and file identity) with the reviewed snapshot. A changed or stale state is blocked and requires a fresh preview. The metadata fingerprint is a conservative change detector, not a cryptographic hash of file contents.
- Preconditions are checked again immediately before the first step. A failed precondition blocks that repository without running shell steps. Named inputs have validated environment-variable keys, optional defaults and required/optional status. The plan prompts for per-run values, clears pre-existing `NORTHPOLE_INPUT_*` environment variables, passes only declared inputs as `NORTHPOLE_INPUT_<KEY>`, and never interpolates them into command text. Per-run values are not retained in run history; do not use them for passwords or access tokens.
- Independent repositories run with a concurrency limit of one to four. Each repository reports its own completed, failed, blocked, stale or cancelled outcome; a failed target does not erase successful results for other targets.
- Shell steps run locally from the repository root. Output is bounded to the most recent 32 KB per step and each command has a bounded timeout. Shell commands are not sandboxed: their effects depend on the command itself, so the impact label is a user-facing declaration rather than a security boundary.
- Cancellation stops scheduling new repositories, checks step boundaries within active repositories and reports queued targets as not started/cancelled. An active shell process is allowed to finish or time out; NorthPole does not automatically kill arbitrary child process trees.
- A target is flagged as a retry candidate only when every step in the complete recipe was explicitly marked idempotent. A failed step may still have partially applied its effects, so this is a cautionary signal rather than a guarantee. NorthPole never replays steps automatically; inspect current state and create a new preview first.
- The Change Inbox groups workspace repositories needing attention and can filter conflicts, working-tree changes, branch divergence and stale snapshots. Stale markers and relative refresh times remain visible so old status is not presented as current. Workflow run cards open a detailed local outcome report that can be copied or exported without shell output or absolute paths.
- Workflow completion is recorded in local Activity History as bounded aggregate counts. A separate local run history retains the recipe name, repository labels, target outcomes and concise blocker messages (up to 100 runs); it does not retain absolute paths, shell commands or command output. Users can clear this history from the Workflow Library.

### Workflow recipe safety model

The impact levels (read-only, local changes, remote changes and destructive) help users understand the declared scope before execution. They do not inspect a shell script deeply and cannot prevent a script from doing more than its label suggests. Treat custom shell commands as trusted code. A preview is a point-in-time description, not a lock on a repository; NorthPole revalidates each repository independently immediately before that target starts.

### Automated tests

The XCTest target includes 33 focused tests for recipe validation and backward-compatible decoding, target filtering and deduplication, named inputs, stale-preview rejection, precondition blocking, retry-safety classification, partial success, cancellation, version history, enable/disable persistence, bounded imports, snapshot fingerprinting and built-in recipe invariants. The tests use injected status/command providers, in-memory Git status fixtures and disposable temporary files; they do not need a real user repository or a network connection.

## Build

From this directory:

```sh
xcodegen generate
xcodebuild -project NorthPoleGitOperationsApp.xcodeproj -scheme NorthPoleGitOperationsApp -configuration Debug -destination 'platform=macOS' build
xcodebuild -project NorthPoleGitOperationsApp.xcodeproj -scheme NorthPoleGitOperationsApp -configuration Debug -destination 'platform=macOS' test
```

The project targets macOS 27.0.
