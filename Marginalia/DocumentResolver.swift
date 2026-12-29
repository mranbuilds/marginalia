import AppKit
import PDFKit
import UniformTypeIdentifiers

enum DocumentResolver {
    private static let storeKey = "windowDocumentMap.v2"
    static let minimumPassage = 40

    static func key(for capture: Capture) -> String? {
        capture.windowTitle.isEmpty ? nil : capture.bundleID + "|" + capture.windowTitle
    }

    static func remember(_ url: URL, for key: String?) {
        guard let key else { return }
        var map = UserDefaults.standard.dictionary(forKey: storeKey) as? [String: String] ?? [:]
        map[key] = url.path
        UserDefaults.standard.set(map, forKey: storeKey)
        Log.write("Remembered \(url.path) for this window")
    }

    @MainActor
    static func chooseFile(message: String) -> URL? {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.title = "Which PDF is this?"
        panel.message = message
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK else { return nil }
        return panel.url
    }

    @MainActor
    static func resolve(_ capture: Capture) async -> URL? {
        if let url = capture.documentURL, url.pathExtension.lowercased() == "pdf",
           FileManager.default.fileExists(atPath: url.path) {
            return url
        }
        let windowKey = key(for: capture)
        let title = capture.windowTitle
        let passage = capture.text
        let strong = PDFAnnotator.foldedLength(passage) >= minimumPassage
        let map = UserDefaults.standard.dictionary(forKey: storeKey) as? [String: String] ?? [:]
        var remembered: URL?
        if let windowKey, let path = map[windowKey], FileManager.default.fileExists(atPath: path) {
            remembered = URL(fileURLWithPath: path)
        }
        let pid = capture.pid
        let hint = capture.pageHint
        if let remembered {
            let confirmed = await Task.detached(priority: .userInitiated) { () -> String? in
                if openPDFs(pid: pid).contains(where: { $0.standardizedFileURL.path == remembered.standardizedFileURL.path }) { return "open in the reader" }
                if !strong { return "short selection" }
                if let hint, contains(passage, remembered, near: hint, nearbyOnly: true) { return "passage found near the current page" }
                return contains(passage, remembered, near: hint, nearbyOnly: false) ? "passage found in the file" : nil
            }.value
            if let confirmed {
                Log.write("File remembered for this window (\(confirmed)): \(remembered.path)")
                return remembered
            }
            Log.write("Remembered file does not contain this passage; searching again")
        }
        Log.write("Searching Spotlight for the open PDF (selection is \(strong ? "long enough" : "short") for checking)")
        let found = await Task.detached(priority: .userInitiated) {
            findOpenFile(pid: pid, title: title, passage: passage, strong: strong) ?? findByName(title: title) ?? findWithSpotlight(title: title, passage: passage, strong: strong)
        }.value
        if let found {
            remember(found, for: windowKey)
            return found
        }
        if let remembered { return remembered }
        Log.write("Spotlight search found nothing; asking the user")
        let shownTitle = title.isEmpty ? "" : " (“\(title)”)"
        guard let url = chooseFile(message: "Marginalia couldn’t find the file open in \(capture.appName)\(shownTitle). Choose it once and Marginalia will remember it.") else { return nil }
        remember(url, for: windowKey)
        return url
    }

    private static func titleStem(_ title: String) -> String {
        var parts = title.components(separatedBy: " - ")
        if parts.count > 1 { parts.removeLast() }
        var stem = parts.joined(separator: " - ")
        if stem.lowercased().hasSuffix(".pdf") { stem = String(stem.dropLast(4)) }
        stem = stem.replacingOccurrences(of: "\"", with: " ")
            .replacingOccurrences(of: "*", with: " ")
            .replacingOccurrences(of: "…", with: " ")
        return stem.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func mdfind(_ query: String) -> [URL] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
        process.arguments = [query]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return []
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
            .split(separator: "\n")
            .map { URL(fileURLWithPath: String($0)) }
            .filter { $0.pathExtension.lowercased() == "pdf" }
    }

    private static func lastOpened(_ url: URL) -> Date {
        let values = try? url.resourceValues(forKeys: [.contentAccessDateKey, .contentModificationDateKey])
        return values?.contentAccessDate ?? values?.contentModificationDate ?? .distantPast
    }

    private static func contains(_ passage: String, _ url: URL, near hint: Int? = nil, nearbyOnly: Bool = false) -> Bool {
        guard let document = PDFDocument(url: url), !document.isLocked else { return false }
        return PDFAnnotator.locate(passage, in: document, near: hint, nearbyOnly: nearbyOnly) != nil
    }

    private static func distinctiveWords(_ passage: String) -> [String] {
        let words = passage.components(separatedBy: CharacterSet.letters.inverted)
            .filter { $0.count >= 7 }
        var seen = Set<String>()
        let unique = words.filter { seen.insert($0.lowercased()).inserted }
        return Array(unique.sorted { $0.count > $1.count }.prefix(4))
    }

    private static func titleWords(_ stem: String) -> [String] {
        let words = stem.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { $0.count >= 4 }
        var seen = Set<String>()
        let unique = words.filter { seen.insert($0.lowercased()).inserted }
        return Array(unique.sorted { $0.count > $1.count }.prefix(4))
    }

    static func findByName(title: String) -> URL? {
        let stem = titleStem(title)
        guard stem.count >= 4 else { return nil }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let folders = ["Downloads", "Desktop", "Documents", ""].map { home.appendingPathComponent($0, isDirectory: true) }
        for folder in folders {
            for name in [stem + ".pdf", title + ".pdf"] {
                let url = folder.appendingPathComponent(name)
                if FileManager.default.fileExists(atPath: url.path) {
                    Log.write("Found by name: \(url.path)")
                    return url
                }
            }
        }
        Log.write("No file named “\(stem).pdf” in Downloads, Desktop or Documents")
        return nil
    }

    static func openPDFs(pid: pid_t) -> [URL] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        process.arguments = ["-Fn", "-p", String(pid)]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        var seen = Set<String>()
        return String(decoding: data, as: UTF8.self)
            .split(separator: "\n")
            .filter { $0.hasPrefix("n") && $0.lowercased().hasSuffix(".pdf") }
            .map { String($0.dropFirst()) }
            .filter { seen.insert($0).inserted && FileManager.default.fileExists(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }
    }

    static func findOpenFile(pid: pid_t, title: String, passage: String, strong: Bool) -> URL? {
        let pdfs = openPDFs(pid: pid)
        Log.write("Files the reader has open: \(pdfs.map(\.lastPathComponent).joined(separator: " | "))")
        guard !pdfs.isEmpty else { return nil }
        let names = Set([title, titleStem(title)].map { $0.lowercased() }.filter { !$0.isEmpty })
        if let named = pdfs.first(where: { names.contains($0.deletingPathExtension().lastPathComponent.lowercased()) }) {
            Log.write("Open file matches the window title: \(named.path)")
            return named
        }
        let words = Set(titleWords(title).map { $0.lowercased() })
        let scored = pdfs.map { url -> (URL, Int) in
            let name = url.deletingPathExtension().lastPathComponent.lowercased()
            return (url, words.filter { name.contains($0) }.count)
        }.sorted { $0.1 > $1.1 }
        if let best = scored.first, best.1 > 0, scored.dropFirst().first.map({ $0.1 < best.1 }) ?? true {
            Log.write("Open file shares the most words with the window title: \(best.0.path)")
            return best.0
        }
        if pdfs.count == 1 { return pdfs[0] }
        if strong, let match = pdfs.first(where: { contains(passage, $0) }) {
            Log.write("Open file contains the passage: \(match.path)")
            return match
        }
        return nil
    }

    static func findWithSpotlight(title: String, passage: String, strong: Bool) -> URL? {
        var checked = Set<URL>()
        func firstContaining(_ urls: [URL], limit: Int, label: String) -> URL? {
            var tried = 0
            for url in urls where !checked.contains(url) {
                if tried >= limit { break }
                tried += 1
                checked.insert(url)
                if contains(passage, url) {
                    Log.write("\(label): passage found in \(url.path)")
                    return url
                }
            }
            Log.write("\(label): \(urls.count) candidates, checked \(tried), no match")
            return nil
        }

        let words = titleWords(titleStem(title))
        var titleMatches: [URL] = []
        if !words.isEmpty {
            let parts = words.map { "(kMDItemFSName == \"*\($0)*\"cd || kMDItemTitle == \"*\($0)*\"cd)" }
            titleMatches = mdfind("kMDItemContentType == \"com.adobe.pdf\" && " + parts.joined(separator: " && "))
                .sorted { lastOpened($0) > lastOpened($1) }
            Log.write("Title search for \(words.joined(separator: ", ")): \(titleMatches.count) candidates")
            if strong {
                if let url = firstContaining(titleMatches, limit: 8, label: "Title search") { return url }
            } else if let first = titleMatches.first {
                Log.write("Short selection; using the most recently opened title match \(first.path)")
                return first
            }
        }
        guard strong else { return nil }

        let distinctive = distinctiveWords(passage)
        if distinctive.count >= 2 {
            let query = distinctive.map { "kMDItemTextContent == \"\($0)\"cdw" }.joined(separator: " && ")
            let contentMatches = mdfind("kMDItemContentType == \"com.adobe.pdf\" && " + query)
                .sorted { lastOpened($0) > lastOpened($1) }
            Log.write("Text search for \(distinctive.joined(separator: ", "))")
            if let url = firstContaining(contentMatches, limit: 15, label: "Text search") { return url }
        }

        let recent = mdfind("kMDItemContentType == \"com.adobe.pdf\" && kMDItemLastUsedDate >= $time.today(-30)")
            .sorted { lastOpened($0) > lastOpened($1) }
        return firstContaining(recent, limit: 25, label: "Recent files")
    }
}
