import Foundation
import PDFKit

struct ChatEntry: Identifiable, Equatable {
    let id = UUID()
    var role: String
    var text: String
    var prompt: String? = nil
}

@MainActor
final class ChatSession: ObservableObject {
    let passage: String
    @Published private(set) var documentURL: URL
    let sourceApp: String
    let windowKey: String?
    let pageHint: Int?

    @Published var entries: [ChatEntry] = []
    @Published var input = ""
    @Published var isBusy = false
    @Published var status = ""
    @Published var pageIndex: Int?
    @Published var located = false
    @Published var modelName = ""
    @Published var draftNote = ""
    @Published var showingNoteEditor = false
    @Published var fallbackPageText = ""
    @Published var saved = false
    @Published var noteType: NoteType = .claim
    @Published var picked: Set<UUID> = []

    private var pageContext = ""
    private var nearContext = ""
    private var sentenceContext = ""
    private var prepared = false
    private var currentTask: Task<Void, Never>?

    init(passage: String, documentURL: URL, sourceApp: String, windowKey: String?, pageHint: Int?) {
        self.passage = passage.trimmingCharacters(in: .whitespacesAndNewlines)
        self.documentURL = documentURL
        self.sourceApp = sourceApp
        self.windowKey = windowKey
        self.pageHint = pageHint
        Task { await prepare() }
    }

    var documentName: String { documentURL.lastPathComponent }

    var documentFolder: String {
        (documentURL.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
    }

    func chooseDifferentFile() {
        guard !isBusy, let url = DocumentResolver.chooseFile(message: "Choose the PDF you are reading. Marginalia will remember it for this window.") else { return }
        Log.write("User chose a different file: \(url.path)")
        DocumentResolver.remember(url, for: windowKey)
        documentURL = url
        saved = false
        prepared = false
        Task { await prepare() }
    }

    var canSummarize: Bool {
        !isBusy && entries.contains { $0.role == "assistant" && !$0.text.isEmpty }
    }

    private func prepare() async {
        status = "Finding the passage in \(documentName)…"
        let url = documentURL
        let text = passage
        let hint = pageHint
        let result = await Task.detached(priority: .userInitiated) { () -> (Int?, String, String, String) in
            guard let document = PDFDocument(url: url) else { return (nil, "", "", "") }
            guard let match = PDFAnnotator.locate(text, in: document, near: hint) else { return (nil, "", "", "") }
            return (
                match.pageIndex,
                PDFAnnotator.context(around: match.pageIndex, in: document),
                PDFAnnotator.neighbourhood(of: match, in: document),
                text.count <= 300 ? PDFAnnotator.sentence(of: match, in: document) : ""
            )
        }.value
        pageIndex = result.0
        pageContext = result.1
        nearContext = result.2
        sentenceContext = result.3
        located = result.0 != nil
        Log.write("Chat opened; reader showed page \(hint.map { String($0 + 1) } ?? "unknown"); passage located on page: \(result.0.map { String($0 + 1) } ?? "not found")")
        if let page = result.0 {
            status = "Found on page \(page + 1)."
        } else {
            status = "Could not find this passage in the file’s text layer. You can still chat; you’ll choose a page when saving."
        }
        do {
            modelName = try await ChatModels.current().displayName()
        } catch {
            status = error.localizedDescription
        }
        prepared = true
    }

    static var baseOverride: String?
    static let baseInstructions = "You help an academic researcher read a text closely. They select a word or passage in a document and ask about it. Answer exactly the question that is asked, directly and specifically, and do not fall back on a summary of the passage. There are two kinds of question. Questions about the text's argument, such as its claims, connections or weaknesses, are answered from the text and its wording; say when the text does not settle such a question. Questions about language or knowledge, such as a translation into another language, an etymology, a definition or background, are answered from your general knowledge; for these the text only shows which word or passage is meant. When asked to rewrite, rephrase or simplify something, always give the rewritten version in plain everyday words, working from the sentence and surrounding text you are given."

    private var instructions: String {
        (Self.baseOverride ?? Self.baseInstructions) + selectionRule + lengthRule
    }

    private func context(compact: Bool) -> String {
        let page = pageIndex.map { " (page \($0 + 1))" } ?? ""
        let text = compact && passage.count > 2500 ? String(passage.prefix(2500)) + "…" : passage
        var block = "Selected passage from “\(documentName)”\(page):\n\"\"\"\n\(text)\n\"\"\""
        if !sentenceContext.isEmpty { block += "\n\nThe full sentence containing the selection:\n\"\"\"\n\(sentenceContext)\n\"\"\"" }
        if compact {
            if !nearContext.isEmpty { block += "\n\nText around the passage, for context:\n" + nearContext }
        } else if !pageContext.isEmpty {
            block += "\n\nSurrounding text from the document, for context only:\n\"\"\"\n\(pageContext)\n\"\"\""
        }
        return block
    }

    private var selectionRule: String {
        "\n\nThe researcher selected exactly this text: \(termPhrase == "the key term in the selected passage" ? "the selected passage" : termPhrase). When they say \"this term\", \"this passage\" or \"this\", they mean that selection, not other words in the surrounding text."
    }

    private var lengthRule: String {
        let short = UserDefaults.standard.object(forKey: SettingsKeys.shortAnswers) as? Bool ?? true
        return short ? "\n\nKeep each answer under 100 words unless the researcher asks you to go further or expand." : ""
    }

    private var history: [OllamaMessage] {
        entries.enumerated()
            .filter { index, entry in
                guard (entry.role == "user" || entry.role == "assistant"), !entry.text.isEmpty else { return false }
                if entry.role == "user", index + 1 < entries.count, entries[index + 1].role == "error" { return false }
                return true
            }
            .map { OllamaMessage(role: $0.element.role, content: Self.visible($0.element.prompt ?? $0.element.text)) }
    }

    var termPhrase: String {
        let selected = passage.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return selected.count <= 100 ? "“\(selected)”" : "the key term in the selected passage"
    }

    static let meaningGuidance = "First give its general meaning in a sentence or two, as a dictionary or a standard reference in the field would, independent of this document. Then explain how this text uses it and where that use departs from the general sense."

    private func fillSelection(_ text: String) -> String {
        var filled = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for token in ["{selection}", "{term}"] {
            filled = filled.replacingOccurrences(of: token, with: termPhrase)
        }
        return filled.replacingOccurrences(of: "this term", with: termPhrase, options: .caseInsensitive)
    }

    func askQuick(_ question: QuickQuestion) {
        let type = question.noteType
        if let type, !entries.contains(where: { $0.role == "user" }) {
            noteType = type
        }
        let shown = fillSelection(question.text)
        guard !shown.isEmpty else { return }
        let builtIn = QuickQuestions.defaults.first { $0.noteType == .meaning }?.text ?? ""
        let asksMeaning = type == .meaning && question.text.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(builtIn) == .orderedSame
        let sent = asksMeaning ? shown + " " + Self.meaningGuidance : shown
        send(sent, display: sent == shown ? nil : shown)
    }

    var canGoFurther: Bool {
        guard !isBusy, let last = entries.last else { return false }
        return last.role == "assistant" && !last.text.isEmpty
    }

    var lastFailed: Bool {
        !isBusy && entries.last?.role == "error"
    }

    func retry() {
        guard lastFailed, entries.count >= 2, entries[entries.count - 2].role == "user" else { return }
        let asked = entries[entries.count - 2]
        entries.removeLast(2)
        send(asked.prompt ?? asked.text, display: asked.prompt == nil ? nil : asked.text)
    }

    func goFurther() {
        send("Go further: expand on your previous answer in more depth. For this answer you may go well beyond the usual length.", display: "Go further")
    }

    func send(_ text: String? = nil, display: String? = nil) {
        let question = (text ?? input).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, !isBusy else { return }
        input = ""
        entries.append(ChatEntry(role: "user", text: display ?? question, prompt: display == nil ? nil : question))
        let messages = history
        entries.append(ChatEntry(role: "assistant", text: ""))
        let replyID = entries[entries.count - 1].id
        isBusy = true
        currentTask = Task {
            do {
                while !prepared { try await Task.sleep(nanoseconds: 100_000_000) }
                let model = try ChatModels.current()
                modelName = try await model.displayName()
                Log.write("Question to \(modelName): “\(Self.preview(question))”")
                try await model.reply(instructions: instructions, context: context(compact: model.compact), history: messages) { full in
                    guard let index = self.entries.firstIndex(where: { $0.id == replyID }) else { return }
                    self.entries[index].text = full
                }
                if let index = entries.firstIndex(where: { $0.id == replyID }) {
                    Log.write("Answer: \(entries[index].text.count) characters, begins “\(Self.preview(entries[index].text))”")
                }
            } catch {
                Log.write("Reply failed: \(error.localizedDescription)")
                if !Task.isCancelled, let index = entries.firstIndex(where: { $0.id == replyID }) {
                    entries[index].text = "⚠️ " + error.localizedDescription
                    entries[index].role = "error"
                }
            }
            isBusy = false
        }
    }

    func stop() {
        currentTask?.cancel()
        isBusy = false
    }

    func togglePick(_ id: UUID) {
        if picked.contains(id) { picked.remove(id) } else { picked.insert(id) }
    }

    func saveAnswers(_ ids: Set<UUID>) {
        let chosen = entries.filter { ids.contains($0.id) && $0.role == "assistant" }.map { Self.plain($0.text) }.filter { !$0.isEmpty }
        guard !chosen.isEmpty, !isBusy else { return }
        draftNote = chosen.joined(separator: "\n\n")
        fallbackPageText = pageIndex.map { String($0 + 1) } ?? ""
        showingNoteEditor = true
        Log.write("Note prepared from \(chosen.count) chosen answer(s), \(draftNote.count) characters")
    }

    func summarize() {
        guard canSummarize else { return }
        let answers = texts(for: "assistant")
        if texts(for: "user").count == 1, answers.count == 1 {
            draftNote = Self.plain(answers[0])
            fallbackPageText = pageIndex.map { String($0 + 1) } ?? ""
            showingNoteEditor = true
            Log.write("Note prepared from the single answer, \(draftNote.count) characters")
            return
        }
        isBusy = true
        status = "Summarizing the conversation…"
        let instruction = (UserDefaults.standard.string(forKey: SettingsKeys.summaryInstruction) ?? SettingsDefaults.summaryInstruction) + " " + noteType.focus + (noteType == .meaning ? " The term is \(termPhrase)." : "") + " Above all, keep the specific content the answers gave, such as translations, definitions, etymologies, quotations and named claims, in their own words where possible; do not replace it with a general description."
        let messages = history
        currentTask = Task {
            do {
                let model = try ChatModels.current()
                let reply = try await model.complete(instructions: instructions, context: context(compact: model.compact), history: messages, instruction: instruction)
                draftNote = Self.visible(reply).trimmingCharacters(in: .whitespacesAndNewlines)
                fallbackPageText = pageIndex.map { String($0 + 1) } ?? ""
                showingNoteEditor = true
                Log.write("Summary ready, \(draftNote.count) characters")
                status = located ? "Found on page \((pageIndex ?? 0) + 1)." : status
            } catch {
                status = error.localizedDescription
            }
            isBusy = false
        }
    }

    func writeNote() {
        let note = draftNote.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !note.isEmpty else { return }
        let fallback = Int(fallbackPageText.trimmingCharacters(in: .whitespaces)).map { $0 - 1 }
        let url = documentURL
        let text = passage
        let hint = pageIndex ?? pageHint
        let type = noteType
        let labelled = type.label + "\n\n" + note
        isBusy = true
        status = "Writing the note into \(documentName)…"
        Task {
            do {
                let page = try await Task.detached(priority: .userInitiated) {
                    try PDFAnnotator.addNote(passage: text, note: labelled, fallbackPage: fallback, near: hint, color: type.color, to: url)
                }.value
                Log.write("\(type.label) note written on page \(page + 1) of \(url.path)")
                showingNoteEditor = false
                saved = true
                picked = []
                status = "Saved as a comment on page \(page + 1) of \(documentName). A backup of the previous version is in Marginalia’s Backups folder."
            } catch {
                status = error.localizedDescription
            }
            isBusy = false
        }
    }

    nonisolated static func preview(_ text: String) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return flat.count > 90 ? String(flat.prefix(90)) + "…" : flat
    }

    private func texts(for role: String) -> [String] {
        history.filter { $0.role == role }.map { $0.content }
    }

    nonisolated static func plain(_ text: String) -> String {
        var lines: [String] = []
        for raw in visible(text).components(separatedBy: "\n") {
            var line = raw.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "__", with: "")
            while line.hasPrefix("#") { line.removeFirst() }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("* ") || trimmed.hasPrefix("- ") {
                line = "• " + trimmed.dropFirst(2)
            }
            lines.append(line.trimmingCharacters(in: .whitespaces))
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    nonisolated static func visible(_ text: String) -> String {
        var result = text
        while let open = result.range(of: "<think>") {
            if let close = result.range(of: "</think>", range: open.upperBound..<result.endIndex) {
                result.removeSubrange(open.lowerBound..<close.upperBound)
            } else {
                result.removeSubrange(open.lowerBound..<result.endIndex)
            }
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
