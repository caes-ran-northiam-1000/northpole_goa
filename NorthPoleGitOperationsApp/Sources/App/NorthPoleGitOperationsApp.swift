import AppKit
import SwiftUI

@main
struct NorthPoleGitOperationsApp: App {
    init() {
        NSWindow.allowsAutomaticWindowTabbing = false
        GitHubGitAskPass.handleIfRequested()
    }

    var body: some Scene {
        Window("NorthPole Git Operations App", id: "main") {
            NorthPoleMainView()
                .rbwmAppTypography()
                .frame(minWidth: 860, minHeight: 520)
                .ignoresSafeArea(.container, edges: .top)
                .background(MainWindowTabbingConfiguration().frame(width: 0, height: 0))
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                ShowMainWindowCommand()
            }
            CommandGroup(after: .toolbar) {
                MainWindowZoomCommands()
            }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1_360, height: 860)

        WindowGroup("Repository Information", for: RepositoryInfoWindow.self) { $target in
            if let target {
                RepositoryInfoView(root: target.root)
                    .externalWindowFrame(title: "Repository Information", icon: "info.circle")
            }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1_140, height: 800)

        WindowGroup("Publish to GitHub", for: RepositoryPublishWindow.self) { $target in
            if let target {
                GitMoreOperationsPanel(folderURL: target.root,
                    gitOverridePath: UserDefaults.standard.string(forKey: "rbwm.gitPathOverride"),
                    onRefresh: {
                        NotificationCenter.default.post(name: .northPoleRepositoryChanged, object: target.root)
                    }, publishOnly: true)
                    .frame(minWidth: 700, minHeight: 500)
                    .externalWindowFrame(title: "Publish to GitHub", icon: "arrow.up.to.line")
            }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 800, height: 720)

        WindowGroup("Workspace Insights", for: WorkspaceInsightsWindow.self) { $target in
            if let target {
                WorkspaceInsightsView(workspaceID: target.workspaceID)
                    .externalWindowFrame(title: "Workspace Insights", icon: "square.grid.2x2")
            }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1_100, height: 780)

        WindowGroup("Git Workspace", for: GitWorkspaceWindow.self) { $target in
            if let target {
                GitWorkspaceWindowRoot(target: target)
                    .externalWindowFrame(title: "Git — \(target.root.lastPathComponent)", icon: "arrow.triangle.branch")
            }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1_180, height: 780)

        WindowGroup("Initialize Git", for: GitInitializationWindow.self) { $target in
            if let target {
                GitInitializationFlow(root: target.root)
                    .frame(minWidth: 860, minHeight: 620)
                    .externalWindowFrame(title: "Initialize Git", icon: "plus.circle")
            } else {
                EmptyView()
            }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1_040, height: 760)

        WindowGroup("Git Diff Viewer", for: GitDiffWindow.self) { $target in
            if let target {
                GitFileDiffSheet(
                    entry: target.entry,
                    root: target.root,
                    gitOverridePath: UserDefaults.standard.string(forKey: "rbwm.gitPathOverride"),
                    entries: target.entries,
                    initialScope: target.scope
                )
                .externalWindowFrame(title: "Git Diff Viewer", icon: "doc.text.magnifyingglass")
            } else {
                EmptyView()
            }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1_180, height: 760)

        WindowGroup("Commit Diff Viewer", for: GitCommitDiffWindow.self) { $target in
            if let target {
                GitCommitDetailsSheet(
                    commit: target.commit,
                    root: target.root,
                    gitOverridePath: target.gitOverridePath,
                    isExternalViewer: true
                )
                .externalWindowFrame(title: "Commit Diff Viewer", icon: "clock.arrow.circlepath")
            } else {
                EmptyView()
            }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1_180, height: 760)

        Settings {
            SettingsView()
                .externalWindowFrame(title: "Settings", icon: "gearshape")
        }
    }
}

private struct ShowMainWindowCommand: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Show Main Window") { openWindow(id: "main") }
            .keyboardShortcut("n", modifiers: .command)
    }
}

private struct MainWindowTabbingConfiguration: NSViewRepresentable {
    func makeNSView(context: Context) -> MainWindowTabbingView {
        MainWindowTabbingView()
    }

    func updateNSView(_ view: MainWindowTabbingView, context: Context) {
        view.window?.tabbingMode = .disallowed
    }
}

private final class MainWindowTabbingView: NSView {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.tabbingMode = .disallowed
    }
}

enum MainWindowZoom {
    static let storageKey = "northpole.mainWindowZoom"
    static let steps: [Double] = [0.25, 0.33, 0.5, 0.67, 0.75, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2, 2.5, 3, 4, 5]

    static func clamped(_ value: Double) -> Double {
        guard value.isFinite else { return 1 }
        return min(5, max(0.25, value))
    }

    static func next(_ value: Double, increasing: Bool) -> Double {
        let current = clamped(value)
        return increasing
            ? (steps.first { $0 > current + 0.001 } ?? 5)
            : (steps.last { $0 < current - 0.001 } ?? 0.25)
    }
}

private struct MainWindowZoomCommands: View {
    @AppStorage(MainWindowZoom.storageKey) private var zoom = 1.0

    var body: some View {
        Button("Zoom In") { zoom = MainWindowZoom.next(zoom, increasing: true) }
            .keyboardShortcut("+", modifiers: .command)
            .disabled(zoom >= 5)
        Button("Zoom Out") { zoom = MainWindowZoom.next(zoom, increasing: false) }
            .keyboardShortcut("-", modifiers: .command)
            .disabled(zoom <= 0.25)
        Button("Actual Size (\(Int(MainWindowZoom.clamped(zoom) * 100))%)") { zoom = 1 }
            .keyboardShortcut("0", modifiers: .command)
            .disabled(zoom == 1)
    }
}
