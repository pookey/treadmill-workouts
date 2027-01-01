import PadKit
import SwiftUI
import WebKit

/// Two check-ins as one 3D figure inside another. The drawing is web/site/js/body3d.js, the same file the web page
/// runs, so the two always show the same thing. It's in the app itself, and nothing here goes online.
struct Body3DPage: View {
    let scene: Body3DScene
    @State private var failure: String?

    var body: some View {
        Group {
            if let failure {
                ContentUnavailableView("No 3D View", systemImage: "cube.transparent", description: Text(failure))
            } else {
                Body3DWeb(scene: scene, failure: $failure).ignoresSafeArea(edges: .bottom)
            }
        }
        .navigationTitle("3D Comparison")
        .navigationBarTitleDisplayMode(.inline)
        .privacySensitive()
    }
}

/// What `Body3D.Panel.show` takes.
struct Body3DScene: Encodable, Equatable {
    struct Part: Encodable, Equatable { var key: String, name: String, before: Double, after: Double, needed: Double }
    var sex: BodySex
    var heightCm: Double
    var parts: [Part]

    /// Nil when nothing was measured from photos in both.
    init?(_ a: BodyCheckIn, _ b: BodyCheckIn, trend: BodyTrend) {
        guard a.id != b.id else { return nil }
        let changes = Dictionary(uniqueKeysWithValues: BodyPart.allCases.compactMap { p in trend.change(.photo(p), from: a.id, to: b.id).map { (p, $0) } })
        parts = BodyPart.listed { changes[$0] != nil }.map { p in
            let c = changes[p]!
            return Part(key: p.rawValue, name: p.name, before: c.from.value, after: c.to.value, needed: c.needed)
        }
        sex = b.profile.sex
        heightCm = b.profile.heightCm
        if parts.isEmpty { return nil }
    }
}

private struct Body3DWeb: UIViewRepresentable {
    let scene: Body3DScene
    @Binding var failure: String?

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.isOpaque = false
        web.backgroundColor = .clear
        web.scrollView.backgroundColor = .clear
        context.coordinator.load(web)
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) { context.coordinator.parent = self }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        var parent: Body3DWeb
        private var crashes = 0
        init(_ parent: Body3DWeb) { self.parent = parent }

        func load(_ web: WKWebView) {
            func file(_ name: String, _ type: String) -> String? {
                Bundle.main.url(forResource: name, withExtension: type).flatMap { try? String(contentsOf: $0, encoding: .utf8) }
            }
            guard let script = file("body3d", "js"), let style = file("body3d", "css"), let figure = file("body3d", "json") else {
                // Not while the view is being made.
                Task { self.parent.failure = "Part of the app is missing. Install it again." }
                return
            }
            web.loadHTMLString("""
            <!DOCTYPE html><html lang="en"><head><meta charset="utf-8">
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'">
            <meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1, viewport-fit=cover">
            <style>:root { color-scheme: dark; } body { margin: 0; padding: 16px 16px calc(16px + env(safe-area-inset-bottom)); font: -apple-system-body; -webkit-text-size-adjust: 100%; -webkit-user-select: none; }
            \(style)</style></head><body><div id="root"></div>
            <script>\(script)</script>
            <script>const panel = new Body3D.Panel(document.getElementById('root'), \(figure));</script></body></html>
            """, baseURL: nil)
        }

        func webView(_ web: WKWebView, didFinish navigation: WKNavigation!) {
            Task {
                do {
                    let json = String(decoding: try JSONEncoder().encode(parent.scene), as: UTF8.self)
                    _ = try await web.callAsyncJavaScript("panel.show(JSON.parse(json)); return true;", arguments: ["json": json], contentWorld: .page)
                } catch { parent.failure = "The 3D view couldn't be drawn. The sizes are in the comparison." }
            }
        }

        func webViewWebContentProcessDidTerminate(_ web: WKWebView) {
            crashes += 1
            if crashes < 3 { load(web) } else { parent.failure = "The 3D view keeps stopping. The sizes are in the comparison." }
        }
    }
}
