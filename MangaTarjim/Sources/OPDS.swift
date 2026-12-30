import SwiftUI

struct OPDSEntry: Identifiable {
    let id = UUID()
    var title = ""
    var folder: String?
    var download: String?
    var type = ""
    var stream: String?
    var count = 0

    var fileExtension: String {
        if type.contains("pdf") { return "pdf" }
        if type.contains("epub") { return "epub" }
        if type.contains("rar") || type.contains("cbr") { return "cbr" }
        return "cbz"
    }
}

final class OPDSParser: NSObject, XMLParserDelegate {
    var entries: [OPDSEntry] = []
    var next: String?
    private var entry: OPDSEntry?
    private var text = ""

    func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String]) {
        text = ""
        if element == "entry" { entry = OPDSEntry() }
        guard element == "link", let href = attributes["href"] else { return }
        let rel = attributes["rel"] ?? ""
        let type = attributes["type"] ?? ""
        if entry == nil {
            if rel == "next" { next = href }
        } else if rel.hasSuffix("opds-pse/stream") {
            entry?.stream = href
            entry?.count = Int(attributes["pse:count"] ?? "") ?? 0
        } else if rel.contains("acquisition") {
            entry?.download = href
            entry?.type = type
        } else if type.contains("atom+xml") {
            entry?.folder = href
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
        if element == "title" { entry?.title = text.trimmingCharacters(in: .whitespacesAndNewlines) }
        if element == "entry", let done = entry {
            entries.append(done)
            entry = nil
        }
    }
}

struct OPDSView: View {
    private let url: URL
    private let auth: String
    @EnvironmentObject var library: Library
    @State private var entries: [OPDSEntry] = []
    @State private var next: URL?
    @State private var status = ""
    @State private var reading: Book?

    init(url: URL, auth: String) {
        self.url = url
        self.auth = auth
    }

    init(file: URL) {
        let config = (try? JSONDecoder().decode([String: String].self, from: Data(contentsOf: file))) ?? [:]
        self.init(url: URL(string: config["server"] ?? "") ?? file, auth: config["auth"] ?? "")
    }

    var body: some View {
        List {
            if !status.isEmpty { Text(status) }
            ForEach(entries) { entry in
                if entry.stream == nil, entry.download == nil, let folder = entry.folder.flatMap({ resolve($0) }) {
                    NavigationLink(entry.title) { OPDSView(url: folder, auth: auth) }
                } else {
                    Button(entry.title) { Task { await read(entry) } }
                }
            }
            if let next {
                Button("المزيد") { Task { await load(next) } }
            }
        }
        .navigationTitle("OPDS")
        .navigationDestination(isPresented: Binding(get: { reading != nil }, set: { if !$0 { reading = nil } })) {
            if let reading { ReaderView(book: reading) }
        }
        .task { if entries.isEmpty { await load(url) } }
    }

    private func resolve(_ href: String) -> URL? { URL(string: href, relativeTo: url)?.absoluteURL }

    private func fetch(_ address: URL) async throws -> Data {
        var request = URLRequest(url: address)
        if !auth.isEmpty { request.setValue(auth, forHTTPHeaderField: "Authorization") }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return data
    }

    private func load(_ address: URL) async {
        status = "جارٍ التحميل…"
        do {
            let data = try await fetch(address)
            let feed = OPDSParser()
            let parser = XMLParser(data: data)
            parser.delegate = feed
            guard parser.parse() else { throw URLError(.cannotParseResponse) }
            entries += feed.entries
            next = feed.next.flatMap { resolve($0) }
            status = entries.isEmpty ? "لا توجد عناصر" : ""
        } catch {
            status = error.localizedDescription
        }
    }

    // يحمل الصفحات مباشرة (PSE) إن أمكن، وإلا ينزل الملف كاملاً
    private func read(_ entry: OPDSEntry) async {
        let title = entry.title.replacingOccurrences(of: "/", with: "-")
        if let saved = library.books.first(where: { $0.title == title }) {
            reading = saved
            return
        }
        do {
            if let template = entry.stream, entry.count > 0 {
                let book = Book(title: title)
                try FileManager.default.createDirectory(at: book.folder, withIntermediateDirectories: true)
                do {
                    for i in 0..<entry.count {
                        status = "تحميل الصفحة \(i + 1) من \(entry.count)"
                        let address = template.replacingOccurrences(of: "{pageNumber}", with: "\(i)")
                            .replacingOccurrences(of: "{maxWidth}", with: "1600")
                        guard let page = resolve(address) else { throw URLError(.badURL) }
                        let data = try await fetch(page)
                        try data.write(to: book.folder.appendingPathComponent(String(format: "%04d.jpg", i)))
                    }
                } catch {
                    try? FileManager.default.removeItem(at: book.folder)
                    throw error
                }
                library.insert(book)
                reading = book
                status = ""
            } else if let link = entry.download.flatMap({ resolve($0) }) {
                status = "جارٍ التنزيل…"
                let file = FileManager.default.temporaryDirectory.appendingPathComponent(title + "." + entry.fileExtension)
                let data = try await fetch(link)
                try data.write(to: file)
                library.add([file])
                status = library.error ?? ""
                library.error = nil
                reading = library.books.first(where: { $0.title == title })
            }
        } catch {
            status = error.localizedDescription
        }
    }
}
