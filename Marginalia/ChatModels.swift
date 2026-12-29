import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

protocol ChatModel {
    var compact: Bool { get }
    func displayName() async throws -> String
    func reply(instructions: String, context: String, history: [OllamaMessage], onUpdate: @escaping @MainActor (String) -> Void) async throws
    func complete(instructions: String, context: String, history: [OllamaMessage], instruction: String) async throws -> String
}

enum Provider: String, CaseIterable, Identifiable {
    case apple
    case ollama
    case claude
    case gemini
    case groq

    var id: String { rawValue }

    var label: String {
        switch self {
        case .apple: return "Apple Intelligence (on this Mac)"
        case .ollama: return "Ollama"
        case .claude: return "Claude (Anthropic)"
        case .gemini: return "Gemini (Google)"
        case .groq: return "Groq (fast, free tier)"
        }
    }

    static var current: Provider {
        Provider(rawValue: UserDefaults.standard.string(forKey: SettingsKeys.provider) ?? "") ?? .apple
    }
}

enum ChatModelError: LocalizedError {
    case appleUnavailable(String)

    var errorDescription: String? {
        switch self {
        case .appleUnavailable(let reason): return reason
        }
    }
}

enum ChatModels {
    static func current() throws -> ChatModel {
        switch Provider.current {
        case .ollama:
            return OllamaChatModel()
        case .claude:
            return CloudChatModel(service: .claude)
        case .gemini:
            return CloudChatModel(service: .gemini)
        case .groq:
            return CloudChatModel(service: .groq)
        case .apple:
            #if canImport(FoundationModels)
            if #available(macOS 26.0, *) {
                if let problem = AppleChatModel.availabilityProblem() {
                    throw ChatModelError.appleUnavailable(problem)
                }
                return AppleChatModel()
            }
            #endif
            throw ChatModelError.appleUnavailable("Apple Intelligence needs macOS 26 or later. Choose Ollama in Marginalia’s Settings instead.")
        }
    }

    static func appleStatus() -> String {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            return AppleChatModel.availabilityProblem() ?? "Apple Intelligence is ready on this Mac."
        }
        #endif
        return "Apple Intelligence needs macOS 26 or later."
    }
}

struct OllamaChatModel: ChatModel {
    let compact = false

    func displayName() async throws -> String {
        try await OllamaClient.current.resolvedModel()
    }

    func reply(instructions: String, context: String, history: [OllamaMessage], onUpdate: @escaping @MainActor (String) -> Void) async throws {
        let client = OllamaClient.current
        let model = try await client.resolvedModel()
        try await client.stream(model: model, messages: [OllamaMessage(role: "system", content: instructions + "\n\n" + context)] + history, onText: onUpdate)
    }

    func complete(instructions: String, context: String, history: [OllamaMessage], instruction: String) async throws -> String {
        let client = OllamaClient.current
        let model = try await client.resolvedModel()
        let messages = [OllamaMessage(role: "system", content: instructions + "\n\n" + context)] + history + [OllamaMessage(role: "user", content: instruction)]
        return try await client.complete(model: model, messages: messages)
    }
}

#if canImport(FoundationModels)
@available(macOS 26.0, *)
struct AppleChatModel: ChatModel {
    let compact = true
    private let characterBudget = 8500

    static func availabilityProblem() -> String? {
        switch SystemLanguageModel.default.availability {
        case .available:
            return nil
        case .unavailable(let reason):
            switch reason {
            case .deviceNotEligible:
                return "This Mac can’t run Apple Intelligence. Choose Ollama in Marginalia’s Settings instead."
            case .appleIntelligenceNotEnabled:
                return "Apple Intelligence is turned off. Turn it on in System Settings › Apple Intelligence & Siri, then try again."
            case .modelNotReady:
                return "Apple Intelligence is still downloading or preparing its model. Try again in a few minutes."
            @unknown default:
                return "Apple Intelligence isn’t available right now."
            }
        }
    }

    func displayName() async throws -> String {
        "Apple Intelligence"
    }

    private func transcript(_ history: [OllamaMessage]) -> String {
        history.map { ($0.role == "user" ? "Question: " : "Answer: ") + $0.content }.joined(separator: "\n\n")
    }

    private func condensed(_ history: [OllamaMessage], budget: Int) async throws -> String {
        var kept: [OllamaMessage] = []
        var used = 0
        for message in history.reversed() {
            let cost = message.content.count + 12
            if used + cost > budget { break }
            kept.insert(message, at: 0)
            used += cost
        }
        let older = Array(history.dropLast(kept.count))
        guard !older.isEmpty else { return transcript(kept) }
        let olderText = String(transcript(older).suffix(6000))
        let summarizer = LanguageModelSession(instructions: "Condense discussions about a text passage. Keep the substance: readings proposed, points agreed, objections and open questions.")
        let summary = try await summarizer.respond(to: "Condense this earlier part of a discussion into at most 120 words:\n\n" + olderText).content
        let recent = transcript(kept)
        return "Summary of the earlier discussion: " + summary + (recent.isEmpty ? "" : "\n\n" + recent)
    }

    private func run(instructions: String, context: String, history: [OllamaMessage], finalPrompt: String, budgetScale: Double, stream onUpdate: (@MainActor (String) -> Void)?) async throws -> String {
        let budget = max(800, Int(Double(characterBudget - instructions.count - context.count - finalPrompt.count) * budgetScale))
        let earlier = try await condensed(history, budget: budget)
        var prompt = context + "\n\n"
        if !earlier.isEmpty { prompt += "The discussion so far:\n\n" + earlier + "\n\n" }
        prompt += finalPrompt
        let session = LanguageModelSession(instructions: instructions)
        if let onUpdate {
            var latest = ""
            for try await snapshot in session.streamResponse(to: prompt) {
                latest = snapshot.content
                await onUpdate(latest)
            }
            return latest
        }
        return try await session.respond(to: prompt).content
    }

    private func withRetry(_ attempt: (Double) async throws -> String) async throws -> String {
        do {
            return try await attempt(1.0)
        } catch LanguageModelSession.GenerationError.exceededContextWindowSize {
            return try await attempt(0.4)
        }
    }

    func reply(instructions: String, context: String, history: [OllamaMessage], onUpdate: @escaping @MainActor (String) -> Void) async throws {
        guard let question = history.last, question.role == "user" else { return }
        let earlier = Array(history.dropLast())
        _ = try await withRetry { scale in
            try await run(instructions: instructions, context: context, history: earlier, finalPrompt: "The researcher now asks: " + question.content + "\n\nAnswer this question about the selected passage. If it asks for something the text does not contain, such as a translation, an etymology, a definition or background, answer it from your general knowledge.", budgetScale: scale, stream: onUpdate)
        }
    }

    func complete(instructions: String, context: String, history: [OllamaMessage], instruction: String) async throws -> String {
        try await withRetry { scale in
            try await run(instructions: instructions, context: context, history: history, finalPrompt: instruction, budgetScale: scale, stream: nil)
        }
    }
}
#endif
