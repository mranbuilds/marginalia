import Foundation
import NaturalLanguage

struct CitedItem: Identifiable {
    var id: String { name }
    let name: String
    let count: Int
}

struct DecadeCount: Identifiable {
    var id: String { label }
    let label: String
    let count: Int
}

struct CitationFacts {
    var works: [CitedItem] = []
    var authors: [CitedItem] = []
    var total = 0
    var numbered = 0
    var paperYear = 0
    var years: [Int] = []
    var decades: [DecadeCount] = []
    var skipped = false

    var oldest: Int? { years.min() }
    var newest: Int? { years.max() }
    var median: Int? { years.isEmpty ? nil : years.sorted()[years.count / 2] }

    func share(within span: Int) -> Int {
        guard !years.isEmpty else { return 0 }
        let recent = years.filter { $0 >= paperYear - span && $0 <= paperYear + 1 }.count
        return Int((Double(recent) / Double(years.count) * 100).rounded())
    }

    var text: String {
        var lines: [String] = []
        if !works.isEmpty {
            lines.append("Most-cited works: " + works.map { "\($0.name) (\($0.count))" }.joined(separator: ", "))
            lines.append("Most-cited authors: " + authors.map { "\($0.name) (\($0.count))" }.joined(separator: ", "))
        }
        if let oldest, let newest, let median {
            lines.append("Reference years: \(oldest) to \(newest), middle year \(median). \(share(within: 5))% from \(paperYear - 5) to \(paperYear) and \(share(within: 10))% from \(paperYear - 10) to \(paperYear), counting from the paper’s year, \(paperYear).")
        }
        return lines.joined(separator: "\n")
    }
}

struct SectionWriting {
    let sentences: Int
    let average: Double
    let overForty: Int
}

struct LongSentence: Identifiable {
    let id = UUID()
    let words: Int
    let page: Int
    let text: String

    var opening: String {
        let parts = text.split(separator: " ")
        return parts.count > 12 ? parts.prefix(12).joined(separator: " ") + "…" : text
    }
}

struct WritingFacts {
    var sentences = 0
    var average = 0.0
    var median = 0
    var overForty = 0
    var longest: [LongSentence] = []
    var perSection: [SectionWriting?] = []
    var skipped = false

    func text(sections: [FactsSection]) -> String {
        guard sentences > 0 else { return "" }
        var lines = ["Sentences: \(sentences), average \(String(format: "%.0f", average)) words, middle \(median) words, \(overForty)% over 40 words."]
        let body = sections.filter { !DocumentFacts.isBackMatter($0.title) }
        let level = body.filter { $0.level == 1 }.count >= 2 ? 1 : 2
        let parts = sections.enumerated().compactMap { index, section -> String? in
            guard section.level == level, !DocumentFacts.isBackMatter(section.title), index < perSection.count, let w = perSection[index], w.sentences >= 3 else { return nil }
            return "\(section.title) \(String(format: "%.0f", w.average)) (\(w.overForty)% over 40)"
        }
        if !parts.isEmpty { lines.append("Average sentence length by section: " + parts.joined(separator: "; ")) }
        if !longest.isEmpty {
            lines.append("Longest sentences:\n" + longest.map { "\($0.words) words, p. \($0.page): \($0.opening)" }.joined(separator: "\n"))
        }
        return lines.joined(separator: "\n")
    }
}

enum FactsAnalysis {
    static let particles = "(?:(?:van|von|de|der|den|du|da|di|la|le|del|dos|ten|ter|Van|Von|De|Du|Da|Di|La|Le|Del|Ten)\\s+){0,2}"
    static let surname = particles + "[A-Z][\\p{L}'’\\-]+"
    static let notNames: Set<String> = ["See", "For", "As", "In", "The", "Also", "And", "But", "Table", "Tables", "Figure", "Figures", "Fig", "Section", "Appendix", "Chapter", "Note", "Notes", "Vol", "No", "Study", "Studies", "Phase", "Round", "Wave", "Interview", "Year", "Years", "Since", "From", "Until", "Before", "After", "During", "Between", "Around", "About", "Approximately", "Circa", "Spring", "Summer", "Fall", "Autumn", "Winter", "January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December", "Jan", "Feb", "Mar", "Apr", "Jun", "Jul", "Aug", "Sep", "Sept", "Oct", "Nov", "Dec", "Q", "N", "Eq", "Equation", "Model", "Data", "Sample", "Survey", "Version", "Retrieved", "Accessed", "Published", "Copyright", "Received", "Accepted", "Revised", "Online", "Issue", "Edition", "Ed", "Eds", "Reprinted", "Originally", "Cited", "Quoted", "Emphasis", "Original", "Translated", "Updated", "Last", "First", "Penguin", "Press", "University", "Random", "House", "Books", "Publishing", "Publishers", "Norton", "Knopf", "Vintage", "Routledge", "Wiley", "Springer", "Elsevier", "Oxford", "Cambridge", "Harvard", "Yale", "Princeton", "Chicago", "London", "Boston", "Giroux", "Straus", "Farrar", "Windus", "Chatto", "Liveright", "This", "That", "These", "Those", "Our", "We", "It", "Its", "Both", "Each", "All", "Some", "Most", "Many", "Other", "Others", "Recent", "Prior", "Early", "Later", "Earlier"]

    static func regex(_ pattern: String, _ options: NSRegularExpression.Options = []) -> NSRegularExpression? {
        try? NSRegularExpression(pattern: pattern, options: options)
    }

    static func names(from raw: String) -> (names: [String], etAl: Bool)? {
        var text = raw.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "’", with: "'")
            .trimmingCharacters(in: CharacterSet(charactersIn: " ,"))
        text = text.replacingOccurrences(of: "'s?$", with: "", options: .regularExpression)
        var etAl = false
        if let range = text.range(of: ",? ?et al\\.?,?$", options: .regularExpression) {
            etAl = true
            text.removeSubrange(range)
        }
        text = text.replacingOccurrences(of: ",? (?:and|&) |&", with: ",", options: .regularExpression)
        let parts = text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !parts.isEmpty, parts.count <= 8 else { return nil }
        let check = "^" + particles + "[A-Z][\\p{L}'\\-]+(?: [A-Z][\\p{L}'\\-]+)?$"
        for part in parts {
            guard part.range(of: check, options: .regularExpression) != nil else { return nil }
            for word in part.split(separator: " ") where notNames.contains(String(word)) { return nil }
            guard part.count >= 2, part.count <= 40 else { return nil }
        }
        return (parts, etAl)
    }

    static func citations(body: String, references: String, firstPage: String, created: Date?) -> CitationFacts {
        var facts = CitationFacts()
        let currentYear = Calendar.current.component(.year, from: Date())
        let yearFinder = regex("(?<!\\d)((?:1[6-9]|20)\\d{2})(?!\\d)")

        if !references.isEmpty, let start = regex("^\\s*" + particles + "[A-Z][\\p{L}'’\\-]+(?: [A-Z][\\p{L}'’\\-]+)?,\\s+[A-Z]", [.anchorsMatchLines]), let yearFinder {
            let ns = references as NSString
            let starts = start.matches(in: references, range: NSRange(location: 0, length: ns.length)).map(\.range.location)
            for (i, s) in starts.enumerated() {
                let end = i + 1 < starts.count ? starts[i + 1] : ns.length
                let window = NSRange(location: s, length: min(end - s, 300))
                if let match = yearFinder.firstMatch(in: references, range: window), let year = Int(ns.substring(with: match.range(at: 1))), year <= currentYear + 1 {
                    facts.years.append(year)
                }
            }
        }

        var firstPageYears: [Int] = []
        if let yearFinder {
            let ns = firstPage as NSString
            for match in yearFinder.matches(in: firstPage, range: NSRange(location: 0, length: ns.length)) {
                if let year = Int(ns.substring(with: match.range(at: 1))), year >= 1900, year <= currentYear { firstPageYears.append(year) }
            }
        }
        let newestReference = facts.years.max() ?? 0
        if let top = firstPageYears.max() {
            facts.paperYear = max(top, newestReference)
        } else {
            let made = created.map { Calendar.current.component(.year, from: $0) } ?? currentYear
            facts.paperYear = max(min(made, currentYear), newestReference)
        }

        if !facts.years.isEmpty {
            var byDecade: [Int: Int] = [:]
            for year in facts.years { byDecade[year / 10 * 10, default: 0] += 1 }
            var decades = byDecade.keys.sorted()
            var earlier = 0
            var cutoff = 0
            if decades.count > 7 {
                cutoff = decades[decades.count - 7]
                earlier = decades.filter { $0 < cutoff }.reduce(0) { $0 + (byDecade[$1] ?? 0) }
                decades = decades.filter { $0 >= cutoff }
            }
            if earlier > 0 { facts.decades.append(DecadeCount(label: "earlier", count: earlier)) }
            if let first = decades.first, let last = decades.last {
                for decade in stride(from: first, through: last, by: 10) {
                    facts.decades.append(DecadeCount(label: "\(decade)s", count: byDecade[decade] ?? 0))
                }
            }
        }

        let flat = body.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        let ns = flat as NSString
        let all = NSRange(location: 0, length: ns.length)
        var workCounts: [String: Int] = [:]
        var workForms: [String: [String: Int]] = [:]
        var authorCounts: [String: Int] = [:]

        func record(_ names: [String], etAl: Bool, years: [String]) {
            guard let first = names.first, !years.isEmpty else { return }
            let form: String
            if names.count == 2 && !etAl {
                form = names[0] + " & " + names[1]
            } else if names.count > 2 || etAl {
                form = first + " et al."
            } else {
                form = first
            }
            for year in years {
                let key = first.lowercased() + "|" + year.lowercased()
                workCounts[key, default: 0] += 1
                workForms[key, default: [:]][form + " " + year, default: 0] += 1
                for name in names { authorCounts[name, default: 0] += 1 }
                facts.total += 1
            }
        }

        let yearToken = regex("(?<![\\d\\p{L}])((?:1[6-9]|20)\\d{2}[a-z]?)(?![\\d\\p{L}])")
        let prefixes = "^\\s*(?:(?:e\\.g\\.|i\\.e\\.|see also|see|cf\\.|for example|for instance|for a review|for reviews|for an overview|also|but see|as in|such as|reviewed by|reviewed in|following|compare|including|and)[,:]?\\s+)+"

        func parse(_ piece: String) {
            var rest = piece.replacingOccurrences(of: prefixes, with: "", options: [.regularExpression, .caseInsensitive])
            var rounds = 0
            while rounds < 6, let yearToken {
                rounds += 1
                let local = rest as NSString
                let matches = yearToken.matches(in: rest, range: NSRange(location: 0, length: local.length))
                guard let first = matches.first else { return }
                let authorPart = local.substring(to: first.range.location)
                var years: [String] = []
                var end = first.range.location
                for (i, match) in matches.enumerated() {
                    if i > 0 {
                        let gap = local.substring(with: NSRange(location: end, length: match.range.location - end)).trimmingCharacters(in: .whitespaces)
                        if gap == "/" {
                            end = match.range.location + match.range.length
                            continue
                        }
                        guard gap == "," || gap.isEmpty else { break }
                    }
                    years.append(local.substring(with: match.range(at: 1)))
                    end = match.range.location + match.range.length
                }
                if let parsed = names(from: authorPart) { record(parsed.names, etAl: parsed.etAl, years: years) }
                let remainder = local.substring(from: end)
                guard let comma = remainder.range(of: "^\\s*,\\s*(?=" + surname + ")", options: .regularExpression) else { return }
                rest = String(remainder[comma.upperBound...])
            }
        }

        if let bracket = regex("\\(([^()]{4,600})\\)") {
            for match in bracket.matches(in: flat, range: all) {
                let inside = ns.substring(with: match.range(at: 1))
                guard inside.range(of: "(?:1[6-9]|20)\\d{2}", options: .regularExpression) != nil else { continue }
                for piece in inside.components(separatedBy: ";") { parse(piece) }
            }
        }

        let name = surname
        let narrative = "(?<![\\p{L}])(" + name + "(?:(?:,\\s+" + name + ")*,?\\s+(?:and|&)\\s+" + name + "|\\s+et\\s+al\\.?)?)(?:['’]s?)?\\s*\\(((?:1[6-9]|20)\\d{2}[a-z]?(?:\\s*[,/]\\s*(?:1[6-9]|20)\\d{2}[a-z]?)*)\\s*[,;)]"
        if let pattern = regex(narrative) {
            for match in pattern.matches(in: flat, range: all) {
                let who = ns.substring(with: match.range(at: 1))
                let when = ns.substring(with: match.range(at: 2))
                guard let parsed = names(from: who) else { continue }
                var years: [String] = []
                for part in when.components(separatedBy: ",") {
                    let year = part.components(separatedBy: "/").first?.trimmingCharacters(in: .whitespaces) ?? ""
                    if !year.isEmpty { years.append(year) }
                }
                record(parsed.names, etAl: parsed.etAl, years: years)
            }
        }

        if let numbered = regex("\\[\\d{1,3}(?:\\s*[,–\\-]\\s*\\d{1,3})*\\]") {
            facts.numbered = numbered.numberOfMatches(in: flat, range: all)
        }

        facts.works = workCounts.filter { $0.value >= 2 }.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
            .prefix(10)
            .map { key, value in
                let form = (workForms[key] ?? [:]).max { $0.value < $1.value }?.key ?? key
                return CitedItem(name: form, count: value)
            }
        if facts.works.count < 3 { facts.works = [] }
        facts.authors = facts.works.isEmpty ? [] : authorCounts.filter { $0.value >= 2 }.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
            .prefix(10)
            .map { CitedItem(name: $0.key, count: $0.value) }
        return facts
    }

    static func writing(full: String, sections: [FactsSection], ranges: [NSRange], backMatter: [Bool], repeated: Set<String>, page: (Int) -> Int) -> WritingFacts {
        var facts = WritingFacts()
        let nsFull = full as NSString
        let cleaned = NSMutableString(string: full)

        struct Line {
            let range: NSRange
            let text: String
            let removed: Bool
        }
        var lines: [Line] = []
        var cursor = 0
        let total = nsFull.length
        while cursor < total {
            let lineRange = nsFull.lineRange(for: NSRange(location: cursor, length: 0))
            var contentLength = lineRange.length
            while contentLength > 0 {
                let c = nsFull.character(at: lineRange.location + contentLength - 1)
                if c == 10 || c == 13 { contentLength -= 1 } else { break }
            }
            let content = NSRange(location: lineRange.location, length: contentLength)
            let text = nsFull.substring(with: content).trimmingCharacters(in: .whitespaces)
            let key = text.replacingOccurrences(of: "\\d+", with: "#", options: .regularExpression).lowercased()
            let hasLetters = text.unicodeScalars.contains { CharacterSet.letters.contains($0) }
            let removed = text.isEmpty || !hasLetters || repeated.contains(key)
            lines.append(Line(range: content, text: text, removed: removed))
            cursor = lineRange.location + max(lineRange.length, 1)
        }

        let lengths = lines.filter { !$0.removed && $0.text.split(separator: " ").count >= 3 }.map { $0.text.count }.sorted()
        let typical = lengths.isEmpty ? 60 : lengths[lengths.count / 2]
        let short = Int(Double(typical) * 0.55)
        let abbreviation = regex("(?:\\bet al|\\be\\.g|\\bi\\.e|\\bcf|\\bpp|\\bvs|\\bFig|\\bNo|\\bVol|\\bEq|\\bDr|\\bMr|\\bMs|\\bMrs|\\bSt|\\bca|\\bapprox|\\bp)\\.$")

        for (i, line) in lines.enumerated() {
            if line.removed {
                if line.range.length > 0 {
                    cleaned.replaceCharacters(in: line.range, with: String(repeating: " ", count: line.range.length))
                }
                continue
            }
            guard let j = lines[(i + 1)...].firstIndex(where: { !$0.removed }) else { continue }
            let text = line.text
            let ns = text as NSString
            let endsSentence = text.range(of: "[.?!][\"”’)\\]]*\\d{0,3}$", options: .regularExpression) != nil
            let abbreviated = abbreviation?.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) != nil
            let join = (!endsSentence || abbreviated) && text.count >= short
            guard join else { continue }
            let gapStart = line.range.location + line.range.length
            let gapEnd = lines[j].range.location
            if gapEnd > gapStart {
                for offset in gapStart..<gapEnd {
                    let c = cleaned.character(at: offset)
                    if c == 10 || c == 13 { cleaned.replaceCharacters(in: NSRange(location: offset, length: 1), with: " ") }
                }
            }
        }

        let protect = "(?:\\bet al\\.|\\be\\.g\\.|\\bi\\.e\\.|\\bcf\\.|\\bpp\\.|\\bvs\\.|\\bFigs?\\.|\\bNo\\.|\\bVol\\.|\\bEq\\.|\\bDr\\.|\\bMr\\.|\\bMs\\.|\\bMrs\\.|\\bSt\\.|\\bca\\.|\\bapprox\\.|\\bp\\.(?= ?\\d)|\\bU\\.S\\.|(?<![\\p{L}])[A-Z]\\.(?= ?[A-Z][\\p{L}]))"
        if let protector = regex(protect) {
            let snapshot = cleaned.copy() as! NSString
            for match in protector.matches(in: snapshot as String, range: NSRange(location: 0, length: snapshot.length)) {
                for offset in match.range.location..<(match.range.location + match.range.length) where cleaned.character(at: offset) == 46 {
                    cleaned.replaceCharacters(in: NSRange(location: offset, length: 1), with: "\u{2219}")
                }
            }
        }

        let source = cleaned as String
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = source
        tokenizer.setLanguage(.english)
        let caption = regex("^(?:Figure|Fig\\.|FIGURE|Table|TABLE|Exhibit)\\s+\\d")
        let ending = regex("[.?!][\"”’)\\]]*\\d{0,3}$")
        var found: [(offset: Int, words: Int, text: String)] = []
        tokenizer.enumerateTokens(in: source.startIndex..<source.endIndex) { range, _ in
            let r = NSRange(range, in: source)
            let text = PDFAnnotator.flatten(nsFull.substring(with: r))
            let ns = text as NSString
            let whole = NSRange(location: 0, length: ns.length)
            guard ns.length >= 15, ns.length <= 1500 else { return true }
            guard let firstScalar = text.unicodeScalars.first, CharacterSet.letters.contains(firstScalar) || "\"“‘'(".unicodeScalars.contains(firstScalar) else { return true }
            guard let firstLetter = text.unicodeScalars.first(where: { CharacterSet.letters.contains($0) }), CharacterSet.uppercaseLetters.contains(firstLetter) else { return true }
            guard ending?.firstMatch(in: text, range: whole) != nil else { return true }
            guard caption?.firstMatch(in: text, range: whole) == nil else { return true }
            let lower = text.lowercased()
            guard !lower.contains("http"), !lower.contains("doi.org"), !lower.contains("doi:") else { return true }
            let tokens = text.split(separator: " ")
            let wordy = tokens.filter { $0.unicodeScalars.contains { CharacterSet.letters.contains($0) } }.count
            guard Double(wordy) / Double(max(tokens.count, 1)) >= 0.75 else { return true }
            let words = DocumentFacts.countWords(text)
            guard words >= 4, words <= 120 else { return true }
            found.append((r.location, words, text))
            return true
        }

        func isBack(_ offset: Int) -> Bool {
            for (index, range) in ranges.enumerated() where backMatter[index] && sections[index].level == 1 {
                if offset >= range.location && offset < range.location + range.length { return true }
            }
            return false
        }
        let kept = found.filter { !isBack($0.offset) }
        guard !kept.isEmpty else { return facts }
        facts.sentences = kept.count
        facts.average = Double(kept.reduce(0) { $0 + $1.words }) / Double(kept.count)
        facts.median = kept.map(\.words).sorted()[kept.count / 2]
        facts.overForty = Int((Double(kept.filter { $0.words > 40 }.count) / Double(kept.count) * 100).rounded())
        facts.longest = kept.sorted { $0.words > $1.words }.prefix(10).map { LongSentence(words: $0.words, page: page($0.offset) + 1, text: $0.text) }

        let offsets = found.map(\.offset)
        func lowerBound(_ value: Int) -> Int {
            var low = 0, high = offsets.count
            while low < high {
                let mid = (low + high) / 2
                if offsets[mid] < value { low = mid + 1 } else { high = mid }
            }
            return low
        }
        facts.perSection = ranges.map { range in
            let from = lowerBound(range.location)
            let to = lowerBound(range.location + range.length)
            guard to > from else { return nil }
            let slice = found[from..<to]
            let count = slice.count
            let average = Double(slice.reduce(0) { $0 + $1.words }) / Double(count)
            let over = Int((Double(slice.filter { $0.words > 40 }.count) / Double(count) * 100).rounded())
            return SectionWriting(sentences: count, average: average, overForty: over)
        }
        return facts
    }
}
