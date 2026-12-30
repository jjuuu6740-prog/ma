import UIKit
import Vision

struct Bubble: Identifiable, Codable {
    var id = UUID()
    var box: CGRect          // نسب من 0 إلى 1، من أعلى اليسار
    var english: String
    var arabic = ""
    var r = 1.0, g = 1.0, b = 1.0
    var note: String?
    var sfx: Bool?
    var area = CGRect.zero   // المساحة الداخلية للفقاعة
}

struct Translated: Decodable {
    let ar: String
    let note: String?
    let sfx: Bool?
}

enum Translator {
    static let cacheDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("translations")

    private static func cacheFile(_ url: URL) -> URL {
        let encoded = Data(url.absoluteString.utf8).base64EncodedString()
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "+", with: "-")
        return cacheDir.appendingPathComponent(encoded + ".json")
    }

    static func cached(_ url: URL) -> [Bubble]? {
        guard let data = try? Data(contentsOf: cacheFile(url)) else { return nil }
        return try? JSONDecoder().decode([Bubble].self, from: data)
    }

    static func store(_ bubbles: [Bubble], _ url: URL) {
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        try? JSONEncoder().encode(bubbles).write(to: cacheFile(url))
    }

    static func clearCache() { try? FileManager.default.removeItem(at: cacheDir) }

    static func translate(_ url: URL, series: String) async throws -> (bubbles: [Bubble], note: String?) {
        let image: UIImage?
        if url.isFileURL {
            image = UIImage(contentsOfFile: url.path)
        } else {
            let (data, _) = try await SourceNetwork.data(from: url)
            image = UIImage(data: data)
        }
        guard let cg = image?.cgImage else { throw URLError(.cannotDecodeContentData) }
        var bubbles = try recognize(cg)
        if bubbles.isEmpty { return ([], "لم أجد نصاً إنجليزياً في الصفحة") }

        let texts = bubbles.map { $0.english }
        var lines: [Translated] = []
        var note: String?
        // المحرك المختار أولاً، ثم أي محرك آخر له مفتاح
        let defaults = UserDefaults.standard
        let chosen = defaults.string(forKey: "engine") ?? "gemini"
        let engines = [chosen] + ["gemini", "openai", "groq", "openrouter", "deepl"].filter { $0 != chosen }
        for engine in engines where lines.count != texts.count {
            let key = defaults.string(forKey: engine + "Key") ?? ""
            if key.isEmpty { continue }
            do {
                switch engine {
                case "gemini": lines = try await gemini(texts, key: key, series: series)
                case "openai": lines = try await ask(defaults.string(forKey: "openaiModel") ?? "gpt-5.4-mini", texts, key: key, series: series)
                case "groq": lines = try await ask(defaults.string(forKey: "groqModel") ?? "openai/gpt-oss-120b", texts, key: key, series: series, endpoint: "https://api.groq.com/openai/v1/chat/completions")
                case "openrouter": lines = try await ask(defaults.string(forKey: "openrouterModel") ?? "openrouter/auto", texts, key: key, series: series, endpoint: "https://openrouter.ai/api/v1/chat/completions")
                default: lines = try await deepl(texts, key: key)
                }
                note = nil
            } catch {
                note = "ترجمة احتياطية، اضغط ترجم لإعادة المحاولة. \(error.localizedDescription)"
                Log.add("ترجمة \(engine): \(error.localizedDescription)")
            }
        }
        if lines.count != texts.count {
            note = note ?? "ترجمة احتياطية، أضف مفتاح Gemini"
            lines = []
            for text in texts { lines.append(Translated(ar: try await myMemory(text), note: nil, sfx: nil)) }
        }
        let memory = UserDefaults.standard.dictionary(forKey: "tm") as? [String: String] ?? [:]
        for i in bubbles.indices {
            bubbles[i].arabic = memory[bubbles[i].english] ?? lines[i].ar
            bubbles[i].note = lines[i].note
            bubbles[i].sfx = lines[i].sfx
        }
        if note == nil { store(bubbles, url) }
        return (bubbles, note)
    }

    private static func recognize(_ cg: CGImage) throws -> [Bubble] {
        let lines = try ocr(cg)

        var groups: [Bubble] = []
        for line in lines.sorted(by: { $0.box.minY < $1.box.minY }) {
            let h = line.box.height
            if let i = groups.firstIndex(where: { $0.box.insetBy(dx: -h * 0.5, dy: -h * 0.8).intersects(line.box) }) {
                groups[i].box = groups[i].box.union(line.box)
                groups[i].english += " " + line.english
            } else {
                groups.append(line)
            }
        }
        let gray = Gray(cg)
        for i in groups.indices {
            let color = background(cg, groups[i].box)
            groups[i].r = color.0
            groups[i].g = color.1
            groups[i].b = color.2
            let luma = Int(255 * (0.299 * color.0 + 0.587 * color.1 + 0.114 * color.2))
            groups[i].area = gray.grow(groups[i].box, luma: luma)
        }
        let mode = UserDefaults.standard.integer(forKey: "mode")
        let bands: CGFloat = mode == 2 || cg.height > cg.width * 2 ? 1000 : 8
        let direction: CGFloat = mode == 0 ? -1 : 1
        return groups.sorted {
            (Int($0.box.minY * bands), $0.box.minX * direction) < (Int($1.box.minY * bands), $1.box.minX * direction)
        }
    }

    // الصور الطويلة (ويبتون) تقسم إلى شرائح متداخلة قبل قراءة النص
    private static func ocr(_ cg: CGImage) throws -> [Bubble] {
        let width = CGFloat(cg.width), height = CGFloat(cg.height)
        let tile = width * 1.6
        var found: [Bubble] = []
        var y: CGFloat = 0
        while y < height {
            let h = min(tile, height - y)
            guard let part = cg.cropping(to: CGRect(x: 0, y: y, width: width, height: h)) else { break }
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["en-US", "pt-BR", "es-ES", "fr-FR"]
            request.automaticallyDetectsLanguage = true
            try VNImageRequestHandler(cgImage: part).perform([request])
            for result in request.results ?? [] {
                guard let text = result.topCandidates(1).first?.string, !isNoise(text) else { continue }
                let b = result.boundingBox
                let middle = y + (1 - b.midY) * h
                if y > 0 && middle < y + tile * 0.05 { continue }
                if y + h < height && middle >= y + tile * 0.95 { continue }
                let box = CGRect(x: b.minX, y: (y + (1 - b.maxY) * h) / height, width: b.width, height: b.height * h / height)
                found.append(Bubble(box: box, english: text))
            }
            if y + h >= height { break }
            y += tile * 0.9
        }
        return found
    }

    private static func isNoise(_ text: String) -> Bool {
        let t = text.lowercased()
        if !t.contains(where: { $0.isLetter }) { return true }
        return ["www.", "http", ".com", ".net", ".org", "scanlat", "discord", "patreon"].contains { t.contains($0) }
    }

    // لون الخلفية: الوسيط من 8 نقاط حول النص
    private static func background(_ cg: CGImage, _ box: CGRect) -> (Double, Double, Double) {
        let r = box.insetBy(dx: -box.width * 0.08, dy: -box.height * 0.08)
        let points: [(CGFloat, CGFloat)] = [(r.minX, r.minY), (r.midX, r.minY), (r.maxX, r.minY), (r.minX, r.midY),
                                            (r.maxX, r.midY), (r.minX, r.maxY), (r.midX, r.maxY), (r.maxX, r.maxY)]
        let colors = points.compactMap { p -> (Double, Double, Double)? in
            let x = (min(max(p.0, 0), 0.999) * CGFloat(cg.width)).rounded(.down)
            let y = (min(max(p.1, 0), 0.999) * CGFloat(cg.height)).rounded(.down)
            guard let crop = cg.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)) else { return nil }
            var px = [UInt8](repeating: 255, count: 4)
            px.withUnsafeMutableBytes { buffer in
                let context = CGContext(data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                        bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                context?.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            }
            return (Double(px[0]) / 255, Double(px[1]) / 255, Double(px[2]) / 255)
        }
        let sorted = colors.sorted { $0.0 + $0.1 + $0.2 < $1.0 + $1.1 + $1.2 }
        return sorted.isEmpty ? (1, 1, 1) : sorted[sorted.count / 2]
    }

    private static func gemini(_ texts: [String], key: String, series: String) async throws -> [Translated] {
        let chosen = UserDefaults.standard.string(forKey: "geminiModel") ?? "gemini-flash-lite-latest"
        var models: [String] = []
        for model in [chosen, "gemini-flash-lite-latest", "gemini-3.1-flash-lite", "gemini-flash-latest"] where !models.contains(model) {
            models.append(model)
        }
        var failures: [String] = []
        var timeouts = 0
        // الخفيف أولاً لأنه أسرع، وعند الازدحام أو انتهاء المهلة ننتقل للتالي
        for model in models {
            for attempt in 1...2 {
                do {
                    return try await ask(model, texts, key: key, series: series)
                } catch let error as GeminiError {
                    if [400, 401, 403].contains(error.code) { throw error }
                    if error.code >= 500 && attempt == 1 {
                        try await Task.sleep(nanoseconds: 2_000_000_000)
                        continue
                    }
                    failures.append("\(model): \(error.code)")
                    break
                } catch let error as URLError where error.code == .timedOut {
                    timeouts += 1
                    failures.append("\(model): انتهت المهلة")
                    break
                }
            }
            if timeouts == 2 { break }
        }
        throw GeminiFailure(summary: failures.joined(separator: "، "))
    }

    private static func ask(_ model: String, _ texts: [String], key: String, series: String, endpoint: String? = nil) async throws -> [Translated] {
        let defaults = UserDefaults.standard
        let style = defaults.bool(forKey: "casual") ? "أسلوب حواري طبيعي خفيف" : "عربية فصحى سلسة"
        let glossary = defaults.string(forKey: "glossary") ?? "elf = إلف"
        let openai = endpoint != nil || model.hasPrefix("gpt") || model.hasPrefix("o")
        let address = endpoint ?? (openai ? "https://api.openai.com/v1/chat/completions"
            : "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent")
        guard let url = URL(string: address) else { throw URLError(.badURL) }
        let explain = (defaults.object(forKey: "explain") as? Bool ?? true)
            ? "شرح عربي قصير للتعبير الاصطلاحي أو العامية أو اللقب الياباني إن وجد، وإلا null" : "null"
        let list = String(decoding: try JSONEncoder().encode(texts), as: UTF8.self)
        let prompt = """
        هذه فقاعات صفحة مانجا مرتبة حسب القراءة، بالإنجليزية أو بلغة أخرى كالبرتغالية. ترجمها إلى العربية بـ\(style) كمشهد واحد مترابط، \
        مع مراعاة جنس المتكلم ونبرته وعلامات الترقيم العربية. صحح أخطاء OCR الواضحة. \
        التزم بهذا القاموس: \(glossary)
        شخصيات ومصطلحات هذه المانجا: \(series)
        أعد مصفوفة JSON بنفس العدد والترتيب، كل عنصر: {"ar": "الترجمة", "sfx": true للمؤثر الصوتي وإلا false, "note": \(explain)}
        \(list)
        """
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(openai ? "Bearer \(key)" : key, forHTTPHeaderField: openai ? "Authorization" : "x-goog-api-key")
        let body: [String: Any] = openai
            ? ["model": model, "messages": [["role": "user", "content": prompt]]]
            : ["contents": [["parts": [["text": prompt]]]], "generationConfig": ["responseMimeType": "application/json"]]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw GeminiError(code: status) }
        struct Reply: Decodable {
            struct Candidate: Decodable { let content: Content }
            struct Content: Decodable { let parts: [Part] }
            struct Part: Decodable { let text: String? }
            struct Choice: Decodable { let message: Message }
            struct Message: Decodable { let content: String }
            let candidates: [Candidate]?
            let choices: [Choice]?
        }
        let reply = try JSONDecoder().decode(Reply.self, from: data)
        let gemini = reply.candidates?.first?.content.parts.compactMap { $0.text }.joined()
        var answer = reply.choices?.first?.message.content ?? gemini ?? ""
        if let a = answer.firstIndex(of: "["), let b = answer.lastIndex(of: "]"), a < b { answer = String(answer[a...b]) }
        guard let result = try? JSONDecoder().decode([Translated].self, from: Data(answer.utf8)),
              result.count == texts.count else { throw GeminiError(code: 500) }
        return result
    }

    private static func deepl(_ texts: [String], key: String) async throws -> [Translated] {
        let host = key.hasSuffix(":fx") ? "api-free.deepl.com" : "api.deepl.com"
        guard let url = URL(string: "https://\(host)/v2/translate") else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("DeepL-Auth-Key \(key.trimmingCharacters(in: .whitespaces))", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = ["text": texts, "target_lang": "AR"]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw GeminiError(code: status) }
        struct Reply: Decodable {
            struct Item: Decodable { let text: String }
            let translations: [Item]
        }
        let reply = try JSONDecoder().decode(Reply.self, from: data)
        return reply.translations.map { Translated(ar: $0.text, note: nil, sfx: nil) }
    }

    private static func myMemory(_ text: String) async throws -> String {
        guard var parts = URLComponents(string: "https://api.mymemory.translated.net/get") else {
            throw URLError(.badURL)
        }
        parts.queryItems = [URLQueryItem(name: "q", value: text), URLQueryItem(name: "langpair", value: "autodetect|ar")]
        guard let url = parts.url else { throw URLError(.badURL) }
        struct Reply: Decodable {
            struct Body: Decodable { let translatedText: String }
            let responseData: Body
        }
        let (data, response) = try await URLSession.shared.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(Reply.self, from: data).responseData.translatedText
    }
}

struct GeminiError: LocalizedError {
    let code: Int
    var errorDescription: String? {
        switch code {
        case 429: return "انتهت حصة المحرك مؤقتاً (429)"
        case 400, 401, 403: return "رفض المحرك الطلب، تحقق من المفتاح (\(code))"
        case 500...: return "خوادم المحرك مزدحمة (\(code))"
        default: return "خطأ المحرك (\(code))"
        }
    }
}

// صورة رمادية مصغرة لتحديد حدود الفقاعة
private struct Gray {
    let w: Int
    let h: Int
    let p: [UInt8]

    init(_ cg: CGImage) {
        let scale = min(1, 900 / CGFloat(cg.width))
        let width = max(Int(CGFloat(cg.width) * scale), 1)
        let height = max(Int(CGFloat(cg.height) * scale), 1)
        var pixels = [UInt8](repeating: 255, count: width * height)
        pixels.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                    bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                    bitmapInfo: CGImageAlphaInfo.none.rawValue)
            context?.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        w = width
        h = height
        p = pixels
    }

    // يوسّع مستطيل النص ما دامت الحواف بلون الخلفية، فيتوقف عند إطار الفقاعة أو الرسم
    func grow(_ box: CGRect, luma: Int) -> CGRect {
        var left = max(Int(box.minX * CGFloat(w)) - 3, 0)
        var right = min(Int(box.maxX * CGFloat(w)) + 3, w - 1)
        var top = max(Int(box.minY * CGFloat(h)) - 3, 0)
        var bottom = min(Int(box.maxY * CGFloat(h)) + 3, h - 1)
        var stepsX = (right - left) * 2 / 5
        var stepsY = (bottom - top) * 2 / 5

        func clear(_ x: Int, _ y: Int) -> Bool { abs(Int(p[y * w + x]) - luma) < 50 }

        var grew = true
        while grew {
            grew = false
            if stepsX > 0, left > 0, right < w - 1,
               (top...bottom).allSatisfy({ clear(left - 1, $0) && clear(right + 1, $0) }) {
                left -= 1; right += 1; stepsX -= 1; grew = true
            }
            if stepsY > 0, top > 0, bottom < h - 1,
               (left...right).allSatisfy({ clear($0, top - 1) && clear($0, bottom + 1) }) {
                top -= 1; bottom += 1; stepsY -= 1; grew = true
            }
        }
        return CGRect(x: CGFloat(left) / CGFloat(w), y: CGFloat(top) / CGFloat(h),
                      width: CGFloat(right - left) / CGFloat(w), height: CGFloat(bottom - top) / CGFloat(h))
    }
}

struct GeminiFailure: LocalizedError {
    let summary: String
    var errorDescription: String? { "فشل Gemini (\(summary))" }
}
