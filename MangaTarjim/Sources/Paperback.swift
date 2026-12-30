import Foundation

// تشغيل مصادر Paperback 0.8 (ملف source.js)
@MainActor
final class PaperbackSource: MangaSource {
    private let runtime = JSRuntime()
    private let code: String

    init(file: URL) {
        code = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
    }

    private func call<T: Decodable>(_ body: String, _ arguments: [String: Any]) async throws -> T {
        let script = paperbackShim + "\n" + code + "\n" + paperbackSetup + "\n" + body
        var values = arguments
        values["agent"] = userAgent
        return try await runtime.run(script, values)
    }

    // إذا عجز كود الإضافة نقرأ الموقع بمحرك Madara العام
    func search(_ query: String) async throws -> [RemoteManga] {
        var failure: Error?
        var list: [RemoteManga] = []
        do { list = try await paperbackSearch(query) } catch { failure = error }
        if list.isEmpty, let site = runtime.site {
            list = (try? await MadaraSource(site: site).search(query)) ?? []
        }
        if list.isEmpty {
            if let failure { throw failure }
            if query.isEmpty { throw runtime.failure("لا نتائج من الإضافة ولا من محرك Madara، فالأغلب أن الموقع غيّر تصميمه") }
        }
        return list.referred(runtime.site)
    }

    func fetchPages(_ chapter: RemoteChapter) async throws -> [RemotePage] {
        if let engine = MadaraSource(link: chapter.url) { return try await engine.fetchPages(chapter) }
        do {
            return try await paperbackPages(chapter)
        } catch {
            // نقرأ صفحة الفصل التي طلبتها الإضافة بمحددات Madara
            guard let last = runtime.lastURL else { throw error }
            let page = RemoteChapter(name: "", url: "madara:" + last.absoluteString)
            guard let engine = MadaraSource(link: page.url),
                  let list = try? await engine.fetchPages(page) else { throw error }
            return list
        }
    }

    private func paperbackSearch(_ query: String) async throws -> [RemoteManga] {
        let list: [RemoteManga] = try await call("""
        let items = [];
        let problem;
        // التصفح يأتي من الصفحة الرئيسية للمصدر كما في Paperback
        if (!query && source.getHomePageSections) {
          const sections = {};
          await source.getHomePageSections(s => { sections[s.id] = s; }).catch(e => { problem = e; });
          items = Object.values(sections).flatMap(s => s.items ?? []);
        }
        if (!items.length) {
          const request = { title: query, includedTags: [], excludedTags: [], parameters: {} };
          try { items = (await source.getSearchResults(request, undefined)).results; }
          catch (e) { throw problem ?? e; }
        }
        const seen = new Set();
        return JSON.stringify(items
          .map(m => ({ name: m.title ?? '', imageUrl: m.image, link: m.mangaId ?? m.id }))
          .filter(m => m.link && !seen.has(m.link) && seen.add(m.link)));
        """, ["query": query])
        return list
    }

    func fetchDetails(_ manga: RemoteManga) async throws -> Details {
        if let engine = MadaraSource(link: manga.link) { return try await engine.fetchDetails(manga) }
        return try await call("""
        const m = await source.getMangaDetails(id);
        const list = await source.getChapters(id);
        const info = m.mangaInfo ?? m;
        return JSON.stringify({
          imageUrl: info.image, description: info.desc,
          genre: (info.tags ?? []).flatMap(s => (s.tags ?? []).map(t => t.label)),
          chapters: list.map(c => ({ name: c.name || ('الفصل ' + c.chapNum), url: JSON.stringify([id, c.id]) }))
        });
        """, ["id": manga.link])
    }

    private func paperbackPages(_ chapter: RemoteChapter) async throws -> [RemotePage] {
        let pages: [RemotePage] = try await call("""
        const [manga, id] = JSON.parse(url);
        const details = await source.getChapterDetails(manga, id);
        const pages = await Promise.all(details.pages.map(async page => {
          let request = { url: page, method: 'GET', headers: {} };
          if (interceptor) request = await interceptor.interceptRequest(request);
          const headers = Object.fromEntries(Object.entries(request.headers ?? {}).map(([k, v]) => [k, String(v)]));
          return { url: request.url ?? page, headers };
        }));
        return JSON.stringify(pages);
        """, ["url": chapter.url])
        if pages.isEmpty { throw runtime.failure("لم يجد المصدر صفحات في هذا الفصل") }
        return pages
    }
}

private let paperbackSetup = """
const Source = Object.values(window.Sources ?? Sources).find(v => typeof v === 'function' && v.prototype?.getChapters);
const source = new Source(cheerio);
"""

// الواجهة التي يتوقعها المصدر من تطبيق Paperback
private let paperbackShim = #"""
const memory = {};
let interceptor;
function send(method, url, headers, body) {
  headers = Object.fromEntries(Object.entries(headers ?? {}).map(([k, v]) => [k, String(v)]));
  if (body && typeof body === 'object') {
    body = String(new URLSearchParams(body));
    headers['content-type'] ??= 'application/x-www-form-urlencoded';
  }
  return window.webkit.messageHandlers.http.postMessage({ method, url, headers, body: body ?? null });
}
function createRequestManager(info) {
  interceptor = info.interceptor;
  return {
    ...info,
    getDefaultUserAgent: async () => agent,
    schedule: async request => {
      if (interceptor) request = await interceptor.interceptRequest(request);
      const headers = { ...request.headers };
      if (request.cookies?.length) headers['cookie'] = request.cookies.map(c => c.name + '=' + c.value).join('; ');
      const reply = await send(request.method ?? 'GET', request.url + (request.param ?? ''), headers, request.data);
      let response = { status: reply.statusCode, data: reply.body, headers: {}, request };
      if (interceptor) response = await interceptor.interceptResponse(response);
      return response;
    }
  };
}
const store = async (k, v) => { memory[k] = v; };
const retrieve = async k => memory[k];
const createSourceStateManager = () => ({ store, retrieve, keychain: { store, retrieve } });
const App = new Proxy({}, { get: (_, name) =>
  name === 'createRequestManager' ? createRequestManager :
  name === 'createSourceStateManager' ? createSourceStateManager : value => value });
window.App = App;
const cheerio = await import('https://esm.sh/cheerio@1.0.0-rc.12');
"""#
