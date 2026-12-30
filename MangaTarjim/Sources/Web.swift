import WebKit

let desktopAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"

// نأخذ هوية متصفح الجهاز نفسه، فتتطابق طلبات التطبيق مع متصفحه الداخلي
@MainActor
func detectUserAgent() {
    guard UserDefaults.standard.string(forKey: "agent") == nil else { return }
    let web = WKWebView()
    web.evaluateJavaScript("navigator.userAgent") { result, _ in
        guard var agent = result as? String else { return }
        if !agent.contains("Safari") { agent += " Version/26.0 Safari/605.1.15" }
        UserDefaults.standard.set(agent, forKey: "agent")
        withExtendedLifetime(web) {}
    }
}

// الكوكيز القديمة قد تجعل الموقع يرفض الطلبات دون كابتشا
@MainActor
func clearWebData() async {
    HTTPCookieStorage.shared.removeCookies(since: .distantPast)
    URLCache.shared.removeAllCachedResponses()
    await WKWebsiteDataStore.default().removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
    UserDefaults.standard.removeObject(forKey: "agent")
}
