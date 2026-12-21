import Foundation

/// Checks every number in the model's prose against what the app read. A sentence that
/// can't be confirmed is dropped, never corrected.
enum AnswerVerifier {
    struct Quantity {
        enum Kind { case money, percent, other, any }
        var value: Decimal
        var kind: Kind
        var subjects: [String] = []
        var isDetail = false
        var isChange = false
        var span: LedgerDaySpan?
        /// For a change, the period it ended up in.
        var changedIn: LedgerDaySpan?
    }

    static func confirms(_ prose: String, evidence: [ToolEvidence]) -> Bool { problem(prose, evidence: evidence) == nil }

    /// The first claim that can't be confirmed, in words a model can act on. Nil when everything checks out.
    static func problem(_ prose: String, evidence: [ToolEvidence], rows: [LedgerResult.Row] = [], context extra: String = "") -> String? {
        let quantities = evidence.flatMap { item in
            let latest = item.tool == .compareSpending ? item.figures.first { !$0.isChange && $0.span != nil }?.span : nil
            return item.allFigures.map { ($0, latest) }
        }.map { figure, latest in
            let kind: Quantity.Kind = switch figure.unit {
            case .money: .money
            case .percent: .percent
            default: .other
            }
            return Quantity(value: figure.value, kind: kind, subjects: figure.subjects, isDetail: figure.isDetail, isChange: figure.isChange, span: figure.span,
                            changedIn: figure.isChange ? latest : nil)
        }
        let context = evidence.flatMap { [$0.headline, $0.period, $0.asOf] + $0.notes + $0.figures.map(\.label) }.joined(separator: "\n")
        let (cells, words) = recorded(rows)
        let today = evidence.compactMap { day($0.asOf) }.max()
        return problem(prose, quantities: quantities + cells, context: [context, extra, words.joined(separator: "\n")].joined(separator: "\n"),
                       names: evidence.flatMap { $0.allFigures.flatMap(\.subjects) } + words, today: today)
    }

    static func confirms(_ prose: String, rows: [LedgerResult.Row], context: String) -> Bool {
        let (quantities, names) = recorded(rows)
        return problem(prose, quantities: quantities, context: context + "\n" + names.joined(separator: "\n"), names: names, today: nil) == nil
    }

    private static func recorded(_ rows: [LedgerResult.Row]) -> ([Quantity], [String]) {
        guard !rows.isEmpty else { return ([], []) }
        var quantities: [Quantity] = [Quantity(value: Decimal(rows.count), kind: .other)]
        var names: [String] = []
        var columns: [String: [Decimal]] = [:]
        for row in rows {
            let words = row.values.compactMap { $0 }.filter { number($0) == nil && $0.count > 2 }
            names += words
            for (column, cell) in row {
                guard let cell, let value = number(cell) else { continue }
                quantities.append(Quantity(value: value, kind: .any, subjects: rows.count > 1 ? words : []))
                columns[column, default: []].append(value)
            }
        }
        // The one calculation a summary may make is the gap between two totals in the same column.
        for values in columns.values {
            let distinct = Set(values)
            if distinct.count == 2, let high = distinct.max(), let low = distinct.min() {
                quantities.append(Quantity(value: high - low, kind: .any))
            }
        }
        return (quantities, names)
    }

    /// True when prose has numbers and every one is already in the result above it.
    static func repeats(_ prose: String, of headline: String) -> Bool {
        func numbers(_ text: String) -> Set<String> {
            var found: Set<String> = []
            var rest = text[...]
            while let range = rest.range(of: #"\d[\d,]*(\.\d+)?"#, options: .regularExpression) {
                found.insert(rest[range].trimmingCharacters(in: CharacterSet(charactersIn: ",")))
                rest = rest[range.upperBound...]
            }
            return found
        }
        let claimed = numbers(prose)
        return !claimed.isEmpty && claimed.isSubset(of: numbers(headline))
    }

    /// Whether the text gives this figure's value anywhere.
    static func states(_ prose: String, _ figure: ToolFigure) -> Bool {
        let kind: Quantity.Kind = switch figure.unit { case .money: .money; case .percent: .percent; default: .other }
        var text = prose
        for (word, value) in spelled { text = text.replacingOccurrences(of: "\\b\(word)\\b", with: "\(value)", options: .regularExpression) }
        let quantity = Quantity(value: figure.value, kind: kind)
        return clauses(text).contains { clause in (claims(in: clause) ?? []).contains { var claim = $0; claim.isNegative = false; return claim.matches(quantity) } }
    }

    /// Records show what changed. A reason the ledger can't show is dropped.
    static func claimsCause(_ prose: String) -> Bool {
        matches(prose.lowercased(), #"\b(because|due to|owing to|caused?|thanks to|likely|probably|perhaps|maybe|might|suggests?|suggesting|indicates?|implies|seems?)\b"#)
    }

    private static func number(_ text: String) -> Decimal? {
        guard text.range(of: #"^-?\d+(\.\d+)?$"#, options: .regularExpression) != nil else { return nil }
        return Decimal(string: text, locale: Locale(identifier: "en_US_POSIX"))
    }

    // MARK: Parsing

    private static let spelled: [String: Int] = [
        "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10,
        "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14, "fifteen": 15, "sixteen": 16, "seventeen": 17,
        "eighteen": 18, "nineteen": 19, "twenty": 20, "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60,
        "seventy": 70, "eighty": 80, "ninety": 90
    ]
    private static let vague = #"\b(half|halved|double|doubled|twice|triple|tripled|dozen|hundred|thousand|million|billion|hundreds|thousands|millions)\b"#
    private static let months = "jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|aug(?:ust)?|sept?(?:ember)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?"
    private static let increases = #"\b(up|rose|risen|increase|increased|higher|more|grew|grown|climbed)\b"#
    private static let decreases = #"\b(down|fell|fallen|decrease|decreased|lower|less|dropped|declined|shrank)\b"#

    /// Words that pick out one end of a ranking, so “the lowest was” can't be given another month's amount.
    private static let ranks = Set(FinancialToolRunner.highest + FinancialToolRunner.lowest)
    /// “Above your usual”, “more than you usually spend” and “is about normal” compare an amount with the usual one.
    private static let reference = #"\b(above|over|below|under|than|beyond|against|from)( what('s| is))? (your |the |a |an |my )?(usual|average|normal|typical)\b"#
        + #"|\b(above|over|below|than|from|like) (what )?you (usually|normally|typically)\b|\b(is|was|isn't|wasn't|looks|not)( (not|about|pretty|fairly|quite|close to|near|exactly))* (usual|average|normal|typical)\b"#
    private static let changeWords = #"\b(up|down|rose|rises?|risen|fell|falls?|fallen|more|less|higher|lower|above|below|extra|increased?|decreased?|differences?|different|changed?|changes|gap|jump\w*|drop\w*|grew|grown|climb\w*|declin\w*|than|swing|saved|saving|savings|average|usual)\b"#
    private static let usual = #"\b(average|averaged|usual|usually|typical|typically|normal|normally)\b"#
    /// “As of November” dates the reading, not the amount.
    private static let cutoff = #"\b(as of|since|through|until|till|by|before|after)( the)?( end of| start of)?\s*$"#

    private static func problem(_ prose: String, quantities: [Quantity], context: String, names: [String], today: LedgerDay?) -> String? {
        func plain(_ text: String) -> String { text.lowercased().replacingOccurrences(of: "’", with: "'") }
        var text = plain(prose)
        let context = plain(context)
        // A merchant called “Save $500 Now” or “Five Guys & Co” is a name. Its digits and punctuation are not claims.
        var tokens: [String: String] = [:]
        for name in Set(names.map(plain)).filter(isAwkward).sorted(by: { ($1.count, $0) < ($0.count, $1) }) {
            let token = "zqn" + letters(tokens.count) + "z"
            tokens[name] = token
            text = text.replacingOccurrences(of: "(?<![a-z0-9])\(NSRegularExpression.escapedPattern(for: name))(?![a-z0-9])", with: token, options: .regularExpression)
        }
        let quantities = quantities.map { quantity in
            var copy = quantity
            copy.subjects = quantity.subjects.map { tokens[plain($0)] ?? plain($0) }
            return copy
        }
        if let range = text.range(of: vague, options: .regularExpression) { return "“\(text[range])” is not an exact figure." }
        for (word, value) in spelled {
            text = text.replacingOccurrences(of: "\\b\(word)\\b", with: "\(value)", options: .regularExpression)
        }
        let dated: String
        switch markingDates(in: text, context: context, today: today) {
        case .success(let value): dated = value
        case .failure(let unknown): return "“\(unknown.text)” is not a date in the figures."
        }

        for sentence in sentences(dated) {
            var carried: [Marker] = []
            for clause in clauses(sentence) {
                guard let found = claims(in: clause) else { return "A number is written in a form that can’t be checked." }
                // Prefer the most specific thing the clause names, so a category can't borrow the total.
                let named = quantities.filter { quantity in quantity.subjects.contains { mentions(clause, $0) } }
                let ranked = named.filter { quantity in quantity.subjects.contains { ranks.contains($0) && mentions(clause, $0) } }
                let detailed = named.filter(\.isDetail)
                let rankedSubjects = Set(ranked.flatMap(\.subjects))
                // “Groceries was the biggest category” is about Groceries, even if a ranking of months was also read.
                let candidates = !ranked.isEmpty && detailed.allSatisfy({ !rankedSubjects.isDisjoint(with: $0.subjects) }) ? ranked
                    : !detailed.isEmpty ? detailed + (matches(clause, Self.changeWords) ? named.filter { $0.isChange && !$0.isDetail } : []) : !named.isEmpty ? named + quantities.filter { $0.subjects.isEmpty } : quantities
                // In “$380 is above your usual”, the amount isn't the usual one, so only the rest of the clause names it.
                let reference = clause.range(of: Self.reference, options: .regularExpression)
                let compared: [Quantity]? = reference.map { range in
                    let rest = clause.replacingCharacters(in: range, with: " ")
                    let others = quantities.filter { $0.isChange || !$0.subjects.contains("average") }
                    let named = others.filter { quantity in quantity.subjects.contains { mentions(rest, $0) } }
                    return named.isEmpty ? others : named + others.filter { $0.subjects.isEmpty }
                }
                let markers = markers(in: clause)
                for claim in found {
                    var candidates = candidates
                    let isUsual = reference.map { claim.range.lowerBound >= $0.upperBound && matches(String(clause[$0.upperBound..<claim.range.lowerBound]), #"^( (month|amount|of|total))*\s*$"#) }
                        ?? matches(clause, Self.usual)
                    let averages = quantities.filter { $0.subjects.contains("average") }
                    if isUsual, !averages.isEmpty { candidates = averages } else if let compared { candidates = compared }
                    if claim.isDuration, contextNumbers(context).contains(claim.value),
                       claim.text.range(of: #"(day|week)s?$"#, options: .regularExpression) != nil
                        || !quantities.contains(where: { $0.kind == .other && $0.subjects == ["runway"] }) { continue }
                    // “Cash covers 3.9 months of essential spending” is about runway, whatever else the clause names.
                    if claim.isDuration, matches(clause, #"\b(cash|runway|covers?|last|essentials?)\b"#) {
                        let runway = quantities.filter { $0.kind == .other && $0.subjects.contains("runway") }
                        if !runway.isEmpty { candidates = runway }
                    }
                    if matches(String(clause[..<claim.range.lowerBound]), #"\b(adds?|added)( (about|another|an extra))?\s*$"#) { candidates = candidates.filter(\.isChange) }
                    // “2 purchases at Green Market” is the whole count when Green Market is the whole amount.
                    if claim.kind == .any, matches(String(clause[claim.range.upperBound...]), #"^\s*(purchases|transactions)\b"#),
                       quantities.contains(where: { whole in !whole.isDetail && whole.kind == .money && detailed.contains { $0.kind == .money && !$0.isChange && $0.value == whole.value } }) {
                        candidates += quantities.filter { $0.kind == .other && !$0.isDetail }
                    }
                    let matching = candidates.filter { claim.matches($0) }
                    guard !matching.isEmpty else { return "“\(claim.text)” doesn’t match the figures for what that sentence describes." }
                    // A change of $80.00 in Groceries doesn't mean $80.00 was spent on them.
                    if matching.allSatisfy(\.isChange), !matches(clause, Self.changeWords),
                       // “$80.00 (26.67%) more”
                       !matches(sentence, NSRegularExpression.escapedPattern(for: claim.text) + #" \([^)]*\) (\w+ ){0,2}(more|less|higher|lower|above|below|up|down|over|under)\b"#),
                       matches(String(clause[..<claim.range.lowerBound]), #"\b(spent|spend|paid|totall?ed|totall?ing|came to|cost|costs|was|were|is|are)( (about|around|only|just|another))?\s*$"#) {
                        return "“\(claim.text)” is a change, not an amount spent."
                    }
                    let bound = markers.count > 1 ? markers.filter { $0.follows(claim.range, in: clause) }.prefix(1).map { $0 }.nonEmpty ?? markers : markers
                    if !bound.isEmpty {
                        guard matching.contains(where: { fits($0, bound) }) else { return "“\(claim.text)” belongs to a different period than the one named with it." }
                    } else if !carried.isEmpty, !matching.contains(where: { fits($0, carried) }),
                              matching.contains(where: { match in
                                  quantities.contains { $0.span != nil && fits($0, carried) && !Set($0.subjects).isDisjoint(with: match.subjects) && $0.kind == match.kind }
                              }) {
                        // “In November, you spent…” sets the month for what follows.
                        return "“\(claim.text)” belongs to a different period than the one named with it."
                    }
                }
                // “October was the highest” is a claim even with no amount.
                if found.isEmpty, !ranked.isEmpty, markers.count == 1, ranked.contains(where: { $0.span != nil }), !ranked.contains(where: { fits($0, markers) }) {
                    return "The month named as highest or lowest is not the one in the figures."
                }
                // “Compared to October, …” is only the other side of the comparison.
                if !markers.isEmpty, carried.isEmpty || !matches(clause, "^\\s*(to|with)\\s+(the )?\(markers[0].text)") { carried = markers }
                if found.isEmpty, sentence.hasSuffix("?") { continue }
                let changes = candidates.filter(\.isChange)
                guard !changes.isEmpty else { continue }
                let relevant = named.isEmpty ? Array(changes.prefix(1)) : changes
                let direction = clause.replacingOccurrences(of: #"\b(more|less) than you\b|\bmore (detail|details|about|info|information|closely|to (check|look))\b|\b(look|looked|looking|break|broken|breaking|made|makes|filed|set|add|adds|added|end|ended|follow|sign|signed) (it |that |this |them )?(up|down)\b"#,
                                                            with: " ", options: .regularExpression)
                if matches(direction, increases), !matches(direction, decreases), !relevant.contains(where: { $0.value > 0 }) {
                    return "It says something went up, but the figures show it went down."
                }
                if matches(direction, decreases), !matches(direction, increases), !relevant.contains(where: { $0.value < 0 }) {
                    return "It says something went down, but the figures show it went up."
                }
                if markers.count == 1, matches(direction, increases) || matches(direction, decreases), matches(clause, "\\b(in|during)\\s+\(markers[0].text)"),
                   relevant.allSatisfy({ $0.changedIn.map { !(markers[0].contains($0.start) || markers[0].contains($0.end)) } ?? false }) {
                    return "That change didn’t happen in the month named with it."
                }
            }
        }
        return nil
    }

    // MARK: Names and dates

    private static func isAwkward(_ name: String) -> Bool {
        guard name.count > 1, number(name) == nil,
              !matches(name, "^(?:\(months))\\.?( 20\\d{2})?( \\(.*\\))?$") else { return false }
        return name.contains(where: \.isNumber) || matches(name, #"[.,;:!?()&\n]|\b(and|while|but|versus|vs|compared)\b"#) || matches(name, vague)
            || matches(name, "\\b(\(spelled.keys.joined(separator: "|")))\\b") || matches(name, "\\b(?:\(months))\\b")
    }

    /// Digits would be read as claims, so markers and tokens are written with letters.
    private static func letters(_ value: Int) -> String {
        String(String(value).unicodeScalars.map { Character(UnicodeScalar($0.value + 49)!) })
    }

    /// A month, a year or both, named in a sentence. Zero means it wasn't given.
    private struct Marker: Equatable {
        var year: Int
        var month: Int
        var text: String

        init(year: Int, month: Int) {
            self.year = year; self.month = month
            text = "zqd" + AnswerVerifier.letters(1_000_000 + year * 100 + month) + "z"
        }

        init?(_ text: String) {
            let digits = text.dropFirst(3).dropLast().unicodeScalars.map { Character(UnicodeScalar($0.value - 49)!) }
            guard let value = Int(String(digits)) else { return nil }
            self.init(year: (value - 1_000_000) / 100, month: value % 100)
        }

        func contains(_ day: LedgerDay) -> Bool { (year == 0 || day.year == year) && (month == 0 || day.month == month) }

        /// True for “$1,560 in October”.
        func follows(_ range: Range<String.Index>, in clause: String) -> Bool {
            clause[range.upperBound...].range(of: "^\\W*(?:[a-z]+\\W+){0,3}?(?:in|for|during|on|of)\\s+\(text)", options: .regularExpression) != nil
        }
    }

    private static func markers(in clause: String) -> [Marker] {
        var found: [Marker] = []
        var rest = clause.startIndex..<clause.endIndex
        while let range = clause.range(of: "zqd[a-j]+z", options: .regularExpression, range: rest) {
            if !matches(String(clause[..<range.lowerBound]), cutoff), let marker = Marker(String(clause[range])), !found.contains(marker) { found.append(marker) }
            rest = range.upperBound..<clause.endIndex
        }
        return found
    }

    /// A figure with no dates of its own, such as a change between two months, fits anywhere.
    private static func fits(_ quantity: Quantity, _ markers: [Marker]) -> Bool {
        guard let span = quantity.span else { return true }
        if markers.contains(where: { marker in
            marker.contains(span.start) && marker.contains(span.end) && (marker.month == 0 || span.start.yearMonth == span.end.yearMonth)
        }) { return true }
        // “From November 22 to December 21”.
        return markers.count > 1 && markers.contains { $0.contains(span.start) } && markers.contains { $0.contains(span.end) }
    }

    private static func day(_ text: String) -> LedgerDay? {
        let parts = text.split(separator: "-").compactMap { Int($0) }
        return parts.count == 3 ? LedgerDay(year: parts[0], month: parts[1], day: parts[2]) : nil
    }

    private struct UnknownDate: Error { var text: String }

    /// Replaces dates with markers. Fails on a date the evidence doesn't have.
    private static func markingDates(in text: String, context: String, today: LedgerDay?) -> Result<String, UnknownDate> {
        var output = text
        let known = contextNumbers(context)
        let days = knownDays(context)
        func month(_ name: String) -> Int { (monthPrefixes.firstIndex(of: String(name.prefix(3))) ?? -1) + 1 }
        func replace(_ pattern: String, _ marker: ([String?], String) -> Marker?) -> UnknownDate? {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return UnknownDate(text: text) }
            for match in regex.matches(in: output, range: NSRange(output.startIndex..., in: output)).reversed() {
                guard let whole = Range(match.range, in: output) else { continue }
                let parts = (1..<match.numberOfRanges).map { Range(match.range(at: $0), in: output).map { String(output[$0]) } }
                guard let marker = marker(parts, String(output[whole])) else { return UnknownDate(text: String(output[whole])) }
                output.replaceSubrange(whole, with: " \(marker.text) ")
            }
            return nil
        }
        func has(_ value: String?) -> Bool { value.flatMap { Decimal(string: $0) }.map(known.contains) ?? true }
        if let today {
            // “Last year” is a claim about a year that was read, not a figure of speech.
            if matches(output, #"(?<!the )\blast year\b"#), !known.contains(Decimal(today.year - 1)) { return .failure(UnknownDate(text: "last year")) }
            for (words, marker) in [("(?<!the )last month", Marker(year: today.yearMonth.addingMonths(-1).year, month: today.yearMonth.addingMonths(-1).month)),
                                    ("this month", Marker(year: today.year, month: today.month)),
                                    ("(?<!the )last year", Marker(year: today.year - 1, month: 0)), ("this year", Marker(year: today.year, month: 0))] {
                output = output.replacingOccurrences(of: "\\b\(words)\\b", with: marker.text, options: .regularExpression)
            }
        }
        let failure = replace(#"\b(\d{4})-(\d{2})(?:-(\d{2}))?\b"#) { parts, _ in
            guard has(parts[0]), has(parts[1]), has(parts[2]), let year = parts[0].flatMap({ Int($0) }), let month = parts[1].flatMap({ Int($0) }) else { return nil }
            if let day = parts[2].flatMap({ Int($0) }), !days.isEmpty, !days.contains([month, day]) { return nil }
            return Marker(year: year, month: month)
        } ?? replace("\\b(\(months))\\.? (\\d{1,2})(?:st|nd|rd|th)?(?:\\s?[–-]\\s?(\\d{1,2}))?(?:,? (20\\d{2}))?\\b(?!%|,\\d|\\.\\d)") { parts, _ in
            guard has(parts[1]), has(parts[2]), has(parts[3]), let name = parts[0] else { return nil }
            // November 14 and October 3 don't make October 14 a date in the records.
            for day in [parts[1], parts[2]].compactMap({ $0.flatMap { Int($0) } }) where !days.isEmpty && !days.contains([month(name), day]) { return nil }
            return Marker(year: parts[3].flatMap { Int($0) } ?? 0, month: month(name))
        } ?? replace("\\b(\(months))\\.?,? (?:of )?(20\\d{2})\\b") { parts, _ in
            guard has(parts[1]), let name = parts[0], let year = parts[1].flatMap({ Int($0) }) else { return nil }
            return Marker(year: year, month: month(name))
        } ?? replace(#"(?<![$€£,.\d])\b(20\d{2})\b(?![,.]\d|%)"#) { parts, _ in
            guard has(parts[0]), let year = parts[0].flatMap({ Int($0) }) else { return nil }
            return Marker(year: year, month: 0)
        } ?? replace("\\b(\(months.replacingOccurrences(of: "may|", with: "").replacingOccurrences(of: "mar(?:ch)?", with: "march")))\\b") { parts, _ in
            Marker(year: 0, month: month(parts[0] ?? ""))
        } ?? replace(#"(?<=\b(?:in|during|for|of|from|than|vs|versus|to)\s)(may)\b"#) { _, _ in Marker(year: 0, month: 5) }
        return failure.map { .failure($0) } ?? .success(output)
    }

    private static let monthPrefixes = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]

    /// Each month and day the evidence mentions, including the days in a label such as “Dec 2026 (1–21, partial)”.
    private static func knownDays(_ context: String) -> Set<[Int]> {
        var found: Set<[Int]> = []
        func scan(_ pattern: String, _ read: ([String]) -> Void) {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return }
            for match in regex.matches(in: context, range: NSRange(context.startIndex..., in: context)) {
                read((1..<match.numberOfRanges).map { Range(match.range(at: $0), in: context).map { String(context[$0]) } ?? "" })
            }
        }
        scan(#"\b\d{4}-(\d{2})-(\d{2})\b"#) { if let month = Int($0[0]), let day = Int($0[1]) { found.insert([month, day]) } }
        scan("\\b(\(months)) 20\\d{2} \\(?(\\d{1,2})–(\\d{1,2})") { parts in
            guard let month = monthPrefixes.firstIndex(of: String(parts[0].prefix(3))) else { return }
            for day in parts.dropFirst().compactMap({ Int($0) }) { found.insert([month + 1, day]) }
        }
        return found
    }

    private struct Claim {
        var value: Decimal
        var decimals: Int
        var kind: Quantity.Kind
        var isNegative: Bool
        var isDuration: Bool
        var text: String
        var range: Range<String.Index>

        func matches(_ quantity: Quantity) -> Bool {
            switch (kind, quantity.kind) {
            case (_, .any), (.any, _), (.money, .money), (.percent, .percent): break
            default: return false
            }
            if isNegative, quantity.value > 0 { return false }
            let magnitude = abs(quantity.value)
            if magnitude == value { return true }
            // Whole-number rounding is only close enough to be fair for larger amounts.
            guard decimals > 0 || magnitude >= 100 else { return false }
            return [NSDecimalNumber.RoundingMode.plain, .bankers].contains {
                FinancialRounding.round(magnitude, scale: decimals, mode: $0) == value
            }
        }
    }

    /// Nil when a number is written in a form that can't be checked, such as “1.2k”.
    private static func claims(in clause: String) -> [Claim]? {
        let pattern = #"([-−–]\s?)?([$€£]\s?)?([-−]\s?)?(\d{1,3}(?:,\d{3})+|\d+)(\.\d+)?(\s?%|\s?percent\b|[a-z]+)?(\s(?:(?:previous|prior|earlier|past|full|other) )?(?:days?|weeks?|months?|years?)\b)?"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        var result: [Claim] = []
        for match in regex.matches(in: clause, range: NSRange(clause.startIndex..., in: clause)) {
            guard let range = Range(match.range, in: clause) else { continue }
            func group(_ index: Int) -> String? { Range(match.range(at: index), in: clause).map { String(clause[$0]) } }
            let fraction = group(5) ?? ""
            let suffix = (group(6) ?? "").trimmingCharacters(in: .whitespaces)
            let isPercent = suffix == "%" || suffix == "percent"
            guard suffix.isEmpty || isPercent,
                  let value = Decimal(string: (group(4) ?? "").replacingOccurrences(of: ",", with: "") + fraction,
                                      locale: Locale(identifier: "en_US_POSIX")) else { return nil }
            result.append(Claim(
                value: value, decimals: max(0, fraction.count - 1),
                kind: isPercent ? .percent : group(2) != nil ? .money : .any,
                isNegative: group(1) != nil || group(3) != nil,
                isDuration: group(2) == nil && !isPercent && group(7) != nil,
                text: clause[range].trimmingCharacters(in: .whitespaces), range: range
            ))
        }
        return result
    }

    private static func sentences(_ text: String) -> [String] {
        text.replacingOccurrences(of: #"([.!?])(?=\s|$)|\n"#, with: "$1\u{2}", options: .regularExpression)
            .split(separator: "\u{2}").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private static func clauses(_ text: String) -> [String] {
        var marked = text.replacingOccurrences(of: #"[;:()]|[.,!?](?=\s|$)|\b(and|while|but|whereas|versus|vs|compared)\b"#,
                                               with: "\u{1}", options: .regularExpression)
        marked = marked.replacingOccurrences(of: "\n", with: "\u{1}")
        return marked.split(separator: "\u{1}").map(String.init)
    }

    private static func contextNumbers(_ context: String) -> Set<Decimal> {
        guard let regex = try? NSRegularExpression(pattern: #"(?<![\d,.$€£])\d+(?![\d%]|[,.]\d)"#) else { return [] }
        return Set(regex.matches(in: context, range: NSRange(context.startIndex..., in: context)).compactMap {
            Range($0.range, in: context).flatMap { Decimal(string: String(context[$0])) }
        })
    }

    /// Whole words only. “Grocery spending” still means Groceries.
    private static func mentions(_ clause: String, _ phrase: String) -> Bool {
        var pattern = NSRegularExpression.escapedPattern(for: phrase)
        if phrase.count > 4, phrase.last?.isLetter == true {
            if phrase.hasSuffix("ies") { pattern = NSRegularExpression.escapedPattern(for: String(phrase.dropLast(3))) + "(?:ies|y)" }
            else if phrase.hasSuffix("s"), !phrase.hasSuffix("ss") { pattern += "?" }
        }
        return matches(clause, "(?<![a-z0-9])\(pattern)(?![a-z0-9])")
    }

    static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }
}

private extension Array {
    var nonEmpty: [Element]? { isEmpty ? nil : self }
}
