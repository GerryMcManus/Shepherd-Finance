import Foundation
actor QwenClient {
    private let endpoint = URL(string: "http://127.0.0.1:11434/api/generate")!
    func complete(prompt: String, model: String = "qwen3.5:9b") async throws -> String {
        struct Request: Encodable { let model, prompt: String; let stream = false; let format = "json"; let think = false }
        struct Response: Decodable { let response: String }
        var request = URLRequest(url: endpoint); request.httpMethod = "POST"; request.setValue("application/json", forHTTPHeaderField: "Content-Type"); request.httpBody = try JSONEncoder().encode(Request(model: model, prompt: prompt))
        let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request); guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }; return try JSONDecoder().decode(Response.self, from: data).response
    }
}
