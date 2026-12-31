import AppKit
import SwiftUI

struct GitWorkspaceWindow: Codable, Hashable {
    let root: URL

    init(root: URL) {
        self.root = root.standardizedFileURL
    }
}

enum GitWorkspacePresentation: String, CaseIterable, Identifiable {
    case inline
    case standalone

    var id: Self { self }

    var title: String {
        switch self {
        case .inline: "Inline panel"
        case .standalone: "Standalone window"
        }
    }

    var explanation: String {
        switch self {
        case .inline: "Keep Git inside the browser's inspector panel."
        case .standalone: "Open Git as a full, independent workspace window."
        }
    }
}

struct GitWorkspaceWindowRoot: View {
    let target: GitWorkspaceWindow

    var body: some View {
        GitPanel(folderURL: target.root, isStandalone: true)
            .frame(minWidth: 900, minHeight: 680)
            .background(Color.canvasBackground.ignoresSafeArea())
            .background {
                GitWindowTitleAccessor(title: "Git — \(target.root.lastPathComponent)")
                    .frame(width: 0, height: 0)
            }
            .rbwmAppearance()
    }
}

private struct GitWindowTitleAccessor: NSViewRepresentable {
    let title: String

    func makeNSView(context: Context) -> GitWindowTitleView {
        let view = GitWindowTitleView()
        view.title = title
        return view
    }

    func updateNSView(_ view: GitWindowTitleView, context: Context) {
        view.title = title
    }
}

private final class GitWindowTitleView: NSView {
    var title = "" {
        didSet { window?.title = title }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.title = title
    }
}

/// Shared chrome for independent windows. The native traffic lights remain interactive.
struct ExternalWindowFrame<Content: View>: View {
    let title: String
    let icon: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                Color.clear.frame(width: ShellRailMetrics.trafficLightSpace, height: 1)
                Text(title)
                    .rbwmFont(size: 12, weight: .semibold)
                    .foregroundStyle(Color.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .foregroundStyle(Color.textSecondary)
            .frame(height: ShellRailMetrics.thickness)
            .background {
                ZStack {
                    Color.headerBackground
                    ShellWindowDragRegion()
                    TrafficLightAlignment()
                        .frame(width: 0, height: 0)
                }
            }

            HStack(spacing: 0) {
                VStack(spacing: 6) {
                    Image(systemName: icon)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color.textSecondary)
                        .frame(width: 26, height: 26)
                        .background(Color.cardSelected, in: RoundedRectangle(cornerRadius: 9))
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 6)
                .frame(width: ShellRailMetrics.thickness)
                .background(Color.headerBackground)

                content()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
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
        .background(ExternalTitlebarConfiguration(title: title).frame(width: 0, height: 0))
        .ignoresSafeArea(.container, edges: .top)
        .rbwmAppTypography()
        .rbwmAppearance()
    }
}

extension View {
    func externalWindowFrame(title: String, icon: String) -> some View {
        ExternalWindowFrame(title: title, icon: icon) { self }
    }
}

private struct ExternalTitlebarConfiguration: NSViewRepresentable {
    let title: String

    func makeNSView(context: Context) -> ExternalTitlebarView {
        let view = ExternalTitlebarView()
        view.title = title
        return view
    }

    func updateNSView(_ view: ExternalTitlebarView, context: Context) {
        view.title = title
        view.configure()
    }
}

private final class ExternalTitlebarView: NSView {
    var title = ""

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        configure()
    }

    func configure() {
        guard let window else { return }
        window.title = title
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.tabbingMode = .disallowed
        if !window.styleMask.contains(.fullSizeContentView) {
            window.styleMask.insert(.fullSizeContentView)
        }
    }
}
