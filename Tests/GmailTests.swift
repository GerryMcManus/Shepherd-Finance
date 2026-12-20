import XCTest
@testable import LocalFinanceApp

final class GmailTests: XCTestCase {
    private let client = GmailClient(client_id: "test.apps.googleusercontent.com", client_secret: "a+b")

    func testDesktopOnlyAndAuthorization() throws {
        XCTAssertThrowsError(try GmailClient.parse(Data(#"{"web":{"client_id":"bad"}}"#.utf8)))
        let parsed = try GmailClient.parse(Data(#"{"installed":{"client_id":"app.apps.googleusercontent.com","auth_uri":"https://invalid.example"}}"#.utf8))
        let auth = try GmailAuthorization()
        let url = auth.url(client: parsed, redirect: "http://127.0.0.1:5000/", email: "test@example.com")
        XCTAssertEqual(url.host, "accounts.google.com")
        XCTAssertFalse(url.absoluteString.contains(auth.verifier))
        let fields = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(fields.first { $0.name == "scope" }?.value, GmailAuthorization.scope)
        XCTAssertEqual(fields.first { $0.name == "code_challenge_method" }?.value, "S256")
        XCTAssertNil(auth.callback("GET /?state=fake&code=x HTTP/1.1\r\nHost: 127.0.0.1:5000", port: 5000))
        XCTAssertNil(auth.callback("GET /?state=\(auth.state)&code=x HTTP/1.1\r\nHost: fake", port: 5000))
        let denied = auth.callback("GET /?state=\(auth.state)&error=access_denied HTTP/1.1\r\nHost: 127.0.0.1:5000", port: 5000)
        XCTAssertThrowsError(try XCTUnwrap(denied).get())
    }

    @MainActor func testLocalBrowserRoundTrip() async throws {
        let browser = GmailSignIn()
        let auth = try GmailAuthorization()
        browser.openBrowser = { url in
            guard let redirect = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "redirect_uri" })?.value,
                  let callback = URL(string: redirect + "?state=" + auth.state + "&code=abc%2Bdef") else { return false }
            Task { _ = try? await URLSession.shared.data(from: callback) }
            return true
        }
        let timeout = Task {
            try await Task.sleep(for: .seconds(5))
            browser.cancel()
        }
        defer { timeout.cancel() }
        let (code, redirect) = try await browser.run(auth, client: client, email: "test@example.com")
        XCTAssertEqual(code, "abc+def")
        XCTAssertTrue(redirect.hasPrefix("http://127.0.0.1:"))
    }

    func testConnectCheckAndRevoke() async throws {
        let service = EmailAlertService { request in
            let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
            switch request.url?.absoluteString {
            case "https://oauth2.googleapis.com/token":
                XCTAssertTrue(body.contains("client_secret=a%2Bb"))
                XCTAssertTrue(body.contains("refresh_token=offline") || body.contains("code_verifier=proof"))
                return (Data(#"{"scope":"https://www.googleapis.com/auth/gmail.readonly","access_token":"access","refresh_token":"offline"}"#.utf8), 200)
            case "https://gmail.googleapis.com/gmail/v1/users/me/profile?fields=emailAddress":
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer access")
                return (Data(#"{"emailAddress":"test@example.com"}"#.utf8), 200)
            case "https://oauth2.googleapis.com/revoke":
                XCTAssertEqual(body, "token=offline")
                return (Data(), 200)
            default: XCTFail("Unexpected request"); return (Data(), 400)
            }
        }
        let grant = try await service.exchange(client: client, code: "code", redirect: "local", verifier: "proof", expected: "test@example.com")
        try await service.check(grant)
        try await service.revoke(grant)
        do {
            _ = try await service.exchange(client: client, code: "code", redirect: "local", verifier: "proof", expected: "other@example.com")
            XCTFail("Wrong mailbox accepted")
        } catch let error as GmailError { XCTAssertTrue(error.localizedDescription.contains("Wrong Gmail")) }
    }

    func testRejectBroaderPermission() async throws {
        let service = EmailAlertService { _ in
            (Data(#"{"scope":"https://mail.google.com/","access_token":"access","refresh_token":"offline"}"#.utf8), 200)
        }
        do {
            _ = try await service.exchange(client: client, code: "code", redirect: "local", verifier: "proof", expected: "test@example.com")
            XCTFail("Overbroad scope")
        } catch let error as GmailError { XCTAssertTrue(error.localizedDescription.contains("permissions")) }
    }
}
