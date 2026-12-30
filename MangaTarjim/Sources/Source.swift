import Foundation
import WebKit

struct RemoteManga: Decodable, Identifiable {
    let name: String
    let imageUrl: String?
    let link: String
    var referer: String?
    var id: String { link }
}

extension Array where Element == RemoteManga {
    // الأغلفة تحتاج عنوان موقعها في Referer
    func referred(_ site: URL?) -> [RemoteManga] {
        map { manga -> RemoteManga in
            var copy = manga
            copy.referer = manga.referer ?? site?.absoluteString
            return copy
        }
    }
}

struct RemoteChapter: Decodable, Identifiable {
    let name: String
    let url: String
    var id: String { url }
}

struct Details: Decodable {
    let imageUrl: String?
    let description: String?
    let genre: [String]?
    let chapters: [RemoteChapter]?
}

struct RemotePage: Codable, Identifiable {
    let url: String
    var headers: [String: String]?
    var id: String { url }
    private enum CodingKeys: CodingKey { case url, headers }
    init(url: String, headers: [String: String]) {
        self.url = url
        self.headers = headers
    }
    init(from decoder: Decoder) throws {
        if let text = try? decoder.singleValueContainer().decode(String.self) {
            url = text
        } else {
            let box = try decoder.container(keyedBy: CodingKeys.self)
            url = try box.decode(String.self, forKey: .url)
            headers = try? box.decode([String: String].self, forKey: .headers)
        }
    }
}

// الواجهة الموحدة: كل محرك مصادر جديد يطبقها
@MainActor
protocol MangaSource {
    func search(_ query: String) async throws -> [RemoteManga]
    func latest() async throws -> [RemoteManga]
    func fetchDetails(_ manga: RemoteManga) async throws -> Details
    func fetchPages(_ chapter: RemoteChapter) async throws -> [RemotePage]
}

extension MangaSource {
    func latest() async throws -> [RemoteManga] { try await search("") }
}

enum SourceNetwork {
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.urlCache = URLCache(
            memoryCapacity: 64 * 1024 * 1024,
            diskCapacity: 256 * 1024 * 1024,
            diskPath: "MangaTarjimSourceCache"
        )
        configuration.requestCachePolicy = .useProtocolCachePolicy
        configuration.timeoutIntervalForRequest = 30
        return URLSession(configuration: configuration)
    }()

    static func data(from url: URL, headers: [String: String] = [:]) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        prepare(&request)

        var lastError: Error = URLError(.badServerResponse)
        var challenged = false
        for attempt in 0..<3 {
            do {
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
                let responseText = String(data: data.prefix(32_768), encoding: .utf8)?.lowercased() ?? ""
                let challengePage = responseText.contains("just a moment")
                    || responseText.contains("cf-chl-")
                    || responseText.contains("cloudflare ray id")
                if !challenged && (http.statusCode == 403 || challengePage) {
                    challenged = true
                    await CloudflareSession.shared.waitForChallenge(at: url)
                    request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
                    prepare(&request)
                    continue
                }
                guard (200..<300).contains(http.statusCode) else {
                    throw SourceError(message: "طلب المصدر فشل [HTTP \(http.statusCode)]", site: url)
                }
                return (data, http)
            } catch {
                if error is SourceError { throw error }
                lastError = error
                if attempt < 2 {
                    try await Task.sleep(nanoseconds: UInt64(attempt + 1) * 300_000_000)
                }
            }
        }
        throw lastError
    }

    static func url(_ path: String, base: URL) throws -> URL {
        guard let resolved = URL(string: path, relativeTo: base)?.absoluteURL,
              ["http", "https"].contains(resolved.scheme?.lowercased() ?? "") else {
            throw URLError(.badURL)
        }
        return resolved
    }
}

enum SourceManager {
    private static let enabledKey = "sourceEnabled"
    private static let languagesKey = "sourceLanguages"

    static func installBuiltIns() {
        let file = sourcesDir.appendingPathComponent("MangaDex.mangadex")
        guard !FileManager.default.fileExists(atPath: file.path) else { return }
        guard let config = try? JSONSerialization.data(withJSONObject: ["language": "en"]) else { return }
        try? config.write(to: file, options: .atomic)
    }

    static func isEnabled(_ file: URL) -> Bool {
        let states = UserDefaults.standard.dictionary(forKey: enabledKey) as? [String: Bool] ?? [:]
        return states[file.lastPathComponent] ?? true
    }

    static func setEnabled(_ enabled: Bool, for file: URL) {
        var states = UserDefaults.standard.dictionary(forKey: enabledKey) as? [String: Bool] ?? [:]
        states[file.lastPathComponent] = enabled
        UserDefaults.standard.set(states, forKey: enabledKey)
    }

    static func setLanguage(_ language: String, for file: URL) {
        var languages = UserDefaults.standard.dictionary(forKey: languagesKey) as? [String: String] ?? [:]
        languages[file.lastPathComponent] = language
        UserDefaults.standard.set(languages, forKey: languagesKey)
    }

    static func language(for file: URL) -> String {
        if let language = (UserDefaults.standard.dictionary(forKey: languagesKey) as? [String: String])?[file.lastPathComponent] {
            return language
        }
        if file.pathExtension == "mangadex",
           let data = try? Data(contentsOf: file),
           let config = try? JSONSerialization.jsonObject(with: data) as? [String: String] {
            return config["language"] ?? "en"
        }
        let name = file.deletingPathExtension().lastPathComponent.lowercased()
        if name.contains("(ar)") || name.contains("arabic") || name.contains("عربي") { return "ar" }
        if name.contains("(en)") || name.contains("english") { return "en" }
        return ""
    }
}

@MainActor
final class MangaDexSource: MangaSource {
    private let api = URL(string: "https://api.mangadex.org/")
    private let language: String

    init(file: URL) {
        language = SourceManager.language(for: file).isEmpty ? "en" : SourceManager.language(for: file)
    }

    func search(_ query: String) async throws -> [RemoteManga] {
        try await list(query, order: "followedCount")
    }

    func latest() async throws -> [RemoteManga] {
        try await list("", order: "latestUploadedChapter")
    }

    private func list(_ query: String, order: String) async throws -> [RemoteManga] {
        guard let api,
              var components = URLComponents(url: api.appendingPathComponent("manga"), resolvingAgainstBaseURL: false) else {
            throw URLError(.badURL)
        }
        components.queryItems = [
            URLQueryItem(name: "limit", value: "50"),
            URLQueryItem(name: "includes[]", value: "cover_art"),
            URLQueryItem(name: "order[\(order)]", value: "desc"),
            URLQueryItem(name: "contentRating[]", value: "safe"),
            URLQueryItem(name: "contentRating[]", value: "suggestive")
        ]
        if !query.isEmpty { components.queryItems?.append(URLQueryItem(name: "title", value: query)) }
        guard let url = components.url else { throw URLError(.badURL) }
        let (data, _) = try await SourceNetwork.data(from: url)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = root["data"] as? [[String: Any]] else { throw URLError(.cannotParseResponse) }
        return items.compactMap { item in
            guard let id = item["id"] as? String,
                  let attributes = item["attributes"] as? [String: Any] else { return nil }
            let title = localized(attributes["title"] as? [String: String] ?? [:])
            guard !title.isEmpty else { return nil }
            let cover = (item["relationships"] as? [[String: Any]])?.first {
                $0["type"] as? String == "cover_art"
            }
            let filename = (cover?["attributes"] as? [String: Any])?["fileName"] as? String
            let image = filename.map { "https://uploads.mangadex.org/covers/\(id)/\($0).256.jpg" }
            return RemoteManga(name: title, imageUrl: image, link: "mdx:\(id)")
        }
    }

    func fetchDetails(_ manga: RemoteManga) async throws -> Details {
        guard let api else { throw URLError(.badURL) }
        let id = manga.link.replacingOccurrences(of: "mdx:", with: "")
        let (mangaData, _) = try await SourceNetwork.data(from: api.appendingPathComponent("manga/\(id)"))
        let mangaRoot = try JSONSerialization.jsonObject(with: mangaData) as? [String: Any]
        let item = mangaRoot?["data"] as? [String: Any]
        let attributes = item?["attributes"] as? [String: Any]
        let description = localized(attributes?["description"] as? [String: String] ?? [:])
        let chapterURL = try feedURL(mangaID: id)
        let (feedData, _) = try await SourceNetwork.data(from: chapterURL)
        guard let feedRoot = try JSONSerialization.jsonObject(with: feedData) as? [String: Any],
              let chapters = feedRoot["data"] as? [[String: Any]] else { throw URLError(.cannotParseResponse) }
        let chapterList = chapters.compactMap { chapter -> RemoteChapter? in
            guard let chapterID = chapter["id"] as? String,
                  let chapterAttributes = chapter["attributes"] as? [String: Any] else { return nil }
            let number = chapterAttributes["chapter"] as? String ?? ""
            let title = chapterAttributes["title"] as? String ?? ""
            let name = [number.isEmpty ? nil : "Chapter \(number)", title.isEmpty ? nil : title]
                .compactMap { $0 }.joined(separator: " - ")
            return RemoteChapter(name: name.isEmpty ? "Chapter" : name, url: "mdx:\(chapterID)")
        }
        return Details(imageUrl: manga.imageUrl, description: description.isEmpty ? nil : description,
                       genre: nil, chapters: chapterList)
    }

    func fetchPages(_ chapter: RemoteChapter) async throws -> [RemotePage] {
        guard let api else { throw URLError(.badURL) }
        let id = chapter.url.replacingOccurrences(of: "mdx:", with: "")
        let endpoint = try SourceNetwork.url("at-home/server/\(id)", base: api)
        let (data, _) = try await SourceNetwork.data(from: endpoint)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let base = root["baseUrl"] as? String,
              let chapterData = root["chapter"] as? [String: Any],
              let hash = chapterData["hash"] as? String else { throw URLError(.cannotParseResponse) }
        let pages = (chapterData["data"] as? [String]) ?? (chapterData["dataSaver"] as? [String]) ?? []
        let folder = chapterData["data"] is [String] ? "data" : "data-saver"
        guard !pages.isEmpty else { throw URLError(.zeroByteResource) }
        return pages.compactMap { name in
            guard let url = URL(string: "\(base)/\(folder)/\(hash)/\(name)") else { return nil }
            return RemotePage(url: url.absoluteString, headers: ["Referer": "https://mangadex.org/"])
        }
    }

    private func feedURL(mangaID: String) throws -> URL {
        guard let api else { throw URLError(.badURL) }
        var components = URLComponents(url: api.appendingPathComponent("manga/\(mangaID)/feed"),
                                       resolvingAgainstBaseURL: false)
        components?.queryItems = [
            URLQueryItem(name: "translatedLanguage[]", value: language),
            URLQueryItem(name: "order[chapter]", value: "desc"),
            URLQueryItem(name: "limit", value: "500")
        ]
        guard let url = components?.url else { throw URLError(.badURL) }
        return url
    }

    private func localized(_ values: [String: String]) -> String {
        values[language] ?? values["en"] ?? values["ja"] ?? values.values.first ?? ""
    }
}

@MainActor
final class HTMLCatalogSource: MangaSource {
    private let base: URL

    init(site: URL) { base = site }

    func search(_ query: String) async throws -> [RemoteManga] {
        var components = URLComponents(url: base, resolvingAgainstBaseURL: false)
        if !query.isEmpty {
            components?.queryItems = [URLQueryItem(name: "s", value: query)]
        }
        guard let url = components?.url else { throw URLError(.badURL) }
        let html = try await page(url)
        var results = parseSearch(html, pageURL: url)
        if !query.isEmpty {
            var madaraComponents = URLComponents(url: url, resolvingAgainstBaseURL: false)
            madaraComponents?.queryItems = [
                URLQueryItem(name: "s", value: query),
                URLQueryItem(name: "post_type", value: "wp-manga")
            ]
            if let madaraURL = madaraComponents?.url, madaraURL != url {
                results += parseSearch(try await page(madaraURL), pageURL: madaraURL)
            }
        }
        if results.isEmpty, let rendered = try? await DOMExtractor.html(for: url) {
            results = parseSearch(rendered, pageURL: url)
        }
        if results.isEmpty, base.host?.contains("mangadex.org") == true {
            return try await MangaDexSource(file: sourcesDir.appendingPathComponent("MangaDex.mangadex")).search(query)
        }
        return Array(Dictionary(grouping: results, by: \.link).compactMap { $0.value.first }.prefix(60))
    }

    private func parseSearch(_ html: String, pageURL: URL) -> [RemoteManga] {
        let anchors = matches(#"(?is)<a\b([^>]*?)href\s*=\s*["']([^"']+)["']([^>]*)>(.*?)</a>"#, in: html)
        var results: [RemoteManga] = []
        var seen = Set<String>()
        for parts in anchors {
            guard parts.count == 5,
                  let target = URL(string: decodeHTML(parts[2]), relativeTo: pageURL)?.absoluteURL,
                  target.host == base.host, target.path != "/", seen.insert(target.absoluteString).inserted else { continue }
            let textTitle = parts[4].replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
            let titleAttribute = matches(#"(?i)\btitle\s*=\s*["']([^"']+)["']"#, in: parts[0]).first?.last ?? ""
            let title = decodeHTML(textTitle.isEmpty ? titleAttribute : textTitle)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard title.count > 1, !title.lowercased().contains("chapter"),
                  title.range(of: #"(?i)(chapter|episode|فصل|حلقة)\s*[\d۰-۹]+"#, options: .regularExpression) == nil else { continue }
            let imageURL = extractImage(in: parts[0], relativeTo: pageURL)
            results.append(RemoteManga(name: title, imageUrl: imageURL, link: "html:\(target.absoluteString)"))
            if results.count == 60 { break }
        }
        return results
    }

    func fetchDetails(_ manga: RemoteManga) async throws -> Details {
        let address = String(manga.link.dropFirst("html:".count))
        guard let url = URL(string: address) else { throw URLError(.badURL) }
        let html = try await page(url)
        let chapterLinks = matches(#"(?is)<a\b[^>]*href\s*=\s*["']([^"']+)["'][^>]*>(.*?)</a>"#, in: html)
        let chapters = chapterLinks.compactMap { fields -> RemoteChapter? in
            guard fields.count == 3 else { return nil }
            let href = decodeHTML(fields[1])
            let label = decodeHTML(fields[2].replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard label.range(of: #"(?i)(chapter|episode|فصل|حلقة)\s*[\d۰-۹]+"#, options: .regularExpression) != nil,
                  let target = URL(string: href, relativeTo: url)?.absoluteURL else { return nil }
            return RemoteChapter(name: label, url: "html:\(target.absoluteString)")
        }
        let description = matches(#"(?is)<(?:div|p)\b[^>]*class\s*=\s*["'][^"']*(?:description|summary|excerpt)[^"']*["'][^>]*>(.*?)</(?:div|p)>"#, in: html)
            .first?.last.map { decodeHTML($0.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)).trimmingCharacters(in: .whitespacesAndNewlines) }
        let cover = extractImage(in: html, relativeTo: url)
        return Details(imageUrl: cover, description: description, genre: nil, chapters: chapters)
    }

    func fetchPages(_ chapter: RemoteChapter) async throws -> [RemotePage] {
        let address = String(chapter.url.dropFirst("html:".count))
        guard let url = URL(string: address) else { throw URLError(.badURL) }
        let html = try await page(url)
        let images = matches(#"(?is)<img\b[^>]*>"#, in: html)
            .compactMap { fields -> RemotePage? in
                guard let tag = fields.first,
                      let address = extractImage(in: tag, relativeTo: url),
                      let image = URL(string: address),
                      ["jpg", "jpeg", "png", "webp"].contains(image.pathExtension.lowercased()) else { return nil }
                return RemotePage(url: image.absoluteString, headers: ["Referer": url.absoluteString])
            }
        guard !images.isEmpty else { throw URLError(.zeroByteResource) }
        return images
    }

    private func page(_ url: URL) async throws -> String {
        let (data, _) = try await SourceNetwork.data(from: url, headers: ["Referer": base.absoluteString])
        return String(decoding: data, as: UTF8.self)
    }

    private func matches(_ pattern: String, in text: String) -> [[String]] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).map { match in
            (0..<match.numberOfRanges).map { index in
                guard let range = Range(match.range(at: index), in: text) else { return "" }
                return String(text[range])
            }
        }
    }

    private func decodeHTML(_ text: String) -> String {
        text.replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&nbsp;", with: " ")
    }

    private func extractImage(in html: String, relativeTo url: URL) -> String? {
        let tags = matches(#"(?is)<img\b[^>]*>"#, in: html)
        guard let tag = tags.first?.first else { return nil }
        let attributes = matches(#"(?is)\b(data-src|data-lazy-src|data-original|data-cfsrc|srcset|data-srcset|src)\s*=\s*["']([^"']+)["']"#, in: tag)
        let candidates = ["data-src", "data-lazy-src", "data-original", "data-cfsrc", "data-srcset", "srcset", "src"]
        for name in candidates {
            guard let raw = attributes.first(where: { $0.count > 2 && $0[1].lowercased() == name })?[2] else { continue }
            let first = raw.split(separator: ",").first.map { String($0).split(separator: " ").first.map(String.init) ?? "" } ?? ""
            if let image = URL(string: decodeHTML(first), relativeTo: url)?.absoluteURL,
               ["http", "https"].contains(image.scheme?.lowercased() ?? "") {
                return image.absoluteString
            }
        }
        return nil
    }
}

@MainActor
final class CommunitySiteSource: MangaSource {
    private let html: HTMLCatalogSource
    private let madara: MadaraSource

    init(site: URL) {
        html = HTMLCatalogSource(site: site)
        madara = MadaraSource(site: site)
    }

    func search(_ query: String) async throws -> [RemoteManga] {
        do {
            let results = try await html.search(query)
            if !results.isEmpty { return results }
        } catch {
            Log.add("محوّل HTML: \(error.localizedDescription)")
        }
        return try await madara.search(query)
    }

    func fetchDetails(_ manga: RemoteManga) async throws -> Details {
        if manga.link.hasPrefix("html:") { return try await html.fetchDetails(manga) }
        return try await madara.fetchDetails(manga)
    }

    func fetchPages(_ chapter: RemoteChapter) async throws -> [RemotePage] {
        if chapter.url.hasPrefix("html:") { return try await html.fetchPages(chapter) }
        return try await madara.fetchPages(chapter)
    }
}

let browserAgent = "Mozilla/5.0 (iPad; CPU OS 18_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Mobile/15E148 Safari/604.1"

let sourcesDir: URL = {
    let dir = documentsDir.appendingPathComponent("sources")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}()

struct SourceError: LocalizedError {
    let message: String
    let site: URL?
    init(message: String, site: URL?) {
        self.message = message
        self.site = site
        Log.add(message)
    }
    var errorDescription: String? { message }
}

// Cloudflare لا تقبل الكوكيز إلا مع هوية المتصفح نفسه
var userAgent: String {
    if let custom = UserDefaults.standard.string(forKey: "customAgent"), !custom.isEmpty { return custom }
    return UserDefaults.standard.string(forKey: "agent") ?? browserAgent
}

func prepare(_ request: inout URLRequest) {
    guard let url = request.url, let stored = HTTPCookieStorage.shared.cookies(for: url), !stored.isEmpty else { return }
    if stored.contains(where: { $0.name == "cf_clearance" }) {
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
    }
    // كوكيز المصدر اليدوية لا تمحو كوكيز الحماية
    if let manual = request.value(forHTTPHeaderField: "Cookie") {
        request.httpShouldHandleCookies = false
        let pairs = stored.map { $0.name + "=" + $0.value } + [manual]
        request.setValue(pairs.joined(separator: "; "), forHTTPHeaderField: "Cookie")
    }
}

// طلبات الشبكة تمر عبر Swift لتجاوز قيود CORS
private final class HTTPBridge: NSObject, WKScriptMessageHandlerWithReply {
    private(set) var lastURL: URL?
    private(set) var lastStatus = 0
    private(set) var lastTitle = ""

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) async -> (Any?, String?) {
        guard let info = message.body as? [String: Any], let text = info["url"] as? String, let url = URL(string: text) else {
            return (nil, "رابط غير صالح")
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.httpMethod = info["method"] as? String ?? "GET"
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        for (key, value) in info["headers"] as? [String: String] ?? [:] { request.setValue(value, forHTTPHeaderField: key) }
        prepare(&request)
        if let body = info["body"] as? String { request.httpBody = Data(body.utf8) }
        lastURL = url
        do {
            var (data, response) = try await URLSession.shared.data(for: request)
            var status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let body = String(data: data.prefix(32_768), encoding: .utf8)?.lowercased() ?? ""
            if status == 403 || body.contains("just a moment") || body.contains("cf-chl-") {
                await CloudflareSession.shared.waitForChallenge(at: url)
                request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
                prepare(&request)
                (data, response) = try await URLSession.shared.data(for: request)
                status = (response as? HTTPURLResponse)?.statusCode ?? 0
            }
            lastStatus = status
            let html = String(decoding: data, as: UTF8.self)
            if let a = html.range(of: "<title>"), let b = html.range(of: "</title>", range: a.upperBound..<html.endIndex) {
                lastTitle = String(html[a.upperBound..<b.lowerBound].prefix(80))
            } else {
                lastTitle = ""
            }
            return (["body": html, "statusCode": status] as [String: Any], nil)
        } catch {
            return (nil, error.localizedDescription)
        }
    }
}

// متصفح مخفي يشغل كود المصدر
@MainActor
final class JSRuntime {
    private let web = WKWebView()
    private let bridge = HTTPBridge()

    init() {
        web.configuration.userContentController.addScriptMessageHandler(bridge, contentWorld: .page, name: "http")
        web.loadHTMLString("", baseURL: nil)
    }

    // خطأ يحمل سببه الحقيقي وعنوان الموقع
    var lastURL: URL? { bridge.lastURL }
    var site: URL? { bridge.lastURL.flatMap { URL(string: "/", relativeTo: $0)?.absoluteURL } }

    func failure(_ text: String) -> SourceError {
        let status = bridge.lastStatus == 0 ? "" : " [HTTP \(bridge.lastStatus)]"
        var message = text + status
        if bridge.lastStatus == 404 { message += "\nالأغلب أن الموقع غيّر روابطه والإضافة قديمة" }
        if !bridge.lastTitle.isEmpty { message += "\nعنوان الصفحة: " + bridge.lastTitle }
        if let url = bridge.lastURL, !text.contains(url.absoluteString) { message += "\n" + url.absoluteString }
        return SourceError(message: message, site: site)
    }

    func run<T: Decodable>(_ script: String, _ arguments: [String: Any]) async throws -> T {
        while web.isLoading { try await Task.sleep(nanoseconds: 50_000_000) }
        let limited = "return await Promise.race([new Promise((_, reject) => setTimeout(() => reject(new Error('انتهت مهلة المصدر')), 45000)), (async () => {\n" + script + "\n})()]);"
        do {
            let result = try await web.callAsyncJavaScript(limited, arguments: arguments, in: nil, contentWorld: .page)
            return try JSONDecoder().decode(T.self, from: Data((result as? String ?? "").utf8))
        } catch {
            throw failure((error as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String ?? error.localizedDescription)
        }
    }
}

@MainActor
final class MangayomiSource: MangaSource {
    private let runtime = JSRuntime()
    private let code: String

    init(file: URL) {
        code = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
    }

    private func call<T: Decodable>(_ expression: String, _ arguments: [String: Any]) async throws -> T {
        let script = mangayomiShim + "\n" + code + "\nconst ext = new DefaultExtension();\nreturn JSON.stringify(await " + expression + ");"
        return try await runtime.run(script, arguments)
    }

    func search(_ query: String) async throws -> [RemoteManga] {
        struct Listing: Decodable { let list: [RemoteManga] }
        let expression = query.isEmpty ? "ext.getPopular(1)" : "ext.search(query, 1, ext.getFilterList())"
        let listing: Listing = try await call(expression, ["query": query])
        if listing.list.isEmpty && query.isEmpty { throw runtime.failure("لم يرجع المصدر أي نتائج") }
        return listing.list.referred(runtime.site)
    }

    func fetchDetails(_ manga: RemoteManga) async throws -> Details {
        try await call("ext.getDetail(url)", ["url": manga.link])
    }

    func fetchPages(_ chapter: RemoteChapter) async throws -> [RemotePage] {
        let pages: [RemotePage] = try await call("ext.getPageList(url)", ["url": chapter.url])
        if pages.isEmpty { throw runtime.failure("لم يجد المصدر صفحات في هذا الفصل") }
        return pages
    }
}

private let mangayomiShim = #"""
class Client {
  send(method, url, headers, body) {
    headers = Object.fromEntries(Object.entries(headers || {}).map(([k, v]) => [k, String(v)]));
    if (body && typeof body === 'object') {
      if ((headers['Content-Type'] || '').includes('json')) body = JSON.stringify(body);
      else { body = String(new URLSearchParams(body)); headers['Content-Type'] = 'application/x-www-form-urlencoded'; }
    }
    return window.webkit.messageHandlers.http.postMessage({ method, url, headers, body: body || null });
  }
  get(url, headers) { return this.send('GET', url, headers); }
  post(url, headers, body) { return this.send('POST', url, headers, body); }
}
class Element {
  constructor(node) { this.node = node; }
  get text() { return this.node?.textContent.trim() ?? ''; }
  get innerHtml() { return this.node?.innerHTML ?? ''; }
  get outerHtml() { return this.node?.outerHTML ?? ''; }
  attr(name) { return this.node?.getAttribute(name) ?? ''; }
  hasAttr(name) { return !!this.node?.hasAttribute(name); }
  select(q) { return [...(this.node?.querySelectorAll(q) ?? [])].map(n => new Element(n)); }
  selectFirst(q) { return new Element(this.node?.querySelector(q)); }
  get children() { return [...(this.node?.children ?? [])].map(n => new Element(n)); }
  get parent() { return new Element(this.node?.parentElement); }
  get nextElementSibling() { return new Element(this.node?.nextElementSibling); }
  get getHref() { return this.attr('href'); }
  get getSrc() { return this.attr('src'); }
  get getDataSrc() { return this.attr('data-src'); }
  get getImg() { return this.attr('data-src') || this.attr('src'); }
}
class Document extends Element {
  constructor(html) { super(new DOMParser().parseFromString(html, 'text/html').documentElement); }
}
class MProvider {
  get source() { return mangayomiSources[0]; }
  get supportsLatest() { return true; }
  getFilterList() { return []; }
  getSourcePreferences() { return []; }
}
class SharedPreferences {
  get(key) {
    const p = new DefaultExtension().getSourcePreferences().find(x => x.key === key) ?? {};
    const list = p.listPreference;
    if (list) return list.entryValues[list.valueIndex];
    return (p.switchPreferenceCompat ?? p.editTextPreference)?.value ?? p.multiSelectListPreference?.values ?? '';
  }
}
Object.assign(String.prototype, {
  substringAfter(p) { const i = this.indexOf(p); return i < 0 ? String(this) : this.slice(i + p.length); },
  substringBefore(p) { const i = this.indexOf(p); return i < 0 ? String(this) : this.slice(0, i); },
  substringAfterLast(p) { const i = this.lastIndexOf(p); return i < 0 ? String(this) : this.slice(i + p.length); },
  substringBeforeLast(p) { const i = this.lastIndexOf(p); return i < 0 ? String(this) : this.slice(0, i); },
  substringBetween(a, b) { return this.substringAfter(a).substringBefore(b); }
});
"""#
