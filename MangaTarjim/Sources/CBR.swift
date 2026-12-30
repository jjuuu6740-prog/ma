import UIKit
#if canImport(Unrar)
import Unrar
#endif

// يفك CBR إلى صور مرقمة حسب ترتيب أسماء الملفات
func extractCBR(_ url: URL, to folder: URL) throws {
#if canImport(Unrar)
    #if RAR_FILEPATH
    let archive = try Unrar.Archive(filePath: url.path)
    #else
    let archive = try Unrar.Archive(path: url.path)
    #endif
    let entries = try archive.entries()
    // نقرأ الاسم بالانعكاس حتى لا نعتمد على أسماء خصائص المكتبة
    let named = entries.map { entry in
        (name: Mirror(reflecting: entry).children.first(where: { $0.label == "fileName" })?.value as? String ?? "", entry: entry)
    }
    let sorted = named.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    for (i, item) in sorted.enumerated() {
        guard let data = try? archive.extract(item.entry), UIImage(data: data) != nil else { continue }
        try data.write(to: folder.appendingPathComponent(String(format: "%04d.jpg", i)))
    }
#else
    throw NSError(domain: "CBR", code: 1, userInfo: [NSLocalizedDescriptionKey: "تعذر تضمين دعم CBR في هذا البناء"])
#endif
}
