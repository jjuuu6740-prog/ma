import SwiftUI
import CoreText
import ZIPFoundation
import UniformTypeIdentifiers

// MARK: - الخطوط المخصصة
let fontsDir: URL = {
    let dir = documentsDir.appendingPathComponent("fonts")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}()

enum Fonts {
    @discardableResult
    static func register() -> [String] {
        let files = (try? FileManager.default.contentsOfDirectory(at: fontsDir, includingPropertiesForKeys: nil)) ?? []
        return files.compactMap { url -> String? in
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            let list = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor]
            guard let first = list?.first else { return nil }
            return CTFontDescriptorCopyAttribute(first, kCTFontNameAttribute) as? String
        }
    }

    static func font(_ size: CGFloat, name: String) -> UIFont {
        UIFont(name: name, size: size) ?? UIFont.systemFont(ofSize: size, weight: .bold)
    }
}

struct FontsView: View {
    @AppStorage("font") private var dialogFont = ""
    @AppStorage("shoutFont") private var shoutFont = ""
    @State private var names: [String] = []
    @State private var importing = false

    var body: some View {
        Form {
            picker("خط الحوار", $dialogFont)
            picker("خط الصراخ (جمل !)", $shoutFont)
            Button("إضافة خط TTF أو OTF") { importing = true }
        }
        .navigationTitle("الخطوط")
        .onAppear { names = Fonts.register() }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.font], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            for url in urls {
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                try? FileManager.default.copyItem(at: url, to: fontsDir.appendingPathComponent(url.lastPathComponent))
            }
            names = Fonts.register()
        }
    }

    private func picker(_ title: String, _ selection: Binding<String>) -> some View {
        Picker(title, selection: selection) {
            Text("خط النظام").tag("")
            ForEach(names, id: \.self) { Text($0).tag($0) }
        }
    }
}

// MARK: - التصدير
enum Exporter {
    // يرسم الترجمة فوق الصفحة بدقتها الأصلية
    static func render(_ url: URL, _ bubbles: [Bubble]) -> UIImage? {
        guard let image = UIImage(contentsOfFile: url.path) else { return nil }
        let size = image.size
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(at: .zero)
            for bubble in bubbles where bubble.sfx != true {
                let area = CGRect(x: bubble.area.minX * size.width, y: bubble.area.minY * size.height,
                                  width: bubble.area.width * size.width, height: bubble.area.height * size.height)
                UIColor(red: CGFloat(bubble.r), green: CGFloat(bubble.g), blue: CGFloat(bubble.b), alpha: 1).setFill()
                UIBezierPath(roundedRect: area, cornerRadius: min(area.width, area.height) * 0.2).fill()

                let light = 0.299 * bubble.r + 0.587 * bubble.g + 0.114 * bubble.b > 0.5
                let color: UIColor = light ? .black : .white
                let name = UserDefaults.standard.string(forKey: bubble.english.contains("!") ? "shoutFont" : "font") ?? ""
                let paragraph = NSMutableParagraphStyle()
                paragraph.alignment = .center
                paragraph.baseWritingDirection = .rightToLeft
                let text = bubble.arabic as NSString
                let width = area.width * 0.9
                var points = size.width / 24
                var attributes: [NSAttributedString.Key: Any] = [:]
                var box = CGRect.zero
                repeat {
                    attributes = [.font: Fonts.font(points, name: name), .foregroundColor: color, .paragraphStyle: paragraph]
                    box = text.boundingRect(with: CGSize(width: width, height: 10_000), options: .usesLineFragmentOrigin,
                                            attributes: attributes, context: nil)
                    points *= 0.92
                } while box.height > area.height * 0.9 && points > 6
                text.draw(with: CGRect(x: area.midX - width / 2, y: area.midY - box.height / 2, width: width, height: box.height),
                          options: .usesLineFragmentOrigin, attributes: attributes, context: nil)
            }
        }
    }

    static func export(_ pages: [URL], _ done: [URL: [Bubble]], title: String, pdf: Bool) throws -> URL {
        let safe = title.replacingOccurrences(of: "/", with: "-")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let images = folder.appendingPathComponent("pages")
        try FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)
        func page(_ url: URL) -> UIImage? { render(url, done[url] ?? Translator.cached(url) ?? []) }

        let file = folder.appendingPathComponent(safe + (pdf ? ".pdf" : ".cbz"))
        if pdf {
            try UIGraphicsPDFRenderer(bounds: .zero).writePDF(to: file) { context in
                for url in pages {
                    guard let image = page(url) else { continue }
                    let bounds = CGRect(origin: .zero, size: image.size)
                    context.beginPage(withBounds: bounds, pageInfo: [:])
                    image.draw(in: bounds)
                }
            }
        } else {
            for (i, url) in pages.enumerated() {
                let data = page(url)?.jpegData(compressionQuality: 0.85)
                try data?.write(to: images.appendingPathComponent(String(format: "%04d.jpg", i)))
            }
            try FileManager.default.zipItem(at: images, to: file, shouldKeepParent: false)
        }
        return file
    }
}

// MARK: - النسخ الاحتياطي
enum Backup {
    private static var settingsFile: URL { documentsDir.appendingPathComponent("settings.plist") }

    static func make() throws -> URL {
        var settings: [String: Any] = [:]
        for key in ["tm", "words", "glossary"] { settings[key] = UserDefaults.standard.object(forKey: key) }
        let data = try PropertyListSerialization.data(fromPropertyList: settings, format: .binary, options: 0)
        try data.write(to: settingsFile)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("MangaTarjim-backup.zip")
        try? FileManager.default.removeItem(at: file)
        try FileManager.default.zipItem(at: documentsDir, to: file, shouldKeepParent: false)
        return file
    }

    static func makeJSON(books: [Book]) throws -> URL {
        let keys = [
            "tm", "words", "glossary", "geminiKey", "engine", "openaiKey", "openaiModel",
            "deeplKey", "groqKey", "groqModel", "openrouterKey", "openrouterModel",
            "customAgent", "agent", "doh", "geminiModel", "casual", "mode", "auto",
            "explain", "dim", "warm", "fontScale", "font", "shoutFont", "repos", "sourceEnabled",
            "sourceLanguages", "trackedAnime"
        ]
        let settings = Dictionary(uniqueKeysWithValues: keys.compactMap { key in
            UserDefaults.standard.object(forKey: key).map { (key, $0) }
        })
        let encodedBooks = try JSONSerialization.jsonObject(with: JSONEncoder().encode(books))
        let data = try JSONSerialization.data(withJSONObject: ["books": encodedBooks, "settings": settings],
                                              options: [.prettyPrinted, .sortedKeys])
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("MangaTarjim-backup.json")
        try data.write(to: file, options: .atomic)
        return file
    }

    static func restoreJSON(_ url: URL) throws -> ([Book], [String: Any]) {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let booksData = try? JSONSerialization.data(withJSONObject: root["books"] ?? []),
              let settings = root["settings"] as? [String: Any] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return (try JSONDecoder().decode([Book].self, from: booksData), settings)
    }

    static func restore(_ url: URL) throws {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.unzipItem(at: url, to: folder)
        // لا نستبدل شيئاً إلا إذا كان الملف نسخة احتياطية فعلاً
        guard FileManager.default.fileExists(atPath: folder.appendingPathComponent("settings.plist").path) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        for item in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
            let target = documentsDir.appendingPathComponent(item.lastPathComponent)
            try? FileManager.default.removeItem(at: target)
            try FileManager.default.moveItem(at: item, to: target)
        }
        let data = try Data(contentsOf: settingsFile)
        let settings = try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any]
        for (key, value) in settings ?? [:] { UserDefaults.standard.set(value, forKey: key) }
    }
}

struct BackupView: View {
    @EnvironmentObject var library: Library
    @State private var file: URL?
    @State private var restoring = false
    @State private var restoringJSON = false
    @State private var status = ""
    @State private var jsonFile: URL?

    var body: some View {
        Form {
            Button("إنشاء نسخة احتياطية") {
                do { file = try Backup.make() } catch { status = error.localizedDescription }
            }
            if let file { ShareLink("حفظ النسخة", item: file) }
            Button("تصدير المكتبة والإعدادات كـ JSON") {
                do { jsonFile = try Backup.makeJSON(books: library.books) }
                catch { status = error.localizedDescription }
            }
            if let jsonFile { ShareLink("حفظ نسخة JSON", item: jsonFile) }
            Button("استعادة نسخة") { restoring = true }
            Button("استيراد نسخة JSON") { restoringJSON = true }
            Text(status)
        }
        .navigationTitle("النسخ الاحتياطي")
        .fileImporter(isPresented: $restoring, allowedContentTypes: [.zip]) { result in
            do {
                try Backup.restore(result.get())
                library.load()
                status = "تمت الاستعادة"
            } catch {
                status = error.localizedDescription
            }
        }
        .fileImporter(isPresented: $restoringJSON, allowedContentTypes: [.json]) { result in
            do {
                let (books, settings) = try Backup.restoreJSON(result.get())
                for (key, value) in settings { UserDefaults.standard.set(value, forKey: key) }
                library.replaceAll(books)
                status = "تم استيراد المكتبة والإعدادات"
            } catch {
                status = error.localizedDescription
            }
        }
    }
}

struct SourceDiagnosticsView: View {
    @State private var files: [URL] = []
    @State private var states: [String: String] = [:]

    var body: some View {
        List(files, id: \.self) { file in
            VStack(alignment: .leading, spacing: 6) {
                Text(file.deletingPathExtension().lastPathComponent)
                    .font(.headline)
                Text(states[file.lastPathComponent] ?? "لم يُختبر")
                    .font(.caption)
                    .foregroundColor(states[file.lastPathComponent]?.hasPrefix("سليم") == true ? .green : .secondary)
            }
        }
        .navigationTitle("تشخيص المصادر")
        .toolbar {
            Button("اختبار الكل") { Task { await testAll() } }
        }
        .task { reload() }
    }

    private func reload() {
        files = ((try? FileManager.default.contentsOfDirectory(at: sourcesDir, includingPropertiesForKeys: nil)) ?? [])
            .filter { !["apk", "aix"].contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    @MainActor
    private func testAll() async {
        for file in files {
            states[file.lastPathComponent] = "جارٍ الاختبار…"
            do {
                let results = try await makeSource(file).search("")
                states[file.lastPathComponent] = results.isEmpty ? "اتصال سليم، لكن دون نتائج" : "سليم (\(results.count) نتيجة)"
            } catch {
                let message = error.localizedDescription
                states[file.lastPathComponent] = message.localizedCaseInsensitiveContains("403")
                    || message.localizedCaseInsensitiveContains("cloudflare")
                    ? "يحتاج تجاوز Cloudflare: \(message)"
                    : "خطأ: \(message)"
            }
        }
    }
}

// MARK: - خادم Komga
@MainActor
final class SuwayomiSource: MangaSource {
    private let server: URL
    private let sourceID: String
    private let auth: String

    init(file: URL) {
        let config = (try? JSONDecoder().decode([String: String].self, from: Data(contentsOf: file))) ?? [:]
        server = URL(string: config["server"] ?? "") ?? URL(fileURLWithPath: "/")
        sourceID = config["sourceID"] ?? ""
        auth = config["auth"] ?? ""
    }

    func search(_ query: String) async throws -> [RemoteManga] {
        let selected = try await sourceIDs()
        var mangas: [RemoteManga] = []
        for id in selected {
            var components = URLComponents(url: server.appendingPathComponent("api/v1/source/\(id)/manga"),
                                           resolvingAgainstBaseURL: false)
            components?.queryItems = [URLQueryItem(name: "query", value: query)]
            guard let url = components?.url else { throw URLError(.badURL) }
            let (data, _) = try await fetch(url)
            for item in objectList(data) {
                guard let mangaID = item["id"] as? String else { continue }
                let title = item["title"] as? String ?? item["name"] as? String ?? "Manga"
                let thumbnail = item["thumbnailUrl"] as? String
                mangas.append(RemoteManga(name: title, imageUrl: thumbnail, link: "sw:\(id):\(mangaID)"))
            }
        }
        return mangas
    }

    func fetchDetails(_ manga: RemoteManga) async throws -> Details {
        let parts = manga.link.split(separator: ":", maxSplits: 2).map(String.init)
        guard parts.count == 3 else { throw URLError(.badURL) }
        let mangaID = parts[2]
        let (data, _) = try await fetch(server.appendingPathComponent("api/v1/manga/\(mangaID)"))
        let info = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let (chapterData, _) = try await fetch(server.appendingPathComponent("api/v1/manga/\(mangaID)/chapters"))
        let chapters = objectList(chapterData).compactMap { item -> RemoteChapter? in
            guard let id = item["id"] as? String else { return nil }
            return RemoteChapter(name: item["name"] as? String ?? item["chapterNumber"] as? String ?? "Chapter", url: "sw:\(id)")
        }
        return Details(imageUrl: info["thumbnailUrl"] as? String,
                       description: info["description"] as? String,
                       genre: info["genre"] as? [String], chapters: chapters)
    }

    func fetchPages(_ chapter: RemoteChapter) async throws -> [RemotePage] {
        let chapterID = String(chapter.url.dropFirst("sw:".count))
        let pageURL = server.appendingPathComponent("api/v1/chapter/\(chapterID)/pages")
        let (data, _) = try await fetch(pageURL)
        let pages = objectList(data)
        let result = pages.enumerated().compactMap { index, page -> RemotePage? in
            if let address = page["url"] as? String ?? page["imageUrl"] as? String,
               let url = URL(string: address, relativeTo: server)?.absoluteURL {
                return RemotePage(url: url.absoluteString, headers: headers)
            }
            let pageIndex = page["index"] as? Int ?? index
            return RemotePage(url: server.appendingPathComponent("api/v1/reader/\(chapterID)/page/\(pageIndex)").absoluteString,
                              headers: headers)
        }
        guard !result.isEmpty else { throw URLError(.zeroByteResource) }
        return result
    }

    private func sourceIDs() async throws -> [String] {
        if !sourceID.isEmpty { return [sourceID] }
        let (data, _) = try await fetch(server.appendingPathComponent("api/v1/source"))
        return objectList(data).compactMap { $0["id"] as? String }
    }

    private var headers: [String: String] {
        auth.isEmpty ? [:] : ["Authorization": auth]
    }

    private func fetch(_ url: URL) async throws -> (Data, HTTPURLResponse) {
        try await SourceNetwork.data(from: url, headers: headers)
    }

    private func objectList(_ data: Data) -> [[String: Any]] {
        guard let root = try? JSONSerialization.jsonObject(with: data) else { return [] }
        if let array = root as? [[String: Any]] { return array }
        if let dict = root as? [String: Any] {
            return dict["data"] as? [[String: Any]] ?? dict["content"] as? [[String: Any]] ?? []
        }
        return []
    }
}

@MainActor
final class KomgaSource: MangaSource {
    private let server: String
    private let auth: String

    init(file: URL) {
        let config = (try? JSONDecoder().decode([String: String].self, from: Data(contentsOf: file))) ?? [:]
        server = config["server"] ?? ""
        auth = config["auth"] ?? ""
    }

    private struct Listing: Decodable { let content: [Item] }
    private struct Item: Decodable {
        struct Meta: Decodable { let title: String? }
        let id: String
        let name: String
        let metadata: Meta?
    }

    private func get<T: Decodable>(_ path: String) async throws -> T {
        let baseAddress = server.hasSuffix("/") ? server : server + "/"
        guard let base = URL(string: baseAddress),
              let url = URL(string: "api/v1/\(path)", relativeTo: base)?.absoluteURL else { throw URLError(.badURL) }
        let (data, _) = try await SourceNetwork.data(from: url, headers: ["Authorization": auth])
        return try JSONDecoder().decode(T.self, from: data)
    }

    func search(_ query: String) async throws -> [RemoteManga] {
        let term = query.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        let listing: Listing = try await get("series?size=50&search=\(term)")
        return listing.content.map { RemoteManga(name: $0.metadata?.title ?? $0.name, imageUrl: nil, link: $0.id) }
    }

    func fetchDetails(_ manga: RemoteManga) async throws -> Details {
        let listing: Listing = try await get("series/\(manga.link)/books?size=500")
        let chapters = listing.content.map { RemoteChapter(name: $0.metadata?.title ?? $0.name, url: $0.id) }
        return Details(imageUrl: nil, description: nil, genre: nil, chapters: chapters)
    }

    func fetchPages(_ chapter: RemoteChapter) async throws -> [RemotePage] {
        struct Number: Decodable { let number: Int }
        let numbers: [Number] = try await get("books/\(chapter.url)/pages")
        return numbers.map {
            RemotePage(url: "\(server)/api/v1/books/\(chapter.url)/pages/\($0.number)", headers: ["Authorization": auth])
        }
    }
}

struct KomgaForm: View {
    let saved: () -> Void
    @State private var server = ""
    @State private var user = ""
    @State private var password = ""

    @State private var kind = "komga"
    @State private var sourceID = ""
    @State private var status = ""

    init(saved: @escaping () -> Void) { self.saved = saved }

    var body: some View {
        Section("خادم Komga أو Suwayomi أو OPDS") {
            Picker("النوع", selection: $kind) {
                Text("Komga").tag("komga")
                Text("Suwayomi / Tachidesk").tag("suwayomi")
                Text("OPDS (Kavita وSuwayomi)").tag("opds")
            }
            TextField("رابط الخادم أو الكتالوج", text: $server)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            TextField("اسم المستخدم", text: $user)
                .textInputAutocapitalization(.never)
            SecureField("كلمة المرور", text: $password)
            if kind == "suwayomi" {
                TextField("معرّف المصدر (اختياري)", text: $sourceID)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
            Button("إضافة الخادم") { add() }
            if !status.isEmpty { Text(status).font(.caption) }
        }
    }

    private func add() {
        let address = server.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard let url = URL(string: address),
              let host = url.host,
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            status = "أدخل رابط خادم صالحاً يبدأ بـ http أو https"
            return
        }
        let auth = user.isEmpty ? "" : "Basic " + Data("\(user):\(password)".utf8).base64EncodedString()
        let config = ["server": address, "auth": auth, "sourceID": sourceID.trimmingCharacters(in: .whitespacesAndNewlines)]
        do {
            let data = try JSONEncoder().encode(config)
            try data.write(to: sourcesDir.appendingPathComponent(host + "." + kind), options: .atomic)
            status = "تم حفظ الخادم"
            saved()
        } catch {
            status = "تعذر حفظ الخادم: \(error.localizedDescription)"
        }
    }
}

@MainActor
func makeSource(_ file: URL) -> any MangaSource {
    if file.pathExtension == "komga" { return KomgaSource(file: file) }
    if file.pathExtension == "suwayomi" { return SuwayomiSource(file: file) }
    if file.pathExtension == "mangadex" { return MangaDexSource(file: file) }
    if file.pathExtension == "site" {
        let address = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        return CommunitySiteSource(site: URL(string: address) ?? file)
    }
    if file.pathExtension == "paperback" { return PaperbackSource(file: file) }
    if file.pathExtension == "madara" {
        let address = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        return CommunitySiteSource(site: URL(string: address) ?? file)
    }
    return MangayomiSource(file: file)
}
