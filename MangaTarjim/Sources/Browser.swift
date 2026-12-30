import SwiftUI
import WebKit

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
