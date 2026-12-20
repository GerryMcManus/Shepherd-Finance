import Foundation

struct SyncRules: Codable, Equatable {
    var creditUnion: UUID?
    var sender = ""
    var marker = ""
    var cardAccount: UUID?
    var lastFour = ""
    var cardDomain: String?

    func validate(accounts: [Account]) throws {
        guard creditUnion != nil || cardAccount != nil else { throw GmailError("Choose at least one account.") }
        if let creditUnion {
            guard accounts.contains(where: { $0.id == creditUnion && $0.isActive && [.checking, .savings].contains($0.kind) }),
                  sender.range(of: #"^[a-z0-9._+-]+@(?:[a-z0-9-]+\.)+[a-z]{2,}$"#, options: .regularExpression) != nil,
                  marker.count >= 3 else {
                throw GmailError("Choose a checking or savings account, enter the exact sender address and a unique account label from the message.")
            }
        }
        if let cardAccount {
            guard accounts.contains(where: { $0.id == cardAccount && $0.isActive && $0.kind == .creditCard }),
                  let cardDomain, CardPurchase.validDomain(cardDomain),
                  lastFour.range(of: #"^[0-9]{4}$"#, options: .regularExpression) != nil else {
                throw GmailError("Choose an active credit card and enter the sender domain and last four digits.")
            }
        }
    }

    var query: String {
        var terms: [String] = []
        if creditUnion != nil { terms.append("from:" + sender) }
        if cardAccount != nil, let cardDomain { terms.append("from:" + cardDomain) }
        return "newer_than:30d {" + terms.joined(separator: " ") + "}"
    }
}

struct SyncBatch {
    var items: [PendingTransaction] = []
    var scanned = 0
    var skipped = 0
    var ambiguous = 0
    var deliveryDates = 0

    mutating func consider(_ message: GmailMessage, rules: SyncRules) {
        scanned += 1
        let count = items.count
        defer { if items.count == count { skipped += 1 } }
        guard let sender = message.authenticatedSender else { return }
        if let account = rules.cardAccount, let domain = rules.cardDomain,
           let purchase = try? CardPurchase.parse(message, domain: domain) {
            guard purchase.card == rules.lastFour else { return }
            if purchase.usedDeliveryDate { deliveryDates += 1 }
            items.append(purchase.pending(account: account))
            return
        }
        guard let account = rules.creditUnion, sender == rules.sender,
              let summary = try? message.summary(), let body = try? message.text(),
              let preview = try? StatementPreview(summary: summary, body: body),
              !rules.marker.isEmpty,
              (summary.subject + "\n" + preview.body).localizedCaseInsensitiveContains(rules.marker)
        else { return }
        // A message-level rule cannot safely assign rows from a multi-account report.
        let headings = preview.body.components(separatedBy: .newlines).filter {
            $0.range(of: #"(?i)\b(checking|savings)\b"#, options: .regularExpression) != nil &&
            $0.range(of: #"\d{1,2}/\d{1,2}/\d{2,4}"#, options: .regularExpression) == nil
        }
        let combined = headings.joined(separator: " ").lowercased()
        guard !(combined.contains("checking") && combined.contains("savings")),
              headings.count <= 1 || headings.allSatisfy({ $0.localizedCaseInsensitiveContains(rules.marker) })
        else { return }
        let received = PendingTransaction.ledgerDay(summary.date)
        for entry in preview.entries where !entry.balance && entry.day != nil {
            guard let incoming = entry.automaticDirection, let day = entry.day,
                  (-86400...2592000).contains(received.timeIntervalSince(day)),
                  let pending = try? preview.pending(entry, account: account, incoming: incoming) else {
                ambiguous += 1
                continue
            }
            items.append(pending)
        }
    }
}
