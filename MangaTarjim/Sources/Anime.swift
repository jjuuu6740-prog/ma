import SwiftUI

private struct AnimeResponse: Decodable {
    struct DataItem: Decodable {
        let mal_id: Int
        let title: String
        let images: Images?
        let episodes: Int?
        let score: Double?
        let url: URL?

        struct Images: Decodable {
            let jpg: JPG?
            struct JPG: Decodable { let image_url: URL? }
        }
    }
    let data: [DataItem]
}

struct AnimeView: View {
    @State private var anime: [AnimeResponse.DataItem] = []
    @State private var query = ""
    @State private var status = ""
    @State private var tracked = Set<Int>(UserDefaults.standard.array(forKey: "trackedAnime") as? [Int] ?? [])
    @State private var mode = "trending"

    private let columns = [GridItem(.adaptive(minimum: 150), spacing: 14)]

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 16) {
                    ForEach(anime, id: \.mal_id) { item in
                        VStack(alignment: .leading, spacing: 8) {
                            AsyncImage(url: item.images?.jpg?.image_url) { phase in
                                if let image = phase.image {
                                    image.resizable().scaledToFill()
                                } else {
                                    RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.08))
                                        .overlay { Image(systemName: "play.rectangle").foregroundStyle(.secondary) }
                                }
                            }
                            .frame(height: 210)
                            .frame(maxWidth: .infinity)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                            Text(item.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                            HStack {
                                Text(item.score.map { String(format: "%.1f", $0) } ?? "—")
                                Spacer()
                                Button {
                                    toggle(item.mal_id)
                                } label: {
                                    Image(systemName: tracked.contains(item.mal_id) ? "bookmark.fill" : "bookmark")
                                }
                                .buttonStyle(.plain)
                            }
                            .font(.caption)
                            if let url = item.url { Link("التفاصيل", destination: url).font(.caption) }
                        }
                        .padding(10)
                        .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 16))
                    }
                }
                .padding()
                if !status.isEmpty { Text(status).font(.footnote).foregroundStyle(.secondary).padding() }
            }
            .background(Color.black)
            .navigationTitle("أنمي")
            .searchable(text: $query, prompt: "ابحث عن أنمي")
            .onSubmit(of: .search) { Task { await load() } }
            .toolbar {
                Menu {
                    Button("الرائج الآن") { mode = "trending"; Task { await load() } }
                    Button("الموسم الحالي") { mode = "latest"; Task { await load() } }
                    Button("قائمتي") { mode = "tracked"; Task { await load() } }
                } label: { Image(systemName: "line.3.horizontal.decrease.circle") }
            }
            .task { await load() }
        }
    }

    private func toggle(_ id: Int) {
        if tracked.contains(id) { tracked.remove(id) } else { tracked.insert(id) }
        UserDefaults.standard.set(Array(tracked), forKey: "trackedAnime")
        if mode == "tracked" { anime.removeAll { !tracked.contains($0.mal_id) } }
    }

    @MainActor
    private func load() async {
        status = "جارٍ التحميل…"
        let endpoint: String
        if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            var components = URLComponents(string: "https://api.jikan.moe/v4/anime")
            components?.queryItems = [URLQueryItem(name: "q", value: query), URLQueryItem(name: "limit", value: "24")]
            guard let url = components?.url else { status = "رابط بحث غير صالح"; return }
            endpoint = url.absoluteString
        } else if mode == "latest" {
            endpoint = "https://api.jikan.moe/v4/seasons/now?limit=24"
        } else {
            endpoint = "https://api.jikan.moe/v4/top/anime?filter=airing&limit=24"
        }
        guard let url = URL(string: endpoint) else { status = "رابط غير صالح"; return }
        do {
            let (data, _) = try await SourceNetwork.data(from: url)
            let response = try JSONDecoder().decode(AnimeResponse.self, from: data)
            anime = mode == "tracked" ? response.data.filter { tracked.contains($0.mal_id) } : response.data
            status = anime.isEmpty ? "لا توجد نتائج" : ""
        } catch {
            status = "تعذر تحميل الأنمي: \(error.localizedDescription)"
        }
    }
}
