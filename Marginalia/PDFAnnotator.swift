import Foundation
import PDFKit
import AppKit

struct PassageMatch {
    let selection: PDFSelection
    let pageIndex: Int
    let startIndex: Int
    let endPageIndex: Int
    let endIndex: Int
}

enum AnnotatorError: LocalizedError {
    case cannotOpen
    case locked
    case commentingNotAllowed
    case writeFailed
    case noPage

    var errorDescription: String? {
        switch self {
        case .cannotOpen: return "The PDF could not be opened."
        case .locked: return "The PDF is password protected, so Marginalia cannot add notes to it."
        case .commentingNotAllowed: return "This PDF’s security settings do not allow comments."
        case .writeFailed: return "The PDF could not be saved. Your original file has not been changed."
        case .noPage: return "Choose a page number for the note."
        }
    }
}

enum PDFAnnotator {
    private struct Slot {
        let page: Int
        let start: Int
        let end: Int
    }

    private static func fold(_ text: String) -> [Unicode.Scalar] {
        let folded = text.precomposedStringWithCompatibilityMapping
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        return folded.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
    }

    static func foldedLength(_ text: String) -> Int {
        fold(text).count
    }

    private static func index(_ document: PDFDocument, pages: [Int]) -> ([Unicode.Scalar], [Slot]) {
        var scalars: [Unicode.Scalar] = []
        var slots: [Slot] = []
        for pageIndex in pages {
            guard let text = document.page(at: pageIndex)?.string as NSString?, text.length > 0 else { continue }
            text.enumerateSubstrings(in: NSRange(location: 0, length: text.length), options: .byComposedCharacterSequences) { piece, range, _, _ in
                guard let piece else { return }
                for scalar in fold(piece) {
                    scalars.append(scalar)
                    slots.append(Slot(page: pageIndex, start: range.location, end: range.location + range.length))
                }
            }
        }
        return (scalars, slots)
    }

    private static func find(_ needle: ArraySlice<Unicode.Scalar>, in haystack: [Unicode.Scalar], from start: Int = 0, limit: Int? = nil) -> Int? {
        guard let first = needle.first, needle.count <= haystack.count else { return nil }
        let lastStart = min(haystack.count - needle.count, limit ?? Int.max)
        guard start <= lastStart else { return nil }
        var i = start
        while i <= lastStart {
            if haystack[i] == first {
                var j = 1
                var k = needle.startIndex + 1
                while k < needle.endIndex && haystack[i + j] == needle[k] {
                    j += 1
                    k += 1
                }
                if k == needle.endIndex { return i }
            }
            i += 1
        }
        return nil
    }

    private static func range(of needle: [Unicode.Scalar], in haystack: [Unicode.Scalar], slots: [Slot], near hint: Int?) -> (Int, Int)? {
        var starts: [Int] = []
        var from = 0
        while starts.count < 500, let start = find(needle[...], in: haystack, from: from) {
            starts.append(start)
            if hint == nil { break }
            from = start + 1
        }
        if !starts.isEmpty {
            let best = hint.map { h in starts.min { abs(slots[$0].page - h) < abs(slots[$1].page - h) }! } ?? starts[0]
            return (best, best + needle.count)
        }
        guard needle.count > 60 else { return nil }
        let head = needle.prefix(30)
        let tail = needle.suffix(30)
        var searchFrom = 0
        while let start = find(head, in: haystack, from: searchFrom) {
            let window = start + Int(Double(needle.count) * 1.5) + 50
            if let tailStart = find(tail, in: haystack, from: start + head.count, limit: window) {
                return (start, tailStart + tail.count)
            }
            searchFrom = start + 1
        }
        return nil
    }

    private static func match(_ found: (Int, Int), slots: [Slot], in document: PDFDocument) -> PassageMatch? {
        let first = slots[found.0]
        let last = slots[found.1 - 1]
        guard let startPage = document.page(at: first.page), let endPage = document.page(at: last.page) else { return nil }
        let selection: PDFSelection?
        if first.page == last.page {
            selection = startPage.selection(for: NSRange(location: first.start, length: last.end - first.start))
        } else {
            selection = document.selection(from: startPage, atCharacterIndex: first.start, to: endPage, atCharacterIndex: max(last.end - 1, 0))
        }
        guard let selection else { return nil }
        return PassageMatch(selection: selection, pageIndex: first.page, startIndex: first.start, endPageIndex: last.page, endIndex: last.end)
    }

    static func locate(_ passage: String, in document: PDFDocument, near hint: Int? = nil, nearbyOnly: Bool = false) -> PassageMatch? {
        let needle = fold(passage)
        guard !needle.isEmpty, document.pageCount > 0 else { return nil }
        if let hint, hint >= 0, hint < document.pageCount {
            let nearby = Array(max(0, hint - 2)...min(document.pageCount - 1, hint + 2))
            let (haystack, slots) = index(document, pages: nearby)
            if let found = range(of: needle, in: haystack, slots: slots, near: hint) {
                return match(found, slots: slots, in: document)
            }
            if nearbyOnly { return nil }
        }
        let (haystack, slots) = index(document, pages: Array(0..<document.pageCount))
        guard let found = range(of: needle, in: haystack, slots: slots, near: hint) else { return nil }
        return match(found, slots: slots, in: document)
    }

    static func neighbourhood(of match: PassageMatch, in document: PDFDocument, radius: Int = 700) -> String {
        if match.endPageIndex == match.pageIndex,
           let text = document.page(at: match.pageIndex)?.string as NSString?,
           match.startIndex < match.endIndex, match.endIndex <= text.length,
           match.endIndex - match.startIndex <= 300 {
            let start = max(0, match.startIndex - radius)
            let end = min(text.length, match.endIndex + radius)
            let before = text.substring(with: NSRange(location: start, length: match.startIndex - start))
            let selected = text.substring(with: NSRange(location: match.startIndex, length: match.endIndex - match.startIndex))
            let after = text.substring(with: NSRange(location: match.endIndex, length: end - match.endIndex))
            return "…" + flatten(before + selected + after) + "…"
        }
        var before = ""
        var after = ""
        if let text = document.page(at: match.pageIndex)?.string as NSString? {
            let start = max(0, match.startIndex - radius)
            before = text.substring(with: NSRange(location: start, length: max(0, min(match.startIndex, text.length) - start)))
        }
        if let text = document.page(at: match.endPageIndex)?.string as NSString?, match.endIndex < text.length {
            let length = min(radius, text.length - match.endIndex)
            after = text.substring(with: NSRange(location: match.endIndex, length: length))
        }
        var parts: [String] = []
        if !before.isEmpty { parts.append("Just before the passage: …" + before.trimmingCharacters(in: .whitespacesAndNewlines)) }
        if !after.isEmpty { parts.append("Just after the passage: " + after.trimmingCharacters(in: .whitespacesAndNewlines) + "…") }
        return parts.joined(separator: "\n\n")
    }

    static func sentence(of match: PassageMatch, in document: PDFDocument) -> String {
        guard match.endPageIndex == match.pageIndex,
              let text = document.page(at: match.pageIndex)?.string as NSString?,
              match.startIndex < match.endIndex, match.endIndex <= text.length,
              let boundary = try? NSRegularExpression(pattern: "([.?!][\"”’)\\]]*)\\s+(?=[A-Z“\"(])") else { return "" }
        let windowStart = max(0, match.startIndex - 800)
        let windowEnd = min(text.length, match.endIndex + 800)
        var start = windowStart
        var end = windowEnd
        for result in boundary.matches(in: text as String, range: NSRange(location: windowStart, length: windowEnd - windowStart)) {
            let close = result.range(at: 1)
            if result.range.location + result.range.length <= match.startIndex {
                start = result.range.location + result.range.length
            } else if close.location >= match.endIndex - 1 {
                end = close.location + close.length
                break
            }
        }
        let sentence = flatten(text.substring(with: NSRange(location: start, length: end - start)))
        return (start == windowStart && windowStart > 0 ? "…" : "") + sentence + (end == windowEnd && windowEnd < text.length ? "…" : "")
    }

    static func styleNote(_ annotation: PDFAnnotation, size: Int = 10) {
        let text = annotation.contents ?? ""
        let escaped = text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        let paragraphs = escaped.components(separatedBy: "\n").map { $0.isEmpty ? "<p>&#160;</p>" : "<p>\($0)</p>" }.joined()
        let style = "font-size:\(size).0pt;text-align:left;color:#000000;font-weight:normal;font-style:normal;font-family:Helvetica;font-stretch:normal"
        let rich = "<?xml version=\"1.0\"?><body xmlns=\"http://www.w3.org/1999/xhtml\" xmlns:xfa=\"http://www.xfa.org/schema/xfa-data/1.0/\" xfa:APIVersion=\"Acrobat:11.0.0\" xfa:spec=\"2.0.2\" style=\"\(style)\">\(paragraphs)</body>"
        annotation.setValue(rich, forAnnotationKey: PDFAnnotationKey(rawValue: "/RC"))
        annotation.setValue("font: Helvetica \(size)pt; text-align:left; color:#000000", forAnnotationKey: PDFAnnotationKey(rawValue: "/DS"))
    }

    static func flatten(_ text: String) -> String {
        let joined = text.replacingOccurrences(of: "(\\p{L})-\\s*\\n\\s*(\\p{Ll})", with: "$1$2", options: .regularExpression)
        return joined.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
    }

    static func context(around pageIndex: Int, in document: PDFDocument, limit: Int = 9000) -> String {
        var parts: [String] = []
        for index in [pageIndex - 1, pageIndex, pageIndex + 1] where index >= 0 && index < document.pageCount {
            if let text = document.page(at: index)?.string, !text.isEmpty {
                parts.append("[Page \(index + 1)]\n" + text)
            }
        }
        let joined = parts.joined(separator: "\n\n")
        return joined.count > limit ? String(joined.prefix(limit)) : joined
    }

    static func addNote(passage: String, note: String, fallbackPage: Int?, near hint: Int?, color: NSColor, to url: URL) throws -> Int {
        guard let document = PDFDocument(url: url) else { throw AnnotatorError.cannotOpen }
        if document.isLocked { throw AnnotatorError.locked }
        if !document.allowsCommenting { throw AnnotatorError.commentingNotAllowed }
        let author = UserDefaults.standard.string(forKey: SettingsKeys.author) ?? SettingsDefaults.author
        let now = Date()
        var notePage: Int

        if let match = locate(passage, in: document, near: hint) {
            notePage = match.pageIndex
            var placedText = false
            for page in match.selection.pages {
                let rects = match.selection.selectionsByLine()
                    .filter { $0.pages.contains(page) }
                    .map { $0.bounds(for: page) }
                    .filter { $0.width > 0.5 && $0.height > 0.5 }
                guard let union = rects.dropFirst().reduce(rects.first, { $0?.union($1) }) else { continue }
                let highlight = PDFAnnotation(bounds: union, forType: .highlight, withProperties: nil)
                highlight.quadrilateralPoints = rects.flatMap { rect -> [NSValue] in
                    [
                        NSValue(point: NSPoint(x: rect.minX - union.minX, y: rect.maxY - union.minY)),
                        NSValue(point: NSPoint(x: rect.maxX - union.minX, y: rect.maxY - union.minY)),
                        NSValue(point: NSPoint(x: rect.minX - union.minX, y: rect.minY - union.minY)),
                        NSValue(point: NSPoint(x: rect.maxX - union.minX, y: rect.minY - union.minY))
                    ]
                }
                highlight.color = color
                highlight.userName = author
                highlight.modificationDate = now
                highlight.contents = placedText ? "(continued from the previous page)" : note
                styleNote(highlight)
                page.addAnnotation(highlight)
                placedText = true
            }
            if !placedText {
                try addStickyNote(document: document, pageIndex: notePage, passage: passage, note: note, author: author, color: color, date: now)
            }
        } else {
            guard let fallbackPage, fallbackPage >= 0, fallbackPage < document.pageCount else { throw AnnotatorError.noPage }
            notePage = fallbackPage
            try addStickyNote(document: document, pageIndex: notePage, passage: passage, note: note, author: author, color: color, date: now)
        }

        try backup(url)
        let replacementDirectory = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true)
        let temporary = replacementDirectory.appendingPathComponent(url.lastPathComponent)
        guard document.write(to: temporary) else { throw AnnotatorError.writeFailed }
        _ = try FileManager.default.replaceItemAt(url, withItemAt: temporary)
        try? FileManager.default.removeItem(at: replacementDirectory)
        return notePage
    }

    static let factsNoteName = "Marginalia facts"

    static func hasFactsNote(in url: URL) -> Bool {
        guard let page = PDFDocument(url: url)?.page(at: 0) else { return false }
        return page.annotations.contains { ($0.value(forAnnotationKey: .name) as? String) == factsNoteName }
    }

    static func setFactsNote(_ text: String, in url: URL) throws -> Bool {
        guard let document = PDFDocument(url: url) else { throw AnnotatorError.cannotOpen }
        if document.isLocked { throw AnnotatorError.locked }
        if !document.allowsCommenting { throw AnnotatorError.commentingNotAllowed }
        guard let page = document.page(at: 0) else { throw AnnotatorError.noPage }
        let old = page.annotations.filter { ($0.value(forAnnotationKey: .name) as? String) == factsNoteName }
        for annotation in old {
            if let popup = annotation.popup { page.removeAnnotation(popup) }
            page.removeAnnotation(annotation)
        }
        let box = page.bounds(for: .cropBox)
        let note = PDFAnnotation(bounds: NSRect(x: box.maxX - 42, y: box.maxY - 42, width: 24, height: 24), forType: .text, withProperties: nil)
        let stamp = DateFormatter.localizedString(from: Date(), dateStyle: .medium, timeStyle: .short)
        note.contents = "Marginalia facts (\(stamp))\n\n" + text
        note.color = NSColor.systemPurple
        note.userName = UserDefaults.standard.string(forKey: SettingsKeys.author) ?? SettingsDefaults.author
        note.modificationDate = Date()
        note.iconType = .note
        note.setValue(factsNoteName, forAnnotationKey: .name)
        styleNote(note)
        page.addAnnotation(note)
        try backup(url)
        let replacementDirectory = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true)
        let temporary = replacementDirectory.appendingPathComponent(url.lastPathComponent)
        guard document.write(to: temporary) else { throw AnnotatorError.writeFailed }
        _ = try FileManager.default.replaceItemAt(url, withItemAt: temporary)
        try? FileManager.default.removeItem(at: replacementDirectory)
        return !old.isEmpty
    }

    private static func addStickyNote(document: PDFDocument, pageIndex: Int, passage: String, note: String, author: String, color: NSColor, date: Date) throws {
        guard let page = document.page(at: pageIndex) else { throw AnnotatorError.noPage }
        let box = page.bounds(for: .cropBox)
        let sticky = PDFAnnotation(bounds: NSRect(x: box.minX + 18, y: box.maxY - 42, width: 24, height: 24), forType: .text, withProperties: nil)
        let quoted = passage.count > 240 ? String(passage.prefix(240)) + "…" : passage
        sticky.contents = "On the passage: “\(quoted.trimmingCharacters(in: .whitespacesAndNewlines))”\n\n" + note
        sticky.color = color.withAlphaComponent(1)
        sticky.userName = author
        sticky.modificationDate = date
        sticky.iconType = .comment
        styleNote(sticky)
        page.addAnnotation(sticky)
    }

    static var backupFolder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Marginalia/Backups", isDirectory: true)
    }

    private static func backup(_ url: URL) throws {
        try FileManager.default.createDirectory(at: backupFolder, withIntermediateDirectories: true)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let stamp = formatter.string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let base = url.deletingPathExtension().lastPathComponent
        try FileManager.default.copyItem(at: url, to: backupFolder.appendingPathComponent(base + " " + stamp + ".pdf"))
        pruneBackups(of: base, keep: 5)
    }

    private static func pruneBackups(of base: String, keep: Int) {
        let files = (try? FileManager.default.contentsOfDirectory(at: backupFolder, includingPropertiesForKeys: nil)) ?? []
        let prefix = base + " "
        let mine = files.filter { file in
            let name = file.deletingPathExtension().lastPathComponent
            guard file.pathExtension.lowercased() == "pdf", name.hasPrefix(prefix) else { return false }
            let rest = name.dropFirst(prefix.count)
            return rest.count >= 19 && rest.first?.isNumber == true && !rest.contains(" ")
        }.sorted { $0.lastPathComponent > $1.lastPathComponent }
        for old in mine.dropFirst(keep) {
            try? FileManager.default.removeItem(at: old)
            Log.write("Removed old backup \(old.lastPathComponent)")
        }
    }
}
