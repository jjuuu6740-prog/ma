import Foundation

struct RepoSource: Identifiable {
    enum Kind { case mangayomi, paperback, madara, website }
    let id = UUID()
    let name: String
    let language: String
    let kind: Kind
    let url: URL

    var fileName: String {
        let suffix: String
        switch kind {
        case .mangayomi: suffix = ".js"
        case .paperback: suffix = ".paperback"
        case .madara: suffix = ".madara"
        case .website: suffix = ".site"
        }
        let safe = name.replacingOccurrences(of: "/", with: "-")
        return safe + (language.isEmpty ? "" : " (\(language))") + suffix
    }
}

enum Repository {
    static func parse(_ data: Data, base: URL) -> [RepoSource] {
        let json = try? JSONSerialization.jsonObject(with: data)
        let root = json as? [String: Any]
        let entries = (json as? [[String: Any]])
            ?? ((json as? [String: Any])?["sources"] as? [[String: Any]])
            ?? ((root?["extensionList"] as? [String: Any])?["extensions"] as? [[String: Any]])
            ?? []
        return entries.flatMap { entry -> [RepoSource] in
            let name = entry["name"] as? String ?? ""
            let isMihon = entry["pkg"] != nil || entry["packageName"] != nil
            if entry["isManga"] as? Bool == false { return [] }

            func make(_ kind: RepoSource.Kind, _ address: String, _ title: String, _ language: String = "") -> [RepoSource] {
                guard !address.isEmpty,
                      let url = URL(string: address, relativeTo: base)?.absoluteURL,
                      ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                      !["aix", "apk", "wasm"].contains(url.pathExtension.lowercased()) else { return [] }
                return [RepoSource(name: title, language: language, kind: kind, url: url)]
            }

            if let code = entry["sourceCodeUrl"] as? String {
                if URL(string: code, relativeTo: base)?.pathExtension.lowercased() == "js" {
                    return make(.mangayomi, code, name, entry["lang"] as? String ?? "")
                }
            }
            if isMihon {
                let sites = entry["sources"] as? [[String: Any]] ?? []
                return sites.flatMap { site -> [RepoSource] in
                    let label = site["name"] as? String ?? name
                    let address = (site["baseUrl"] as? String) ?? (site["homeUrl"] as? String) ?? ""
                    let isAndroidCatalog = entry["resources"] != nil
                    return make(isAndroidCatalog ? .website : .madara,
                                address, label, site["lang"] as? String ?? "")
                }
            }
            if let address = (entry["baseUrl"] as? String)
                ?? (entry["baseURL"] as? String)
                ?? (entry["base_url"] as? String)
                ?? (entry["website"] as? String) {
                let type = entry["typeSource"] as? String ?? ""
                let kind: RepoSource.Kind = type.localizedCaseInsensitiveContains("madara") ? .madara : .website
                return make(kind, address, name, entry["lang"] as? String ?? "")
            }
            if let id = entry["id"] as? String {
                return make(.paperback, id + "/source.js", name, entry["lang"] as? String ?? "")
            }
            return []
        }
    }
}

enum RepoManager {
    private static let key = "repos"
    private static let seededVersionKey = "popularReposSeedVersion"
    struct PopularRepository: Identifiable {
        let name: String
        let description: String
        let url: URL
        var id: String { url.absoluteString }
    }
    private static let repositoryCatalogs = [
        (
            "Keiyoushi — Mihon / Tachiyomi",
            "كتالوج مجتمعي واسع؛ يستورد روابط المواقع فقط ولا يثبت APK.",
            "https://raw.githubusercontent.com/keiyoushi/extensions/repo/index.json"
        ),
        (
            "Mangayomi Community",
            "مصادر JavaScript وروابط المواقع؛ ملفات Dart لا تُشغّل داخل التطبيق.",
            "https://raw.githubusercontent.com/mangayomi-forked/mangayomi-extensions/main/index.json"
        ),
        (
            "TheNetsky — Paperback 0.8",
            "إضافات Paperback 0.8 المتوافقة مع محرك التطبيق.",
            "https://raw.githubusercontent.com/TheNetsky/netskys-extensions/gh-pages/0.8/versioning.json"
        )
    ]
    static let popularRepositories: [PopularRepository] = repositoryCatalogs.compactMap { catalog in
        guard let url = URL(string: catalog.2) else { return nil }
        return PopularRepository(name: catalog.0, description: catalog.1, url: url)
    }

    static var urls: [String] {
        UserDefaults.standard.stringArray(forKey: key) ?? []
    }

    static func add(_ url: URL) {
        var saved = urls
        if !saved.contains(url.absoluteString) { saved.append(url.absoluteString) }
        UserDefaults.standard.set(saved, forKey: key)
    }

    static func addPopularRepositories() {
        guard UserDefaults.standard.integer(forKey: seededVersionKey) < 1 else { return }
        for repository in popularRepositories {
            add(repository.url)
        }
        UserDefaults.standard.set(1, forKey: seededVersionKey)
    }

    static func remove(_ address: String) {
        UserDefaults.standard.set(urls.filter { $0 != address }, forKey: key)
    }
}
