import AppKit
import SwiftUI

private struct FolderRenameTarget: Identifiable {
    let id = UUID()
    let url: URL
}

private enum FolderRenameError: LocalizedError {
    case invalidName
    case destinationExists
    case sourceUnavailable

    var errorDescription: String? {
        switch self {
        case .invalidName:
            "Enter a valid folder name without a slash."
        case .destinationExists:
            "A file or folder with that name already exists here."
        case .sourceUnavailable:
            "The folder is no longer available."
        }
    }
}

private enum RepositoryStatusRefreshResult: Sendable {
    case success(GitStatus?)
    case failure(String)
}

enum ShellRailMetrics {
    static let thickness: CGFloat = 36 * 1.2
    static let trafficLightSpace: CGFloat = 96
    static let trafficLightInset: CGFloat = 23
    static let trafficLightSpacing: CGFloat = 20
}

@MainActor
struct NorthPoleMainView: View {
    @AppStorage("northpole.repositories.v1") private var savedRepositoryPaths = "[]"
    @AppStorage("northpole.selectedRepositoryPath") private var savedSelectedRepositoryPath = ""
    @AppStorage("northpole.dropTargetBannerDismissed") private var dropTargetBannerDismissed = false
    @AppStorage("northpole.workspaces.v1") private var savedWorkspacesJSON = "[]"
    @AppStorage("northpole.activeWorkspaceID") private var activeWorkspaceID = ""
    @State private var repositories: [URL] = []
    @State private var workspaces: [NorthPoleWorkspace] = []
    @State private var isWorkspacePickerPresented = false
    @State private var newWorkspaceName = ""
    @State private var nonGitRepositoryPaths = Set<String>()
    @State private var repositoryStatuses: [String: GitStatus] = [:]
    @State private var selectedRepositoryPath: String?
    @State private var selectedRepositoryPaths = Set<String>()
    @State private var pinnedRepositoryPaths = Set<String>()
    @State private var folderRenameTarget: FolderRenameTarget?
    @State private var filterText = ""
    @State private var isDropTargeted = false
    @State private var isImporting = false
    @State private var isRefreshingRepositories = false
    @State private var isDiscoveryPresented = false
    @State private var errorMessage: String?
    @Environment(\.openWindow) private var openWindow
    @State private var activePage = "home"
    @State private var tabs = ["home"]
    @State private var navigationHistory = ["home"]
    @State private var historyIndex = 0
    @State private var sidebarVisible = true
    @State private var isCompactViewport = false
    @AppStorage(MainWindowZoom.storageKey) private var zoom = 1.0
    @State private var homeQuery = ""
    @State private var selectingFolders = false
    @FocusState private var sidebarSearchFocused: Bool
    @AppStorage("northpole.recentFolders") private var recentFoldersJSON = "[]"

    private var visibleRepositories: [URL] {
        let query = filterText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return repositories }
        return repositories.filter {
            $0.lastPathComponent.localizedCaseInsensitiveContains(query)
                || $0.path.localizedCaseInsensitiveContains(query)
        }
    }

    private var pinnedVisibleRepositories: [URL] {
        visibleRepositories.filter { pinnedRepositoryPaths.contains($0.path) }
    }

    private var otherVisibleRepositories: [URL] {
        visibleRepositories.filter { !pinnedRepositoryPaths.contains($0.path) }
    }

    private var selectedRepository: URL? {
        guard let selectedRepositoryPath else { return nil }
        return repositories.first { $0.path == selectedRepositoryPath }
    }

    private var activeWorkspace: NorthPoleWorkspace? {
        workspaces.first { $0.id.uuidString == activeWorkspaceID }
    }

    var body: some View {
        VStack(spacing: 0) {
            shellHeader
            HStack(spacing: 0) {
                navigationRail
                GeometryReader { viewport in
                    let scale = MainWindowZoom.clamped(zoom)
                    let width = viewport.size.width / scale
                    let height = viewport.size.height / scale
                    HStack(spacing: 0) {
                        if sidebarVisible && width >= 540 {
                            shellSidebar
                                .frame(width: 258)
                        }
                        shellContent
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Color.canvasBackground)
                    }
                    .frame(width: width, height: height)
                    .overlay(alignment: .leading) {
                        if sidebarVisible && width < 540 {
                            shellSidebar
                                .frame(width: min(258, width * 0.85), height: height)
                                .background(Color.canvasBackground)
                        }
                    }
                    .scaleEffect(scale, anchor: .topLeading)
                    .frame(width: viewport.size.width, height: viewport.size.height, alignment: .topLeading)
                    .clipped()
                    .onChange(of: width < 540, initial: true) { _, compact in
                        isCompactViewport = compact
                        if compact { sidebarVisible = false }
                    }
                }
                .background(Color.canvasBackground)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay {
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(Color.outline.opacity(0.65), lineWidth: 1)
                        .allowsHitTesting(false)
                }
                .padding(.trailing, 3)
                .padding(.bottom, 3)
            }
        }
        .background(Color.headerBackground.ignoresSafeArea())
        .rbwmAppearance()
        .background {
            HStack {
                Button("Toggle sidebar") { sidebarVisible.toggle() }
                    .keyboardShortcut("b", modifiers: .command)
                Button("Zoom in") { zoom = MainWindowZoom.next(zoom, increasing: true) }
                    .keyboardShortcut("=", modifiers: .command)
            }
            .opacity(0).frame(width: 0, height: 0)
        }
        .onChange(of: activeWorkspaceID) { _, _ in
            tabs = ["home"]
            activePage = "home"
            navigationHistory = ["home"]
            historyIndex = 0
        }
        .onAppear(perform: restoreRepositories)
        .onChange(of: selectedRepositoryPath) { _, newPath in
            savedSelectedRepositoryPath = newPath ?? ""
            updateActiveWorkspaceSelection(newPath)
        }
        .onReceive(NotificationCenter.default.publisher(for: .northPoleRepositoryInitialized)) { notification in
            guard let path = notification.object as? String else { return }
            Task { await refreshRepositoryKind(at: URL(fileURLWithPath: path, isDirectory: true)) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .northPoleRepositoryChanged)) { notification in
            guard let root = notification.object as? URL else { return }
            Task { await refreshRepositoryKind(at: root) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .rbwmGitStatusChanged)) { notification in
            let changedRoot = notification.object as? URL
            let target = changedRoot ?? selectedRepository
            if let target { Task { await refreshRepositoryKind(at: target) } }
        }
        .onReceive(NotificationCenter.default.publisher(for: .rbwmStorePinnedItemsChanged)) { _ in
            Task { await refreshPinnedRepositories() }
        }
        .sheet(item: $folderRenameTarget) { target in
            FolderRenameSheet(url: target.url) { newName in
                try await renameRepositoryFolder(at: target.url, to: newName)
            }
        }
        .sheet(isPresented: $isDiscoveryPresented) {
            RepositoryDiscoverySheet(existingRepositoryPaths: Set(repositories.map { $0.standardizedFileURL.path })) { discovered in
                addRepositories(discovered)
            }
        }
    }

    private var shellHeader: some View {
        HStack(spacing: 5) {
            Color.clear.frame(width: ShellRailMetrics.trafficLightSpace, height: 1)
            shellIcon("sidebar.left", help: "Toggle sidebar") { sidebarVisible.toggle() }
            shellIcon("arrow.left", help: "Back") { moveHistory(-1) }
                .disabled(historyIndex == 0)
            shellIcon("arrow.right", help: "Forward") { moveHistory(1) }
                .disabled(historyIndex >= navigationHistory.count - 1)
            Button {
                isWorkspacePickerPresented.toggle()
            } label: {
                HStack(spacing: 6) {
                    Text(activeWorkspace?.name ?? "Workspace").lineLimit(1)
                }
                .rbwmFont(size: 12, weight: .semibold)
                .foregroundStyle(Color.textPrimary)
                .padding(.horizontal, 6)
                .frame(height: 24)
            }
            .buttonStyle(.plain)
            .popover(isPresented: $isWorkspacePickerPresented, arrowEdge: .bottom) { workspacePicker }
            Rectangle().fill(Color.outline).frame(width: 1, height: 15)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    ForEach(tabs, id: \.self) { tab in
                        HStack(spacing: 4) {
                            Button {
                                navigate(to: tab)
                            } label: {
                                Label(tabTitle(tab), systemImage: tabIcon(tab))
                                    .lineLimit(1)
                                    .rbwmFont(size: 11)
                                    .frame(maxWidth: 140, alignment: .leading)
                                    .padding(.horizontal, 8)
                                    .frame(height: 24)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            if tab != "home" && activePage == tab {
                                Button {
                                    closeTab(tab)
                                } label: {
                                    Image(systemName: "xmark").font(.system(size: 8, weight: .medium))
                                        .frame(width: 16, height: 20)
                                }
                                .buttonStyle(.plain)
                                .help("Close tab")
                            }
                        }
                        .foregroundStyle(activePage == tab ? Color.themeAccent : Color.textSecondary)
                        .background(activePage == tab ? Color.cardSelected : .clear,
                                    in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
            shellIcon("plus", help: "New home tab") {
                homeQuery = ""
                navigate(to: "home:" + UUID().uuidString)
            }
        }
        .foregroundStyle(Color.textSecondary)
        .padding(.trailing, 8)
        .frame(height: ShellRailMetrics.thickness)
        .background {
            ZStack {
                Color.headerBackground
                ShellWindowDragRegion()
                TrafficLightAlignment()
                    .frame(width: 0, height: 0)
            }
        }
    }

    private var navigationRail: some View {
        VStack(spacing: 6) {
            railButton("house", title: "Home", selected: isHomePage(activePage)) { navigate(to: "home") }
            railButton("folder", title: "Folders", selected: activePage.hasPrefix("/") || isRepositoryInfoPage(activePage)) {
                sidebarVisible = true
                sidebarSearchFocused = true
            }
            railButton("square.grid.2x2", title: "Workspace insights", selected: activePage == "insights") {
                openWorkspaceInsights()
            }
            railButton("magnifyingglass", title: "Search folders", selected: false) {
                sidebarVisible = true
                sidebarSearchFocused = true
            }
            railButton("clock", title: "Recent folders", selected: activePage == "recent") {
                navigate(to: "recent")
            }
            Spacer()
            SettingsLink {
                Image(systemName: "gearshape")
                    .font(.system(size: 13))
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Settings")
        }
        .foregroundStyle(Color.textSecondary)
        .padding(.vertical, 6)
        .frame(width: ShellRailMetrics.thickness)
        .background(Color.headerBackground)
    }

    private var shellSidebar: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Folders").rbwmFont(size: 16, weight: .semibold)
                Spacer()
                shellIcon("info.circle", help: "Workspace insights") {
                    openWorkspaceInsights()
                }
                Menu {
                    Section(selectedRepositoryPaths.isEmpty ? "Folder actions" : "\(selectedRepositoryPaths.count) selected") {
                        batchRepositoryActions
                            .disabled(selectedRepositoryPaths.isEmpty)
                    }
                    Divider()
                    Button(selectingFolders ? "Finish selecting" : "Select folders") {
                        selectingFolders.toggle()
                        if !selectingFolders { selectedRepositoryPaths.removeAll() }
                    }
                    Button("Select all visible") {
                        selectingFolders = true
                        selectAllVisibleRepositories()
                    }
                    if !selectedRepositoryPaths.isEmpty {
                        Button("Clear selection", systemImage: "xmark.circle") {
                            selectedRepositoryPaths.removeAll()
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis").frame(width: 24, height: 28)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                shellIcon("plus", help: "Add folders", action: chooseRepositories)
            }
            .padding(.horizontal, 12)
            .padding(.top, 14)
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").foregroundStyle(Color.textSecondary)
                TextField("Filter folders", text: $filterText)
                    .textFieldStyle(.plain)
                    .focused($sidebarSearchFocused)
                    .rbwmTextInputShortcutScope()
            }
            .padding(9)
            .background(Color.searchAddressBackground, in: RoundedRectangle(cornerRadius: 9))
            .padding(.horizontal, 12)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    sidebarCaption("Workspace")
                    sidebarDestination("Home", icon: "house", selected: isHomePage(activePage)) {
                        navigate(to: "home")
                    }
                    sidebarDestination("Insights", icon: "square.grid.2x2", selected: activePage == "insights") {
                        openWorkspaceInsights()
                    }
                    sidebarDestination("Recently opened", icon: "clock", selected: activePage == "recent") {
                        navigate(to: "recent")
                    }
                    if !pinnedVisibleRepositories.isEmpty {
                        sidebarCaption("Pinned")
                        ForEach(pinnedVisibleRepositories, id: \.path) { shellFolderRow($0) }
                    }
                    if !otherVisibleRepositories.isEmpty {
                        sidebarCaption("Workspace folders")
                        ForEach(otherVisibleRepositories, id: \.path) { shellFolderRow($0) }
                    }
                    if repositories.isEmpty {
                        Text("Add a folder to get started.")
                            .foregroundStyle(Color.textSecondary).padding(12)
                    } else if visibleRepositories.isEmpty {
                        Text("No matching folders.").foregroundStyle(Color.textSecondary).padding(12)
                    }
                }
                .padding(.horizontal, 8)
            }
            if !selectedRepositoryPaths.isEmpty {
                Label("\(selectedRepositoryPaths.count) selected", systemImage: "checkmark.circle")
                    .foregroundStyle(Color.textSecondary)
                    .padding(12)
            }
            if let errorMessage {
                Text(errorMessage).font(.caption).foregroundStyle(Color.statusWarning).padding(10)
            }
            if isImporting { ProgressView("Checking folders…").controlSize(.small).padding(10) }
        }
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(Color.canvasBackground)
        .dropDestination(for: URL.self) { urls, _ in addRepositories(urls); return true }
    }

    private func sidebarCaption(_ title: String) -> some View {
        Text(title.uppercased())
            .rbwmFont(size: 10, weight: .bold)
            .tracking(1.3)
            .foregroundStyle(Color.textSecondary)
            .padding(.horizontal, 10)
            .padding(.top, 10)
            .padding(.bottom, 3)
    }

    private func sidebarDestination(_ title: String, icon: String, selected: Bool,
                                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .rbwmFont(size: 12, weight: selected ? .semibold : .regular)
                .foregroundStyle(selected ? Color.themeAccent : Color.textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 9)
                .background(selected ? Color.cardSelected : .clear, in: RoundedRectangle(cornerRadius: 9))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func shellFolderRow(_ folder: URL) -> some View {
        HStack(spacing: 6) {
            if selectingFolders {
                Toggle("", isOn: Binding(
                    get: { selectedRepositoryPaths.contains(folder.path) },
                    set: { selected in
                        if selected { selectedRepositoryPaths.insert(folder.path) }
                        else { selectedRepositoryPaths.remove(folder.path) }
                    }
                ))
                .toggleStyle(.checkbox)
                .labelsHidden()
            }
            Button {
                navigate(to: folder.path)
            } label: {
                HStack(spacing: 9) {
                    Image(systemName: "folder")
                        .foregroundStyle(Color.textSecondary)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(folder.lastPathComponent)
                            .rbwmFont(
                                size: 13,
                                weight: activePage == folder.path || repositoryInfoRoot(for: activePage)?.path == folder.path
                                    ? .semibold
                                    : .medium
                            )
                            .foregroundStyle(Color.textPrimary)
                            .lineLimit(1)
                        if let status = repositoryStatuses[folder.path] {
                            Text("\(status.branch ?? "Detached") · \(status.entries.isEmpty ? "Clean" : "\(status.entries.count) changes")")
                                .font(.caption).foregroundStyle(Color.textSecondary).lineLimit(1)
                        } else {
                            Text((folder.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath)
                                .font(.caption).foregroundStyle(Color.textSecondary).lineLimit(1).truncationMode(.middle)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button {
                openRepositoryInfo(folder)
            } label: {
                Image(systemName: "info.circle").foregroundStyle(Color.textSecondary)
            }
            .buttonStyle(.plain)
            .help("Repository information")
            Menu {
                repositoryActions(folder)
            } label: {
                Image(systemName: "ellipsis").foregroundStyle(Color.textSecondary)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(width: 20)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .background(activePage == folder.path ? Color.cardSelected : .clear,
                    in: RoundedRectangle(cornerRadius: 9))
        .contextMenu { repositoryActions(folder) }
    }

    private var shellContent: some View {
        Group {
            if isHomePage(activePage) {
                homeCanvas
            } else if activePage == "recent" {
                recentCanvas
            } else if activePage == "insights" {
                WorkspaceInsightsView(
                    workspaceID: activeWorkspaceID,
                    onOpenRepositoryInfo: openRepositoryInfo
                )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let root = repositoryInfoRoot(for: activePage) {
                RepositoryInfoView(root: root)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                repositoryDetail
            }
        }
    }

    private var homeMatches: [URL] {
        let query = homeQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        return Array(repositories.filter {
            $0.lastPathComponent.localizedCaseInsensitiveContains(query) ||
                $0.path.localizedCaseInsensitiveContains(query)
        }.prefix(6))
    }

    private var homeCanvas: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 10) {
                    NorthPoleEyebrow(title: "Workspace overview")
                    Text("NorthPole Git")
                        .rbwmFont(size: 38, weight: .bold)
                        .foregroundStyle(Color.textPrimary)
                    Text("Your local workspace for repositories, changes and branches.")
                        .rbwmFont(size: 16)
                        .foregroundStyle(Color.textSecondary)
                    HStack(spacing: 9) {
                        Button { chooseRepositories() } label: {
                            Label("Add folders", systemImage: "folder.badge.plus")
                        }
                        .buttonStyle(NorthPoleActionStyle(prominent: true))
                        Button { isDiscoveryPresented = true } label: {
                            Label("Discover", systemImage: "folder.badge.questionmark")
                        }
                        .buttonStyle(NorthPoleActionStyle())
                        Button { Task { await refreshRepositoryKinds() } } label: {
                            Label(isRefreshingRepositories ? "Refreshing…" : "Refresh workspace", systemImage: "arrow.clockwise")
                        }
                        .buttonStyle(NorthPoleActionStyle())
                        .disabled(isRefreshingRepositories || repositories.isEmpty)
                        Button { openWorkspaceInsights() } label: {
                            Label("Workspace insights", systemImage: "square.grid.2x2")
                        }
                        .buttonStyle(NorthPoleActionStyle())
                    }
                    .padding(.top, 4)
                }

                HStack(spacing: 9) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Color.textSecondary)
                    TextField("Find a folder in this workspace", text: $homeQuery)
                        .textFieldStyle(.plain)
                        .rbwmTextInputShortcutScope()
                        .onSubmit {
                            if let match = homeMatches.first { navigate(to: match.path); homeQuery = "" }
                        }
                }
                .padding(13)
                .background(Color.searchAddressBackground, in: RoundedRectangle(cornerRadius: 12))
                .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Color.outline) }

                if !homeQuery.isEmpty {
                    if homeMatches.isEmpty { Text("No matching folders.").foregroundStyle(Color.textSecondary) }
                    ForEach(homeMatches, id: \.path) { folder in
                        Button { navigate(to: folder.path); homeQuery = "" } label: {
                            Label(folder.lastPathComponent, systemImage: "folder")
                                .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                        }
                        .buttonStyle(.plain)
                    }
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text(activeWorkspace?.name ?? "Workspace")
                        .font(.system(size: 17, weight: .semibold))
                    HStack(spacing: 10) {
                        homeMetric("Folders", value: repositories.count, icon: "folder") {
                            sidebarVisible = true
                            sidebarSearchFocused = true
                        }
                        homeMetric("With changes", value: repositories.compactMap { repositoryStatuses[$0.path] }.filter { !$0.entries.isEmpty }.count,
                                   icon: "doc.text") { openWorkspaceInsights() }
                        homeMetric("Ahead of upstream", value: repositories.compactMap { repositoryStatuses[$0.path] }.filter { $0.ahead > 0 }.count,
                                   icon: "arrow.up.circle") { openWorkspaceInsights() }
                    }
                }

                WorkspaceCommandCenterView(
                    repositories: repositories,
                    statuses: repositoryStatuses,
                    onOpenRepository: { navigate(to: $0.path) },
                    onOpenInsights: { openWorkspaceInsights() },
                    onRefresh: { await refreshRepositoryKinds() }
                )
                RepositoryCollectionsView(
                    repositories: repositories,
                    onOpenRepository: { navigate(to: $0.path) }
                )
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Recently opened").font(.system(size: 17, weight: .semibold))
                        Spacer()
                        Button("View recent") { navigate(to: "recent") }.buttonStyle(.plain)
                            .foregroundStyle(Color.textSecondary)
                    }
                    let paths = (try? JSONDecoder().decode([String].self, from: Data(recentFoldersJSON.utf8))) ?? []
                    let recent = paths.compactMap { path in repositories.first { $0.path == path } }
                    if recent.isEmpty {
                        Text("Folders you open will appear here.")
                            .foregroundStyle(Color.textSecondary).padding(14)
                    } else {
                        ForEach(Array(recent.prefix(5)), id: \.path) { folder in shellFolderRow(folder) }
                    }
                }
            }
            .frame(maxWidth: 800, alignment: .leading)
            .padding(28)
            .frame(maxWidth: .infinity, alignment: .top)
        }
    }

    private func homeMetric(_ title: String, value: Int, icon: String,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: icon).foregroundStyle(Color.themeAccent)
                Text("\(value)").rbwmFont(size: 27, weight: .bold).monospacedDigit()
                Text(title).font(.caption).foregroundStyle(Color.textSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .modifier(NorthPoleSurface())
        }
        .buttonStyle(.plain)
    }

    private func homeAction(_ title: String, subtitle: String, icon: String,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon).font(.system(size: 17)).foregroundStyle(Color.textSecondary)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.system(size: 14, weight: .semibold))
                    Text(subtitle).font(.caption).foregroundStyle(Color.textSecondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.textSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .modifier(NorthPoleSurface())
        }
        .buttonStyle(.plain)
    }

    private var recentCanvas: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Recent folders").font(.title.bold())
                let paths = (try? JSONDecoder().decode([String].self, from: Data(recentFoldersJSON.utf8))) ?? []
                let recent = paths.compactMap { path in repositories.first { $0.path == path } }
                if recent.isEmpty { Text("Open a folder to see it here.").foregroundStyle(Color.textSecondary) }
                ForEach(recent, id: \.path) { folder in shellFolderRow(folder) }
            }
            .padding(24)
            .frame(maxWidth: 760, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .top)
    }

    private func shellIcon(_ icon: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .medium))
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }

    private func railButton(_ icon: String, title: String, selected: Bool,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: selected ? .semibold : .regular))
                .frame(width: 26, height: 26)
                .foregroundStyle(selected ? Color.themeAccent : Color.textSecondary)
                .background(selected ? Color.cardSelected : .clear,
                            in: RoundedRectangle(cornerRadius: 10))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
    }

    private func isHomePage(_ page: String) -> Bool {
        page == "home" || page.hasPrefix("home:")
    }

    private func tabTitle(_ tab: String) -> String {
        if isHomePage(tab) { return "Home" }
        if let root = repositoryInfoRoot(for: tab) { return "\(root.lastPathComponent) · Info" }
        return switch tab {
        case "home": "Home"
        case "recent": "Recent"
        case "insights": "Insights"
        default: URL(fileURLWithPath: tab).lastPathComponent
        }
    }

    private func tabIcon(_ tab: String) -> String {
        if isHomePage(tab) { return "house" }
        if isRepositoryInfoPage(tab) { return "info.circle" }
        return switch tab {
        case "home": "house"
        case "recent": "clock"
        case "insights": "square.grid.2x2"
        default: "folder"
        }
    }

    private func openWorkspaceInsights() {
        navigate(to: "insights")
    }

    private func openRepositoryInfo(_ root: URL) {
        let standardizedRoot = root.standardizedFileURL
        selectedRepositoryPath = standardizedRoot.path
        navigate(to: repositoryInfoPage(for: standardizedRoot))
    }

    private func repositoryInfoPage(for root: URL) -> String {
        "repository-info:" + root.standardizedFileURL.path
    }

    private func isRepositoryInfoPage(_ page: String) -> Bool {
        page.hasPrefix("repository-info:")
    }

    private func repositoryInfoRoot(for page: String) -> URL? {
        guard isRepositoryInfoPage(page) else { return nil }
        let path = String(page.dropFirst("repository-info:".count))
        guard !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path).standardizedFileURL
    }

    private func navigate(to page: String) {
        if !tabs.contains(page) { tabs.append(page) }
        if activePage != page {
            navigationHistory = Array(navigationHistory.prefix(historyIndex + 1)) + [page]
            historyIndex = navigationHistory.count - 1
        }
        showPage(page)
    }

    private func showPage(_ page: String) {
        activePage = page
        if let root = repositoryInfoRoot(for: page) {
            selectedRepositoryPath = root.path
            return
        }
        guard repositories.contains(where: { $0.path == page }) else { return }
        if isCompactViewport { sidebarVisible = false }
        selectedRepositoryPath = page
        var recent = (try? JSONDecoder().decode([String].self, from: Data(recentFoldersJSON.utf8))) ?? []
        recent.removeAll { $0 == page }
        recent.insert(page, at: 0)
        if let data = try? JSONEncoder().encode(Array(recent.prefix(30))),
           let json = String(data: data, encoding: .utf8) { recentFoldersJSON = json }
    }

    private func moveHistory(_ delta: Int) {
        let index = historyIndex + delta
        guard navigationHistory.indices.contains(index) else { return }
        historyIndex = index
        showPage(navigationHistory[index])
    }

    private func discardTabs(for paths: Set<String>) {
        tabs.removeAll { paths.contains($0) }
        navigationHistory.removeAll { paths.contains($0) }
        if navigationHistory.isEmpty { navigationHistory = ["home"] }
        historyIndex = min(historyIndex, navigationHistory.count - 1)
        if paths.contains(activePage) { showPage(navigationHistory[historyIndex]) }
    }

    private func closeTab(_ page: String) {
        tabs.removeAll { $0 == page }
        navigationHistory = navigationHistory.filter { $0 != page }
        historyIndex = max(0, navigationHistory.count - 1)
        if navigationHistory.isEmpty { navigationHistory = ["home"]; historyIndex = 0 }
        showPage(navigationHistory[historyIndex])
    }

    private var workspacePicker: some View {
        VStack(spacing: 8) {
            ForEach(workspaces) { workspace in
                HStack(spacing: 6) {
                    Button {
                        activateWorkspace(workspace)
                    } label: {
                        HStack {
                            Text(workspace.name)
                                .rbwmFont(size: 13, weight: workspace.id.uuidString == activeWorkspaceID ? .semibold : .regular)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                            if workspace.id.uuidString == activeWorkspaceID {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 11, weight: .semibold))
                            }
                        }
                        .foregroundStyle(workspace.id.uuidString == activeWorkspaceID ? Color.themeAccent : Color.primary)
                        .padding(.horizontal, 10)
                        .frame(height: 36)
                        .background(
                            workspace.id.uuidString == activeWorkspaceID ? Color.themeAccent.opacity(0.1) : .clear,
                            in: RoundedRectangle(cornerRadius: 9)
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Switch to \(workspace.name) workspace")

                    if workspace.name != "Default" {
                        Button {
                            deleteWorkspace(workspace)
                        } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 11))
                                .foregroundStyle(Color.statusDanger)
                                .frame(width: 28, height: 30)
                        }
                        .buttonStyle(.plain)
                        .help("Delete \(workspace.name) workspace")
                        .accessibilityLabel("Delete \(workspace.name) workspace")
                    }
                }
            }

            Divider()

            HStack(spacing: 6) {
                TextField("New workspace…", text: $newWorkspaceName)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(createWorkspace)
                Button(action: createWorkspace) {
                    Label("Create", systemImage: "folder.badge.plus")
                        .labelStyle(.titleAndIcon)
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 9)
                        .frame(height: 30)
                        .background(Color.themeAccent.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
                .disabled(newWorkspaceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(12)
        .frame(width: 320)
    }

    private var repositoryDetail: some View {
        Group {
            if let selectedRepository {
                if nonGitRepositoryPaths.contains(selectedRepository.path) {
                    VStack(spacing: 12) {
                        Image(systemName: "arrow.triangle.branch")
                            .font(.system(size: 36))
                            .foregroundStyle(Color.themeAccent)
                        Text("Git is not initialized")
                            .rbwmFont(size: 18, weight: .semibold)
                        Text("Initialize Git for this folder to open its Git workspace.")
                            .rbwmFont(size: 12)
                            .foregroundStyle(Color.textSecondary)
                        Button("Initialize Git") {
                            openWindow(value: GitInitializationWindow(root: selectedRepository))
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    GitPanel(folderURL: selectedRepository, isStandalone: true)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .padding(20)
                }
            } else {
                ContentUnavailableView(
                    "Select a folder",
                    systemImage: "arrow.triangle.branch",
                    description: Text("Choose a folder from the sidebar, or drop folders there to add more.")
                )
            }
        }
        .frame(minWidth: 320, maxWidth: .infinity, minHeight: 420, maxHeight: .infinity)
        .background(Color.canvasBackground.ignoresSafeArea())
    }

    @ViewBuilder
    private func repositoryActions(_ repository: URL) -> some View {
        Button("Repository information", systemImage: "info.circle") {
            openRepositoryInfo(repository)
        }
        if !nonGitRepositoryPaths.contains(repository.path) {
            Button("Publish to GitHub…", systemImage: "arrow.up.to.line") {
                openWindow(value: RepositoryPublishWindow(root: repository))
            }
            Button("Open in external GW", systemImage: "macwindow") {
                openWindow(value: GitWorkspaceWindow(root: repository))
            }
            Divider()
        }
        if nonGitRepositoryPaths.contains(repository.path) {
            Button("Initialize Git", systemImage: "arrow.triangle.branch") {
                openWindow(value: GitInitializationWindow(root: repository))
            }
            Divider()
        }
        Button("Reveal in Finder", systemImage: "folder") {
            NSWorkspace.shared.activateFileViewerSelecting([repository])
        }
        Button("Open in Finder", systemImage: "folder") {
            NSWorkspace.shared.open(repository)
        }
        Button("Rename Folder…", systemImage: "pencil") {
            folderRenameTarget = FolderRenameTarget(url: repository)
        }
        Button("Open in Terminal", systemImage: "terminal") {
            openRepositoryInTerminal(repository)
        }
        if let applicationURL = Self.visualStudioCodeApplicationURL {
            Button("Open in Visual Studio Code", systemImage: "curlybraces") {
                openRepository(repository, with: applicationURL)
            }
        }
        Divider()
        let isPinned = pinnedRepositoryPaths.contains(repository.path)
        Button(isPinned ? "Unpin" : "Pin", systemImage: isPinned ? "pin.slash" : "pin") {
            pinRepositories([repository], isPinned: !isPinned)
        }
        Divider()
        Button("Remove from NorthPole", systemImage: "minus.circle", role: .destructive) {
            removeRepository(repository)
        }
    }

    private static var visualStudioCodeApplicationURL: URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.microsoft.VSCode")
            ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.microsoft.VSCodeInsiders")
    }

    @ViewBuilder
    private var batchRepositoryActions: some View {
        let repositories = selectedRepositoryURLs
        Button("Reveal in Finder", systemImage: "folder") {
            NSWorkspace.shared.activateFileViewerSelecting(repositories)
        }
        Button("Open in Finder", systemImage: "folder") {
            repositories.forEach { NSWorkspace.shared.open($0) }
        }
        Button("Open in Terminal", systemImage: "terminal") {
            repositories.forEach(openRepositoryInTerminal)
        }
        if let applicationURL = Self.visualStudioCodeApplicationURL {
            Button("Open in Visual Studio Code", systemImage: "curlybraces") {
                repositories.forEach { openRepository($0, with: applicationURL) }
            }
        }
        Divider()
        let allPinned = !repositories.isEmpty && repositories.allSatisfy {
            pinnedRepositoryPaths.contains($0.path)
        }
        Button(allPinned ? "Unpin" : "Pin", systemImage: allPinned ? "pin.slash" : "pin") {
            pinRepositories(repositories, isPinned: !allPinned)
        }
        Divider()
        Button("Remove from NorthPole", systemImage: "minus.circle", role: .destructive) {
            removeRepositories(repositories)
        }
    }

    private var selectedRepositoryURLs: [URL] {
        repositories.filter { selectedRepositoryPaths.contains($0.path) }
    }

    private func selectAllVisibleRepositories() {
        selectedRepositoryPaths = Set(visibleRepositories.map(\.path))
    }

    private func openRepositoryInTerminal(_ repository: URL) {
        Task {
            do {
                try await TerminalFolderLauncher().openFolder(at: repository)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func openRepository(_ repository: URL, with applicationURL: URL) {
        NSWorkspace.shared.open(
            [repository],
            withApplicationAt: applicationURL,
            configuration: NSWorkspace.OpenConfiguration()
        ) { _, error in
            guard let error else { return }
            Task { @MainActor in errorMessage = error.localizedDescription }
        }
    }

    private func createWorkspace() {
        let name = newWorkspaceName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 64 else {
            errorMessage = "Workspace names must contain between 1 and 64 characters."
            return
        }
        let normalizedName = name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        guard !workspaces.contains(where: {
            $0.name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current) == normalizedName
        }) else {
            errorMessage = "A workspace with that name already exists."
            return
        }

        saveActiveWorkspaceSnapshot()
        let workspace = NorthPoleWorkspace(name: name)
        workspaces.append(workspace)
        activeWorkspaceID = workspace.id.uuidString
        loadWorkspace(workspace)
        persistWorkspaces()
        newWorkspaceName = ""
        errorMessage = nil
        isWorkspacePickerPresented = false
    }

    private func activateWorkspace(_ workspace: NorthPoleWorkspace) {
        guard workspace.id.uuidString != activeWorkspaceID else {
            isWorkspacePickerPresented = false
            return
        }
        saveActiveWorkspaceSnapshot()
        activeWorkspaceID = workspace.id.uuidString
        loadWorkspace(workspace)
        isWorkspacePickerPresented = false
    }

    private func deleteWorkspace(_ workspace: NorthPoleWorkspace) {
        guard workspace.name != "Default", workspaces.count > 1 else { return }
        workspaces.removeAll { $0.id == workspace.id }
        persistWorkspaces()
        if workspace.id.uuidString == activeWorkspaceID, let fallback = workspaces.first {
            activeWorkspaceID = fallback.id.uuidString
            loadWorkspace(fallback)
        }
    }

    private func saveActiveWorkspaceSnapshot() {
        guard let index = workspaces.firstIndex(where: { $0.id.uuidString == activeWorkspaceID }) else { return }
        workspaces[index].folderPaths = repositories.map(\.path)
        workspaces[index].selectedFolderPath = selectedRepositoryPath
        persistWorkspaces()
    }

    private func updateActiveWorkspaceSelection(_ path: String?) {
        guard let index = workspaces.firstIndex(where: { $0.id.uuidString == activeWorkspaceID }) else { return }
        workspaces[index].selectedFolderPath = path
        persistWorkspaces()
    }

    private func loadWorkspace(_ workspace: NorthPoleWorkspace) {
        repositories = workspace.folderPaths.map { URL(fileURLWithPath: $0).standardizedFileURL }
        selectedRepositoryPaths.removeAll()
        filterText = ""
        selectedRepositoryPath = repositories.contains(where: { $0.path == workspace.selectedFolderPath })
            ? workspace.selectedFolderPath
            : repositories.first?.path
        savedSelectedRepositoryPath = selectedRepositoryPath ?? ""
        Task { await refreshRepositoryKinds() }
    }

    private func persistWorkspaces() {
        do {
            let data = try JSONEncoder().encode(workspaces)
            guard let json = String(data: data, encoding: .utf8) else {
                errorMessage = "Workspaces could not be saved as UTF-8."
                return
            }
            savedWorkspacesJSON = json
        } catch {
            errorMessage = "Workspaces could not be saved: \(error.localizedDescription)"
        }
    }

    private func restoreRepositories() {
        if let data = savedWorkspacesJSON.data(using: .utf8),
           let savedWorkspaces = try? JSONDecoder().decode([NorthPoleWorkspace].self, from: data),
           !savedWorkspaces.isEmpty {
            workspaces = savedWorkspaces
            let workspace = workspaces.first(where: { $0.id.uuidString == activeWorkspaceID }) ?? workspaces[0]
            activeWorkspaceID = workspace.id.uuidString
            loadWorkspace(workspace)
            Task { await refreshPinnedRepositories() }
            return
        }

        guard let data = savedRepositoryPaths.data(using: .utf8) else {
            errorMessage = "The saved repository list could not be decoded."
            return
        }
        do {
            let paths = try JSONDecoder().decode([String].self, from: data)
            repositories = paths.map { URL(fileURLWithPath: $0).standardizedFileURL }
            selectedRepositoryPath = repositories.contains { $0.path == savedSelectedRepositoryPath }
                ? savedSelectedRepositoryPath
                : repositories.first?.path
            let workspace = NorthPoleWorkspace(
                name: "Default",
                folderPaths: repositories.map(\.path),
                selectedFolderPath: selectedRepositoryPath
            )
            workspaces = [workspace]
            activeWorkspaceID = workspace.id.uuidString
            persistWorkspaces()
            Task { await refreshRepositoryKinds() }
            Task { await refreshPinnedRepositories() }
        } catch {
            errorMessage = "The saved repository list could not be loaded: \(error.localizedDescription)"
        }
    }

    private func chooseRepositories() {
        let panel = NSOpenPanel()
        panel.title = "Add Folders"
        panel.message = "Choose one or several local folders. Git repositories are detected automatically."
        panel.prompt = "Add Folders"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.canCreateDirectories = false
        guard panel.runModal() == .OK else { return }
        addRepositories(panel.urls)
    }

    private func addRepositories(_ candidates: [URL]) {
        guard !candidates.isEmpty else { return }
        isImporting = true
        errorMessage = nil

        Task {
            var accepted: [URL] = []
            var nonGitPaths = Set<String>()
            var failures: [String] = []
            for candidate in candidates {
                let folder = candidate.standardizedFileURL
                do {
                    let values = try folder.resourceValues(forKeys: [.isDirectoryKey])
                    guard values.isDirectory == true else {
                        failures.append("\(folder.lastPathComponent) is not a folder.")
                        continue
                    }
                    let status = try? await GitService().status(for: folder)
                    let repository = status?.root.standardizedFileURL ?? folder
                    accepted.append(repository)
                    if status == nil {
                        nonGitPaths.insert(repository.path)
                    }
                } catch {
                    failures.append("\(folder.lastPathComponent): \(error.localizedDescription)")
                }
            }

            var merged = repositories
            var knownPaths = Set(merged.map(\.path))
            for repository in accepted where knownPaths.insert(repository.path).inserted {
                merged.append(repository)
            }
            repositories = merged
            nonGitRepositoryPaths.formUnion(nonGitPaths)
            for repository in accepted where !nonGitPaths.contains(repository.path) {
                nonGitRepositoryPaths.remove(repository.path)
            }
            if selectedRepositoryPath == nil, let first = accepted.first {
                selectedRepositoryPath = first.path
            }
            persistRepositories()
            await refreshRepositoryKinds()
            errorMessage = failures.isEmpty ? nil : failures.joined(separator: "\n")
            isImporting = false
        }
    }

    private func refreshRepositoryKinds() async {
        guard !isRefreshingRepositories else { return }
        let roots = repositories
        guard !roots.isEmpty else { return }
        isRefreshingRepositories = true
        defer { isRefreshingRepositories = false }
        var nextIndex = 0
        var results: [(URL, RepositoryStatusRefreshResult)] = []
        await withTaskGroup(of: (URL, RepositoryStatusRefreshResult).self) { group in
            while nextIndex < min(6, roots.count) {
                let root = roots[nextIndex]
                group.addTask {
                    do { return (root, .success(try await GitService().status(for: root, forceRefresh: true))) }
                    catch { return (root, .failure(error.localizedDescription)) }
                }
                nextIndex += 1
            }
            while let result = await group.next() {
                results.append(result)
                if nextIndex < roots.count {
                    let root = roots[nextIndex]
                    group.addTask {
                        do { return (root, .success(try await GitService().status(for: root, forceRefresh: true))) }
                        catch { return (root, .failure(error.localizedDescription)) }
                    }
                    nextIndex += 1
                }
            }
        }
        var failures: [String] = []
        for (root, result) in results {
            let path = root.standardizedFileURL.path
            switch result {
            case .success(let status):
                if let status {
                    repositoryStatuses[path] = status
                    nonGitRepositoryPaths.remove(path)
                } else {
                    repositoryStatuses.removeValue(forKey: path)
                    nonGitRepositoryPaths.insert(path)
                }
            case .failure(let message):
                if let previous = repositoryStatuses[path] {
                    repositoryStatuses[path] = previous.markingStale(message)
                } else {
                    failures.append("\(root.lastPathComponent): \(message)")
                }
            }
        }
        if !failures.isEmpty { errorMessage = failures.joined(separator: "\n") }
    }

    private func refreshRepositoryKind(at folder: URL) async {
        let path = folder.standardizedFileURL.path
        do {
            if let status = try await GitService().status(for: folder, forceRefresh: true) {
                repositoryStatuses[path] = status
                nonGitRepositoryPaths.remove(path)
            } else {
                repositoryStatuses.removeValue(forKey: path)
                nonGitRepositoryPaths.insert(path)
            }
        } catch {
            if let previous = repositoryStatuses[path] {
                repositoryStatuses[path] = previous.markingStale(error.localizedDescription)
            } else {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func removeRepository(_ repository: URL) {
        repositories.removeAll { $0.path == repository.path }
        discardTabs(for: [repository.path])
        repositoryStatuses.removeValue(forKey: repository.path)
        selectedRepositoryPaths.remove(repository.path)
        if selectedRepositoryPath == repository.path {
            selectedRepositoryPath = repositories.first?.path
        }
        persistRepositories()
    }

    private func removeRepositories(_ selectedRepositories: [URL]) {
        let paths = Set(selectedRepositories.map(\.path))
        repositories.removeAll { paths.contains($0.path) }
        discardTabs(for: paths)
        for path in paths { repositoryStatuses.removeValue(forKey: path) }
        selectedRepositoryPaths.subtract(paths)
        if let selected = selectedRepositoryPath, paths.contains(selected) {
            selectedRepositoryPath = repositories.first?.path
        }
        persistRepositories()
    }

    private func renameRepositoryFolder(at source: URL, to proposedName: String) async throws {
        let name = proposedName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty,
              name != ".",
              name != "..",
              !name.contains("/"),
              !name.contains(where: \.isNewline) else {
            throw FolderRenameError.invalidName
        }
        let oldRoot = source.standardizedFileURL
        let newRoot = oldRoot.deletingLastPathComponent()
            .appendingPathComponent(name, isDirectory: true)
            .standardizedFileURL
        guard oldRoot != newRoot else { return }

        try await Task.detached(priority: .userInitiated) {
            guard try oldRoot.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
                throw FolderRenameError.sourceUnavailable
            }
            guard !FileManager.default.fileExists(atPath: newRoot.path) else {
                throw FolderRenameError.destinationExists
            }
            try FileManager.default.moveItem(at: oldRoot, to: newRoot)
        }.value

        let oldPath = oldRoot.path
        let newPath = newRoot.path
        func updatedTab(_ path: String) -> String {
            Self.renamedPath(path, from: oldPath, to: newPath) ?? path
        }
        tabs = tabs.map(updatedTab)
        navigationHistory = navigationHistory.map(updatedTab)
        activePage = updatedTab(activePage)
        repositoryStatuses.removeValue(forKey: oldPath)
        repositories = repositories.map { repository in
            let path = Self.renamedPath(repository.path, from: oldPath, to: newPath)
            return path.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? repository
        }
        if let selectedRepositoryPath {
            self.selectedRepositoryPath = Self.renamedPath(selectedRepositoryPath, from: oldPath, to: newPath)
                ?? selectedRepositoryPath
        }
        selectedRepositoryPaths = Set(selectedRepositoryPaths.map {
            Self.renamedPath($0, from: oldPath, to: newPath) ?? $0
        })
        nonGitRepositoryPaths = Set(nonGitRepositoryPaths.map {
            Self.renamedPath($0, from: oldPath, to: newPath) ?? $0
        })
        pinnedRepositoryPaths = Set(pinnedRepositoryPaths.map {
            Self.renamedPath($0, from: oldPath, to: newPath) ?? $0
        })
        for index in workspaces.indices {
            workspaces[index].folderPaths = workspaces[index].folderPaths.map {
                Self.renamedPath($0, from: oldPath, to: newPath) ?? $0
            }
            if let selectedPath = workspaces[index].selectedFolderPath {
                workspaces[index].selectedFolderPath = Self.renamedPath(selectedPath, from: oldPath, to: newPath)
                    ?? selectedPath
            }
        }

        persistRepositories()

        do {
            try await PinnedStore.shared.updatePaths(renaming: oldRoot, to: newRoot)
            await refreshPinnedRepositories()
        } catch {
            errorMessage = "Folder renamed, but pinned items could not be updated: \(error.localizedDescription)"
        }
    }

    private static func renamedPath(_ path: String, from oldRoot: String, to newRoot: String) -> String? {
        guard path == oldRoot || path.hasPrefix(oldRoot + "/") else { return nil }
        return newRoot + String(path.dropFirst(oldRoot.count))
    }

    private func pinRepositories(_ repositories: [URL], isPinned: Bool) {
        Task {
            do {
                for repository in repositories {
                    try await PinnedStore.shared.setPinned(repository, isPinned: isPinned)
                }
                await refreshPinnedRepositories()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func refreshPinnedRepositories() async {
        do {
            let pinned = try await PinnedStore.shared.pinnedURLs()
            pinnedRepositoryPaths = Set(pinned.map { $0.standardizedFileURL.path })
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func persistRepositories() {
        if let index = workspaces.firstIndex(where: { $0.id.uuidString == activeWorkspaceID }) {
            workspaces[index].folderPaths = repositories.map(\.path)
            workspaces[index].selectedFolderPath = selectedRepositoryPath
            persistWorkspaces()
        }
        do {
            let data = try JSONEncoder().encode(repositories.map(\.path))
            guard let json = String(data: data, encoding: .utf8) else {
                errorMessage = "The repository list could not be saved as UTF-8."
                return
            }
            savedRepositoryPaths = json
        } catch {
            errorMessage = "The repository list could not be saved: \(error.localizedDescription)"
        }
    }
}

private struct FolderRenameSheet: View {
    let url: URL
    let onRename: (String) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var isRenaming = false
    @State private var errorMessage: String?

    init(url: URL, onRename: @escaping (String) async throws -> Void) {
        self.url = url
        self.onRename = onRename
        _name = State(initialValue: url.lastPathComponent)
    }

    private var normalizedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var validationMessage: String? {
        guard !normalizedName.isEmpty,
              normalizedName != ".",
              normalizedName != "..",
              !normalizedName.contains("/"),
              !normalizedName.contains(where: \.isNewline) else {
            return "Enter a valid folder name without a slash."
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Rename Folder")
                    .rbwmFont(size: 19, weight: .bold)
                Text("This changes the folder’s name on this device and updates its saved NorthPole workspace paths.")
                    .rbwmFont(size: 12)
                    .foregroundStyle(Color.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            TextField("Folder name", text: $name)
                .textFieldStyle(.roundedBorder)
                .disabled(isRenaming)
                .accessibilityIdentifier("northpole.renameFolder.name")
            if let validationMessage {
                Text(validationMessage)
                    .rbwmFont(size: 11)
                    .foregroundStyle(Color.statusWarning)
            }
            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .rbwmFont(size: 12)
                    .foregroundStyle(Color.statusDanger)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(isRenaming)
                Button {
                    Task {
                        isRenaming = true
                        errorMessage = nil
                        defer { isRenaming = false }
                        do {
                            try await onRename(normalizedName)
                            dismiss()
                        } catch {
                            errorMessage = error.localizedDescription
                        }
                    }
                } label: {
                    if isRenaming {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("Rename Folder", systemImage: "pencil")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isRenaming || validationMessage != nil || normalizedName == url.lastPathComponent)
                .accessibilityIdentifier("northpole.renameFolder.confirm")
            }
        }
        .padding(22)
        .frame(width: 440)
    }
}


struct ShellWindowDragRegion: NSViewRepresentable {
    func makeNSView(context: Context) -> ShellDragView { ShellDragView() }
    func updateNSView(_ view: ShellDragView, context: Context) {}
}

final class ShellDragView: NSView {
    override var mouseDownCanMoveWindow: Bool { true }
    override func mouseDown(with event: NSEvent) {
        window?.performDrag(with: event)
    }
}

/// Positions native window controls within the shell header.
struct TrafficLightAlignment: NSViewRepresentable {
    func makeNSView(context: Context) -> TrafficLightAlignmentView { TrafficLightAlignmentView() }
    func updateNSView(_ view: TrafficLightAlignmentView, context: Context) { view.scheduleAlignment() }
}

final class TrafficLightAlignmentView: NSView {
    private var alignmentPending = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResizeNotification, object: nil)
        if let window {
            NotificationCenter.default.addObserver(self, selector: #selector(windowResized),
                name: NSWindow.didResizeNotification, object: window)
        }
        scheduleAlignment()
    }

    @objc private func windowResized() { scheduleAlignment() }

    override func layout() {
        super.layout()
        scheduleAlignment()
    }

    func scheduleAlignment() {
        guard !alignmentPending else { return }
        alignmentPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.alignmentPending = false
            self.alignButtons()
        }
    }

    private func alignButtons() {
        guard let window else { return }
        let kinds: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        for (index, kind) in kinds.enumerated() {
            guard let button = window.standardWindowButton(kind), let parent = button.superview else { continue }
            let screenCenter = NSPoint(
                x: window.frame.minX + ShellRailMetrics.trafficLightInset + CGFloat(index) * ShellRailMetrics.trafficLightSpacing,
                y: window.frame.maxY - ShellRailMetrics.thickness / 2
            )
            let center = parent.convert(window.convertPoint(fromScreen: screenCenter), from: nil)
            let origin = NSPoint(x: center.x - button.frame.width / 2, y: center.y - button.frame.height / 2)
            if abs(button.frame.minX - origin.x) > 0.5 || abs(button.frame.minY - origin.y) > 0.5 {
                button.setFrameOrigin(origin)
            }
        }
    }
}
