import SwiftUI

@main
struct MangaTarjimApp: App {
    @StateObject private var library = Library()
    @StateObject private var cloudflare = CloudflareSession.shared

    init() {
        Fonts.register()
        applyDNS()
    }

    var body: some Scene {
        WindowGroup {
            TabView {
                LibraryView().tabItem { Label("المكتبة", systemImage: "books.vertical") }
                BrowseView()
                    .tabItem { Label("التصفح", systemImage: "globe") }
                AnimeView()
                    .tabItem { Label("أنمي", systemImage: "play.rectangle") }
                HistoryView().tabItem { Label("السجل", systemImage: "clock") }
                SettingsView().tabItem { Label("الإعدادات", systemImage: "gearshape") }
            }
            .environmentObject(library)
            .environment(\.layoutDirection, .rightToLeft)
            .preferredColorScheme(.dark)
            .task { detectUserAgent() }
            .sheet(item: $cloudflare.challenge) { challenge in
                CloudflareChallengeView(request: challenge)
            }
        }
    }
}

struct HistoryView: View {
    @EnvironmentObject var library: Library

    var body: some View {
        NavigationStack {
            List(library.books.compactMap { book -> (Book, Date)? in
                guard let date = book.lastRead else { return nil }
                return (book, date)
            }.sorted { $0.1 > $1.1 }.map { $0.0 }) { book in
                NavigationLink { ReaderView(book: book) } label: {
                    LabeledContent(book.title, value: "صفحة \(book.lastPage + 1)")
                }
            }
            .navigationTitle("السجل")
        }
    }
}

struct SettingsView: View {
    @AppStorage("geminiKey") private var key = ""
    @AppStorage("engine") private var engine = "gemini"
    @AppStorage("openaiKey") private var openaiKey = ""
    @AppStorage("openaiModel") private var openaiModel = "gpt-5.4-mini"
    @AppStorage("deeplKey") private var deeplKey = ""
    @AppStorage("groqKey") private var groqKey = ""
    @AppStorage("groqModel") private var groqModel = "openai/gpt-oss-120b"
    @AppStorage("openrouterKey") private var openrouterKey = ""
    @AppStorage("openrouterModel") private var openrouterModel = "openrouter/auto"
    @AppStorage("customAgent") private var customAgent = ""
    @AppStorage("doh") private var doh = ""
    @AppStorage("geminiModel") private var model = "gemini-flash-lite-latest"
    @AppStorage("casual") private var casual = false
    @AppStorage("glossary") private var glossary = "elf = إلف"
    @AppStorage("mode") private var mode = 0
    @AppStorage("auto") private var auto = false
    @AppStorage("explain") private var explain = true
    @AppStorage("dim") private var dim = 0.0
    @AppStorage("warm") private var warm = 0.0
    @AppStorage("fontScale") private var fontScale = 1.0

    var body: some View {
        NavigationStack {
            Form {
                Section("الترجمة") {
                    Picker("المحرك", selection: $engine) {
                        Text("Gemini").tag("gemini")
                        Text("OpenAI").tag("openai")
                        Text("DeepL").tag("deepl")
                        Text("Groq").tag("groq")
                        Text("OpenRouter").tag("openrouter")
                    }
                    SecureField("مفتاح Gemini API", text: $key)
                    SecureField("مفتاح OpenAI", text: $openaiKey)
                    TextField("نموذج OpenAI", text: $openaiModel)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("مفتاح DeepL", text: $deeplKey)
                    TextField("اسم النموذج", text: $model)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Toggle("أسلوب حواري خفيف", isOn: $casual)
                    TextField("القاموس، مثل: elf = إلف", text: $glossary, axis: .vertical)
                }
                Section("Groq و OpenRouter") {
                    SecureField("مفتاح Groq", text: $groqKey)
                    TextField("نموذج Groq", text: $groqModel).textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("مفتاح OpenRouter", text: $openrouterKey)
                    TextField("نموذج OpenRouter", text: $openrouterModel).textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                Section("الشبكة") {
                    Picker("DNS مشفر", selection: $doh) {
                        Text("إعداد الجهاز").tag("")
                        Text("Cloudflare").tag("cloudflare")
                        Text("Google").tag("google")
                    }
                    Text("يسري تغيير DNS بعد إعادة فتح التطبيق").font(.caption).foregroundStyle(.secondary)
                    TextField("User-Agent (فارغ = الافتراضي)", text: $customAgent)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("استعادة User-Agent الافتراضي") {
                        customAgent = ""
                        UserDefaults.standard.removeObject(forKey: "agent")
                    }
                    Button("مسح الكوكيز والكاش", role: .destructive) { Task { await clearWebData() } }
                }
                Section("القارئ") {
                    Picker("نمط القراءة", selection: $mode) {
                        Text("مانجا").tag(0)
                        Text("كوميكس").tag(1)
                        Text("ويبتون").tag(2)
                    }
                    Toggle("ترجمة تلقائية للصفحة الحالية والتالية", isOn: $auto)
                    Toggle("شرح التعابير والمصطلحات", isOn: $explain)
                    LabeledContent("تعتيم") { Slider(value: $dim, in: 0...0.7) }
                    LabeledContent("مرشح دافئ") { Slider(value: $warm, in: 0...0.5) }
                    LabeledContent("حجم خط الترجمة") { Slider(value: $fontScale, in: 0.7...1.5) }
                    NavigationLink("دفتر الكلمات") { WordbookView() }
                    NavigationLink("الخطوط") { FontsView() }
                    NavigationLink("النسخ الاحتياطي") { BackupView() }
                    NavigationLink("تشخيص المصادر") { SourceDiagnosticsView() }
                    NavigationLink("سجل التشخيص") { LogView() }
                }
                Button("مسح الترجمات المحفوظة", role: .destructive) { Translator.clearCache() }
            }
            .navigationTitle("الإعدادات")
        }
    }
}

struct WordbookView: View {
    @State private var words = UserDefaults.standard.stringArray(forKey: "words") ?? []

    var body: some View {
        List {
            ForEach(words, id: \.self) { Text($0) }
                .onDelete {
                    words.remove(atOffsets: $0)
                    UserDefaults.standard.set(words, forKey: "words")
                }
        }
        .navigationTitle("دفتر الكلمات")
    }
}
