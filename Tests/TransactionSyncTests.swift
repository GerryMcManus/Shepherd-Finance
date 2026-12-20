import XCTest
@testable import LocalFinanceApp

final class TransactionSyncTests: XCTestCase {
    let checking = Account(name: "Checking", institution: "Credit union", kind: .checking, balance: 300)
    let card = Account(name: "Card", institution: "Bank", kind: .creditCard, balance: -40)
    var rules: SyncRules {
        SyncRules(creditUnion: checking.id, sender: "alerts@cu.example", marker: "Checking **5432",
                  cardAccount: card.id, lastFour: "1234", cardDomain: "cards.example")
    }
    let cu = "Checking **5432\nBalance $4,000.00\n01/02/2024 Coffee -$4.25\n01/02/2024 Payroll Deposit $400.00\n01/02/2024 Unknown $2.00"
    let purchase = "Your card ending in 1234\nMerchant: Example Cafe\nAmount: $19.25\nDate: 01/02/2024"

    private func fixture(_ body: String, domain: String = "cu.example", subject: String = "Daily summary", pass: Bool = true) -> GmailMessage {
        let authentication = "mx.google.com; dkim=pass header.i=@\(domain) header.s=a; dmarc=\(pass ? "pass" : "fail") (p=REJECT) header.from=\(domain)"
        return GmailMessage(id: "message1", internalDate: "1704196800000", payload: GmailMessage.Part(headers: [
            .init(name: "From", value: "Example <alerts@\(domain)>"), .init(name: "Subject", value: subject),
            .init(name: "Authentication-Results", value: authentication)
        ], mimeType: "text/plain", filename: nil, parts: nil, body: .init(data: Data(body.utf8).base64EncodedString())))
    }

    func testOnlyTransactionsAndNoBalances() async throws {
        var batch = SyncBatch()
        batch.consider(fixture(cu), rules: rules)
        XCTAssertEqual(batch.items.map(\.amount), [Decimal(string: "-4.25")!, 400])
        XCTAssertEqual(batch.ambiguous, 1)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let db = DatabaseManager(directory: folder)
        try await db.open(key: Data(repeating: 2, count: 32))
        try await db.save(accounts: [checking])
        let added = try await db.addPending(batch.items)
        let repeated = try await db.addPending(batch.items)
        let balances = try await db.fetchAccounts()
        XCTAssertEqual(added, 2)
        XCTAssertEqual(repeated, 0)
        XCTAssertEqual(balances.first?.balance, 300)
    }

    func testWrongIdentityOrMixedReport() {
        for message in [fixture(cu, pass: false), fixture(cu, domain: "other.example"),
                        fixture(cu.replacingOccurrences(of: "5432", with: "0000")),
                        fixture(cu + "\nSavings **5433\n01/02/2024 Shop -$22.00")] {
            var batch = SyncBatch()
            batch.consider(message, rules: rules)
            XCTAssertTrue(batch.items.isEmpty)
        }
    }

    func testPurchaseAndExclusions() throws {
        let domain = "notification.cards.example"
        var batch = SyncBatch()
        batch.consider(fixture(purchase, domain: domain, subject: "Purchase alert"), rules: rules)
        let item = try XCTUnwrap(batch.items.first)
        XCTAssertEqual(item.amount, Decimal(string: "-19.25"))
        XCTAssertEqual(item.merchant, "Example Cafe")
        XCTAssertEqual(item.accountID, card.id)
        XCTAssertEqual(batch.deliveryDates, 0)
        batch.consider(fixture(purchase, domain: domain, subject: "Purchase declined"), rules: rules)
        batch.consider(fixture(purchase, domain: domain, subject: "Purchase alert", pass: false), rules: rules)
        batch.consider(fixture(purchase, domain: "cards.example.example", subject: "Purchase alert"), rules: rules)
        batch.consider(fixture(purchase + "\n$24.00", domain: domain, subject: "Purchase alert"), rules: rules)
        batch.consider(fixture(purchase.replacingOccurrences(of: "1234", with: "4444"), domain: domain, subject: "Purchase alert"), rules: rules)
        XCTAssertEqual(batch.items.count, 1)
    }

    func testSyncFollowsPagesWithoutWritingGmail() async throws {
        let data = Data(cu.utf8).base64EncodedString()
        let service = EmailAlertService { request in
            let url = try XCTUnwrap(request.url)
            if url.host == "oauth2.googleapis.com" { return (Data(#"{"access_token":"test"}"#.utf8), 200) }
            XCTAssertEqual(request.httpMethod, "GET")
            switch url.lastPathComponent {
            case "profile": return (Data(#"{"emailAddress":"test@example.com"}"#.utf8), 200)
            case "messages":
                XCTAssertTrue(url.absoluteString.contains("newer_than"))
                if url.absoluteString.contains("pageToken=more") {
                    return (Data(#"{"messages":[{"id":"summary"}]}"#.utf8), 200)
                }
                return (Data(#"{"nextPageToken":"more"}"#.utf8), 200)
            case "summary":
                let json = """
                {"id":"summary","internalDate":"1704196800000","payload":{"headers":[
                {"name":"From","value":"alerts@cu.example"},
                {"name":"Subject","value":"Summary"},
                {"name":"Authentication-Results","value":"mx.google.com; dkim=pass header.i=@cu.example; dmarc=pass header.from=cu.example"}
                ],"mimeType":"text/plain","body":{"data":"\(data)"}}}
                """
                return (Data(json.utf8), 200)
            default: XCTFail("Unexpected endpoint"); return (Data(), 400)
            }
        }
        let grant = GmailGrant(client: GmailClient(client_id: "test", client_secret: nil), email: "test@example.com", refresh: "mock")
        let batch = try await service.transactions(grant, rules: rules)
        XCTAssertEqual(batch.scanned, 1)
        XCTAssertEqual(batch.items.count, 2)
    }

    func testRulesAndExistingConnection() throws {
        let json = #"{"client":{"client_id":"example"},"email":"test@example.com","refresh":"mock"}"#
        let grant = try JSONDecoder().decode(GmailGrant.self, from: Data(json.utf8))
        XCTAssertNil(grant.rules)
        try rules.validate(accounts: [checking, card])
        XCTAssertThrowsError(try rules.validate(accounts: [checking]))
        let onlyCard = SyncRules(cardAccount: card.id, lastFour: "1234", cardDomain: "cards.example")
        XCTAssertTrue(onlyCard.query.contains("from:cards.example"))
        for invalid in ["", "example", "bad.example OR from:any", "@cards.example", ".cards.example"] {
            var bad = onlyCard
            bad.cardDomain = invalid
            XCTAssertThrowsError(try bad.validate(accounts: [card]))
        }
        XCTAssertFalse(onlyCard.query.contains("cu.example"))
        XCTAssertThrowsError(try SyncRules().validate(accounts: [checking, card]))
    }
}
