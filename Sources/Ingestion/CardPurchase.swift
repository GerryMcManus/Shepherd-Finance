import Foundation

struct CardPurchase: Identifiable {
    let id: String
    let card: String
    let merchant: String
    let amount: Decimal
    let day: Date
    let usedDeliveryDate: Bool

    func pending(account: UUID) -> PendingTransaction {
        PendingTransaction(accountID: account, day: day, merchant: merchant, amount: -amount,
                           sourceID: "card:" + StatementPreview.fingerprint(id))
    }

    fileprivate static func captures(_ pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .anchorsMatchLines]) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            guard let span = Range(match.range(at: 1), in: text) else { return nil }
            return String(text[span]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    static func validDomain(_ domain: String) -> Bool {
        domain.count <= 253 && domain.range(
            of: #"^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$"#,
            options: .regularExpression) != nil
    }

    static func parse(_ message: GmailMessage, domain: String) throws -> Self? {
        let summary = try message.summary()
        guard let sender = message.authenticatedSender,
              validDomain(domain), sender.hasSuffix("@" + domain) || sender.hasSuffix("." + domain) else { return nil }
        let body = try message.text().components(separatedBy: .newlines).map {
            $0.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        }.filter { !$0.isEmpty }.joined(separator: "\n")
        let subject = summary.subject
        guard subject.range(of: #"\b(purchase|transaction|charge|spent)\b"#, options: [.caseInsensitive, .regularExpression]) != nil,
              subject.range(of: #"\b(payment|refund|declined|reversal|dispute|fraud|cash advance|credit posted)\b"#, options: [.caseInsensitive, .regularExpression]) == nil,
              body.range(of: #"(?i)\b(?:declined|refunded|reversed|unsuccessful|was denied|payment received)\b"#, options: .regularExpression) == nil
        else { return nil }
        let text = subject + "\n" + body
        let cards = Set(captures(#"(?:ending\s+(?:in\s+)?|(?:[•*x]{2,})\s*|last four digits\s*:?\s*)(\d{4})\b"#, in: text))
        let amounts = Set(captures(#"\$\s*((?:\d{1,3}(?:,\d{3})+|\d+)\.\d{2})(?!\d)"#, in: text))
        guard cards.count == 1, let card = cards.first, amounts.count == 1, let raw = amounts.first,
              let amount = Decimal(string: raw.replacingOccurrences(of: ",", with: ""), locale: Locale(identifier: "en_US_POSIX")),
              amount > 0 else { return nil }

        var merchants = captures(#"^(?:merchant(?: name)?|where|business)(?:\s*:\s*|\s+)([^\n]{1,100})$"#, in: body)
        if merchants.isEmpty {
            merchants = captures(#"\$[\d,.]+\s+(?:was (?:made|approved) )?(?:at|from)\s+([^\n]{1,100}?)(?=\s+(?:on|using|with|for)\s+|\.(?:\s|$)|$)"#, in: text)
        }
        guard Set(merchants).count == 1, let merchant = merchants.first, merchant.contains(where: \.isLetter),
              !merchant.contains("$"), !merchant.contains("://") else { return nil }
        guard !merchant.lowercased().hasPrefix("amount:"), !merchant.contains("@") else { return nil }
        let dates = Set(captures(#"\b(\d{1,2}/\d{1,2}/\d{4}|\d{4}-\d{2}-\d{2}|(?:Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)[a-z]* \d{1,2}, \d{4})\b"#, in: body))
        var day = PendingTransaction.ledgerDay(summary.date)
        if let raw = dates.first {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = .gmt
            formatter.dateFormat = raw.contains("/") ? "M/d/yyyy" : (raw.contains("-") ? "yyyy-MM-dd" : "MMMM d, yyyy")
            guard dates.count == 1, let parsed = formatter.date(from: raw),
                  (-86400...604800).contains(day.timeIntervalSince(parsed)) else { return nil }
            day = parsed
        }
        return Self(id: summary.id, card: card, merchant: merchant, amount: amount,
                    day: day, usedDeliveryDate: dates.isEmpty)
    }
}

extension GmailMessage {
    var authenticatedSender: String? {
        let headers = payload.headers ?? []
        let auth = headers.filter { $0.name.lowercased() == "authentication-results" }
        guard headers.filter({ $0.name.lowercased() == "from" }).count == 1,
              auth.count == 1, payload.header("Resent-From") == nil else { return nil }
        guard let rawSender = payload.header("From") else { return nil }
        let from = rawSender.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard from.range(of: #"^(?:[^<>@]*<[^<>]+>|[^<>]+)$"#, options: .regularExpression) != nil else { return nil }
        let sender = from.split(separator: "<").last.map(String.init)?.trimmingCharacters(in: CharacterSet(charactersIn: ">")) ?? ""
        let domain = sender.split(separator: "@").last.map(String.init) ?? ""
        let results = auth[0].value.lowercased().split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        guard sender.range(of: #"^[a-z0-9._+-]+@(?:[a-z0-9-]+\.)+[a-z]{2,}$"#, options: .regularExpression) != nil,
              results.hasPrefix("mx.google.com;"),
              CardPurchase.captures(#"(?:^|;)\s*dmarc=pass\b[^;]*\bheader\.from=([a-z0-9.-]+)"#, in: results) == [domain],
              CardPurchase.captures(#";\s*dkim=pass\b[^;]*\bheader\.(?:i=@|d=)([a-z0-9.-]+)"#, in: results)
                .contains(where: { signing in
                    signing == domain || signing.hasSuffix("." + domain) ||
                    (signing.contains(".") && domain.hasSuffix("." + signing))
                })
        else { return nil }
        return sender
    }
}
