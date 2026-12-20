import Foundation
import CryptoKit
import Security

struct GmailError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

struct GmailClient: Codable {
    let client_id: String
    let client_secret: String?

    static func parse(_ data: Data) throws -> Self {
        struct Export: Decodable { let installed: GmailClient }
        guard data.count < 65536, let client = try? JSONDecoder().decode(Export.self, from: data).installed,
              client.client_id.range(of: #"^[A-Za-z0-9_-]+\.apps\.googleusercontent\.com$"#, options: .regularExpression) != nil
        else { throw GmailError("Choose the Desktop app JSON downloaded from Google Auth Platform → Clients.") }
        return client
    }
}

struct GmailGrant: Codable {
    let client: GmailClient
    let email: String
    let refresh: String
    var rules: SyncRules? = nil
}

struct GmailAuthorization {
    static let scope = "https://www.googleapis.com/auth/gmail.readonly"
    let state: String
    let verifier: String

    init() throws {
        func random() throws -> String {
            var bytes = [UInt8](repeating: 0, count: 32)
            guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
                throw GmailError("Could not start secure sign-in.")
            }
            return bytes.map { String(format: "%02x", $0) }.joined()
        }
        state = try random()
        verifier = try random()
    }

    func url(client: GmailClient, redirect: String, email: String) -> URL {
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        var url = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        url.queryItems = [
            "client_id": client.client_id, "redirect_uri": redirect, "response_type": "code",
            "scope": Self.scope, "state": state, "access_type": "offline", "prompt": "select_account consent",
            "code_challenge_method": "S256", "code_challenge": challenge, "login_hint": email
        ].map { URLQueryItem(name: $0.key, value: $0.value) }
        return url.url!
    }

    func callback(_ request: String, port: UInt16) -> Result<String, GmailError>? {
        let lines = request.components(separatedBy: "\r\n")
        let parts = lines[0].split(separator: " ")
        guard parts.count == 3, parts[0] == "GET", parts[1].hasPrefix("/?"),
              lines.contains(where: { $0.lowercased() == "host: 127.0.0.1:\(port)" }),
              let items = URLComponents(string: String(parts[1]))?.queryItems else { return nil }
        func unique(_ name: String) -> String? {
            let found = items.filter { $0.name == name }
            return found.count == 1 ? found[0].value : nil
        }
        guard unique("state") == state else { return nil }
        guard !items.contains(where: { $0.name == "error" }), let code = unique("code"), !code.isEmpty else {
            return .failure(GmailError("Google sign-in was declined or cancelled."))
        }
        return .success(code)
    }
}

private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct EmailAlertService {
    private static let network = URLSession(configuration: .ephemeral, delegate: NoRedirects(), delegateQueue: nil)
    var send: @Sendable (URLRequest) async throws -> (Data, Int) = { request in
        let (data, response) = try await network.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    private struct Tokens: Decodable {
        let access_token: String
        let refresh_token: String?
        let scope: String?
    }

    private func post(_ endpoint: String, fields: [String: String]) async throws -> (Data, Int) {
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/" + endpoint)!, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        request.httpBody = Data(fields.map { key, value in
            key + "=" + value.addingPercentEncoding(withAllowedCharacters: allowed)!
        }.joined(separator: "&").utf8)
        return try await send(request)
    }

    private func authorize(_ client: GmailClient, fields: [String: String], expected: String) async throws -> Tokens {
        var form = fields
        form["client_id"] = client.client_id
        form["client_secret"] = client.client_secret
        let (data, status) = try await post("token", fields: form)
        guard status == 200, let tokens = try? JSONDecoder().decode(Tokens.self, from: data),
              !tokens.access_token.isEmpty else {
            throw GmailError("Google did not issue an access token. Reconnect with your Desktop app JSON and check your test user.")
        }
        guard tokens.scope == GmailAuthorization.scope || (tokens.scope == nil && fields["grant_type"] == "refresh_token") else {
            throw GmailError("Unexpected Google permissions. Remove Shepherd’s access at Google and reconnect with Gmail read-only access only.")
        }
        struct Profile: Decodable { let emailAddress: String }
        var request = URLRequest(url: URL(string: "https://gmail.googleapis.com/gmail/v1/users/me/profile?fields=emailAddress")!, timeoutInterval: 30)
        request.setValue("Bearer " + tokens.access_token, forHTTPHeaderField: "Authorization")
        let (profile, result) = try await send(request)
        guard result == 200, let identity = try? JSONDecoder().decode(Profile.self, from: profile) else {
            throw GmailError("Google could not verify this mailbox. Check that Gmail API is enabled and read-only access is granted.")
        }
        guard identity.emailAddress.caseInsensitiveCompare(expected) == .orderedSame else {
            throw GmailError("Wrong Gmail account. No new credentials saved. Remove the unintended grant in Google Account connections.")
        }
        return tokens
    }

    func exchange(client: GmailClient, code: String, redirect: String, verifier: String, expected: String) async throws -> GmailGrant {
        let tokens = try await authorize(client, fields: ["grant_type": "authorization_code", "code": code,
            "redirect_uri": redirect, "code_verifier": verifier], expected: expected)
        guard let refresh = tokens.refresh_token, !refresh.isEmpty else {
            throw GmailError("No offline access was granted. Remove Shepherd’s access at Google and reconnect.")
        }
        return GmailGrant(client: client, email: expected, refresh: refresh)
    }

    func check(_ grant: GmailGrant) async throws {
        _ = try await access(grant)
    }

    func revoke(_ grant: GmailGrant) async throws {
        let (_, status) = try await post("revoke", fields: ["token": grant.refresh])
        guard status == 200 else { throw GmailError("Revocation failed. Check your Google Account connections.") }
    }
}

extension EmailAlertService {
    private func gmail<T: Decodable>(_ type: T.Type, token: String, id: String? = nil,
                                      query: [URLQueryItem]) async throws -> T {
        var url = URLComponents(string: "https://gmail.googleapis.com/gmail/v1/users/me/messages")!
        if let id {
            guard id.range(of: "^[a-zA-Z0-9_-]+$", options: .regularExpression) != nil else {
                throw GmailError("Unexpected Gmail message identifier.")
            }
            url.path += "/" + id
        }
        url.queryItems = query
        var request = URLRequest(url: url.url!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        let (data, status) = try await send(request)
        guard status == 200, data.count <= 8_000_000,
              let response = try? JSONDecoder().decode(type, from: data) else {
            throw GmailError("Could not read this Gmail response. Check the connection or try a smaller message.")
        }
        return response
    }

    private func access(_ grant: GmailGrant) async throws -> String {
        try await authorize(grant.client, fields: ["grant_type": "refresh_token", "refresh_token": grant.refresh],
                            expected: grant.email).access_token
    }

    func summaries(_ grant: GmailGrant, search: String) async throws -> [GmailSummary] {
        struct Page: Decodable {
            struct Reference: Decodable { let id: String }
            let messages: [Reference]?
        }
        let token = try await access(grant)
        let page = try await gmail(Page.self, token: token, query: [
            .init(name: "q", value: search), .init(name: "maxResults", value: "10"),
            .init(name: "fields", value: "messages(id)")
        ])
        var result: [GmailSummary] = []
        for ref in page.messages ?? [] {
            try Task.checkCancellation()
            let message = try await gmail(GmailMessage.self, token: token, id: ref.id, query: [
                .init(name: "format", value: "metadata"), .init(name: "metadataHeaders", value: "From"),
                .init(name: "metadataHeaders", value: "Subject"), .init(name: "fields", value: "id,internalDate,payload(headers)")
            ])
            result.append(try message.summary())
        }
        return result.sorted { $0.date > $1.date }
    }

    func inspect(_ grant: GmailGrant, summary: GmailSummary) async throws -> StatementPreview {
        let token = try await access(grant)
        let message = try await gmail(GmailMessage.self, token: token, id: summary.id, query: [
            .init(name: "format", value: "full"), .init(name: "fields", value: "id,internalDate,payload")
        ])
        guard try message.summary() == summary else { throw GmailError("Message changed. Search again.") }
        return try StatementPreview(summary: summary, body: message.text())
    }
}

extension EmailAlertService {
    func transactions(_ grant: GmailGrant, rules: SyncRules) async throws -> SyncBatch {
        struct Page: Decodable {
            struct Reference: Decodable { let id: String }
            let messages: [Reference]?
            let nextPageToken: String?
        }
        let token = try await access(grant)
        var batch = SyncBatch()
        var next: String?
        var seen = Set<String>()
        var pages = Set<String>()
        repeat {
            var query = [URLQueryItem(name: "q", value: rules.query), .init(name: "maxResults", value: "100"),
                         .init(name: "fields", value: "nextPageToken,messages(id)")]
            if let next {
                guard pages.insert(next).inserted else { throw GmailError("Gmail repeated a page. Retry sync.") }
                query.append(.init(name: "pageToken", value: next))
            }
            let page = try await gmail(Page.self, token: token, query: query)
            for ref in page.messages ?? [] where seen.insert(ref.id).inserted {
                try Task.checkCancellation()
                let message = try await gmail(GmailMessage.self, token: token, id: ref.id, query: [
                    .init(name: "format", value: "full"), .init(name: "fields", value: "id,internalDate,payload")
                ])
                batch.consider(message, rules: rules)
            }
            next = page.nextPageToken
        } while next != nil
        return batch
    }
}
