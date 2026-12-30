import Foundation

// محرك Madara العام: محددات متعددة تغطي القوالب القديمة والجديدة (طريقة Mihon)
@MainActor
final class MadaraSource: MangaSource {
    private let runtime = JSRuntime()
    private let base: String

    init(site: URL) {
        let address = site.absoluteString
        base = address.hasSuffix("/") ? address : address + "/"
    }

    init?(link: String) {
        guard link.hasPrefix("madara:"), let url = URL(string: String(link.dropFirst(7))),
              let root = URL(string: "/", relativeTo: url)?.absoluteURL else { return nil }
        base = root.absoluteString
    }

    private func call<T: Decodable>(_ expression: String, _ value: String) async throws -> T {
        let script = madaraScript + "\nreturn JSON.stringify(await " + expression + ");"
        return try await runtime.run(script, ["base": base, "value": value])
    }

    func search(_ query: String) async throws -> [RemoteManga] {
        let list: [RemoteManga] = try await call("search(value)", query)
        return list.referred(runtime.site)
    }

    func fetchDetails(_ manga: RemoteManga) async throws -> Details {
        try await call("details(value)", String(manga.link.dropFirst(7)))
    }

    func fetchPages(_ chapter: RemoteChapter) async throws -> [RemotePage] {
        let pages: [RemotePage] = try await call("pages(value)", String(chapter.url.dropFirst(7)))
        if pages.isEmpty { throw runtime.failure("لم أجد صفحات في هذا الفصل") }
        return pages
    }
}

private let madaraScript = #"""
const http = async (address, post) => {
  const headers = { referer: base };
  if (post !== undefined) Object.assign(headers, { 'x-requested-with': 'XMLHttpRequest', 'content-type': 'application/x-www-form-urlencoded' });
  const reply = await window.webkit.messageHandlers.http.postMessage({ method: post === undefined ? 'GET' : 'POST', url: address, headers, body: post ?? null });
  if (reply.statusCode >= 400) throw new Error('HTTP ' + reply.statusCode);
  return new DOMParser().parseFromString(reply.body, 'text/html');
};
const full = (href, from) => new URL(href.trim(), from).href;
const image = (img, from) => {
  const set = img && (img.getAttribute('data-srcset') || img.getAttribute('data-lazy-srcset'));
  const src = img && (img.getAttribute('data-src') || img.getAttribute('data-lazy-src') || img.getAttribute('data-cfsrc') || set?.trim().split(' ')[0] || img.getAttribute('src'));
  return src ? full(src, from) : null;
};
async function search(query) {
  const paths = query ? ['?s=' + encodeURIComponent(query) + '&post_type=wp-manga'] : ['manga/?m_orderby=views', '?s=&post_type=wp-manga&m_orderby=views', ''];
  for (const path of paths) {
    const page = await http(base + path).catch(() => null);
    const found = new Map();
    for (const card of page?.querySelectorAll('div.c-tabs-item__content, .manga__item, div.page-item-detail') ?? []) {
      const a = card.querySelector('.post-title a, h3 a, h5 a, a[title]');
      if (!a?.getAttribute('href')) continue;
      const link = 'madara:' + full(a.getAttribute('href'), base);
      const name = a.textContent.trim() || a.getAttribute('title') || '';
      found.set(link, { name, imageUrl: image(card.querySelector('img'), base), link });
    }
    if (found.size) return [...found.values()];
  }
  return [];
}
async function details(url) {
  const page = await http(url);
  const rows = doc => [...doc.querySelectorAll('li.wp-manga-chapter')].map(li => li.querySelector('a'))
    .filter(a => a?.getAttribute('href') && a.getAttribute('href') !== '#');
  let chapters = rows(page);
  if (!chapters.length) chapters = rows(await http(url.replace(/\/?$/, '/') + 'ajax/chapters/', '').catch(() => page));
  const id = page.querySelector('div[id^=manga-chapters-holder]')?.getAttribute('data-id');
  if (!chapters.length && id) chapters = rows(await http(base + 'wp-admin/admin-ajax.php', 'action=manga_get_chapters&manga=' + id));
  const text = q => page.querySelector(q)?.textContent.trim();
  return {
    imageUrl: image(page.querySelector('.summary_image img'), url),
    description: text('.summary__content') ?? text('.manga-excerpt'),
    genre: [...page.querySelectorAll('.genres-content a')].map(a => a.textContent.trim()),
    chapters: chapters.map(a => ({ name: a.textContent.trim(), url: 'madara:' + full(a.getAttribute('href'), url) }))
  };
}
async function pages(url) {
  const page = await http(url + (url.includes('?') ? '&' : '?') + 'style=list');
  return [...page.querySelectorAll('div.page-break img, .reading-content img, li.blocks-gallery-item img')]
    .map(img => image(img, url)).filter(Boolean)
    .map(address => ({ url: address, headers: { Referer: base } }));
}
"""#
