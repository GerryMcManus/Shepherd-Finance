import Foundation

protocol LocalModelProvider: Sendable {
    func installedModels() async throws -> [String]
    func complete(prompt: String, model: String) async throws -> String
    func complete(request: ModelRequest) async throws -> ModelCompletion
    func capabilities(for model: String) async -> ModelCapabilities
    func runtimeStatus(for model: String) async -> ModelRuntimeStatus
    func unload(model: String) async
}

extension LocalModelProvider {
    func complete(request: ModelRequest) async throws -> ModelCompletion {
        ModelCompletion(text: try await complete(prompt: request.prompt, model: request.model), usage: nil, firstResponseLatency: nil)
    }
    func capabilities(for model: String) async -> ModelCapabilities { .unavailable }
    func runtimeStatus(for model: String) async -> ModelRuntimeStatus { .unavailable }
    func unload(model: String) async {}
}

enum ModelError: LocalizedError {
    case offline, timedOut, interrupted, insufficientMemory, unavailable(String), invalidResponse

    var errorDescription: String? {
        switch self {
        case .insufficientMemory: "Ollama needs more memory. Close other apps and retry, or choose a smaller local model."
        case .timedOut: "Ollama took too long to respond. Retry or choose a smaller local model."
        case .interrupted: "The local Ollama request was interrupted. Retry your question."
        case .offline: "Cannot reach Ollama on this Mac. Start Ollama and refresh models."
        case .unavailable(let name): "\(name) is unavailable locally. Choose an installed model or install it in Ollama and refresh models."
        case .invalidResponse: "Unexpected Ollama response. Check the local service and refresh models."
        }
    }
}

private final class LoopbackDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct QwenClient: LocalModelProvider {
    static let defaultModel = "qwen3.5:9b"
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        config.httpShouldSetCookies = false
        return URLSession(configuration: config, delegate: LoopbackDelegate(), delegateQueue: nil)
    }()

    typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)
    private let transport: Transport

    init(transport: @escaping Transport = { try await session.data(for: $0) }) {
        self.transport = transport
    }

    private struct Failure: Decodable { let error: String }

    private struct Metadata: Decodable {
        let remote_host, remote_model: String?
        struct Details: Decodable { let format: String }
        let details: Details?
        var local: Bool { remote_host == nil && remote_model == nil && details?.format.isEmpty == false }
    }

    static func isLocalName(_ name: String) -> Bool {
        !name.isEmpty && !name.lowercased().contains("cloud") && !name.contains("@")
    }

    func installedModels() async throws -> [String] {
        struct Tag: Decodable {
            let name: String
            let remote_host, remote_model: String?
        }
        struct Catalog: Decodable { let models: [Tag] }
        let catalog: Catalog = try await request("tags")
        return catalog.models.filter {
            Self.isLocalName($0.name) && $0.remote_host == nil && $0.remote_model == nil
        }.map(\.name)
    }

    func complete(prompt: String, model: String = Self.defaultModel) async throws -> String {
        try await complete(request: ModelRequest(prompt: prompt, model: model)).text
    }

    func complete(request: ModelRequest) async throws -> ModelCompletion {
        struct Request: Encodable {
            let model, prompt: String
            let stream: Bool
            let format: String?
            let think = false
            let options: Options
            struct Options: Encodable { let num_ctx: Int }
        }
        struct Response: Decodable {
            let model, response: String
            let prompt_eval_count, eval_count: Int?
            let prompt_eval_duration, eval_duration: UInt64?
        }
        guard Self.isLocalName(request.model) else { throw ModelError.unavailable(request.model) }
        // A locally named alias can point at a remote model. Check before sending any prompt.
        let metadata: Metadata = try await self.request("show", model: request.model, body: JSONEncoder().encode(["model": request.model]))
        guard metadata.local else { throw ModelError.unavailable(request.model) }
        let body = try JSONEncoder().encode(Request(model: request.model, prompt: request.prompt,
                                                    stream: false, format: request.structuredJSON ? "json" : nil,
                                                    options: .init(num_ctx: request.settings.contextTokens)))
        let clock = ContinuousClock(); let started = clock.now
        let result: Response = try await self.request("generate", model: request.model, body: body,
                                                      timeout: request.settings.timeoutSeconds)
        guard result.model == request.model else { throw ModelError.invalidResponse }
        let usage = ModelUsage(promptTokens: result.prompt_eval_count, completionTokens: result.eval_count,
                               promptDuration: result.prompt_eval_duration.map { .nanoseconds(Int64(clamping: $0)) },
                               completionDuration: result.eval_duration.map { .nanoseconds(Int64(clamping: $0)) })
        let elapsed = started.duration(to: clock.now)
        return ModelCompletion(text: result.response, usage: usage, firstResponseLatency: elapsed)
    }

    func capabilities(for model: String) async -> ModelCapabilities {
        // Ollama's JSON endpoint is used until a provider exposes safe token streaming.
        ModelCapabilities(supportsStreaming: false, supportsThinking: false, supportsUnload: true)
    }

    func runtimeStatus(for model: String) async -> ModelRuntimeStatus {
        struct ProcessList: Decodable {
            struct Process: Decodable { let name: String; let size_vram: Int? }
            let models: [Process]
        }
        guard let list: ProcessList = try? await request("ps") else { return .unavailable }
        guard let process = list.models.first(where: { $0.name == model }) else { return .unloaded }
        return .loaded(memoryBytes: process.size_vram)
    }

    func unload(model: String) async {
        struct Unload: Encodable { let model: String; let keep_alive = 0 }
        // No ledger or question content is sent when releasing local model memory.
        _ = try? await request("generate", model: model, body: JSONEncoder().encode(Unload(model: model)), timeout: 15) as EmptyResponse
    }

    private struct EmptyResponse: Decodable {}

    private func request<T: Decodable>(_ path: String, model: String? = nil, body: Data? = nil,
                                       timeout: TimeInterval? = nil) async throws -> T {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:11434/api/\(path)")!)
        // Non-streaming generation can be silent through model loading and inference.
        if path == "generate" { request.timeoutInterval = timeout ?? 180 }
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        let data: Data
        let response: URLResponse
        do { (data, response) = try await transport(request) }
        catch URLError.timedOut { throw ModelError.timedOut }
        catch URLError.cannotConnectToHost, URLError.notConnectedToInternet { throw ModelError.offline }
        catch { throw ModelError.interrupted }
        let status = (response as? HTTPURLResponse)?.statusCode
        if status == 404, let model { throw ModelError.unavailable(model) }
        if status == 500, let message = try? JSONDecoder().decode(Failure.self, from: data).error,
           message.contains("model requires") && message.contains("available") {
            throw ModelError.insufficientMemory
        }
        guard status == 200, let decoded = try? JSONDecoder().decode(T.self, from: data) else {
            throw ModelError.invalidResponse
        }
        return decoded
    }
}
