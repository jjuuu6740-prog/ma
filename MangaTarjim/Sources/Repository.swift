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
            let isMihon = entry["pkg"] != nil

            func make(_ kind: RepoSource.Kind, _ address: String, _ title: String, _ language: String = "") -> [RepoSource] {
                guard !address.isEmpty,
                      let url = URL(string: address, relativeTo: base)?.absoluteURL,
                      ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                      !["aix", "apk", "wasm"].contains(url.pathExtension.lowercased()) else { return [] }
                return [RepoSource(name: title, language: language, kind: kind, url: url)]
            }

            if let code = entry["sourceCodeUrl"] as? String {
                guard URL(string: code, relativeTo: base)?.pathExtension.lowercased() == "js" else { return [] }
                return make(.mangayomi, code, name, entry["lang"] as? String ?? "")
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
                return make(.madara, address, name, entry["lang"] as? String ?? "")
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
    private static let seededKey = "popularReposSeeded"
    struct PopularRepository: Identifiable {
        let name: String
        let url: URL
        var id: String { url.absoluteString }
    }
    static let popularRepositories: [PopularRepository] = {
        guard let url = URL(string: "https://raw.githubusercontent.com/keiyoushi/extensions/repo/index.json") else {
            return []
        }
        return [PopularRepository(name: "Keiyoushi community catalog (site links)", url: url)]
    }()

    static var urls: [String] {
        UserDefaults.standard.stringArray(forKey: key) ?? []
    }

    static func add(_ url: URL) {
        var saved = urls
        if !saved.contains(url.absoluteString) { saved.append(url.absoluteString) }
        UserDefaults.standard.set(saved, forKey: key)
    }

    static func addPopularRepositories() {
        guard !UserDefaults.standard.bool(forKey: seededKey) else { return }
        for repository in popularRepositories { add(repository.url) }
        UserDefaults.standard.set(true, forKey: seededKey)
    }

    static func remove(_ address: String) {
        UserDefaults.standard.set(urls.filter { $0 != address }, forKey: key)
    }
}
