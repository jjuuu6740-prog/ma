import SwiftUI
import AVFoundation
import CoreText
import ImageIO

let speaker = AVSpeechSynthesizer()

@MainActor
final class Jobs: ObservableObject {
    @Published var results: [URL: [Bubble]] = [:]
    @Published var notes: [URL: String] = [:]
    @Published var busy: Set<URL> = []

    func load(_ url: URL) {
        if results[url] == nil { results[url] = Translator.cached(url) }
    }

    func translate(_ url: URL, series: String, force: Bool = false) async {
        load(url)
        guard !busy.contains(url), force || results[url] == nil else { return }
        busy.insert(url)
        defer { busy.remove(url) }
        notes[url] = nil
        do {
            let result = try await Translator.translate(url, series: series)
            results[url] = result.bubbles
            notes[url] = result.note
        } catch {
            notes[url] = error.localizedDescription
        }
    }

    func update(_ url: URL, _ bubbles: [Bubble]) {
        results[url] = bubbles
        Translator.store(bubbles, url)
    }
}

struct ReaderView: View {
    let book: Book
    @EnvironmentObject var library: Library
    @StateObject private var jobs = Jobs()
    @AppStorage("mode") private var mode = 0
    @AppStorage("auto") private var auto = false
    @AppStorage("dim") private var dim = 0.0
    @AppStorage("warm") private var warm = 0.0
    @State private var pages: [URL] = []
    @State private var page = 0
    @State private var start = 0
    @State private var progress = ""
    @State private var exported: URL?
    @State private var tall = false

    private var webtoon: Bool { mode == 2 || tall }

    // صفحات المانهوا طويلة جداً: تعرض بعرض الشاشة مع تمرير عمودي
    nonisolated static func isLongStrip(_ url: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int,
              let height = info[kCGImagePropertyPixelHeight] as? Int else { return false }
        return height > width * 2
    }

    init(book: Book) { self.book = book }

    private var current: Book { library.books.first { $0.id == book.id } ?? book }

    var body: some View {
        content
            .overlay {
                ZStack {
                    Color.black.opacity(dim)
                    Color.orange.opacity(warm * 0.18)
                }
                .allowsHitTesting(false)
            }
            .background(Color.black)
            .navigationTitle(progress.isEmpty ? "\(page + 1) / \(pages.count)" : progress)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .tabBar)
            .statusBarHidden()
            .overlay(alignment: .bottomTrailing) {
                if webtoon, pages.indices.contains(page) {
                    Button(jobs.busy.contains(pages[page]) ? "جارٍ الترجمة…" : "ترجم الظاهر") {
                        Task { await jobs.translate(pages[page], series: current.notes ?? "", force: true) }
                    }
                    .buttonStyle(.borderedProminent)
                    .padding()
                }
            }
            .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
            .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
            .toolbar {
                Menu {
                    Button("ترجمة الفصل كاملاً") { Task { await translateAll() } }
                    Button("تصدير CBZ") { export(pdf: false) }
                    Button("تصدير PDF") { export(pdf: true) }
                } label: { Image(systemName: "ellipsis.circle") }
                if let exported { ShareLink(item: exported) }
                Menu {
                    ForEach(current.bookmarks ?? [], id: \.self) { i in
                        Button("صفحة \(i + 1)") { page = i; start = i }
                    }
                } label: { Image(systemName: "list.bullet") }
                Button { library.toggleBookmark(book.id, page) } label: {
                    Image(systemName: current.bookmarks?.contains(page) == true ? "bookmark.fill" : "bookmark")
                }
            }
            .onAppear {
                guard pages.isEmpty else { return }
                page = book.lastPage
                start = book.lastPage
                pages = book.pages
                tall = pages.prefix(3).contains(where: ReaderView.isLongStrip)
                library.read(book.id, page: book.lastPage)
                prefetch(after: book.lastPage)
                autoTranslate()
            }
            .onChange(of: page) { new in
                library.read(book.id, page: new)
                prefetch(after: new)
                autoTranslate()
            }
    }

    @ViewBuilder private var content: some View {
        if webtoon {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(pages.indices, id: \.self) { i in
                            PageView(url: pages[i], jobs: jobs, series: current.notes ?? "",
                                     headers: remoteHeaders(for: pages[i]))
                                .id(i)
                                .onAppear { page = i }
                        }
                    }
                }
                .onAppear { proxy.scrollTo(start, anchor: .top) }
                .onChange(of: start) { new in proxy.scrollTo(new, anchor: .top) }
            }
        } else {
            TabView(selection: $page) {
                ForEach(pages.indices, id: \.self) { i in
                    PageView(url: pages[i], jobs: jobs, series: current.notes ?? "",
                             headers: remoteHeaders(for: pages[i])).tag(i)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .environment(\.layoutDirection, mode == 0 ? .rightToLeft : .leftToRight)
        }
    }

    private func remoteHeaders(for url: URL) -> [String: String] {
        current.remotePages?.first(where: { $0.url == url.absoluteString })?.headers ?? [:]
    }

    private func prefetch(after index: Int) {
        guard let remotePages = current.remotePages else { return }
        let pending = Array(remotePages.dropFirst(index + 1).prefix(3))
        Task(priority: .utility) {
            for page in pending {
                guard let url = URL(string: page.url) else { continue }
                _ = try? await SourceNetwork.data(from: url, headers: page.headers ?? [:])
            }
        }
    }

    private func translateAll() async {
        for (i, url) in pages.enumerated() {
            progress = "ترجمة \(i + 1) من \(pages.count)"
            await jobs.translate(url, series: current.notes ?? "")
        }
        progress = ""
    }

    private func export(pdf: Bool) {
        let list = pages, done = jobs.results, name = current.title
        progress = "جارٍ التصدير…"
        Task {
            exported = try? await Task.detached { try Exporter.export(list, done, title: name, pdf: pdf) }.value
            progress = exported == nil ? "فشل التصدير" : ""
        }
    }

    // يترجم الصفحة الحالية ثم التالية في الخلفية
    private func autoTranslate() {
        let requested = page
        Task {
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard auto, requested == page else { return }
            for i in [requested, requested + 1] where i < pages.count {
                await jobs.translate(pages[i], series: current.notes ?? "")
            }
        }
    }
}

struct PageView: View {
    let url: URL
    @ObservedObject var jobs: Jobs
    let series: String
    var headers: [String: String] = [:]
    @State private var image: UIImage?
    @State private var imageError: String?
    @State private var loading = false
    @State private var peeking = false
    @State private var editing: Bubble?
    @State private var draft = ""
    @State private var size = CGSize(width: 1, height: 1)
    @State private var anchor: UnitPoint?

    var body: some View {
        let bubbles = jobs.results[url] ?? []
        ZStack(alignment: .bottom) {
            Color.black.frame(minHeight: image == nil ? 700 : 0)
            if let image {
                let limit: CGFloat = image.size.height > image.size.width * 2 ? 820 : CGFloat.infinity
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .overlay { if !peeking { BubbleLayer(bubbles: bubbles) { editing = $0; draft = $0.arabic } } }
                    .background {
                        GeometryReader { proxy in
                            Color.clear
                                .onAppear { size = proxy.size }
                                .onChange(of: proxy.size) { size = $0 }
                        }
                    }
                    .onTapGesture(count: 2) { point in
                        anchor = anchor == nil ? UnitPoint(x: point.x / size.width, y: point.y / size.height) : nil
                    }
                    .scaleEffect(anchor == nil ? 1 : 2.5, anchor: anchor ?? .center)
                    .frame(maxWidth: limit)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            VStack {
                if let note = jobs.notes[url] {
                    Text(note).font(.caption).padding(8)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
                }
                if let imageError {
                    VStack(spacing: 8) {
                        Text(imageError).font(.caption)
                        Button("إعادة تحميل الصفحة") { Task { await loadImage() } }
                            .buttonStyle(.borderedProminent)
                    }
                    .padding(8)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
                } else if loading && image == nil {
                    ProgressView("تحميل الصفحة…")
                        .padding(8)
                        .background(.ultraThinMaterial, in: Capsule())
                }
                HStack {
                    Button(jobs.busy.contains(url) ? "جارٍ الترجمة…" : "ترجم") {
                        Task { await jobs.translate(url, series: series, force: true) }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(jobs.busy.contains(url))
                    if !bubbles.isEmpty {
                        Image(systemName: "eye")
                            .padding(10)
                            .background(.ultraThinMaterial, in: Circle())
                            .onLongPressGesture(minimumDuration: 60, perform: {}, onPressingChanged: { peeking = $0 })
                    }
                }
            }
            .padding()
        }
        .environment(\.layoutDirection, .leftToRight)
        .task {
            await loadImage()
            jobs.load(url)
        }
        .alert("تعديل الترجمة", isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } }),
               presenting: editing) { bubble in
            TextField("الترجمة", text: $draft)
            Button("حفظ") { save(bubble) }
            Button("نطق الإنجليزية") { speaker.speak(AVSpeechUtterance(string: bubble.english)) }
            Button("أضف إلى دفتر الكلمات") { addWord(bubble) }
            Button("إلغاء", role: .cancel) {}
        } message: { bubble in
            Text(bubble.english + (bubble.note.map { "\n\n" + $0 } ?? ""))
        }
    }

    @MainActor
    private func loadImage() async {
        if url.isFileURL {
            image = UIImage(contentsOfFile: url.path)
            return
        }
        loading = true
        imageError = nil
        defer { loading = false }
        do {
            let (data, _) = try await SourceNetwork.data(from: url, headers: headers)
            guard let decoded = UIImage(data: data) else { throw URLError(.cannotDecodeContentData) }
            image = decoded
        } catch {
            imageError = error.localizedDescription
        }
    }

    // التعديل يحفظ في ذاكرة الترجمة ويطبق على الصفحات القادمة
    private func save(_ bubble: Bubble) {
        var all = jobs.results[url] ?? []
        guard let i = all.firstIndex(where: { $0.id == bubble.id }) else { return }
        all[i].arabic = draft
        jobs.update(url, all)
        var memory = UserDefaults.standard.dictionary(forKey: "tm") as? [String: String] ?? [:]
        memory[bubble.english] = draft
        UserDefaults.standard.set(memory, forKey: "tm")
    }

    private func addWord(_ bubble: Bubble) {
        var words = UserDefaults.standard.stringArray(forKey: "words") ?? []
        let entry = "\(bubble.english) — \(bubble.note ?? bubble.arabic)"
        if !words.contains(entry) { words.append(entry) }
        UserDefaults.standard.set(words, forKey: "words")
    }
}

struct BubbleLayer: View {
    let bubbles: [Bubble]
    let onTap: (Bubble) -> Void

    var body: some View {
        GeometryReader { geo in
            let largest: CGFloat = geo.size.width / 24 * CGFloat(UserDefaults.standard.double(forKey: "fontScale") == 0 ? 1 : UserDefaults.standard.double(forKey: "fontScale"))
            ForEach(bubbles) { bubble in
                let w: CGFloat = bubble.area.width * geo.size.width
                let h: CGFloat = bubble.area.height * geo.size.height
                let light: Bool = 0.299 * bubble.r + 0.587 * bubble.g + 0.114 * bubble.b > 0.5
                let name: String = UserDefaults.standard.string(forKey: bubble.english.contains("!") ? "shoutFont" : "font") ?? ""
                let points: CGFloat = bubble.sfx == true ? 11 : fontSize(bubble.arabic, width: w * 0.9, height: h * 0.9, largest: largest, name: name)
                if bubble.sfx == true {
                    // المؤثرات الصوتية: ترجمة صغيرة شفافة أسفلها دون تغطية الرسم
                    Text(bubble.arabic)
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Color.white)
                        .padding(3)
                        .background(Color.black.opacity(0.55), in: Capsule())
                        .environment(\.layoutDirection, .rightToLeft)
                        .onTapGesture { onTap(bubble) }
                        .position(x: bubble.box.midX * geo.size.width, y: bubble.box.maxY * geo.size.height + 8)
                } else {
                    Text(bubble.arabic)
                        .font(Font(Fonts.font(points, name: name) as CTFont))
                        .multilineTextAlignment(.center)
                        .minimumScaleFactor(0.5)
                        .foregroundStyle(light ? Color.black : Color.white)
                        .frame(width: w, height: h)
                        .background(Color(red: bubble.r, green: bubble.g, blue: bubble.b),
                                    in: RoundedRectangle(cornerRadius: min(w, h) * 0.2))
                        .environment(\.layoutDirection, .rightToLeft)
                        .onTapGesture { onTap(bubble) }
                        .position(x: bubble.area.midX * geo.size.width, y: bubble.area.midY * geo.size.height)
                }
            }
        }
        .environment(\.layoutDirection, .leftToRight)
    }

    // بحث ثنائي عن أكبر خط يتسع داخل المساحة دون قطع الكلمات
    private func fontSize(_ text: String, width: CGFloat, height: CGFloat, largest: CGFloat, name: String) -> CGFloat {
        var low: CGFloat = 5
        var high = largest
        let words = text.split(separator: " ").map { String($0) }
        for _ in 0..<8 {
            let mid = (low + high) / 2
            let attributes: [NSAttributedString.Key: Any] = [.font: Fonts.font(mid, name: name)]
            let rect = (text as NSString).boundingRect(with: CGSize(width: width, height: 10_000),
                                                       options: .usesLineFragmentOrigin,
                                                       attributes: attributes, context: nil)
            let wordsFit = words.allSatisfy { ($0 as NSString).size(withAttributes: attributes).width <= width }
            if wordsFit && rect.height <= height { low = mid } else { high = mid }
        }
        return low
    }
}
