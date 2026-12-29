import Foundation
import Security

enum Keychain {
    private static let service = "Marginalia"

    static func get(_ account: String) -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let value = String(data: data, encoding: .utf8) else { return "" }
        return value
    }

    static func set(_ value: String, for account: String) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(base as CFDictionary)
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(trimmed.utf8)
        SecItemAdd(add as CFDictionary, nil)
    }
}

enum CloudService: String {
    case claude
    case gemini
    case groq

    var name: String {
        switch self {
        case .claude: return "Claude"
        case .gemini: return "Gemini"
        case .groq: return "Groq"
        }
    }
    var keyAccount: String {
        switch self {
        case .claude: return "anthropic-api-key"
        case .gemini: return "gemini-api-key"
        case .groq: return "groq-api-key"
        }
    }
    var modelKey: String {
        switch self {
        case .claude: return SettingsKeys.claudeModel
        case .gemini: return SettingsKeys.geminiModel
        case .groq: return SettingsKeys.groqModel
        }
    }
    var apiKey: String { Keychain.get(keyAccount) }
}

enum CloudError: LocalizedError {
    case noKey(CloudService)
    case server(String)
    case noModels(CloudService)

    var errorDescription: String? {
        switch self {
        case .noKey(let service): return "Add your \(service.name) API key in Marginalia’s Settings first."
        case .server(let message): return message
        case .noModels(let service): return "Your \(service.name) key works, but no suitable models were listed."
        }
    }
}

struct CloudClient {
    let service: CloudService
    let key: String

    init(service: CloudService, key: String? = nil) {
        self.service = service
        self.key = key ?? service.apiKey
    }

    private static var cachedModels: [CloudService: [String]] = [:]

    func models() async throws -> [String] {
        guard !key.isEmpty else { throw CloudError.noKey(service) }
        var request: URLRequest
        switch service {
        case .claude:
            request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/models?limit=100")!)
            request.setValue(key, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        case .gemini:
            request = URLRequest(url: URL(string: "https://generativelanguage.googleapis.com/v1beta/models?pageSize=200")!)
            request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        case .groq:
            request = URLRequest(url: URL(string: "https://api.groq.com/openai/v1/models")!)
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        request.timeoutInterval = 20
        let (data, response) = try await URLSession.shared.data(for: request)
        try check(response, data)
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        var names: [String] = []
        switch service {
        case .claude:
            names = (json["data"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
        case .gemini:
            let excluded = ["embedding", "tts", "image", "live", "audio", "robotics", "aqa", "veo", "imagen", "lyria", "computer"]
            names = (json["models"] as? [[String: Any]] ?? []).compactMap { model in
                guard let name = model["name"] as? String,
                      (model["supportedGenerationMethods"] as? [String] ?? []).contains("generateContent") else { return nil }
                let id = name.replacingOccurrences(of: "models/", with: "")
                guard id.hasPrefix("gemini"), !excluded.contains(where: { id.contains($0) }) else { return nil }
                return id
            }
        case .groq:
            let excluded = ["whisper", "tts", "guard", "embed", "orpheus", "playai", "compound", "safeguard", "allam"]
            names = (json["data"] as? [[String: Any]] ?? []).compactMap { model in
                guard let id = model["id"] as? String, !excluded.contains(where: { id.lowercased().contains($0) }) else { return nil }
                if let active = model["active"] as? Bool, !active { return nil }
                return id
            }.sorted()
        }
        Self.cachedModels[service] = names
        return names
    }

    func resolvedModel() async throws -> String {
        let chosen = UserDefaults.standard.string(forKey: service.modelKey) ?? ""
        if !chosen.isEmpty { return chosen }
        let list: [String]
        if let cached = Self.cachedModels[service], !cached.isEmpty {
            list = cached
        } else {
            list = try await models()
        }
        let preferred: String?
        switch service {
        case .claude:
            preferred = list.first { $0.contains("sonnet") } ?? list.first
        case .gemini:
            func version(_ id: String) -> Double {
                guard let range = id.range(of: "[0-9]+(\\.[0-9]+)?", options: .regularExpression) else { return 0 }
                return Double(id[range]) ?? 0
            }
            let stable = list.filter { !$0.contains("preview") && !$0.contains("exp") }.sorted { version($0) > version($1) }
            preferred = stable.first { $0.contains("flash") && !$0.contains("lite") } ?? stable.first ?? list.first
        case .groq:
            preferred = list.first { $0 == "openai/gpt-oss-120b" } ?? list.first { $0.contains("gpt-oss-120b") } ?? list.first { $0.contains("llama-3.3-70b") } ?? list.first
        }
        guard let preferred else { throw CloudError.noModels(service) }
        return preferred
    }

    private func check(_ response: URLResponse, _ data: Data) throws {
        guard let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) else { return }
        throw CloudError.server(Self.message(from: data, status: http.statusCode, service: service))
    }

    private static func message(from data: Data, status: Int, service: CloudService) -> String {
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let error = json["error"] as? [String: Any],
           let text = error["message"] as? String {
            if text.lowercased().contains("access denied") {
                return "\(service.name) refused this connection three times. This usually happens when a VPN or a network that \(service.name) blocks is on. Turn the VPN off for a moment, or switch to another engine in Settings."
            }
            return "\(service.name): \(text)"
        }
        if status == 401 || status == 403 { return "\(service.name) did not accept the API key. Check it in Marginalia’s Settings." }
        return "\(service.name) answered with error \(status)."
    }

    private func turns(_ history: [OllamaMessage]) -> [(role: String, text: String)] {
        var result: [(role: String, text: String)] = []
        for message in history where message.role == "user" || message.role == "assistant" {
            if let last = result.last, last.role == message.role {
                result[result.count - 1].text += "\n\n" + message.content
            } else if !(result.isEmpty && message.role == "assistant") {
                result.append((message.role, message.content))
            }
        }
        return result
    }

    private func request(system: String, history: [OllamaMessage], model: String) throws -> URLRequest {
        let conversation = turns(history)
        var request: URLRequest
        var body: [String: Any]
        switch service {
        case .claude:
            request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
            request.setValue(key, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            body = [
                "model": model,
                "max_tokens": 2048,
                "system": system,
                "stream": true,
                "messages": conversation.map { turn -> [String: Any] in ["role": turn.role, "content": turn.text] }
            ]
        case .gemini:
            request = URLRequest(url: URL(string: "https://generativelanguage.googleapis.com/v1beta/interactions?alt=sse")!)
            request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
            request.setValue("2026-05-20", forHTTPHeaderField: "Api-Revision")
            var transcript = system + "\n\nConversation so far:"
            for turn in conversation {
                transcript += "\n\n" + (turn.role == "assistant" ? "Assistant: " : "Researcher: ") + turn.text
            }
            transcript += "\n\nReply to the researcher's last message as the assistant. Give only the reply."
            body = [
                "model": model,
                "input": transcript,
                "stream": true,
                "store": false
            ]
        case .groq:
            request = URLRequest(url: URL(string: "https://api.groq.com/openai/v1/chat/completions")!)
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            body = [
                "model": model,
                "stream": true,
                "max_tokens": 1024,
                "messages": [["role": "system", "content": system]] + conversation.map { turn -> [String: Any] in ["role": turn.role, "content": turn.text] }
            ]
        }
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 120
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    private func piece(from line: String) throws -> String? {
        guard line.hasPrefix("data:") else { return nil }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        guard !payload.isEmpty, payload != "[DONE]",
              let json = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any] else { return nil }
        if let error = json["error"] as? [String: Any] {
            throw CloudError.server("\(service.name): \(error["message"] as? String ?? "the request failed.")")
        }
        switch service {
        case .claude:
            guard json["type"] as? String == "content_block_delta",
                  let delta = json["delta"] as? [String: Any] else { return nil }
            return delta["text"] as? String
        case .gemini:
            guard json["event_type"] as? String == "step.delta",
                  let delta = json["delta"] as? [String: Any],
                  delta["type"] as? String == "text" else { return nil }
            return delta["text"] as? String
        case .groq:
            guard let choices = json["choices"] as? [[String: Any]],
                  let delta = choices.first?["delta"] as? [String: Any] else { return nil }
            return delta["content"] as? String
        }
    }

    func stream(system: String, history: [OllamaMessage], onText: (@MainActor (String) -> Void)?) async throws -> String {
        guard !key.isEmpty else { throw CloudError.noKey(service) }
        let model = try await resolvedModel()
        var attempt = 0
        var opened: (URLSession.AsyncBytes, URLResponse)?
        while opened == nil {
            attempt += 1
            let (bytes, response) = try await URLSession.shared.bytes(for: request(system: system, history: history, model: model))
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                var data = Data()
                for try await byte in bytes { data.append(byte) }
                if http.statusCode == 403, attempt < 3 {
                    Log.write("\(service.name) refused the connection (403), trying again; attempt \(attempt)")
                    try await Task.sleep(nanoseconds: 1_500_000_000)
                    continue
                }
                throw CloudError.server(Self.message(from: data, status: http.statusCode, service: service))
            }
            opened = (bytes, response)
        }
        guard let (bytes, _) = opened else { throw CloudError.server("\(service.name) could not be reached.") }
        var text = ""
        var unread: [String] = []
        for try await line in bytes.lines {
            try Task.checkCancellation()
            if let chunk = try piece(from: line), !chunk.isEmpty {
                text += chunk
                if let onText { await onText(text) }
            } else if unread.count < 6, !line.isEmpty {
                unread.append(String(line.prefix(300)))
            }
        }
        if text.isEmpty {
            Log.write("\(service.name) sent no text. First lines: " + unread.joined(separator: " | "))
            throw CloudError.server("\(service.name) sent no answer. Details are in the log.")
        }
        return text
    }
}

struct CloudChatModel: ChatModel {
    let service: CloudService
    let compact = false

    func displayName() async throws -> String {
        try await CloudClient(service: service).resolvedModel()
    }

    func reply(instructions: String, context: String, history: [OllamaMessage], onUpdate: @escaping @MainActor (String) -> Void) async throws {
        _ = try await CloudClient(service: service).stream(system: instructions + "\n\n" + context, history: history, onText: onUpdate)
    }

    func complete(instructions: String, context: String, history: [OllamaMessage], instruction: String) async throws -> String {
        try await CloudClient(service: service).stream(system: instructions + "\n\n" + context, history: history + [OllamaMessage(role: "user", content: instruction)], onText: nil)
    }
}
