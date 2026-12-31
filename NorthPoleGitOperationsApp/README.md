# NorthPole Git Operations App

NorthPole Git is a native macOS workspace for managing multiple local repositories from discovery and daily inspection through change review, branch coordination, remote synchronization, and GitHub workflows.

## Workspace capabilities

- Add local repositories directly, or discover nested repositories and linked worktrees from a user-selected folder.
- Review discovery results before import. Discovery is depth-bounded, cancellable, and read-only; it does not modify discovered folders.
- Organize repositories into persistent collections. A repository can belong to multiple collections, and deleting a collection never removes a repository.
- Use the workspace command center to identify working-tree changes, conflicts, branch divergence, and stale status snapshots.
- Refresh a workspace with bounded concurrency rather than serially waiting on every repository.

## Shared Git state

Repository status is served by a shared, coalescing snapshot broker. Simultaneous reads for the same worktree reuse one in-flight request; successful local Git mutations invalidate the relevant snapshot and notify other open views. When a refresh fails, the last known status remains available with a visible stale indicator and the reason for the failed refresh.

Repository operations continue to use each repository's existing Git configuration. Repositories without remotes, upstreams, or a clean working tree remain valid workspace members.

## Existing Git tools

The repository detail workspace includes changes and staging, commit workflows, branches, history, highlighted diffs, remote operations, worktree tools, and GitHub integration. Git actions operate on the selected repository; workspace-level refresh does not push or pull.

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

## Build

From this directory:

```sh
xcodegen generate
xcodebuild -project NorthPoleGitOperationsApp.xcodeproj -scheme NorthPoleGitOperationsApp -configuration Debug -destination 'platform=macOS' build
```

The project targets macOS 27.0.
