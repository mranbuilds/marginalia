import Foundation
import PDFKit

@MainActor
enum SelfTest {
    struct Case: Decodable {
        let file: String?
        let page: Int?
        let passage: String
        let questions: [String]
        let instructions: String?
    }

    static let trigger = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Marginalia-selftest.json")

    static let factsTrigger = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Marginalia-factstest.txt")

    static func runIfRequested() {
        guard !Bundle.main.bundlePath.hasPrefix("/Applications/") else {
            for file in [trigger, factsTrigger] where FileManager.default.fileExists(atPath: file.path) {
                try? FileManager.default.removeItem(at: file)
                Log.write("Ignored a test request: tests only run in copies started from Xcode")
            }
            return
        }
        if let list = try? String(contentsOf: factsTrigger, encoding: .utf8) {
            try? FileManager.default.removeItem(at: factsTrigger)
            let paths = list.split(separator: "\n").map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            Task.detached {
                for entry in paths where entry.hasPrefix("note:") {
                    let source = URL(fileURLWithPath: String(entry.dropFirst(5)))
                    let copy = FileManager.default.temporaryDirectory.appendingPathComponent("marginalia-facts-test.pdf")
                    try? FileManager.default.removeItem(at: copy)
                    var report = ""
                    do {
                        try FileManager.default.copyItem(at: source, to: copy)
                        let first = try PDFAnnotator.setFactsNote("First version", in: copy)
                        let second = try PDFAnnotator.setFactsNote("Second version", in: copy)
                        let notes = PDFDocument(url: copy)?.page(at: 0)?.annotations.filter { ($0.value(forAnnotationKey: .name) as? String) == PDFAnnotator.factsNoteName } ?? []
                        report = "first replaced: \(first), second replaced: \(second), facts notes on page 1: \(notes.count), text: \(notes.first?.contents?.split(separator: "\n").last ?? "")"
                    } catch {
                        report = "failed: \(error.localizedDescription)"
                    }
                    try? FileManager.default.removeItem(at: copy)
                    let line = report
                    await MainActor.run { Log.write("Facts note test: " + line) }
                }
                for entry in paths where entry.hasPrefix("jump:") {
                    let parts = entry.dropFirst(5).split(separator: ":", maxSplits: 1).map(String.init)
                    if parts.count == 2, let page = Int(parts[0]) {
                        await MainActor.run { ReaderJump.go(to: page, in: URL(fileURLWithPath: parts[1])) }
                        try? await Task.sleep(nanoseconds: 4_000_000_000)
                    }
                }
                for path in paths where !path.hasPrefix("note:") && !path.hasPrefix("jump:") {
                    let started = Date()
                    let facts = DocumentFacts.compute(url: URL(fileURLWithPath: path))
                    let seconds = String(format: "%.1f", Date().timeIntervalSince(started))
                    let text = facts.map { $0.summaryText + "\n" + $0.sectionSource + "\nSearch “the”: \($0.occurrences(of: "the").count), first hit: \($0.occurrences(of: "the").hits.first?.snippet ?? "")" } ?? "could not read"
                    await MainActor.run { Log.write("Facts test (\(seconds) s) for \(path):\n\(text)") }
                }
            }
        }
        guard let data = try? Data(contentsOf: trigger) else { return }
        try? FileManager.default.removeItem(at: trigger)
        guard let cases = try? JSONDecoder().decode([Case].self, from: data) else {
            Log.write("Self-test: request could not be read")
            return
        }
        Task {
            Log.write("Self-test started: \(cases.count) passages")
            for (number, item) in cases.enumerated() {
                ChatSession.baseOverride = item.instructions
                if item.instructions != nil { Log.write("Self-test \(number + 1) uses other instructions") }
                let url = URL(fileURLWithPath: item.file ?? "/nonexistent/selftest.pdf")
                let session = ChatSession(passage: item.passage, documentURL: url, sourceApp: "Self-test", windowKey: nil, pageHint: item.page.map { $0 - 1 })
                let quick = QuickQuestions.load()
                for question in item.questions {
                    if let match = quick.first(where: { $0.text == question }) {
                        session.askQuick(match)
                    } else {
                        session.send(question)
                    }
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    while session.isBusy { try? await Task.sleep(nanoseconds: 200_000_000) }
                    let answer = session.entries.last?.text ?? ""
                    Log.write("Self-test \(number + 1) Q: \(question)\nSelf-test \(number + 1) A: \(answer)")
                }
            }
            ChatSession.baseOverride = nil
            Log.write("Self-test finished")
        }
    }
}
