import Foundation

struct OllamaMessage: Codable, Equatable {
    var role: String
    var content: String
}

enum OllamaError: LocalizedError {
    case unreachable(String)
    case server(String)
    case noModel

    var errorDescription: String? {
        switch self {
        case .unreachable(let host):
            return "Ollama isn’t answering at \(host). Open the Ollama app (or run “ollama serve”) and try again."
        case .server(let message):
            return "Ollama reported an error: \(message)"
        case .noModel:
            return "No Ollama model is installed. In Terminal, run “ollama pull” followed by a model name, then choose it in Marginalia’s Settings."
        }
    }
}

struct OllamaClient {
    var baseURL: URL

    static var current: OllamaClient {
        let raw = UserDefaults.standard.string(forKey: SettingsKeys.ollamaURL) ?? SettingsDefaults.ollamaURL
        return OllamaClient(baseURL: URL(string: raw) ?? URL(string: SettingsDefaults.ollamaURL)!)
    }

    func models() async throws -> [String] {
        struct Tags: Decodable {
            struct Model: Decodable { let name: String }
            let models: [Model]
        }
        do {
            let (data, _) = try await URLSession.shared.data(from: baseURL.appendingPathComponent("api/tags"))
            return try JSONDecoder().decode(Tags.self, from: data).models.map(\.name).sorted()
        } catch is DecodingError {
            throw OllamaError.server("unexpected reply from /api/tags")
        } catch {
            throw OllamaError.unreachable(baseURL.absoluteString)
        }
    }

    func resolvedModel() async throws -> String {
        let chosen = UserDefaults.standard.string(forKey: SettingsKeys.model) ?? ""
        let available = try await models()
        if !chosen.isEmpty, available.contains(chosen) { return chosen }
        guard let first = available.first else { throw OllamaError.noModel }
        return first
    }

    private func request(model: String, messages: [OllamaMessage], stream: Bool) throws -> URLRequest {
        struct Options: Encodable {
            let num_ctx: Int
        }
        struct Body: Encodable {
            let model: String
            let messages: [OllamaMessage]
            let stream: Bool
            let options: Options
        }
        var request = URLRequest(url: baseURL.appendingPathComponent("api/chat"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 600
        request.httpBody = try JSONEncoder().encode(Body(model: model, messages: messages, stream: stream, options: Options(num_ctx: 16384)))
        return request
    }

    private struct ChatChunk: Decodable {
        let message: OllamaMessage?
        let done: Bool?
        let error: String?
    }

    func stream(model: String, messages: [OllamaMessage], onText: @escaping @MainActor (String) -> Void) async throws {
        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await URLSession.shared.bytes(for: request(model: model, messages: messages, stream: true))
        } catch {
            throw OllamaError.unreachable(baseURL.absoluteString)
        }
        if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
            var body = ""
            for try await line in bytes.lines { body += line }
            let chunk = try? JSONDecoder().decode(ChatChunk.self, from: Data(body.utf8))
            throw OllamaError.server(chunk?.error ?? "HTTP \(http.statusCode)")
        }
        var text = ""
        for try await line in bytes.lines {
            guard let data = line.data(using: .utf8), !data.isEmpty else { continue }
            let chunk = try JSONDecoder().decode(ChatChunk.self, from: data)
            if let error = chunk.error { throw OllamaError.server(error) }
            if let token = chunk.message?.content, !token.isEmpty {
                text += token
                await onText(text)
            }
            if chunk.done == true { break }
        }
    }

    func complete(model: String, messages: [OllamaMessage]) async throws -> String {
        let data: Data
        do {
            (data, _) = try await URLSession.shared.data(for: request(model: model, messages: messages, stream: false))
        } catch {
            throw OllamaError.unreachable(baseURL.absoluteString)
        }
        let chunk = try JSONDecoder().decode(ChatChunk.self, from: data)
        if let error = chunk.error { throw OllamaError.server(error) }
        return chunk.message?.content ?? ""
    }
}
