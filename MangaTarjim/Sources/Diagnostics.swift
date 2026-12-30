import SwiftUI

// سجل التشخيص: آخر الأخطاء لنسخها من الآيباد
enum Log {
    static var lines: [String] { UserDefaults.standard.stringArray(forKey: "log") ?? [] }

    static func add(_ text: String) {
        let stamp = Date().formatted(date: .omitted, time: .standard)
        UserDefaults.standard.set(Array(([stamp + " " + text] + lines).prefix(100)), forKey: "log")
    }
}

struct LogView: View {
    @State private var lines = Log.lines

    var body: some View {
        List {
            Button("نسخ السجل") { UIPasteboard.general.string = lines.joined(separator: "\n") }
            Button("مسح السجل", role: .destructive) {
                UserDefaults.standard.removeObject(forKey: "log")
                lines = []
            }
            ForEach(lines.indices, id: \.self) { i in
                Text(lines[i]).font(.caption).textSelection(.enabled)
            }
        }
        .navigationTitle("سجل التشخيص")
        .onAppear { lines = Log.lines }
    }
}
