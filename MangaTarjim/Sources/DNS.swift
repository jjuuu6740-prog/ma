import Foundation
import Network

// DNS مشفر (DoH) لتجاوز حجب مزود الإنترنت للنطاقات
func applyDNS() {
    let server: String
    let address: NWEndpoint
    switch UserDefaults.standard.string(forKey: "doh") ?? "" {
    case "cloudflare":
        server = "https://cloudflare-dns.com/dns-query"
        address = .hostPort(host: "1.1.1.1", port: 443)
    case "google":
        server = "https://dns.google/dns-query"
        address = .hostPort(host: "8.8.8.8", port: 443)
    default:
        return
    }
    guard let url = URL(string: server) else { return }
    NWParameters.PrivacyContext.default.requireEncryptedNameResolution(true, fallbackResolver: .https(url, serverAddresses: [address]))
}
