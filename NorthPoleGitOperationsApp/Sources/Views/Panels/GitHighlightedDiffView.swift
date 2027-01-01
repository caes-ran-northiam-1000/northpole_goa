import AppKit
import SwiftUI
import WebKit

struct GitHighlightedDiffView: NSViewRepresentable {
    let diff: String
    let filePath: String?
    let colorScheme: ColorScheme
    var backgroundColorName: String? = nil
    @AppStorage("rbwm.accentsEnabled") private var accentsEnabled = true
    @Environment(\.rbwmFontFace) private var fontFace
    @Environment(\.rbwmTextScale) private var textScale

    func makeCoordinator() -> GitHighlightedDiffCoordinator { GitHighlightedDiffCoordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let webView = WKWebView()
        webView.navigationDelegate = context.coordinator
        webView.loadHTMLString(Self.html, baseURL: Bundle.main.resourceURL)
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.update(webView, diff: diff, filePath: filePath, colorScheme: colorScheme,
                                   fontFace: fontFace, textScale: textScale,
                                   backgroundColorName: backgroundColorName,
                                   accentsEnabled: accentsEnabled)
    }

    private static let html = #"""
    <!doctype html>
    <html>
    <head>
      <meta charset="utf-8">
      <meta name="viewport" content="width=device-width, initial-scale=1">
      <style>
        * { box-sizing: border-box; }
        html, body { margin: 0; min-height: 100%; }
        body {
          --background: #ffffff; --foreground: #1f2328; --muted: #59636e;
          --hunk: #ddf4ff; --added: rgba(46,160,67,.13); --removed: rgba(248,81,73,.14);
          background: var(--background); color: var(--foreground);
          font: var(--font-size, 13px) var(--font-family, -apple-system, system-ui, sans-serif);
        }
        body[data-theme="dark"] {
          --background: #0d1117; --foreground: #e6edf3; --muted: #8b949e;
          --hunk: #121d2f; --added: rgba(46,160,67,.2); --removed: rgba(248,81,73,.2);
        }
        #diff { min-width: max-content; padding: 8px 0; }
        .line { display:flex; min-height:1.55em; white-space:pre; }
        .marker { flex:0 0 2.2em; padding-left:.7em; color:var(--muted); user-select:none; }
        .code { padding-right:1em; }
        .add { background:var(--added); }
        .remove { background:var(--removed); }
        .meta { color:var(--muted); }
        .hunk { color:var(--hunk-text, #0969da); background:var(--hunk); }
        body[data-theme="dark"] .hunk { color:var(--hunk-text, #79c0ff); }
        .fallback { padding:12px; color:var(--muted); white-space:normal; line-height:1.5; }
        pre { white-space:pre; font:inherit; margin:0; padding:8px; }
      </style>
      <script src="diff-highlighter.js"></script>
    </head>
    <body data-theme="light"><main id="diff"></main></body>
    </html>
    """#
}

final class GitHighlightedDiffCoordinator: NSObject, WKNavigationDelegate {
    private struct Payload: Equatable {
        let diff: String
        let filePath: String?
        let theme: String
    }

    private struct ViewerStyle: Equatable {
        let theme: String
        let font: String
        let size: Double
        let background: String
        let foreground: String
        let muted: String
        let accent: String
        let added: String
        let removed: String
    }

    private var latestStyle: ViewerStyle?
    private var appliedStyle: ViewerStyle?
    private var latestPayload: Payload?
    private var renderedPayload: Payload?
    private var latestNotice: String?
    private var renderedNotice: String?
    private var pageLoaded = false

    func update(_ webView: WKWebView, diff: String, filePath: String?, colorScheme: ColorScheme,
                fontFace: String, textScale: CGFloat, backgroundColorName: String?,
                accentsEnabled: Bool) {
        let dark = colorScheme == .dark
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        func color(_ name: String, fallback: String) -> String {
            guard let asset = NSColor(named: NSColor.Name(name)), let appearance else { return fallback }
            var result = fallback
            appearance.performAsCurrentDrawingAppearance {
                guard let rgb = asset.usingColorSpace(.sRGB) else { return }
                result = String(format: "#%02X%02X%02X", Int(round(rgb.redComponent * 255)),
                                Int(round(rgb.greenComponent * 255)), Int(round(rgb.blueComponent * 255)))
            }
            return result
        }
        latestStyle = ViewerStyle(
            theme: dark ? "dark" : "light",
            font: fontFace.hasPrefix("system:") ? "" : fontFace,
            size: Double(13 * textScale),
            background: color(
                backgroundColorName ?? "cardBackground",
                fallback: dark ? "#2C2C2C" : "#FCFCFC"
            ),
            foreground: color("textPrimary", fallback: dark ? "#F4F4F4" : "#252525"),
            muted: color("textSecondary", fallback: dark ? "#A6A6A6" : "#727272"),
            accent: color(
                accentsEnabled ? "themeAccent" : "textSecondary",
                fallback: dark ? "#A6A6A6" : "#727272"
            ),
            added: accentsEnabled
                ? (dark ? "rgba(46,160,67,.2)" : "rgba(46,160,67,.13)")
                : (dark ? "rgba(255,255,255,.07)" : "rgba(0,0,0,.045)"),
            removed: accentsEnabled
                ? (dark ? "rgba(248,81,73,.2)" : "rgba(248,81,73,.14)")
                : (dark ? "rgba(255,255,255,.07)" : "rgba(0,0,0,.045)")
        )
        let assessment = GitDiffPolicy.assess(diff)
        latestNotice = assessment.notice
        latestPayload = assessment.notice == nil
            ? Payload(diff: diff, filePath: filePath, theme: colorScheme == .dark ? "dark" : "light")
            : nil
        renderIfNeeded(in: webView)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        pageLoaded = true
        renderIfNeeded(in: webView)
    }

    private func renderIfNeeded(in webView: WKWebView) {
        guard pageLoaded else { return }
        if let style = latestStyle, style != appliedStyle {
            appliedStyle = style
            webView.callAsyncJavaScript(
                """
                const body = document.body;
                body.dataset.theme = theme;
                body.style.setProperty('--font-family', font ? JSON.stringify(font) + ', -apple-system, system-ui, sans-serif' : '-apple-system, system-ui, sans-serif');
                body.style.setProperty('--font-size', size + 'px');
                body.style.setProperty('--background', background);
                body.style.setProperty('--foreground', foreground);
                body.style.setProperty('--muted', muted);
                body.style.setProperty('--hunk', 'color-mix(in srgb, ' + accent + ' 10%, transparent)');
                body.style.setProperty('--hunk-text', accent);
                body.style.setProperty('--added', added);
                body.style.setProperty('--removed', removed);
                """,
                arguments: ["theme": style.theme, "font": style.font, "size": style.size,
                            "background": style.background, "foreground": style.foreground,
                            "muted": style.muted, "accent": style.accent,
                            "added": style.added, "removed": style.removed],
                in: nil, in: .page
            ) { result in
                if case .failure(let error) = result {
                    NSLog("Git diff styling failed: %@", error.localizedDescription)
                }
            }
        }
        if let notice = latestNotice {
            guard notice != renderedNotice else { return }
            renderedNotice = notice
            renderedPayload = nil
            webView.callAsyncJavaScript(
                "const node = document.getElementById('diff'); node.className = 'fallback'; node.textContent = message;",
                arguments: ["message": notice],
                in: nil,
                in: .page
            ) { result in
                if case .failure(let error) = result {
                    NSLog("Git diff fallback could not be displayed: %@", error.localizedDescription)
                }
            }
            return
        }
        guard let payload = latestPayload, payload != renderedPayload else { return }
        renderedNotice = nil
        renderedPayload = payload
        webView.callAsyncJavaScript(
            "await window.rbwmRenderDiff(diff, filePath, colorScheme)",
            arguments: [
                "diff": payload.diff,
                "filePath": payload.filePath ?? "",
                "colorScheme": payload.theme
            ],
            in: nil,
            in: .page
        ) { result in
            if case .failure(let error) = result {
                NSLog("Shiki Git diff rendering failed: %@", error.localizedDescription)
            }
        }
    }
}
