import SwiftUI
import AppKit

enum SettingsKeys {
    static let provider = "provider"
    static let shortAnswers = "shortAnswers"
    static let maxWindows = "maxWindows"
    static let alwaysOnTop = "alwaysOnTop"
    static let ollamaURL = "ollamaURL"
    static let model = "model"
    static let claudeModel = "claudeModel"
    static let geminiModel = "geminiModel"
    static let groqModel = "groqModel"
    static let author = "author"
    static let highlightColor = "highlightColor"
    static let summaryInstruction = "summaryInstruction"
}

enum SettingsDefaults {
    static let ollamaURL = "http://127.0.0.1:11434"
    static let author = "Marginalia"
    static let highlightColor = "yellow"
    static let summaryInstruction = """
    Write a note to be attached to this passage in the PDF. Summarize what the conversation established about the passage: the reading we arrived at, the key points, any objections or open questions, and any connections to other work that came up. Write in plain text with no markdown, no headings and no bullet symbols. Use short paragraphs. Keep it under 200 words. Do not mention that this was a conversation or refer to "the user" or "the assistant".
    """
}

struct QuickQuestion: Codable, Identifiable, Equatable {
    var id = UUID()
    var text: String
    var type: String

    var noteType: NoteType? { NoteType(rawValue: type) }
}

enum QuickQuestions {
    static let key = "quickQuestions"

    static var defaults: [QuickQuestion] {
        [
            QuickQuestion(text: "Explain this passage", type: ""),
            QuickQuestion(text: "What does this term mean here?", type: NoteType.meaning.rawValue),
            QuickQuestion(text: "What is the central claim?", type: NoteType.claim.rawValue),
            QuickQuestion(text: "How does this connect to the surrounding argument?", type: NoteType.connection.rawValue),
            QuickQuestion(text: "What are the weaknesses or gaps?", type: NoteType.critique.rawValue)
        ]
    }

    static func load() -> [QuickQuestion] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let list = try? JSONDecoder().decode([QuickQuestion].self, from: data) else { return defaults }
        return list
    }

    static func save(_ list: [QuickQuestion]) {
        if let data = try? JSONEncoder().encode(list) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}

struct QuickQuestionsEditor: View {
    @State private var questions = QuickQuestions.load()

    var body: some View {
        ForEach($questions) { $question in
            HStack(spacing: 8) {
                Circle()
                    .fill(question.noteType?.swatch ?? Color.secondary.opacity(0.3))
                    .frame(width: 10, height: 10)
                TextField("Question", text: $question.text)
                    .textFieldStyle(.roundedBorder)
                Picker("", selection: $question.type) {
                    Text("No type").tag("")
                    ForEach(NoteType.allCases) { type in
                        Text(type.label).tag(type.rawValue)
                    }
                }
                .labelsHidden()
                .frame(width: 120)
                Button {
                    move(question.id, by: -1)
                } label: {
                    Image(systemName: "arrow.up")
                }
                .buttonStyle(.borderless)
                .disabled(questions.first?.id == question.id)
                .help("Move up")
                Button {
                    questions.removeAll { $0.id == question.id }
                } label: {
                    Image(systemName: "minus.circle")
                }
                .buttonStyle(.borderless)
                .help("Remove")
            }
        }
        HStack {
            Button("Add question") {
                questions.append(QuickQuestion(text: "", type: ""))
            }
            .disabled(questions.count >= 8)
            Spacer()
            Button("Restore defaults") {
                questions = QuickQuestions.defaults
            }
        }
        Text("Changes apply to chats you open next. “this term” or {selection} is replaced by what you selected. The type sets the colour and the kind of note. The built-in question “What does this term mean here?” also asks for the general meaning first; your own questions are sent exactly as you write them.")
            .font(.caption)
            .foregroundStyle(.secondary)
            .onChange(of: questions) { _, list in
                QuickQuestions.save(list)
            }
    }

    private func move(_ id: UUID, by offset: Int) {
        guard let index = questions.firstIndex(where: { $0.id == id }) else { return }
        let target = index + offset
        guard target >= 0, target < questions.count else { return }
        questions.swapAt(index, target)
    }
}

enum NoteType: String, CaseIterable, Identifiable {
    case claim
    case meaning
    case connection
    case critique

    var id: String { rawValue }

    var label: String {
        switch self {
        case .claim: return "Claim"
        case .meaning: return "Meaning"
        case .connection: return "Connection"
        case .critique: return "Critique"
        }
    }

    var color: NSColor {
        switch self {
        case .claim: return NSColor(calibratedRed: 1.0, green: 0.87, blue: 0.2, alpha: 0.45)
        case .meaning: return NSColor(calibratedRed: 0.4, green: 0.82, blue: 0.4, alpha: 0.45)
        case .connection: return NSColor(calibratedRed: 1.0, green: 0.35, blue: 0.35, alpha: 0.45)
        case .critique: return NSColor(calibratedRed: 0.35, green: 0.6, blue: 1.0, alpha: 0.45)
        }
    }

    var swatch: Color { Color(nsColor: color.withAlphaComponent(1)) }

    var focus: String {
        switch self {
        case .claim: return "Focus the note on the claim the passage makes and what supports it."
        case .meaning: return "Write the note in two short paragraphs. Begin the first with \"In general:\" and give, in one or two sentences, the general meaning of the term as a dictionary or a standard reference in the relevant field would give it, independent of this document. Begin the second with \"In this text:\" and explain how the passage uses the term and where this use departs from the general sense. If the general meaning is uncertain or contested, say so briefly."
        case .connection: return "Focus the note on how the passage connects to the surrounding argument and to other work or ideas that came up."
        case .critique: return "Focus the note on the weaknesses, gaps or objections that came up and how far they hold."
        }
    }
}

struct SettingsView: View {
    @AppStorage(SettingsKeys.provider) private var provider = Provider.apple.rawValue
    @AppStorage(SettingsKeys.shortAnswers) private var shortAnswers = true
    @AppStorage(SettingsKeys.maxWindows) private var maxWindows = 4
    @AppStorage(SettingsKeys.alwaysOnTop) private var alwaysOnTop = true
    @State private var openAtLogin = LoginItem.isEnabled
    @AppStorage(SettingsKeys.ollamaURL) private var ollamaURL = SettingsDefaults.ollamaURL
    @AppStorage(SettingsKeys.model) private var model = ""
    @AppStorage(SettingsKeys.author) private var author = SettingsDefaults.author
    @AppStorage(SettingsKeys.summaryInstruction) private var summaryInstruction = SettingsDefaults.summaryInstruction
    @State private var models: [String] = []
    @State private var status = ""

    var body: some View {
        Form {
            Section("AI engine") {
                Picker("Use", selection: $provider) {
                    ForEach(Provider.allCases) { option in
                        Text(option.label).tag(option.rawValue)
                    }
                }
                if provider == Provider.apple.rawValue {
                    Text(ChatModels.appleStatus())
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("Apple’s model has a short memory, so it sees the passage with a paragraph or two around it, and long discussions are condensed as they go.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if provider == Provider.claude.rawValue {
                    CloudSettings(service: .claude, keyPage: "console.anthropic.com › API Keys")
                }
                if provider == Provider.gemini.rawValue {
                    CloudSettings(service: .gemini, keyPage: "aistudio.google.com › Get API key")
                }
                if provider == Provider.groq.rawValue {
                    CloudSettings(service: .groq, keyPage: "console.groq.com › API Keys")
                }
                if provider == Provider.claude.rawValue || provider == Provider.gemini.rawValue || provider == Provider.groq.rawValue {
                    Text("The passage, its page and your questions are sent to \(provider == Provider.claude.rawValue ? "Anthropic" : provider == Provider.gemini.rawValue ? "Google" : "Groq") over the internet. Ollama is not used, so you can quit the Ollama app to free its memory.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Section("Answers") {
                Toggle("Keep answers under 100 words", isOn: $shortAnswers)
                Text("Use Go further under an answer to ask for more depth.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Startup") {
                Toggle("Open at login", isOn: $openAtLogin)
                    .onChange(of: openAtLogin) { _, value in
                        LoginItem.set(value)
                        openAtLogin = LoginItem.isEnabled
                    }
                Text("Keeps Marginalia ready in the menu bar after you restart your Mac.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Quick questions") {
                QuickQuestionsEditor()
            }
            Section("Chat windows") {
                Toggle("Keep chat windows on top of other windows", isOn: $alwaysOnTop)
                Picker("Keep open at most", selection: $maxWindows) {
                    ForEach(1...5, id: \.self) { count in
                        Text(count == 1 ? "1 window" : "\(count) windows").tag(count)
                    }
                }
                Text("When you open one more, the oldest chat closes. Save a chat to the PDF first if you want to keep it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Ollama") {
                TextField("Address", text: $ollamaURL)
                HStack {
                    Picker("Model", selection: $model) {
                        Text("First available").tag("")
                        ForEach(models, id: \.self) { Text($0).tag($0) }
                    }
                    Button("Refresh") { Task { await loadModels() } }
                }
                if !status.isEmpty {
                    Text(status).font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Notes in the PDF") {
                TextField("Author name on notes", text: $author)
                HStack(spacing: 14) {
                    ForEach(NoteType.allCases) { type in
                        HStack(spacing: 5) {
                            Circle().fill(type.swatch).frame(width: 10, height: 10)
                            Text(type.label).font(.caption)
                        }
                    }
                }
                Text("You choose the type when saving; each type has its own highlight colour.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Summary instruction") {
                TextEditor(text: $summaryInstruction)
                    .font(.body)
                    .frame(minHeight: 120)
                Button("Restore default") { summaryInstruction = SettingsDefaults.summaryInstruction }
            }
            Section("Shortcut") {
                Text("Select a passage in any PDF reader and press ⌃⌥A (Control, Option, A).")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 600, height: 720)
        .task { await loadModels() }
        .onAppear { NSApp.activate(ignoringOtherApps: true) }
    }

    private func loadModels() async {
        do {
            let client = OllamaClient(baseURL: URL(string: ollamaURL) ?? URL(string: SettingsDefaults.ollamaURL)!)
            models = try await client.models()
            status = models.isEmpty ? "Ollama is running, but no models are installed yet." : "Connected. \(models.count) model(s) installed."
        } catch {
            models = []
            status = error.localizedDescription
        }
    }
}

struct CloudSettings: View {
    let service: CloudService
    let keyPage: String
    @State private var key = ""
    @State private var models: [String] = []
    @State private var model = ""
    @State private var status = ""

    var body: some View {
        SecureField("\(service.name) API key", text: $key)
            .onSubmit { Task { await saveAndCheck() } }
        HStack {
            Picker("Model", selection: $model) {
                Text("Recommended").tag("")
                ForEach(models, id: \.self) { Text($0).tag($0) }
            }
            .onChange(of: model) { _, value in
                UserDefaults.standard.set(value, forKey: service.modelKey)
            }
            Button("Save key and check") { Task { await saveAndCheck() } }
        }
        Text(status.isEmpty ? "Get a key at \(keyPage), paste it here and press Save key and check. The key is kept in your Mac’s keychain." : status)
            .font(.caption)
            .foregroundStyle(.secondary)
            .onAppear {
                key = service.apiKey
                model = UserDefaults.standard.string(forKey: service.modelKey) ?? ""
                if !key.isEmpty { Task { await check() } }
            }
    }

    private func saveAndCheck() async {
        Keychain.set(key, for: service.keyAccount)
        key = service.apiKey
        await check()
    }

    private func check() async {
        guard !key.isEmpty else {
            status = "No key saved yet."
            return
        }
        status = "Checking…"
        do {
            let client = CloudClient(service: service, key: key)
            models = try await client.models()
            if !model.isEmpty && !models.contains(model) { models.insert(model, at: 0) }
            let recommended = try await client.resolvedModel()
            status = "Key works. Recommended uses \(recommended)."
        } catch {
            status = error.localizedDescription
        }
    }
}
