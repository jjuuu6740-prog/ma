import Foundation

struct RepoSource: Identifiable {
    enum Kind { case mangayomi, paperback, madara }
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
        }
        let safe = name.replacingOccurrences(of: "/", with: "-")
        return safe + (language.isEmpty ? "" : " (\(language))") + suffix
    }
}

enum Repository {
    static func parse(_ data: Data, base: URL) -> [RepoSource] {
        let json = try? JSONSerialization.jsonObject(with: data)
        let entries = (json as? [[String: Any]])
            ?? ((json as? [String: Any])?["sources"] as? [[String: Any]])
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
                    return make(.madara, site["baseUrl"] as? String ?? "", label, site["lang"] as? String ?? "")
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

    static var urls: [String] {
        UserDefaults.standard.stringArray(forKey: key) ?? []
    }

    static func add(_ url: URL) {
        var saved = urls
        if !saved.contains(url.absoluteString) { saved.append(url.absoluteString) }
        UserDefaults.standard.set(saved, forKey: key)
    }

    static func remove(_ address: String) {
        UserDefaults.standard.set(urls.filter { $0 != address }, forKey: key)
    }
}
