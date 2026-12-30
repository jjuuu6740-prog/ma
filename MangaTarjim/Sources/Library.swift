import SwiftUI
import UniformTypeIdentifiers
import ZIPFoundation
import PDFKit

let documentsDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]

struct Book: Identifiable, Codable {
    var id = UUID()
    var title: String
    var lastPage = 0
    var lastRead: Date?
    var notes: String?
    var bookmarks: [Int]?

    var folder: URL { documentsDir.appendingPathComponent(id.uuidString) }

    var pages: [URL] {
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
        return files
            .filter { ["jpg", "jpeg", "png", "webp"].contains($0.pathExtension.lowercased()) && !$0.path.contains("__MACOSX") }
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }
}

@MainActor
final class Library: ObservableObject {
    private let index = documentsDir.appendingPathComponent("library.json")
    @Published var books: [Book] = []
    @Published var error: String?

    init() { load() }

    func load() {
        if let data = try? Data(contentsOf: index), let saved = try? JSONDecoder().decode([Book].self, from: data) {
            books = saved
        }
    }

    private func save() { try? JSONEncoder().encode(books).write(to: index) }

    func add(_ urls: [URL]) {
        let isArchive = { (u: URL) -> Bool in ["cbz", "zip", "epub", "pdf", "cbr"].contains(u.pathExtension.lowercased()) }
        var groups = urls.filter(isArchive).map { [$0] }
        let images = urls.filter { !isArchive($0) }
        if !images.isEmpty { groups.append(images) }

        for group in groups {
            let book = Book(title: group[0].deletingPathExtension().lastPathComponent)
            do {
                try FileManager.default.createDirectory(at: book.folder, withIntermediateDirectories: true)
                for url in group {
                    let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    if url.pathExtension.lowercased() == "pdf" {
                        guard let pdf = PDFDocument(url: url) else { throw CocoaError(.fileReadCorruptFile) }
                        for i in 0..<pdf.pageCount {
                            guard let sheet = pdf.page(at: i) else { continue }
                            let bounds = sheet.bounds(for: .mediaBox)
                            guard bounds.width > 0, bounds.height > 0 else { continue }
                            let target = CGSize(width: 1000, height: 1000 * bounds.height / bounds.width)
                            let data = sheet.thumbnail(of: target, for: .mediaBox).jpegData(compressionQuality: 0.85)
                            try data?.write(to: book.folder.appendingPathComponent(String(format: "%04d.jpg", i)))
                        }
                    } else if url.pathExtension.lowercased() == "cbr" {
                        // بعض ملفات CBR هي ZIP في الحقيقة
                        do { try FileManager.default.unzipItem(at: url, to: book.folder) }
                        catch { try extractCBR(url, to: book.folder) }
                    } else if isArchive(url) {
                        try FileManager.default.unzipItem(at: url, to: book.folder)
                    } else {
                        try FileManager.default.copyItem(at: url, to: book.folder.appendingPathComponent(url.lastPathComponent))
                    }
                }
                if book.pages.isEmpty { throw CocoaError(.fileReadCorruptFile) }
                books.append(book)
            } catch {
                try? FileManager.default.removeItem(at: book.folder)
                self.error = error.localizedDescription
            }
        }
        save()
    }

    func insert(_ book: Book) {
        books.append(book)
        save()
    }

    func remove(_ book: Book) {
        try? FileManager.default.removeItem(at: book.folder)
        books.removeAll { $0.id == book.id }
        save()
    }

    func setNotes(_ id: UUID, _ text: String) {
        guard let i = books.firstIndex(where: { $0.id == id }) else { return }
        books[i].notes = text
        save()
    }

    func toggleBookmark(_ id: UUID, _ page: Int) {
        guard let i = books.firstIndex(where: { $0.id == id }) else { return }
        var marks = books[i].bookmarks ?? []
        if let j = marks.firstIndex(of: page) { marks.remove(at: j) } else { marks.append(page) }
        books[i].bookmarks = marks.sorted()
        save()
    }

    func read(_ id: UUID, page: Int) {
        guard let i = books.firstIndex(where: { $0.id == id }) else { return }
        books[i].lastPage = page
        books[i].lastRead = Date()
        save()
    }
}

struct LibraryView: View {
    @EnvironmentObject var library: Library
    @State private var importing = false
    @State private var editingBook: Book?
    @State private var notesDraft = ""

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 16)], spacing: 20) {
                    ForEach(library.books) { book in
                        NavigationLink { ReaderView(book: book) } label: { BookCard(book: book) }
                            .contextMenu {
                                Button("قاموس وشخصيات المانجا") { notesDraft = book.notes ?? ""; editingBook = book }
                                Button("حذف", role: .destructive) { library.remove(book) }
                            }
                    }
                }
                .padding()
                .alert("قاموس وشخصيات هذه المانجا", isPresented: Binding(get: { editingBook != nil }, set: { if !$0 { editingBook = nil } }), presenting: editingBook) { book in
                    TextField("مثال: Aria = آريا (أنثى)", text: $notesDraft)
                    Button("حفظ") { library.setNotes(book.id, notesDraft) }
                    Button("إلغاء", role: .cancel) {}
                }
            }
            .overlay {
                if library.books.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "books.vertical").font(.largeTitle)
                        Text("اضغط + لإضافة CBZ أو PDF أو صور")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("المكتبة")
            .toolbar { Button { importing = true } label: { Image(systemName: "plus") } }
            .fileImporter(isPresented: $importing,
                          allowedContentTypes: [.zip, .image, .pdf, .epub, UTType(filenameExtension: "cbz") ?? .zip, UTType(filenameExtension: "cbr") ?? .zip],
                          allowsMultipleSelection: true) { result in
                if case .success(let urls) = result { library.add(urls) }
            }
            .alert("تعذر الاستيراد", isPresented: Binding(get: { library.error != nil }, set: { if !$0 { library.error = nil } })) {
            } message: {
                Text(library.error ?? "")
            }
        }
    }
}

struct BookCard: View {
    let book: Book
    @State private var cover: UIImage?

    var body: some View {
        VStack(alignment: .leading) {
            Color.gray.opacity(0.2)
                .aspectRatio(2.0 / 3.0, contentMode: .fit)
                .overlay { if let cover { Image(uiImage: cover).resizable().scaledToFill() } }
                .clipShape(RoundedRectangle(cornerRadius: 10))
            Text(book.title).font(.subheadline).lineLimit(2).foregroundStyle(.primary)
        }
        .task {
            if let first = book.pages.first, let image = UIImage(contentsOfFile: first.path) {
                let size = CGSize(width: 400, height: 400 * image.size.height / image.size.width)
                cover = image.preparingThumbnail(of: size)
            }
        }
    }
}
