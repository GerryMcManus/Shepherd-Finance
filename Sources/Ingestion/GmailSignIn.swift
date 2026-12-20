import AppKit
import Network

/// One temporary listener per interactive sign-in. Only localhost can reach it.
@MainActor
final class GmailSignIn {
    var openBrowser: (URL) -> Bool = { NSWorkspace.shared.open($0) }
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var continuation: CheckedContinuation<(String, String), Error>?
    private var timeout: Task<Void, Never>?

    func run(_ auth: GmailAuthorization, client: GmailClient, email: String) async throws -> (String, String) {
        let config = NWParameters.tcp
        config.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let server = try NWListener(using: config)
        listener = server
        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            server.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in
                    guard let self, let server = self.listener else { return }
                    switch state {
                    case .ready:
                        guard let port = server.port else { self.cancel(); return }
                        let redirect = "http://127.0.0.1:\(port.rawValue)/"
                        if !self.openBrowser(auth.url(client: client, redirect: redirect, email: email)) {
                            self.cancel()
                        }
                    case .failed, .waiting:
                        self.finish(.failure(GmailError("Could not listen for Google’s local sign-in response.")))
                    default: break
                    }
                }
            }
            server.newConnectionHandler = { [weak self] connection in
                Task { @MainActor in
                    guard let self, let port = self.listener?.port, self.connections.count < 12 else {
                        connection.cancel()
                        return
                    }
                    self.connections[ObjectIdentifier(connection)] = connection
                    connection.start(queue: .main)
                    self.receive(connection, auth: auth, port: port.rawValue, buffer: Data())
                }
            }
            timeout = Task { [weak self] in
                try? await Task.sleep(for: .seconds(180))
                if !Task.isCancelled { self?.finish(.failure(GmailError("Sign-in timed out. Please try again."))) }
            }
            server.start(queue: .main)
        }
    }

    private func receive(_ connection: NWConnection, auth: GmailAuthorization, port: UInt16, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] bytes, _, done, error in
            Task { @MainActor in
                guard let self, self.listener != nil else { connection.cancel(); return }
                var data = buffer
                data.append(bytes ?? Data())
                if data.count < 16384, data.range(of: Data("\r\n\r\n".utf8)) == nil, !done, error == nil {
                    self.receive(connection, auth: auth, port: port, buffer: data)
                    return
                }
                self.connections.removeValue(forKey: ObjectIdentifier(connection))
                guard data.count <= 16384, let result = auth.callback(String(decoding: data, as: UTF8.self), port: port) else {
                    connection.cancel()
                    return
                }
                let response = "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\n\r\nReturn to Shepherd Finance to check the connection. You can close this tab."
                connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
                self.finish(result.map { ($0, "http://127.0.0.1:\(port)/") }.mapError { $0 as Error })
            }
        }
    }

    func cancel() { finish(.failure(CancellationError())) }

    private func finish(_ result: Result<(String, String), Error>) {
        listener?.cancel()
        listener = nil
        timeout?.cancel()
        for connection in connections.values { connection.cancel() }
        connections.removeAll()
        continuation?.resume(with: result)
        continuation = nil
    }
}
