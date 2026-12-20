import Foundation

struct GmailSummary: Identifiable, Hashable {
    let id: String
    let sender: String
    let subject: String
    let date: Date
}

struct GmailMessage: Decodable {
    struct Part: Decodable {
        struct Header: Decodable { let name: String; let value: String }
        struct Body: Decodable { let data: String? }
        let headers: [Header]?
        let mimeType: String?
        let filename: String?
        let parts: [Part]?
        let body: Body?

        func header(_ name: String) -> String? {
            headers?.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
        }

        func content(_ type: String) -> String? {
            guard (filename ?? "").isEmpty, !(header("Content-Disposition") ?? "").lowercased().contains("attachment"),
                  mimeType != "message/rfc822" else { return nil }
            for part in parts ?? [] {
                if let text = part.content(type) { return text }
            }
            guard mimeType == type, var encoded = body?.data, encoded.count <= 700_000 else { return nil }
            encoded = encoded.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            encoded += String(repeating: "=", count: (4 - encoded.count % 4) % 4)
            guard let bytes = Data(base64Encoded: encoded), let text = String(data: bytes, encoding: .utf8),
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return text
        }
    }
    let id: String
    let internalDate: String
    let payload: Part

    func summary() throws -> GmailSummary {
        guard let milliseconds = Int64(internalDate), let sender = payload.header("From") else {
            throw GmailError("Missing sender or delivery date.")
        }
        return GmailSummary(id: id, sender: sender, subject: payload.header("Subject") ?? "(No subject)",
                            date: Date(timeIntervalSince1970: Double(milliseconds) / 1000))
    }

    func text() throws -> String {
        if let plain = payload.content("text/plain") { return plain }
        guard var html = payload.content("text/html") else {
            throw GmailError("No supported text body. Attachments are excluded.")
        }
        // Text only. Never give untrusted email markup to a browser or remote resource loader.
        html = html.components(separatedBy: .newlines).joined(separator: " ")
        for (pattern, replacement) in [
            (#"(?is)<(script|style|head)\b[^>]*>.*?</\1\s*>"#, ""),
            (#"(?i)<(?:br\b[^>]*|/(?:p|div|tr|li|h[1-6]))\s*>"#, "\n"),
            (#"<[^<>]*>"#, " ")
        ] {
            html = html.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }
        for (key, value) in ["&nbsp;":" ", "&#160;":" ", "&#36;":"$", "&dollar;":"$", "&minus;":"-",
                             "&#45;":"-", "&amp;":"&", "&quot;":"\"", "&#39;":"'"] {
            html = html.replacingOccurrences(of: key, with: value)
        }
        return html
    }
}
