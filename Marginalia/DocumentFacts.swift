import Foundation
import PDFKit
import SwiftUI
import AppKit
import NaturalLanguage

struct FactsSection: Identifiable {
    let id = UUID()
    let title: String
    let level: Int
    let firstPage: Int
    let lastPage: Int
    let words: Int
}

struct FactsTerm: Identifiable {
    var id: String { term }
    let term: String
    let count: Int
    var variants: [String] = []
}

struct DocumentFacts {
    let name: String
    let pages: Int
    let words: Int
    let referenceWords: Int
    let referenceEntries: Int
    let sections: [FactsSection]
    let sectionSource: String
    let figures: Int
    let tables: Int
    let terms: [FactsTerm]
    let phrases: [FactsTerm]
    let triples: [FactsTerm]
    let pageTexts: [String]
    let pageStarts: [Int]
    let fullText: String
    let citations: CitationFacts
    let writing: WritingFacts

    static let stopwords: Set<String> = Set("""
    a about above after again against all also although am an and any are aren't as at be because been before being below between both but by can can't cannot could couldn't did didn't do does doesn't doing don't down during each either et al etc few for from further had hadn't has hasn't have haven't having he her here hers herself him himself his how however i if in into is isn't it it's its itself just let's may me might more most much must my myself no nor not now of off on once one only or other others our ours ourselves out over own per rather same she should shouldn't so some such than that that's the their theirs them themselves then there there's these they this those though through thus to too two under until up upon us very via was wasn't we were weren't what when where whether which while who whom whose why will with within without would wouldn't yet you your yours yourself also even many well like see use used using new first second three four five see e.g i.e page pp vol ibid
    """.split(whereSeparator: { $0.isWhitespace }).map(String.init))

    static let knownHeadings = ["abstract", "introduction", "background", "literature review", "theoretical background", "theory", "theoretical framework", "conceptual framework", "related work", "method", "methods", "methodology", "research design", "data", "data and methods", "materials and methods", "case", "case description", "research setting", "findings", "results", "analysis", "discussion", "implications", "theoretical implications", "practical implications", "limitations", "limitations and future research", "future research", "conclusion", "conclusions", "concluding remarks", "acknowledgements", "acknowledgments", "references", "bibliography", "works cited", "appendix", "appendices", "notes", "endnotes", "funding", "declarations"]

    static func ngrams(in text: String, lemmatise: Bool) -> ([FactsTerm], [FactsTerm], [FactsTerm]) {
        var counts: [[String: Int]] = [[:], [:], [:]]
        var surfaces: [[String: [String: Int]]] = [[:], [:], [:]]
        var window: [(lemma: String, surface: String)] = []
        let breaks = CharacterSet(charactersIn: ".,;:!?()[]{}\"“”")
        func add(_ item: (lemma: String, surface: String)?) {
            guard let item else {
                window.removeAll()
                return
            }
            window.append(item)
            if window.count > 3 { window.removeFirst() }
            for n in 1...window.count {
                let slice = window.suffix(n)
                let key = slice.map(\.lemma).joined(separator: " ")
                let surface = slice.map(\.surface).joined(separator: " ")
                counts[n - 1][key, default: 0] += 1
                surfaces[n - 1][key, default: [:]][surface, default: 0] += 1
            }
        }
        func classify(_ raw: String, lemma: String?) -> (lemma: String, surface: String)? {
            let surface = raw.lowercased().replacingOccurrences(of: "’", with: "'").trimmingCharacters(in: CharacterSet(charactersIn: "'-"))
            guard surface.count >= 4, surface.first?.isLetter == true, !stopwords.contains(surface) else { return nil }
            let base = (lemma ?? surface).lowercased().replacingOccurrences(of: "’", with: "'")
            guard !stopwords.contains(base) else { return nil }
            return (base, surface)
        }
        if lemmatise {
            let tagger = NLTagger(tagSchemes: [.lemma])
            tagger.string = text
            tagger.setLanguage(.english, range: text.startIndex..<text.endIndex)
            var last = text.startIndex
            tagger.enumerateTags(in: text.startIndex..<text.endIndex, unit: .word, scheme: .lemma, options: [.omitWhitespace]) { tag, range in
                let gap = text[last..<range.lowerBound]
                last = range.upperBound
                let token = String(text[range])
                if gap.unicodeScalars.contains(where: { breaks.contains($0) }) || token.unicodeScalars.allSatisfy({ breaks.contains($0) || CharacterSet.punctuationCharacters.contains($0) }) {
                    add(nil)
                    if !token.unicodeScalars.contains(where: { CharacterSet.letters.contains($0) }) { return true }
                }
                add(classify(token, lemma: tag?.rawValue))
                return true
            }
        } else if let regex = try? NSRegularExpression(pattern: "[\\p{L}][\\p{L}'’\\-]*") {
            let ns = text as NSString
            var previousEnd = 0
            for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                let gap = ns.substring(with: NSRange(location: previousEnd, length: match.range.location - previousEnd))
                previousEnd = match.range.location + match.range.length
                if gap.unicodeScalars.contains(where: { breaks.contains($0) }) { add(nil) }
                let token = ns.substring(with: match.range)
                var lemma = token.lowercased()
                if lemma.count > 4, lemma.hasSuffix("s"), !lemma.hasSuffix("ss"), !lemma.hasSuffix("is"), !lemma.hasSuffix("us") { lemma.removeLast() }
                add(classify(token, lemma: lemma))
            }
        }
        func top(_ n: Int, limit: Int, minimum: Int) -> [FactsTerm] {
            counts[n].filter { $0.value >= minimum }
                .sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
                .prefix(limit)
                .map { key, value in
                    let forms = (surfaces[n][key] ?? [:]).sorted { $0.value > $1.value }.map(\.key)
                    return FactsTerm(term: forms.first ?? key, count: value, variants: forms)
                }
        }
        return (top(0, limit: 15, minimum: 2), top(1, limit: 10, minimum: 3), top(2, limit: 8, minimum: 3))
    }

    static func isBackMatter(_ title: String) -> Bool {
        let t = title.lowercased()
        return isReferences(t) || t.contains("appendi") || t.contains("acknowledg") || t.contains("notes") || t.contains("index")
    }

    static func isReferences(_ title: String) -> Bool {
        let t = title.lowercased()
        return t.contains("reference") || t.contains("bibliograph") || t.contains("works cited")
    }

    static func countWords(_ text: String) -> Int {
        guard let regex = try? NSRegularExpression(pattern: "[\\p{L}\\p{N}][\\p{L}\\p{N}'’\\-]*") else { return 0 }
        return regex.numberOfMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length))
    }

    static func compute(url: URL) -> DocumentFacts? {
        guard let document = PDFDocument(url: url) else { return nil }
        var pageTexts: [String] = []
        var pageStarts: [Int] = []
        var length = 0
        for index in 0..<document.pageCount {
            let raw = document.page(at: index)?.string ?? ""
            let text = raw.replacingOccurrences(of: "(\\p{L})-\\s*\\n\\s*(\\p{Ll})", with: "$1$2", options: .regularExpression)
            pageStarts.append(length)
            pageTexts.append(text)
            length += (text as NSString).length + 1
        }
        let full = pageTexts.joined(separator: "\n") + "\n"
        let nsFull = full as NSString
        func page(at offset: Int) -> Int {
            var low = 0, high = pageStarts.count - 1
            while low < high {
                let mid = (low + high + 1) / 2
                if pageStarts[mid] <= offset { low = mid } else { high = mid - 1 }
            }
            return low
        }

        var marks: [(title: String, level: Int, offset: Int)] = []
        var source = ""
        if let root = document.outlineRoot, root.numberOfChildren > 0 {
            func walk(_ item: PDFOutline, level: Int) {
                for i in 0..<item.numberOfChildren {
                    guard let child = item.child(at: i) else { continue }
                    let title = (child.label ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    if let destinationPage = child.destination?.page ?? (child.action as? PDFActionGoTo)?.destination.page {
                        let index = document.index(for: destinationPage)
                        var offset = pageStarts[index]
                        let pageText = pageTexts[index] as NSString
                        let probe = String(title.prefix(40))
                        if !probe.isEmpty {
                            let found = pageText.range(of: probe, options: [.caseInsensitive, .diacriticInsensitive])
                            if found.location != NSNotFound { offset += found.location }
                        }
                        if !title.isEmpty { marks.append((title, level, offset)) }
                    }
                    if level < 4 { walk(child, level: level + 1) }
                }
            }
            walk(root, level: 1)
            source = "Sections come from the PDF’s bookmarks."
        }
        if marks.count < 4 {
            let fromBookmarks = marks
            let bookmarkSource = source
            marks = []
            var candidates: [(title: String, level: Int, offset: Int, page: Int)] = []
            var lastTop = 0
            let numbered = try? NSRegularExpression(pattern: "^((?:\\d{1,2}\\.){0,3}\\d{1,2})\\.?\\s+([A-Z][^.!?]{2,110})$")
            let connectors: Set<String> = ["for", "and", "of", "the", "in", "on", "to", "with", "a", "an", "from", "between", "through", "at", "by", "or", "as", "into", "toward", "towards"]
            let subHeadings: Set<String> = ["research setting", "research design", "data", "data collection", "data analysis", "case", "case description", "theoretical implications", "practical implications", "implications", "limitations", "future research", "limitations and future research", "analysis"]
            let parentHeadings: Set<String> = ["method", "methods", "methodology", "materials and methods", "data and methods", "discussion", "findings", "results"]
            var currentTop = ""
            for (index, text) in pageTexts.enumerated() {
                let lines = text.components(separatedBy: "\n")
                var starts: [Int] = []
                var running = 0
                for line in lines {
                    starts.append(running)
                    running += (line as NSString).length + 1
                }
                for i in lines.indices {
                    var trimmed = lines[i].trimmingCharacters(in: .whitespaces)
                    guard trimmed.count >= 3, trimmed.count <= 90 else { continue }
                    guard let firstLetter = trimmed.unicodeScalars.first(where: { CharacterSet.letters.contains($0) }), CharacterSet.uppercaseLetters.contains(firstLetter) else { continue }
                    let lineOffset = pageStarts[index] + starts[i]
                    let lower = trimmed.lowercased().replacingOccurrences(of: "^(?:[ivx]+|\\d+(?:\\.\\d+)*)\\.?\\s+", with: "", options: .regularExpression)
                    if knownHeadings.contains(lower) {
                        let unnumbered = trimmed.first?.isNumber != true
                        var level = 1
                        if unnumbered, subHeadings.contains(lower), parentHeadings.contains(currentTop) {
                            level = 2
                        } else if unnumbered {
                            currentTop = lower
                        }
                        candidates.append((trimmed, level, lineOffset, index))
                        continue
                    }
                    if trimmed.first?.isNumber == true, i + 1 < lines.count {
                        let lastWord = trimmed.split(separator: " ").last.map { String($0).lowercased() } ?? ""
                        let next = lines[i + 1].trimmingCharacters(in: .whitespaces)
                        let wraps = connectors.contains(lastWord) || trimmed.hasSuffix(",") || trimmed.hasSuffix(":") || trimmed.hasSuffix("-")
                        if wraps, !next.isEmpty, next.count <= 70, next.first?.isNumber != true, !next.hasSuffix("."), (trimmed + " " + next).count <= 110 {
                            trimmed = trimmed.hasSuffix("-") ? String(trimmed.dropLast()) + next : trimmed + " " + next
                        }
                    }
                    let range = NSRange(location: 0, length: (trimmed as NSString).length)
                    if let match = numbered?.firstMatch(in: trimmed, range: range) {
                        let number = (trimmed as NSString).substring(with: match.range(at: 1))
                        let words = trimmed.split(separator: " ").count
                        guard words <= 16, let first = Int(number.split(separator: ".").first ?? ""), first <= 30 else { continue }
                        guard let last = trimmed.last, !",;".contains(last), !last.isNumber else { continue }
                        let long = (trimmed as NSString).substring(with: match.range(at: 2)).split(separator: " ").filter { $0.count >= 4 }
                        let capitalised = long.filter { $0.first?.isUppercase == true }.count
                        guard long.isEmpty || Double(capitalised) / Double(long.count) >= 0.6 else { continue }
                        guard first >= lastTop else { continue }
                        lastTop = first
                        candidates.append((trimmed, number.split(separator: ".").count, lineOffset, index))
                    }
                }
            }
            var perPage: [Int: Int] = [:]
            for c in candidates { perPage[c.page, default: 0] += 1 }
            var seen = Set<String>()
            for c in candidates where (perPage[c.page] ?? 0) < 6 {
                let key = c.title.lowercased()
                if seen.contains(key) { continue }
                seen.insert(key)
                marks.append((c.title, c.level, c.offset))
            }
            if marks.count < fromBookmarks.count + 2 && !fromBookmarks.isEmpty {
                marks = fromBookmarks
                source = bookmarkSource
            } else if marks.isEmpty {
                source = "No sections were found: the PDF has no bookmarks and no recognisable headings."
            } else {
                source = fromBookmarks.isEmpty ? "This PDF has no bookmarks, so sections were found from headings such as “Introduction” or “2.1 Method”. Check that they look right." : "This PDF has only a few bookmarks, so sections were found from headings such as “Introduction” or “2.1 Method”. Check that they look right."
            }
        }
        marks.sort { $0.offset < $1.offset }

        var sections: [FactsSection] = []
        var sectionRanges: [NSRange] = []
        if let first = marks.first, first.offset > 0 {
            let words = countWords(nsFull.substring(to: first.offset))
            if words > 0 {
                sections.append(FactsSection(title: "Before the first section", level: 1, firstPage: 1, lastPage: page(at: max(first.offset - 1, 0)) + 1, words: words))
                sectionRanges.append(NSRange(location: 0, length: first.offset))
            }
        }
        var referenceWords = 0
        var referenceText = ""
        for (i, mark) in marks.enumerated() {
            var end = nsFull.length
            for later in marks[(i + 1)...] where later.level <= mark.level {
                end = later.offset
                break
            }
            end = max(end, mark.offset)
            let body = nsFull.substring(with: NSRange(location: mark.offset, length: end - mark.offset))
            let words = countWords(body)
            sections.append(FactsSection(title: mark.title, level: mark.level, firstPage: page(at: mark.offset) + 1, lastPage: page(at: max(end - 1, mark.offset)) + 1, words: words))
            sectionRanges.append(NSRange(location: mark.offset, length: end - mark.offset))
            if isReferences(mark.title), referenceText.isEmpty {
                referenceWords = words
                referenceText = body
            }
        }

        var referenceEntries = 0
        if !referenceText.isEmpty, let entry = try? NSRegularExpression(pattern: "^[A-Z][\\p{L}'’\\-]+(?: [A-Z][\\p{L}'’\\-]+)?,\\s", options: [.anchorsMatchLines]) {
            referenceEntries = entry.numberOfMatches(in: referenceText, range: NSRange(location: 0, length: (referenceText as NSString).length))
        }

        var figureNumbers = Set<String>()
        var tableNumbers = Set<String>()
        if let caption = try? NSRegularExpression(pattern: "^\\s*(Figure|Fig\\.|FIGURE|Table|TABLE)\\s+(\\d+[a-z]?|[IVX]+)\\b", options: [.anchorsMatchLines]) {
            for match in caption.matches(in: full, range: NSRange(location: 0, length: nsFull.length)) {
                let kind = nsFull.substring(with: match.range(at: 1)).lowercased()
                let number = nsFull.substring(with: match.range(at: 2))
                if kind.hasPrefix("t") { tableNumbers.insert(number) } else { figureNumbers.insert(number) }
            }
        }

        var lineCounts: [String: Int] = [:]
        for text in pageTexts {
            var seenOnPage = Set<String>()
            for line in text.components(separatedBy: "\n") {
                let key = line.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "\\d+", with: "#", options: .regularExpression).lowercased()
                if key.count >= 4, !seenOnPage.contains(key) {
                    seenOnPage.insert(key)
                    lineCounts[key, default: 0] += 1
                }
            }
        }
        let threshold = max(3, pageTexts.count / 5)
        let repeated = Set(lineCounts.filter { $0.value >= threshold }.keys)
        let withoutReferences = referenceText.isEmpty ? full : full.replacingOccurrences(of: referenceText, with: " ")
        var textForTerms = ""
        for line in withoutReferences.components(separatedBy: "\n") {
            let key = line.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "\\d+", with: "#", options: .regularExpression).lowercased()
            if !repeated.contains(key) { textForTerms += line + "\n" }
        }
        let grams = DocumentFacts.ngrams(in: textForTerms, lemmatise: countWords(textForTerms) <= 400_000)
        let terms = grams.0
        let phrases = grams.1
        let triples = grams.2

        let totalWords = countWords(full)
        var citations = CitationFacts()
        var writing = WritingFacts()
        if totalWords <= 1_000_000 {
            let created = document.documentAttributes?[PDFDocumentAttribute.creationDateAttribute] as? Date
            citations = FactsAnalysis.citations(body: textForTerms, references: referenceText, firstPage: pageTexts.first ?? "", created: created)
            let wholeDocument = sections.isEmpty ? [FactsSection(title: "Document", level: 1, firstPage: 1, lastPage: document.pageCount, words: totalWords)] : sections
            let ranges = sections.isEmpty ? [NSRange(location: 0, length: nsFull.length)] : sectionRanges
            let back = wholeDocument.map { isBackMatter($0.title) }
            writing = FactsAnalysis.writing(full: full, sections: wholeDocument, ranges: ranges, backMatter: back, repeated: repeated, page: page(at:))
            if sections.isEmpty { writing.perSection = [] }
        } else {
            citations.skipped = true
            writing.skipped = true
        }

        return DocumentFacts(
            name: url.deletingPathExtension().lastPathComponent,
            pages: document.pageCount,
            words: totalWords,
            referenceWords: referenceWords,
            referenceEntries: referenceEntries,
            sections: sections,
            sectionSource: source,
            figures: figureNumbers.count,
            tables: tableNumbers.count,
            terms: terms,
            phrases: phrases,
            triples: triples,
            pageTexts: pageTexts,
            pageStarts: pageStarts,
            fullText: full,
            citations: citations,
            writing: writing
        )
    }

    struct Hit: Identifiable {
        let id = UUID()
        let page: Int
        let snippet: String
    }

    func occurrences(of query: String) -> (count: Int, pages: [Int], hits: [Hit]) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return (0, [], []) }
        var pattern = NSRegularExpression.escapedPattern(for: trimmed).replacingOccurrences(of: "\\ ", with: " ").replacingOccurrences(of: " ", with: "\\s+")
        if let first = trimmed.unicodeScalars.first, CharacterSet.alphanumerics.contains(first) { pattern = "(?<![\\p{L}\\p{N}])" + pattern }
        if let last = trimmed.unicodeScalars.last, CharacterSet.alphanumerics.contains(last) { pattern += "(?![\\p{L}\\p{N}])" }
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return (0, [], []) }
        var count = 0
        var pages: [Int] = []
        var hits: [Hit] = []
        for (index, text) in pageTexts.enumerated() {
            let ns = text as NSString
            let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
            guard !matches.isEmpty else { continue }
            count += matches.count
            pages.append(index + 1)
            for match in matches where hits.count < 200 {
                let from = max(0, match.range.location - 70)
                let to = min(ns.length, match.range.location + match.range.length + 70)
                let before = PDFAnnotator.flatten(ns.substring(with: NSRange(location: from, length: match.range.location - from)))
                let word = ns.substring(with: match.range)
                let after = PDFAnnotator.flatten(ns.substring(with: NSRange(location: match.range.location + match.range.length, length: to - match.range.location - match.range.length)))
                hits.append(Hit(page: index + 1, snippet: (from > 0 ? "…" : "") + before + " **" + PDFAnnotator.flatten(word) + "** " + after + (to < ns.length ? "…" : "")))
            }
        }
        return (count, pages, hits)
    }

    var overviewText: String {
        var lines = ["\(pages) pages, \(words) words" + (referenceWords > 0 ? " (\(words - referenceWords) without the references)" : "")]
        lines.append("Figures: \(figures). Tables: \(tables)." + (referenceEntries > 0 ? " References: about \(referenceEntries) entries." : ""))
        return lines.joined(separator: "\n")
    }

    var sectionsText: String {
        sections.map { s in
            String(repeating: "  ", count: max(s.level - 1, 0)) + "\(s.title): \(s.words) words, p. \(s.firstPage)\(s.lastPage > s.firstPage ? "–\(s.lastPage)" : "")"
        }.joined(separator: "\n")
    }

    var termsText: String {
        var lines: [String] = []
        if !terms.isEmpty { lines.append("Most-used words: " + terms.map { "\($0.term) (\($0.count))" }.joined(separator: ", ")) }
        if !phrases.isEmpty { lines.append("Most-used two-word phrases: " + phrases.map { "\($0.term) (\($0.count))" }.joined(separator: ", ")) }
        if !triples.isEmpty { lines.append("Most-used three-word phrases: " + triples.map { "\($0.term) (\($0.count))" }.joined(separator: ", ")) }
        return lines.joined(separator: "\n")
    }

    func occurrences(ofAny forms: [String]) -> (count: Int, pages: [Int], hits: [Hit]) {
        var count = 0
        var pages = Set<Int>()
        var hits: [Hit] = []
        for form in forms {
            let found = occurrences(of: form)
            count += found.count
            pages.formUnion(found.pages)
            hits += found.hits
        }
        hits.sort { $0.page < $1.page }
        return (count, pages.sorted(), Array(hits.prefix(200)))
    }

    var summaryText: String {
        var parts = [name, overviewText]
        if !sections.isEmpty { parts.append("Sections:\n" + sectionsText) }
        if !termsText.isEmpty { parts.append(termsText) }
        if !citations.text.isEmpty { parts.append(citations.text) }
        let writingText = writing.text(sections: sections)
        if !writingText.isEmpty { parts.append(writingText) }
        return parts.joined(separator: "\n\n")
    }
}

@MainActor
final class FactsModel: ObservableObject {
    let url: URL
    @Published var facts: DocumentFacts?
    @Published var failed = false
    @Published var query = ""
    @Published var result = ""
    @Published var hits: [DocumentFacts.Hit] = []
    @Published var showingAdd = false
    @Published var includeOverview = true
    @Published var includeSections = true
    @Published var includeTerms = true
    @Published var includeSearch = false
    @Published var includeCitations = false
    @Published var includeWriting = false
    @Published var tab = 0
    @Published var hasNote = false
    @Published var notice = ""

    init(url: URL) {
        self.url = url
        Task {
            let started = Date()
            let computed = await Task.detached(priority: .userInitiated) { DocumentFacts.compute(url: url) }.value
            let existing = await Task.detached(priority: .utility) { PDFAnnotator.hasFactsNote(in: url) }.value
            facts = computed
            failed = computed == nil
            hasNote = existing
            Log.write("Facts for \(url.lastPathComponent): \(computed.map { "\($0.pages) pages, \($0.words) words, \($0.sections.count) sections" } ?? "could not read the PDF") in \(String(format: "%.1f", Date().timeIntervalSince(started))) s")
        }
    }

    func search(_ text: String? = nil) {
        if let text { query = text }
        guard let facts else { return }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            result = ""
            hits = []
            return
        }
        let found = facts.occurrences(of: trimmed)
        hits = found.hits
        if found.count == 0 {
            result = "“\(trimmed)” does not appear in this PDF."
        } else {
            result = "“\(trimmed)” appears \(found.count) time\(found.count == 1 ? "" : "s") on \(found.pages.count) page\(found.pages.count == 1 ? "" : "s")."
        }
    }

    func search(term: FactsTerm) {
        guard let facts else { return }
        query = term.term
        let forms = term.variants.isEmpty ? [term.term] : term.variants
        let found = facts.occurrences(ofAny: forms)
        hits = found.hits
        let shown = forms.count > 1 ? " (" + forms.joined(separator: ", ") + ")" : ""
        result = "“\(term.term)”\(shown) appears \(found.count) time\(found.count == 1 ? "" : "s") on \(found.pages.count) page\(found.pages.count == 1 ? "" : "s")."
    }

    func jump(to page: Int) {
        ReaderJump.go(to: page, in: url)
    }

    var searchSummary: String {
        guard let facts, !result.isEmpty else { return "" }
        let found = facts.occurrences(of: query)
        let pages = found.pages.map(String.init).joined(separator: ", ")
        return result + (pages.isEmpty ? "" : " Pages: " + pages + ".")
    }

    var noteText: String {
        guard let facts else { return "" }
        var parts: [String] = []
        if includeOverview { parts.append(facts.overviewText) }
        if includeSections, !facts.sections.isEmpty { parts.append("Sections:\n" + facts.sectionsText) }
        if includeTerms, !facts.termsText.isEmpty { parts.append(facts.termsText) }
        if includeCitations, !facts.citations.text.isEmpty { parts.append(facts.citations.text) }
        if includeWriting {
            let text = facts.writing.text(sections: facts.sections)
            if !text.isEmpty { parts.append(text) }
        }
        if includeSearch, !searchSummary.isEmpty { parts.append(searchSummary) }
        return parts.joined(separator: "\n\n")
    }

    func addToPDF() {
        let text = noteText
        guard !text.isEmpty else { return }
        let target = url
        Task {
            do {
                let replaced = try await Task.detached(priority: .userInitiated) { try PDFAnnotator.setFactsNote(text, in: target) }.value
                hasNote = true
                showingAdd = false
                notice = replaced ? "Facts note on the first page updated." : "Facts note added to the first page."
                Log.write("\(notice) \(text.count) characters")
            } catch {
                notice = "Could not save: \(error.localizedDescription)"
                Log.write("Facts note failed: \(error.localizedDescription)")
            }
        }
    }
}

struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 400
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x + size.width > width, x > 0 {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: width, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x + size.width > bounds.maxX, x > bounds.minX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

struct FactsView: View {
    @ObservedObject var model: FactsModel

    var body: some View {
        Group {
            if let facts = model.facts {
                content(facts)
            } else if model.failed {
                Text("Marginalia could not read this PDF.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 8) {
                    ProgressView()
                    Text("Counting…").font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 540, minHeight: 600)
        .tint(.purple)
        .sheet(isPresented: $model.showingAdd) { addSheet }
    }

    private static let shades: [Color] = [
        Color(red: 0.93, green: 0.93, blue: 1.0),
        Color(red: 0.81, green: 0.80, blue: 0.96),
        Color(red: 0.69, green: 0.66, blue: 0.93),
        Color(red: 0.50, green: 0.47, blue: 0.87)
    ]

    private func isBackMatter(_ title: String) -> Bool {
        DocumentFacts.isBackMatter(title)
    }

    private func mapSections(_ facts: DocumentFacts) -> [FactsSection] {
        let top = facts.sections.filter { $0.level == 1 }
        return Array((top.isEmpty ? facts.sections : top).prefix(60))
    }

    private func documentMap(_ facts: DocumentFacts) -> some View {
        let items = mapSections(facts)
        let total = max(items.reduce(0) { $0 + $1.words }, 1)
        let ranked = items.filter { !isBackMatter($0.title) && $0.title != "Before the first section" }.map(\.words).sorted(by: >)
        func shade(_ s: FactsSection) -> Color {
            if isBackMatter(s.title) { return Color.gray.opacity(DocumentFacts.isReferences(s.title) ? 0.28 : 0.42) }
            if s.title == "Before the first section" { return Self.shades[0] }
            let rank = ranked.firstIndex(of: s.words) ?? ranked.count
            return rank == 0 ? Self.shades[3] : (rank <= ranked.count / 2 ? Self.shades[2] : Self.shades[1])
        }
        return VStack(alignment: .leading, spacing: 4) {
            GeometryReader { proxy in
                HStack(spacing: 0) {
                    ForEach(items) { section in
                        let width = proxy.size.width * CGFloat(section.words) / CGFloat(total)
                        let dark = shade(section) == Self.shades[3]
                        Button {
                            model.jump(to: section.firstPage)
                        } label: {
                            ZStack(alignment: .leading) {
                                Rectangle().fill(shade(section))
                                if width > 54 {
                                    Text(section.title.replacingOccurrences(of: "^(?:\\d+(?:\\.\\d+)*)\\.?\\s+", with: "", options: .regularExpression))
                                        .font(.system(size: 12))
                                        .lineLimit(1)
                                        .foregroundStyle(dark ? Color.white : Color(red: 0.15, green: 0.13, blue: 0.36))
                                        .padding(.horizontal, 6)
                                }
                            }
                            .frame(width: max(width, 1))
                        }
                        .buttonStyle(.plain)
                        .help("\(section.title): \(section.words.formatted()) words, from page \(section.firstPage). Click to open it.")
                    }
                }
            }
            .frame(height: 26)
            .clipShape(RoundedRectangle(cornerRadius: 7))
            HStack {
                Text("p. 1")
                Spacer()
                if items.contains(where: { isBackMatter($0.title) }) { Text("references and back matter in grey") }
                Spacer()
                Text("p. \(facts.pages)")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.system(size: 19, weight: .medium, design: .monospaced))
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 9)
        .background(Color.secondary.opacity(0.09), in: RoundedRectangle(cornerRadius: 9))
    }

    private func termColumn(_ label: String, _ items: [FactsTerm]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption).foregroundStyle(.secondary).padding(.bottom, 2)
            ForEach(items) { term in
                Button {
                    model.search(term: term)
                } label: {
                    HStack(spacing: 5) {
                        Text(term.term).lineLimit(1)
                        Text("\(term.count)").foregroundStyle(.secondary).monospacedDigit()
                    }
                    .font(.callout)
                }
                .buttonStyle(.plain)
                .help(term.variants.count > 1 ? "Counts " + term.variants.joined(separator: ", ") + ". Click to see where they appear." : "Click to see where it appears.")
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private func pageLink(_ first: Int, _ last: Int) -> some View {
        Button {
            model.jump(to: first)
        } label: {
            Text("p. \(first)\(last > first ? "–\(last)" : "")")
                .monospacedDigit()
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color(red: 0.50, green: 0.47, blue: 0.87))
        .help("Open page \(first) in your PDF reader")
    }

    private func content(_ facts: DocumentFacts) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(facts.name).font(.title3.weight(.semibold)).lineLimit(2)
                    Text("\(facts.pages) pages" + (facts.referenceEntries > 0 ? " · about \(facts.referenceEntries) references" : ""))
                        .font(.callout).foregroundStyle(.secondary)
                }
                Picker("", selection: $model.tab) {
                    Text("Overview").tag(0)
                    Text("Citations and writing").tag(1)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 320)
            }
            .padding([.horizontal, .top], 16)
            .padding(.bottom, 10)
            Divider()
            if model.tab == 0 {
                overviewTab(facts)
            } else {
                ScrollView {
                    citationsTab(facts)
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Divider()
            footer(facts)
        }
    }

    private func overviewTab(_ facts: DocumentFacts) -> some View {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        VStack(alignment: .leading, spacing: 10) {
                            if !facts.sections.isEmpty { documentMap(facts) }
                            HStack(spacing: 8) {
                                stat(facts.words.formatted(), "words")
                                if facts.referenceWords > 0 { stat((facts.words - facts.referenceWords).formatted(), "without refs") }
                                stat("\(facts.figures)", "figures")
                                stat("\(facts.tables)", "tables")
                            }
                        }
                        if !facts.sections.isEmpty {
                            VStack(alignment: .leading, spacing: 0) {
                                Divider().padding(.bottom, 6)
                                ForEach(facts.sections.prefix(400)) { section in
                                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                                        Button {
                                            model.jump(to: section.firstPage)
                                        } label: {
                                            Text(section.title)
                                                .lineLimit(2)
                                                .multilineTextAlignment(.leading)
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                        }
                                        .buttonStyle(.plain)
                                        .foregroundStyle(section.level == 1 ? Color.primary : Color.secondary)
                                        .padding(.leading, CGFloat(max(section.level - 1, 0)) * 16)
                                        .help("Open page \(section.firstPage) in your PDF reader")
                                        Text(section.words.formatted())
                                            .monospacedDigit()
                                            .frame(width: 64, alignment: .trailing)
                                        pageLink(section.firstPage, section.lastPage)
                                            .frame(width: 74, alignment: .trailing)
                                    }
                                    .font(.system(size: 14))
                                    .padding(.vertical, 4)
                                }
                                if facts.sections.count > 400 {
                                    Text("Showing the first 400 of \(facts.sections.count) sections.").font(.caption).foregroundStyle(.secondary)
                                }
                                Text(facts.sectionSource).font(.caption).foregroundStyle(.secondary).padding(.top, 6)
                            }
                        } else {
                            Text(facts.sectionSource).font(.caption).foregroundStyle(.secondary)
                        }
                        if !facts.terms.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(alignment: .top, spacing: 16) {
                                    termColumn("One word", Array(facts.terms.prefix(10)))
                                    termColumn("Two words", Array(facts.phrases.prefix(10)))
                                    termColumn("Three words", Array(facts.triples.prefix(10)))
                                }
                                Text("Forms of a word are counted together, such as nurse and nurses. Click a term to see where it appears.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                TextField("Count any word or phrase", text: $model.query)
                                    .textFieldStyle(.roundedBorder)
                                    .onSubmit { model.search() }
                                Button("Count") { model.search() }
                            }
                            if !model.result.isEmpty {
                                Text(model.result).font(.callout).textSelection(.enabled)
                            }
                            if !model.hits.isEmpty {
                                VStack(alignment: .leading, spacing: 5) {
                                    ForEach(model.hits) { hit in
                                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                                            pageLink(hit.page, hit.page)
                                                .frame(width: 48, alignment: .leading)
                                            Text(MessageBubble.render(hit.snippet))
                                                .font(.callout)
                                                .foregroundStyle(.secondary)
                                                .fixedSize(horizontal: false, vertical: true)
                                        }
                                    }
                                    if model.hits.count >= 200 {
                                        Text("Showing the first 200.").font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                .padding(10)
                                .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 9))
                            }
                        }
                        .id("search")
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: model.result) { _, value in
                    if !value.isEmpty { withAnimation { proxy.scrollTo("search", anchor: .top) } }
                }
            }
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary)
    }

    private func citedColumn(_ label: String, _ items: [CitedItem]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            caption(label).padding(.bottom, 2)
            ForEach(items) { item in
                HStack(spacing: 6) {
                    Text(item.name).lineLimit(1)
                    Spacer(minLength: 4)
                    Text("\(item.count)").foregroundStyle(.secondary).monospacedDigit()
                }
                .font(.callout)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private func yearsView(_ c: CitationFacts) -> some View {
        let peak = max(c.decades.map(\.count).max() ?? 1, 1)
        return VStack(alignment: .leading, spacing: 4) {
            caption("Reference years").padding(.bottom, 2)
            HStack(alignment: .bottom, spacing: 5) {
                ForEach(c.decades) { decade in
                    VStack(spacing: 3) {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(decade.count == peak ? Self.shades[3] : (decade.count * 2 >= peak ? Self.shades[2] : Self.shades[1]))
                            .frame(width: 30, height: max(3, 70 * CGFloat(decade.count) / CGFloat(peak)))
                        Text(decade.label).font(.system(size: 10)).foregroundStyle(.secondary).fixedSize()
                    }
                    .frame(width: 34)
                    .help("\(decade.label): \(decade.count) reference\(decade.count == 1 ? "" : "s")")
                }
            }
            .frame(height: 90, alignment: .bottom)
            if let oldest = c.oldest, let newest = c.newest, let median = c.median {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(String(oldest)) to \(String(newest)) · middle year \(String(median))")
                    Text("\(c.share(within: 5))% from \(String(c.paperYear - 5)) to \(String(c.paperYear))")
                    Text("\(c.share(within: 10))% from \(String(c.paperYear - 10)) to \(String(c.paperYear))")
                    Text("Counted from the paper’s year, \(String(c.paperYear)).").foregroundStyle(.tertiary)
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private func citationsTab(_ facts: DocumentFacts) -> some View {
        let c = facts.citations
        let w = facts.writing
        VStack(alignment: .leading, spacing: 20) {
            if c.skipped || w.skipped {
                Text("This PDF is too long for citations and sentences to be counted.").font(.callout).foregroundStyle(.secondary)
            } else {
                HStack(alignment: .top, spacing: 24) {
                    VStack(alignment: .leading, spacing: 6) {
                        caption("Most cited")
                        if !c.works.isEmpty {
                            HStack(alignment: .top, spacing: 16) {
                                citedColumn("works", c.works)
                                citedColumn("authors", c.authors)
                            }
                            caption("About \(c.total) citations in the text, in author and year form.")
                        } else if c.numbered >= 10 {
                            Text("This paper uses numbered citations, such as [12], which Marginalia does not read yet.").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        } else {
                            Text("No author and year citations were found.").font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    if !c.years.isEmpty {
                        yearsView(c)
                    } else {
                        VStack(alignment: .leading, spacing: 6) {
                            caption("Reference years")
                            Text("No reference list with years was found.").font(.callout).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                }
                Divider()
                if w.sentences == 0 {
                    Text("No sentences could be read from this PDF.").font(.callout).foregroundStyle(.secondary)
                } else {
                    HStack(spacing: 8) {
                        stat(String(format: "%.0f", w.average), "average sentence")
                        stat("\(w.median)", "middle sentence")
                        stat("\(w.overForty)%", "over 40 words")
                    }
                    if !w.perSection.isEmpty {
                        VStack(alignment: .leading, spacing: 0) {
                            HStack {
                                caption("Sentence length by section")
                                Spacer()
                                caption("average · over 40").frame(width: 130, alignment: .trailing)
                                Spacer().frame(width: 74)
                            }
                            .padding(.bottom, 4)
                            ForEach(Array(facts.sections.prefix(400).enumerated()), id: \.element.id) { index, section in
                                if !isBackMatter(section.title) {
                                    let data = index < w.perSection.count ? w.perSection[index] : nil
                                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                                        Button {
                                            model.jump(to: section.firstPage)
                                        } label: {
                                            Text(section.title)
                                                .lineLimit(2)
                                                .multilineTextAlignment(.leading)
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                        }
                                        .buttonStyle(.plain)
                                        .foregroundStyle(section.level == 1 ? Color.primary : Color.secondary)
                                        .padding(.leading, CGFloat(max(section.level - 1, 0)) * 16)
                                        Group {
                                            if let data, data.sentences >= 3 {
                                                Text("\(String(format: "%.0f", data.average)) · \(data.overForty)%")
                                            } else {
                                                Text("–").foregroundStyle(.secondary)
                                            }
                                        }
                                        .monospacedDigit()
                                        .frame(width: 130, alignment: .trailing)
                                        pageLink(section.firstPage, section.lastPage)
                                            .frame(width: 74, alignment: .trailing)
                                    }
                                    .font(.system(size: 14))
                                    .padding(.vertical, 4)
                                }
                            }
                        }
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        caption("Ten longest sentences")
                        ForEach(w.longest) { sentence in
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Text("\(sentence.words)")
                                    .font(.system(size: 13, design: .monospaced))
                                    .frame(width: 34, alignment: .leading)
                                Button {
                                    model.jump(to: sentence.page)
                                } label: {
                                    Text(sentence.opening)
                                        .lineLimit(1)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(.secondary)
                                .help(sentence.text)
                                pageLink(sentence.page, sentence.page)
                                    .frame(width: 56, alignment: .trailing)
                            }
                            .font(.callout)
                        }
                        caption("The number is the word count. Point at a sentence to read it whole. Tables, captions and the reference list are left out, but a sentence may now and then be cut or joined in the wrong place.")
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private func footer(_ facts: DocumentFacts) -> some View {
            HStack(spacing: 8) {
                Text(model.notice.isEmpty ? "Counted by Marginalia, not by AI. Click a section, a page or the strip to open it." : model.notice)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Copy all") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(facts.summaryText, forType: .string)
                }
                Button(model.hasNote ? "Update in PDF…" : "Add to PDF…") {
                    model.includeSearch = !model.result.isEmpty && model.includeSearch
                    model.showingAdd = true
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(12)
    }

    private var citationsEmpty: Bool { model.facts?.citations.text.isEmpty ?? true }
    private var writingEmpty: Bool { (model.facts?.writing.sentences ?? 0) == 0 }

    private var addSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(model.hasNote ? "Update the facts note on the first page" : "Add the facts to the first page")
                .font(.headline)
            Text(model.hasNote ? "The old facts note will be replaced by this one." : "They are saved as a purple note at the top right of page 1. You can update it later.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Toggle("Pages, words, figures, tables and references", isOn: $model.includeOverview)
            Toggle("Sections with word counts", isOn: $model.includeSections)
            Toggle("Most-used terms and phrases", isOn: $model.includeTerms)
            Toggle("Most-cited works and reference years", isOn: $model.includeCitations)
                .disabled(citationsEmpty)
            Toggle("Sentence length and the longest sentences", isOn: $model.includeWriting)
                .disabled(writingEmpty)
            Toggle(model.result.isEmpty ? "Last count (count a word first)" : "Last count: \(model.query)", isOn: $model.includeSearch)
                .disabled(model.result.isEmpty)
            ScrollView {
                Text(model.noteText.isEmpty ? "Choose at least one part." : model.noteText)
                    .font(.caption)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .frame(height: 180)
            .padding(8)
            .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
            HStack {
                Spacer()
                Button("Cancel") { model.showingAdd = false }
                    .keyboardShortcut(.cancelAction)
                Button(model.hasNote ? "Update note" : "Add note") { model.addToPDF() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(model.noteText.isEmpty)
            }
        }
        .padding(16)
        .frame(width: 480)
        .tint(.purple)
    }
}

@MainActor
enum FactsWindows {
    private static var open: [NSWindow] = []

    static func show(url: URL) {
        if let existing = open.first(where: { $0.representedURL == url }) {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 720), styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        window.title = "Facts — " + url.deletingPathExtension().lastPathComponent
        window.representedURL = url
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: FactsView(model: FactsModel(url: url)))
        window.level = (UserDefaults.standard.object(forKey: SettingsKeys.alwaysOnTop) as? Bool ?? true) ? .floating : .normal
        window.center()
        open.append(window)
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { note in
            MainActor.assumeIsolated {
                open.removeAll { $0 === note.object as? NSWindow }
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        CloudFloat.open(window)
    }
}
