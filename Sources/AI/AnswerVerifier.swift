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
    }

    static func confirms(_ prose: String, evidence: [ToolEvidence]) -> Bool {
        let quantities = evidence.flatMap(\.figures).map { figure in
            let kind: Quantity.Kind = switch figure.unit {
            case .money: .money
            case .percent: .percent
            default: .other
            }
            return Quantity(value: figure.value, kind: kind, subjects: figure.subjects, isDetail: figure.isDetail, isChange: figure.isChange)
        }
        let context = evidence.flatMap { [$0.headline, $0.period, $0.asOf] + $0.notes + $0.figures.map(\.label) }.joined(separator: "\n")
        return confirms(prose, quantities: quantities, context: context, names: evidence.flatMap { $0.figures.flatMap(\.subjects) })
    }

    static func confirms(_ prose: String, rows: [LedgerResult.Row], context: String) -> Bool {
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
        return confirms(prose, quantities: quantities, context: context + "\n" + names.joined(separator: "\n"), names: names)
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

    private static func confirms(_ prose: String, quantities: [Quantity], context: String, names: [String]) -> Bool {
        var text = prose.lowercased()
        let context = context.lowercased()
        // Digits inside a merchant or account name are not claims.
        for name in Set(names.map { $0.lowercased() }) where name.contains(where: \.isNumber) && number(name) == nil {
            text = text.replacingOccurrences(of: name, with: name.filter { !$0.isNumber })
        }
        if matches(text, vague) { return false }
        for (word, value) in spelled {
            text = text.replacingOccurrences(of: "\\b\(word)\\b", with: "\(value)", options: .regularExpression)
        }
        guard let dated = removingDates(from: text, context: context) else { return false }

        for clause in clauses(dated) {
            let found = claims(in: clause)
            guard let found else { return false }
            // Prefer the most specific thing the clause names, so a category can't borrow the total.
            let named = quantities.filter { quantity in quantity.subjects.contains { mentions(clause, $0.lowercased()) } }
            let detailed = named.filter(\.isDetail)
            let candidates = !detailed.isEmpty ? detailed : !named.isEmpty ? named + quantities.filter { $0.subjects.isEmpty } : quantities
            for claim in found {
                if claim.isDuration, contextNumbers(context).contains(claim.value),
                   !quantities.contains(where: { $0.kind == .other && $0.subjects == ["runway"] }) { continue }
                guard candidates.contains(where: { claim.matches($0) }) else { return false }
            }
            let changes = candidates.filter(\.isChange)
            guard !changes.isEmpty else { continue }
            let relevant = named.isEmpty ? Array(changes.prefix(1)) : changes
            if matches(clause, increases), !matches(clause, decreases), !relevant.contains(where: { $0.value > 0 }) { return false }
            if matches(clause, decreases), !matches(clause, increases), !relevant.contains(where: { $0.value < 0 }) { return false }
        }
        return true
    }

    private struct Claim {
        var value: Decimal
        var decimals: Int
        var kind: Quantity.Kind
        var isNegative: Bool
        var isDuration: Bool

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
        let pattern = #"([-−–]\s?)?([$€£]\s?)?([-−]\s?)?(\d{1,3}(?:,\d{3})+|\d+)(\.\d+)?(\s?%|\s?percent\b|[a-z]+)?(\s(?:days?|weeks?|months?|years?)\b)?"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        var result: [Claim] = []
        for match in regex.matches(in: clause, range: NSRange(clause.startIndex..., in: clause)) {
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
                isDuration: group(2) == nil && !isPercent && group(7) != nil
            ))
        }
        return result
    }

    private static func clauses(_ text: String) -> [String] {
        var marked = text.replacingOccurrences(of: #"[;:()]|[.,!?](?=\s|$)|\b(and|while|but|whereas|versus|vs|compared)\b"#,
                                               with: "\u{1}", options: .regularExpression)
        marked = marked.replacingOccurrences(of: "\n", with: "\u{1}")
        return marked.split(separator: "\u{1}").map(String.init)
    }

    /// Removes dates that appear in the evidence. Returns nil if a date does not.
    private static func removingDates(from text: String, context: String) -> String? {
        var output = text
        let known = contextNumbers(context)
        let patterns = [#"\b(\d{4})-(\d{2})(?:-(\d{2}))?\b"#,
                        "\\b(?:\(months))\\.? (\\d{1,2})(?:st|nd|rd|th)?(?:\\s?[–-]\\s?(\\d{1,2}))?(?:,? (20\\d{2}))?\\b",
                        "\\b(?:\(months))\\.? (20\\d{2})\\b", #"(?<![$€£,.\d])\b(20\d{2})\b(?![,.]\d|%)"#]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
            for match in regex.matches(in: output, range: NSRange(output.startIndex..., in: output)).reversed() {
                guard let whole = Range(match.range, in: output) else { continue }
                let parts = (1..<match.numberOfRanges).compactMap { Range(match.range(at: $0), in: output).flatMap { Decimal(string: String(output[$0])) } }
                guard parts.allSatisfy(known.contains) else { return nil }
                output.replaceSubrange(whole, with: " ")
            }
        }
        return output
    }

    private static func contextNumbers(_ context: String) -> Set<Decimal> {
        guard let regex = try? NSRegularExpression(pattern: #"(?<![\d,.$€£])\d+(?![\d%]|[,.]\d)"#) else { return [] }
        return Set(regex.matches(in: context, range: NSRange(context.startIndex..., in: context)).compactMap {
            Range($0.range, in: context).flatMap { Decimal(string: String(context[$0])) }
        })
    }

    private static func mentions(_ clause: String, _ phrase: String) -> Bool {
        matches(clause, "(?<![a-z0-9])\(NSRegularExpression.escapedPattern(for: phrase))(?![a-z0-9])")
    }

    private static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }
}
