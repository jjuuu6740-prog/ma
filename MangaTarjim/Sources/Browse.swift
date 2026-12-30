import SwiftUI

struct BrowseView: View {
    @EnvironmentObject var library: Library
    @State private var link = ""
    @State private var query = ""
    @State private var status = ""
    @State private var files: [URL] = []
    @State private var repo: [RepoSource] = []
    @State private var filter = ""
    @State private var languageFilter = "all"
    @State private var repositories: [String] = []

    private var shown: [RepoSource] {
        Array(repo.filter {
            let matchesText = filter.isEmpty || $0.name.localizedCaseInsensitiveContains(filter)
            let matchesLanguage = languageFilter == "all" || $0.language.lowercased().hasPrefix(languageFilter)
            return matchesText && matchesLanguage
        }.prefix(60))
    }

    private var availableFiles: [URL] {
        files.filter { file in
            guard !["aix", "apk"].contains(file.pathExtension.lowercased()), SourceManager.isEnabled(file) else { return false }
            let language = SourceManager.language(for: file).lowercased()
            return languageFilter == "all" || language.isEmpty || language.hasPrefix(languageFilter)
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("الصق أي رابط: مستودع أو مصدر أو موقع أو ملف") {
                    TextField("https://", text: $link)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("إضافة") { Task { await add() } }
                    if !status.isEmpty { Text(status) }
                }
                Section("مستودعات مجتمعية جاهزة") {
                    ForEach(RepoManager.popularRepositories, id: \.url) { repository in
                        Button {
                            RepoManager.add(repository.url)
                            repositories = RepoManager.urls
                            Task {
                                if let data = await fetch(repository.url) {
                                    repo = Repository.parse(data, base: repository.url)
                                    status = repo.isEmpty
                                        ? "المستودع متاح، لكن لا يحتوي روابط مواقع مدعومة"
                                        : "تم تحميل \(repo.count) رابط موقع. تُستخدم روابط المواقع فقط؛ ملفات APK لا تعمل على iOS."
                                } else {
                                    status = "تعذر الوصول إلى المستودع الآن"
                                }
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(repository.name)
                                Text("تحميل قائمة المواقع المتوافقة مع محرك الويب")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                if !repo.isEmpty {
                    Section("مصادر المستودع: اضغط للتثبيت") {
                        TextField("ابحث بالاسم أو اللغة", text: $filter)
                        Picker("اللغة", selection: $languageFilter) {
                            Text("الكل").tag("all")
                            Text("العربية").tag("ar")
                            Text("الإنجليزية").tag("en")
                        }
                        .pickerStyle(.segmented)
                        ForEach(shown) { source in
                            Button(source.name) { Task { await install(source) } }
                        }
                    }
                }
                if !repositories.isEmpty {
                    Section("المستودعات المحفوظة") {
                        ForEach(repositories, id: \.self) { address in
                            Button(address) {
                                if let url = URL(string: address) { Task { await openRepo(url) } }
                            }
                            .contextMenu {
                                Button("حذف المستودع", role: .destructive) { removeRepository(address) }
                            }
                        }
                    }
                }
                KomgaForm { reload() }
                if !files.isEmpty {
                    if !availableFiles.isEmpty {
                        Section("البحث الموحد") {
                            TextField("اسم المانجا", text: $query)
                            NavigationLink("بحث في المصادر المفعّلة") {
                                ResultsView(files: availableFiles.filter { $0.pathExtension != "opds" }, query: query)
                            }
                        }
                    }
                    Section("المصادر") {
                        Button("تحديث المصادر من المستودعات") { Task { await updateAll() } }
                        ForEach(files, id: \.self) { file in
                            if !["aix", "apk"].contains(file.pathExtension.lowercased()) {
                                HStack {
                                    Toggle(file.deletingPathExtension().lastPathComponent,
                                           isOn: Binding(
                                            get: { SourceManager.isEnabled(file) },
                                            set: { SourceManager.setEnabled($0, for: file) }
                                           ))
                                    if file.pathExtension == "mangadex" {
                                        Menu {
                                            Button("لغة الفصول: العربية") { SourceManager.setLanguage("ar", for: file) }
                                            Button("لغة الفصول: الإنجليزية") { SourceManager.setLanguage("en", for: file) }
                                        } label: {
                                            Image(systemName: "character.book.closed")
                                        }
                                    }
                                    NavigationLink("فتح") {
                                        if file.pathExtension == "opds" {
                                            OPDSView(file: file)
                                        } else {
                                            ResultsView(files: [file], query: "")
                                        }
                                    }
                                }
                                .contextMenu {
                                    if file.pathExtension != "mangadex" {
                                        Button("حذف المصدر", role: .destructive) {
                                            try? FileManager.default.removeItem(at: file)
                                            reload()
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("التصفح")
            .task {
                SourceManager.installBuiltIns()
                RepoManager.addPopularRepositories()
                reload()
                await loadSavedRepositories()
            }
        }
    }

    private func reload() {
        files = ((try? FileManager.default.contentsOfDirectory(at: sourcesDir, includingPropertiesForKeys: nil)) ?? [])
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        repositories = RepoManager.urls
    }

    private func loadSavedRepositories() async {
        var loaded: [RepoSource] = []
        for address in repositories {
            guard let url = URL(string: address), let data = await fetch(url) else { continue }
            loaded += Repository.parse(data, base: url)
        }
        repo = loaded
    }

    private func removeRepository(_ address: String) {
        repositories.removeAll { $0 == address }
        RepoManager.remove(address)
        Task { await loadSavedRepositories() }
    }

    // يكتشف نوع الرابط: مستودع بأي صيغة، أو موقع Madara مباشرة
    private func openRepo(_ url: URL) async {
        var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        parts?.fragment = nil
        guard var base = parts?.url else { return }
        if base.pathExtension.lowercased() == "html" { base.deleteLastPathComponent() }
        status = "جارٍ التعرف على الرابط…"
        repo = []
        let candidates = base.pathExtension.lowercased() == "json" ? [base]
            : ["versioning.json", "index.min.json", "index.json"].map { base.appendingPathComponent($0) }
        for candidate in candidates {
            guard let data = await fetch(candidate) else { continue }
            repo = Repository.parse(data, base: candidate)
            if !repo.isEmpty {
                RepoManager.add(candidate)
                repositories = RepoManager.urls
                status = "وجدت \(repo.count) مصدراً، اختر من القائمة"
                return
            }
        }
        await addMadara(URL(string: "/", relativeTo: url)?.absoluteURL ?? url, name: url.host ?? "madara")
    }

    // يفحص الموقع قبل إضافته
    private func addMadara(_ site: URL, name: String) async {
        status = "فحص الموقع \(site.host ?? "")…"
        do {
            var extensionName = "site"
            var probe: [RemoteManga] = []
            do { probe = try await HTMLCatalogSource(site: site).search("") }
            catch { Log.add("فحص HTML للمصدر \(site.host ?? ""): \(error.localizedDescription)") }
            if probe.isEmpty {
                extensionName = "madara"
                probe = try await MadaraSource(site: site).search("")
            }
            guard !probe.isEmpty else {
                status = "لم أتعرف على الرابط: ليس مستودعاً معروفاً ولا موقعاً بقالب Madara"
                return
            }
            try site.absoluteString.write(to: sourcesDir.appendingPathComponent(name + "." + extensionName),
                                          atomically: true, encoding: .utf8)
            reload()
            status = "تمت إضافة \(name) إلى المصادر"
        } catch {
            status = "تعذر الوصول للموقع: \(error.localizedDescription)"
        }
    }

    private func install(_ source: RepoSource) async {
        if source.kind == .madara || source.kind == .website {
            do {
                try source.url.absoluteString.write(
                    to: sourcesDir.appendingPathComponent(source.fileName),
                    atomically: true,
                    encoding: .utf8
                )
                let file = sourcesDir.appendingPathComponent(source.fileName)
                SourceManager.setLanguage(source.language.lowercased(), for: file)
                SourceManager.setEnabled(true, for: file)
                reload()
                status = "تمت إضافة \(source.name)"
            } catch {
                status = "تعذرت إضافة المصدر: \(error.localizedDescription)"
            }
            return
        }
        status = "جارٍ تثبيت \(source.name)…"
        do {
            let (data, _) = try await SourceNetwork.data(from: source.url)
            try data.write(to: sourcesDir.appendingPathComponent(source.fileName))
            SourceManager.setLanguage(source.language.lowercased(), for: sourcesDir.appendingPathComponent(source.fileName))
            SourceManager.setEnabled(true, for: sourcesDir.appendingPathComponent(source.fileName))
            reload()
            status = "تم تثبيت \(source.name)، تجده في قسم المصادر"
        } catch {
            status = "تعذر التثبيت: \(error.localizedDescription)"
            Log.add("تثبيت \(source.name): \(error.localizedDescription)")
        }
    }

    // يعيد تنزيل المصادر المثبتة من مستودعاتها المحفوظة
    private func updateAll() async {
        let repos = RepoManager.urls
        if repos.isEmpty {
            status = "الصق رابط المستودع مرة واحدة ليُحفظ، ثم حدّث"
            return
        }
        status = "جارٍ التحديث…"
        var updated = 0
        for address in repos {
            guard let url = URL(string: address), let index = await fetch(url) else { continue }
            for source in Repository.parse(index, base: url) {
                let file = sourcesDir.appendingPathComponent(source.fileName)
                guard let old = try? Data(contentsOf: file) else { continue }
                let new: Data?
                if source.kind == .madara || source.kind == .website {
                    new = Data(source.url.absoluteString.utf8)
                } else {
                    new = await fetch(source.url)
                }
                if let new, new != old, (try? new.write(to: file)) != nil { updated += 1 }
            }
        }
        await loadSavedRepositories()
        status = updated == 0 ? "كل المصادر محدثة" : "تم تحديث \(updated) من المصادر"
        reload()
    }

    private func fetch(_ url: URL) async -> Data? {
        do {
            let (data, _) = try await SourceNetwork.data(from: url)
            return data
        }
        catch { return nil }
    }

    private func add() async {
        var text = link.trimmingCharacters(in: .whitespacesAndNewlines)
        // رابط الإضافة المباشر paperback:// يحمل رابط المستودع داخله
        if text.hasPrefix("paperback://") {
            text = URLComponents(string: text)?.queryItems?.first(where: { $0.name == "url" })?.value ?? text
        }
        guard let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            status = "رابط غير صالح"
            return
        }
        let kind = url.pathExtension.lowercased()
        guard ["js", "cbz", "zip", "pdf", "epub", "cbr", "jpg", "jpeg", "png", "webp"].contains(kind) else {
            await openRepo(url)
            return
        }
        status = "جارٍ التنزيل…"
        do {
            var request = URLRequest(url: url)
            request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            prepare(&request)
            let (temp, response) = try await URLSession.shared.download(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            let isSource = kind == "js"
            var name = url.lastPathComponent
            // مصدر Paperback ملفه source.js واسمه هو اسم المجلد
            let code = (try? String(contentsOf: temp, encoding: .utf8)) ?? ""
            if kind == "js", code.isEmpty {
                status = "الملف ليس شفرة JavaScript صالحة"
                return
            }
            if kind == "js", code.hasPrefix("<") {
                status = "هذه صفحة ويب وليست ملف المصدر، استعمل رابط Raw"
                return
            }
            if kind == "js", !code.contains("mangayomiSources") {
                name = url.deletingLastPathComponent().lastPathComponent + ".paperback"
            }
            let folder = isSource ? sourcesDir : FileManager.default.temporaryDirectory
            let file = folder.appendingPathComponent(name)
            try? FileManager.default.removeItem(at: file)
            try FileManager.default.moveItem(at: temp, to: file)
            if isSource { reload() } else { library.add([file]) }
            status = library.error ?? "تمت الإضافة"
            library.error = nil
            link = ""
        } catch {
            status = error.localizedDescription
        }
    }
}

// يطلب الغلاف بهوية المتصفح وReferer، وإلا رفضه كثير من المواقع
struct Cover: View {
    let link: String?
    var referer: String?
    @State private var image: UIImage?
    private static let cache = NSCache<NSString, UIImage>()

    var body: some View {
        Color.gray.opacity(0.2)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: "photo")
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .task(id: link) { await load() }
    }

    private func load() async {
        guard let link, let url = URL(string: link, relativeTo: referer.flatMap { URL(string: $0) })?.absoluteURL else { return }
        let key = url.absoluteString as NSString
        if let cached = Cover.cache.object(forKey: key) {
            image = cached
            return
        }
        let sourceReferer = referer ?? "https://" + (url.host ?? "") + "/"
        guard let (data, _) = try? await SourceNetwork.data(from: url, headers: ["Referer": sourceReferer]),
              let full = UIImage(data: data), full.size.width > 0 else { return }
        let size = CGSize(width: 300, height: 300 * full.size.height / full.size.width)
        let small = full.preparingThumbnail(of: size) ?? full
        Cover.cache.setObject(small, forKey: key)
        image = small
    }
}

struct ResultsView: View {
    let files: [URL]
    let query: String
    @State private var results: [URL: [RemoteManga]] = [:]
    @State private var errors: [URL: String] = [:]
    @State private var sites: [URL: URL] = [:]
    @State private var blocked: BlockedSite?
    @State private var text = ""
    @State private var submitted: String?
    @State private var sortOrder = "popular"

    var body: some View {
        List {
            ForEach(files, id: \.self) { file in
                Section(file.deletingPathExtension().lastPathComponent) {
                    ForEach(results[file] ?? []) { manga in
                        NavigationLink { DetailsView(file: file, manga: manga) } label: {
                            HStack {
                                Cover(link: manga.imageUrl, referer: manga.referer).frame(width: 46, height: 66)
                                Text(manga.name)
                            }
                        }
                    }
                    if let message = errors[file] {
                        Text(message).font(.footnote)
                        if let site = sites[file] {
                            Button("افتح الموقع لتخطي الحماية") { blocked = BlockedSite(file: file, url: site) }
                        }
                        Button("إعادة المحاولة") { load(file) }
                    } else if results[file] == nil {
                        Text("جارٍ التحميل…")
                    }
                }
            }
        }
        .navigationTitle(query.isEmpty ? "الأشهر" : query)
        .searchable(text: $text, prompt: "ابحث في المصدر")
        .onSubmit(of: .search) {
            submitted = text
            results = [:]
            for file in files { load(file) }
        }
        .toolbar {
            Menu {
                Button("الأكثر شعبية") { changeSort("popular") }
                Button("الأحدث") { changeSort("latest") }
            } label: {
                Image(systemName: "arrow.up.arrow.down")
            }
            if files.count == 1, let file = files.first {
                Button {
                    if let url = site(file) { blocked = BlockedSite(file: file, url: url) }
                } label: { Image(systemName: "globe") }
            }
        }
        .task {
            for file in files where results[file] == nil && errors[file] == nil { load(file) }
        }
        .sheet(item: $blocked) { site in
            ProtectionSheet(url: site.url) { load(site.file) }
        }
    }

    // عنوان موقع المصدر لفتحه في المتصفح الداخلي
    private func site(_ file: URL) -> URL? {
        if file.pathExtension == "madara" || file.pathExtension == "site" {
            let address = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
            return URL(string: address)
        }
        if file.pathExtension == "site" {
            let address = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
            return URL(string: address)
        }
        if let manga = results[file]?.first, manga.link.hasPrefix("html:") {
            return URL(string: String(manga.link.dropFirst("html:".count)))
        }
        if let url = sites[file] { return url }
        if let address = results[file]?.first?.referer { return URL(string: address) }
        return nil
    }

    private func load(_ file: URL) {
        errors[file] = nil
        Task {
            do {
                let engine = makeSource(file)
                let term = submitted ?? query
                let list: [RemoteManga]
                if term.isEmpty && sortOrder == "latest" {
                    list = try await engine.latest()
                } else {
                    list = try await engine.search(term)
                }
                results[file] = list
            } catch {
                errors[file] = error.localizedDescription
                sites[file] = (error as? SourceError)?.site
            }
        }
    }

    private func changeSort(_ value: String) {
        sortOrder = value
        guard text.isEmpty else { return }
        submitted = nil
        results = [:]
        errors = [:]
        for file in files { load(file) }
    }
}

struct DetailsView: View {
    let file: URL
    let manga: RemoteManga
    @EnvironmentObject var library: Library
    @State private var details: Details?
    @State private var status = ""
    @State private var reading: Book?
    @State private var site: URL?
    @State private var protecting = false
    @State private var failedChapter: RemoteChapter?

    private var saved: [Book] { library.books.filter { $0.title.hasPrefix(manga.name + " - ") } }

    var body: some View {
        List {
            HStack(alignment: .top) {
                Cover(link: details?.imageUrl ?? manga.imageUrl, referer: manga.referer).frame(width: 130, height: 190)
                VStack(alignment: .leading, spacing: 6) {
                    Text(manga.name).font(.title3.bold())
                    Text(details?.genre?.joined(separator: "، ") ?? "").font(.caption).foregroundStyle(.secondary)
                    Text(details?.description ?? "").font(.footnote).lineLimit(7)
                }
            }
            if let last = saved.filter({ $0.lastRead != nil }).max(by: {
                ($0.lastRead ?? .distantPast) < ($1.lastRead ?? .distantPast)
            }) {
                Button("متابعة القراءة") { reading = last }
            }
            if !status.isEmpty { Text(status).font(.footnote) }
            if details == nil && !status.isEmpty {
                Button("إعادة محاولة جلب التفاصيل") { Task { await loadDetails() } }
            }
            if let failedChapter {
                Button("إعادة محاولة تنزيل \(failedChapter.name)") { Task { await read(failedChapter) } }
            }
            if site != nil {
                Button("افتح الموقع لتخطي الحماية") { protecting = true }
            }
            ForEach(details?.chapters ?? []) { chapter in
                HStack {
                    Button {
                        Task { await read(chapter) }
                    } label: {
                        HStack {
                            Text(chapter.name)
                            Spacer()
                            if saved.first(where: { $0.title == title(chapter) })?.lastRead != nil {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    Button {
                        Task { await download(chapter) }
                    } label: {
                        Image(systemName: "arrow.down.to.line")
                            .accessibilityLabel("تنزيل الفصل دون اتصال")
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
        .navigationDestination(isPresented: Binding(get: { reading != nil }, set: { if !$0 { reading = nil } })) {
            if let reading { ReaderView(book: reading) }
        }
        .toolbar {
            if let page {
                Button {
                    site = page
                    protecting = true
                } label: { Image(systemName: "globe") }
            }
        }
        .task { await loadDetails() }
        .sheet(isPresented: $protecting) {
            if let site {
                ProtectionSheet(url: site) {
                    status = ""
                    self.site = nil
                    Task { await loadDetails() }
                }
            }
        }
    }

    private var page: URL? {
        if manga.link.hasPrefix("madara:") { return URL(string: String(manga.link.dropFirst(7))) }
        if manga.link.hasPrefix("html:") { return URL(string: String(manga.link.dropFirst("html:".count))) }
        return manga.referer.flatMap { URL(string: $0) }
    }

    private func loadDetails() async {
        guard details == nil else { return }
        do {
            details = try await makeSource(file).fetchDetails(manga)
        } catch {
            status = error.localizedDescription
            site = (error as? SourceError)?.site
        }
    }

    private func title(_ chapter: RemoteChapter) -> String { "\(manga.name) - \(chapter.name)" }

    // ينزل الفصل كاملاً إلى المكتبة فيقرأ لاحقاً دون إنترنت
    private func read(_ chapter: RemoteChapter) async {
        if let book = saved.first(where: { $0.title == title(chapter) }) {
            reading = book
            return
        }
        do {
            status = "جارٍ تجهيز الفصل للبث…"
            let pages = try await makeSource(file).fetchPages(chapter)
            guard !pages.isEmpty else { throw URLError(.zeroByteResource) }
            let book = Book(title: title(chapter), remotePages: pages)
            library.insert(book)
            status = ""
            reading = book
        } catch {
            status = error.localizedDescription
            failedChapter = chapter
            site = (error as? SourceError)?.site
        }
    }

    private func download(_ chapter: RemoteChapter) async {
        let existing = saved.first(where: { $0.title == title(chapter) })
        if let existing, existing.remotePages == nil {
            status = "الفصل محفوظ دون اتصال"
            return
        }
        let book = existing ?? Book(title: title(chapter))
        do {
            status = "جارٍ تنزيل الفصل…"
            let pages: [RemotePage]
            if let remotePages = book.remotePages {
                pages = remotePages
            } else {
                pages = try await makeSource(file).fetchPages(chapter)
            }
            try FileManager.default.createDirectory(at: book.folder, withIntermediateDirectories: true)
            for (index, page) in pages.enumerated() {
                status = "تحميل الصفحة \(index + 1) من \(pages.count)"
                guard let url = URL(string: page.url) else { throw URLError(.badURL) }
                let (data, _) = try await SourceNetwork.data(from: url, headers: page.headers ?? [:])
                try data.write(to: book.folder.appendingPathComponent(String(format: "%04d.jpg", index)), options: .atomic)
            }
            var offline = book
            offline.remotePages = nil
            guard !offline.pages.isEmpty else { throw URLError(.zeroByteResource) }
            if existing == nil { library.insert(offline) } else { library.replace(offline) }
            status = "اكتمل تنزيل الفصل دون اتصال"
        } catch {
            if existing == nil { try? FileManager.default.removeItem(at: book.folder) }
            status = "تعذر تنزيل الفصل: \(error.localizedDescription)"
            failedChapter = chapter
            site = (error as? SourceError)?.site
        }
    }
}
