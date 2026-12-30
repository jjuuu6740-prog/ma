import SwiftUI
import WebKit
import UIKit

struct CloudflareChallengeRequest: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}

@MainActor
final class CloudflareSession: ObservableObject {
    static let shared = CloudflareSession()
    @Published var challenge: CloudflareChallengeRequest?
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func waitForChallenge(at url: URL) async {
        if challenge == nil { challenge = CloudflareChallengeRequest(url: url) }
        await withCheckedContinuation { waiters.append($0) }
    }

    func complete(userAgent: String) {
        if !userAgent.isEmpty { UserDefaults.standard.set(userAgent, forKey: "agent") }
        let pending = waiters
        waiters.removeAll()
        challenge = nil
        pending.forEach { $0.resume() }
    }
}

struct CloudflareChallengeView: View {
    let request: CloudflareChallengeRequest
    @State private var web = WKWebView()
    @State private var finished = false

    var body: some View {
        NavigationStack {
            ChallengeWebView(web: web, url: request.url) { Task { await finish() } }
                .navigationTitle("تحقق حماية الموقع")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("تم") { Task { await finish() } }
                    }
                    ToolbarItem(placement: .cancellationAction) {
                        Button("إعادة التحميل") { web.reload() }
                    }
                }
        }
        .task { await load() }
    }

    private func load() async {
        let store = web.configuration.websiteDataStore.httpCookieStore
        for cookie in HTTPCookieStorage.shared.cookies ?? [] {
            await withCheckedContinuation { continuation in
                store.setCookie(cookie) { continuation.resume() }
            }
        }
        web.load(URLRequest(url: request.url))
    }

    @MainActor
    private func finish() async {
        guard !finished else { return }
        finished = true
        let store = web.configuration.websiteDataStore.httpCookieStore
        let cookies = await store.allCookies()
        cookies.forEach { HTTPCookieStorage.shared.setCookie($0) }
        let detectedAgent: String = await withCheckedContinuation { continuation in
            web.evaluateJavaScript("navigator.userAgent") { value, _ in
                continuation.resume(returning: value as? String ?? "")
            }
        }
        CloudflareSession.shared.complete(userAgent: detectedAgent)
    }
}

private struct ChallengeWebView: UIViewRepresentable {
    let web: WKWebView
    let url: URL
    let onPassed: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(url: url, onPassed: onPassed) }
    func makeUIView(context: Context) -> WKWebView {
        web.navigationDelegate = context.coordinator
        return web
    }
    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        private let url: URL
        private let onPassed: () -> Void
        private var didPass = false

        init(url: URL, onPassed: @escaping () -> Void) {
            self.url = url
            self.onPassed = onPassed
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            Task { @MainActor in
                for _ in 0..<15 {
                    if didPass { return }
                    let clear: Bool = await withCheckedContinuation { continuation in
                        webView.evaluateJavaScript("""
                        (() => {
                          const text = ((document.title || '') + ' ' + (document.body?.innerText || '')).toLowerCase();
                          return document.readyState === 'complete' &&
                            !/just a moment|checking your browser|cloudflare|verify you are human|challenge-platform/.test(text);
                        })()
                        """) { value, _ in continuation.resume(returning: value as? Bool ?? false) }
                    }
                    if clear, webView.url?.host == url.host {
                        didPass = true
                        onPassed()
                        return
                    }
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                }
            }
        }
    }
}

@MainActor
enum DOMExtractor {
    static func html(for url: URL) async throws -> String {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        let web = WKWebView(frame: .zero, configuration: configuration)
        web.customUserAgent = userAgent
        let resolver = DOMNavigationResolver()
        web.navigationDelegate = resolver
        return try await withCheckedThrowingContinuation { continuation in
            resolver.continuation = continuation
            web.load(URLRequest(url: url))
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 25_000_000_000)
                resolver.fail(URLError(.timedOut))
            }
        }
    }
}

@MainActor
private final class DOMNavigationResolver: NSObject, WKNavigationDelegate {
    var continuation: CheckedContinuation<String, Error>?

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        webView.evaluateJavaScript("document.documentElement.outerHTML") { [weak self] value, error in
            guard let self, let continuation = self.continuation else { return }
            self.continuation = nil
            if let html = value as? String {
                continuation.resume(returning: html)
            } else {
                continuation.resume(throwing: error ?? URLError(.cannotParseResponse))
            }
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        fail(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        fail(error)
    }

    func fail(_ error: Error) {
        guard let continuation else { return }
        self.continuation = nil
        continuation.resume(throwing: error)
    }
}

struct BlockedSite: Identifiable {
    let file: URL
    let url: URL
    var id: URL { file }
}

// يفتح الموقع ليجتاز المستخدم تحقق Cloudflare، ثم تنتقل الكوكيز إلى طلبات التطبيق
struct ProtectionSheet: View {
    private let url: URL
    private let done: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var web = WKWebView()
    @State private var desktop = false

    init(url: URL, done: @escaping () -> Void) {
        self.url = url
        self.done = done
    }

    var body: some View {
        NavigationStack {
            SiteView(web: web)
                .navigationTitle("أكمل التحقق ثم اضغط تم")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    Button(desktop ? "وضع الجوال" : "سطح المكتب") { toggleDesktop() }
                    Button("تم") { Task { await save() } }
                }
        }
        .task {
            // المتصفح الداخلي يستعمل هوية الطلبات نفسها
            desktop = userAgent.contains("Macintosh")
            web.customUserAgent = userAgent
            web.load(URLRequest(url: url))
        }
    }

    private func toggleDesktop() {
        desktop.toggle()
        web.customUserAgent = desktop ? desktopAgent : browserAgent
        web.reload()
    }

    private func save() async {
        let cookies = await web.configuration.websiteDataStore.httpCookieStore.allCookies()
        for cookie in cookies { HTTPCookieStorage.shared.setCookie(cookie) }
        if let agent = web.customUserAgent, agent != userAgent {
            UserDefaults.standard.removeObject(forKey: "customAgent")
            UserDefaults.standard.set(agent, forKey: "agent")
        }
        dismiss()
        done()
    }
}

private struct SiteView: UIViewRepresentable {
    let web: WKWebView
    func makeUIView(context: Context) -> WKWebView { web }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
