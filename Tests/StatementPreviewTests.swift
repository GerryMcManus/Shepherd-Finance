import XCTest
@testable import LocalFinanceApp

final class StatementPreviewTests: XCTestCase {
    let summary = GmailSummary(id: "test1", sender: "Example <alerts@example.com>", subject: "Balance", date: Date(timeIntervalSince1970: 1800000000))

    func testOnlySelectedMessageLoadsBody() async throws {
        let grant = GmailGrant(client: GmailClient(client_id: "test", client_secret: nil), email: "test@example.com", refresh: "test")
        let data = Data("Current balance: $1,234.56".utf8).base64EncodedString().replacingOccurrences(of: "=", with: "")
        let service = EmailAlertService { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(request.httpMethod, url.host == "oauth2.googleapis.com" ? "POST" : "GET")
            switch url.lastPathComponent {
            case "token": return (Data(#"{"access_token":"mock"}"#.utf8), 200)
            case "profile": return (Data(#"{"emailAddress":"test@example.com"}"#.utf8), 200)
            case "messages":
                XCTAssertTrue(url.absoluteString.contains("q=balance"))
                return (Data(#"{"messages":[{"id":"test1"}]}"#.utf8), 200)
            case "test1":
                let full = url.absoluteString.contains("format=full")
                XCTAssertTrue(full || url.absoluteString.contains("format=metadata"))
                let text = full ? data : ""
                let json = """
                {"id":"test1","internalDate":"1800000000000","payload":{"headers":[{"name":"From","value":"Example <alerts@example.com>"},{"name":"Subject","value":"Balance"}],"mimeType":"text/plain","body":{"data":"\(text)"}}}
                """
                return (Data(json.utf8), 200)
            default: XCTFail("Unexpected endpoint"); return (Data(), 400)
            }
        }
        let results = try await service.summaries(grant, search: "balance")
        XCTAssertEqual(results, [summary])
        let preview = try await service.inspect(grant, summary: summary)
        XCTAssertEqual(preview.entries.first?.amount, Decimal(string: "1234.56"))
        XCTAssertEqual(preview.entries.first?.balance, true)
    }

    func testHTMLAndDuplicateRows() throws {
        let html = """
        <style>.x{color:red}</style><script>ignore()</script><img src="https://example.invalid">
        <table><tr><td>Available balance</td><td>($55.22)</td></tr>
        <tr><td>12/12/2026</td><td>Coffee &amp; Co</td><td>-$3.50</td></tr>
        <tr><td>12/12/2026</td><td>Coffee &amp; Co</td><td>-$3.50</td></tr></table>
        """
        let data = Data(html.utf8).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
        let json = """
        {"id":"test","internalDate":"10000","payload":{"parts":[{"mimeType":"text/plain","filename":"file.txt","body":{"data":"YmFk"}},{"mimeType":"text/html","body":{"data":"\(data)"}}]}}
        """
        let message = try JSONDecoder().decode(GmailMessage.self, from: Data(json.utf8))
        let preview = try StatementPreview(summary: summary, body: message.text())
        XCTAssertFalse(preview.body.contains("ignore"))
        XCTAssertFalse(preview.body.contains("https"))
        XCTAssertEqual(preview.entries.map(\.amount), [-55.22, -3.5, -3.5])
        let rows = try preview.entries.dropFirst().map { try preview.pending($0, account: UUID(), incoming: false) }
        XCTAssertEqual(rows.first?.merchant, "Coffee & Co")
        XCTAssertEqual(Set(rows.map(\.sourceID)).count, 2)
    }

    func testApprovedImportAtomicAndStaleProtection() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let db = DatabaseManager(directory: folder)
        try await db.open(key: Data(repeating: 22, count: 32))
        var account = Account(name: "Checking", institution: "Credit union", kind: .checking, balance: 50)
        try await db.save(accounts: [account])
        let preview = try StatementPreview(summary: summary, body: "12/10/2026 Sample $4.99")
        let row = try preview.pending(XCTUnwrap(preview.entries.first), account: account.id, incoming: false)
        let bad = PendingTransaction(accountID: account.id, day: row.day, merchant: "", amount: -3, sourceID: "invalid")
        do {
            _ = try await db.applySummary(account: account, balance: 100, summary: summary, items: [row, bad])
            XCTFail("Expected atomic rollback")
        } catch CSVError.invalid(_) {}
        let count = try await db.applySummary(account: account, balance: 100, summary: summary, items: [row])
        XCTAssertEqual(count, 1)
        account.balance = 100
        let older = GmailSummary(id: "older", sender: "test", subject: "test", date: summary.date.addingTimeInterval(-100))
        for invalid in [older, summary] {
            do {
                _ = try await db.applySummary(account: account, balance: 80, summary: invalid, items: [])
                XCTFail("Replaced newer balance")
            } catch is GmailError {}
        }
        let repeatCount = try await db.applySummary(account: account, balance: nil, summary: summary, items: [row])
        XCTAssertEqual(repeatCount, 0)
        let pending = try await db.fetchPending()
        let saved = try await db.fetchAccounts()
        XCTAssertEqual(pending.map(\.amount), [Decimal(string: "-4.99")!])
        XCTAssertEqual(saved.first?.balance, 100)
    }
}
