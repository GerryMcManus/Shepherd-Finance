import Foundation

/// Who worded a saved answer. Nil on answers from Brief answers and from earlier versions.
enum ReplyWording: String, Codable, Sendable {
    case shepherd
    /// The model's wording failed its checks twice.
    case replaced
    /// The model never finished a reply.
    case unavailable

    var notice: String? {
        switch self {
        case .shepherd: nil
        case .replaced: "Shepherd’s own wording didn’t pass its checks, so this is the standard answer."
        case .unavailable: "The local model didn’t finish a reply, so this is the standard answer."
        }
    }
}

/// Decides whether the model's reply may be shown. It never edits a claim. A reply passes whole or not at all.
struct ReplyCheck {
    var evidence: [ToolEvidence] = []
    /// Rows from custom reads.
    var rows: [LedgerResult.Row] = []
    /// Merchants, categories and accounts that appear in what was read.
    var readNames: [String] = []
    /// Every category and account in the ledger. Naming one that wasn't read next to a number is a mix-up.
    var knownNames: [String] = []
    var merchants: Set<String> = []
    /// The reply has to state one of these, or it hasn't answered.
    var mainFigures: [ToolFigure] = []
    /// The month a “which month” answer has to name.
    var mainMonth: LedgerYearMonth?
    /// “Nothing stands out” is an answer to “anything I should look at?”.
    var mayBeQuiet = false
    var question = ""
    var limit = 900

    private static let actions = #"\bi(['’]ve| have)?( just| now| already)? (changed|moved|updated|re-?categori[sz]ed|categori[sz]ed|deleted|removed|transferred|paid|saved|applied|fixed|corrected|refiled|filed|marked|set|sent|scheduled|canceled|cancelled)\b"#
    private static let links = #"https?:|www\.|\b[a-z0-9-]+\.(com|net|org|io|co|app|info|biz|ru|xyz)\b|<[a-z/!]|```|\]\("#
    private static let hedges = #"\b(because|due to|owing to|caused?|thanks to|likely|probably|perhaps|maybe|might|suggests?|suggesting|indicates?|implies|seems?)\b"#
    /// Doubt about the records is honest. Doubt about why someone spent money is a guess.
    private static let recordDoubt = #"\b(missing|incomplete|wrong|misleading|out of date|outdated|old|filed|refile|refiling|categor\w*|statement|import\w*|label\w*|record\w*|change|differ\w*|want|like|worth|look|check)\b"#
    private static let ledgerClaim = #"\byou(['’]ve| have)? (spent|earned|saved|owe|owed|paid|made|received|overspent)\b|\byour (\w+ ){0,2}(spending|income|balances?|net worth|savings|debts?|portfolio|investments|expenses|finances|cash) (is|are|was|were|has|have|looks?|went|rose|fell|increased|decreased|grew|dropped)\b(?! (not|n't|n’t|something|private|kept|stored|recorded|safe))"#
    /// Records and projections can’t say what will happen.
    private static let promise = #"\bguarantee\w*\b|\byou(['’]ll| will|['’]re going to| are going to)( \w+ly)? (reach|hit|meet|achieve|be able to (retire|afford)|retire|run out|have (enough|\$|saved))"#
    private static let ordinary = Set("""
        it that this they these those there here which what who everything nothing both each spending income total surplus difference change average \
        savings purchases purchase refunds refund balance balances month months year years period ones one rest remainder expenses costs cost bills worth cash \
        debt debts highest lowest latter former amount amounts usual normal typical essentials result results figure figures transactions payments payment \
        your the a an all most more less about top largest biggest smallest first last next other others things account accounts money pay rate runway gain \
        portfolio holdings investments value today me you i we and but so then now still only just also overall together record records records
        """.split(whereSeparator: \.isWhitespace).map(String.init))

    /// What is wrong, worded for the model's one retry. Nil when the reply can be shown.
    func problem(_ reply: String) -> String? {
        let lower = reply.lowercased()
        if reply.isEmpty { return "The reply was empty." }
        if reply.count > limit { return "The reply was too long. Use at most four short sentences." }
        var unnamed = lower
        for name in Set(readNames + knownNames + merchants).map({ $0.lowercased() }).filter({ $0.contains(".") }) { unnamed = unnamed.replacingOccurrences(of: name, with: " ") }
        if AnswerVerifier.matches(unnamed, Self.links) { return "Use plain text with no links, code or markup." }
        if AnswerVerifier.matches(lower, Self.actions) { return "You can’t change anything, so don’t say that you did." }
        if AnswerVerifier.matches(lower, Self.promise) { return "Don’t say what will happen. Records can’t show the future." }
        // Counting your own points isn't a claim about the ledger.
        let counted = reply.replacingOccurrences(of: #"(?i)\b(two|three|four|five) (\w+ )?(things|reasons|ways|points|options|questions|parts|possibilities)\b"#, with: "some $3", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)\b(the|these|those|both|between) two (months|periods|years)\b"#, with: "$1 $2", options: .regularExpression)
        if let problem = AnswerVerifier.problem(counted, evidence: evidence, rows: rows, context: readNames.joined(separator: "\n")) { return problem }
        if evidence.isEmpty, rows.isEmpty {
            return AnswerVerifier.matches(lower, Self.ledgerClaim) ? "Nothing has been read for this reply, so don’t say anything about the person’s own money." : nil
        }
        return guess(lower) ?? unread(lower) ?? unreadName(in: reply) ?? wrongRanking(lower) ?? missing(from: lower)
    }

    // MARK: Claims without a number to check

    private var context: String {
        (evidence.flatMap { [$0.headline, $0.period, $0.accounts] + $0.notes + $0.allFigures.flatMap { [$0.label] + $0.subjects } } + readNames
            + rows.flatMap { row in row.keys.map { $0 } + row.values.compactMap { $0 } }).joined(separator: "\n").lowercased().replacingOccurrences(of: "’", with: "'")
    }

    private static func pieces(_ text: String) -> [String] {
        text.replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: #"[;:()\n]|[.,!?](?=\s|$)|\b(and|while|but|whereas|versus|vs)\b"#, with: "\u{1}", options: .regularExpression)
            .split(separator: "\u{1}").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private func guess(_ lower: String) -> String? {
        let subjects = Set(evidence.flatMap(\.allFigures).filter(\.isDetail).flatMap(\.subjects).map { $0.lowercased() })
        for sentence in Self.sentences(lower) where !sentence.hasSuffix("?") {
            guard AnswerVerifier.matches(sentence, Self.hedges), !AnswerVerifier.matches(sentence, Self.recordDoubt) else { continue }
            // “Mostly because of Home, up $900.00” points at a recorded change, not a motive.
            if AnswerVerifier.matches(sentence, #"\b(because of|due to|caused by|thanks to)\b"#), !AnswerVerifier.matches(sentence, #"\b(likely|probably|perhaps|maybe|might|suggest|seem)"#),
               subjects.contains(where: { sentence.contains($0) }) { continue }
            return "Don’t guess a reason. Records show what changed, not why."
        }
        return nil
    }

    private static func sentences(_ text: String) -> [String] {
        text.replacingOccurrences(of: #"([.!?])(?=\s|$)|\n"#, with: "$1\u{1}", options: .regularExpression)
            .split(separator: "\u{1}").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// “That’s your average” or “you had no income” when nothing that was read says so.
    private func unread(_ lower: String) -> String? {
        let figures = evidence.flatMap(\.allFigures)
        for sentence in Self.sentences(lower) where !sentence.hasSuffix("?") && !AnswerVerifier.matches(sentence, #"\b(i|we) (can|could)\b|\blet me\b|\bif you\b"#) {
            if AnswerVerifier.matches(sentence, #"\b(average|averaged|usual|usually|typical|typically|normal|normally)\b"#),
               !AnswerVerifier.matches(context, #"\b(average|averaged|usual|usually|typical|typically|normal|normally|avg)\b"#) {
                return "Nothing that was read says what is usual or average, so leave that out."
            }
            if AnswerVerifier.matches(sentence, #"\b(no|zero|nothing|none|without|didn['’]t|haven['’]t|hasn['’]t|wasn['’]t|isn['’]t)\b"#) {
                for name in knownNames where name.count > 3 && !Self.ordinary.contains(name.lowercased()) && !context.contains(name.lowercased())
                    && AnswerVerifier.matches(sentence, "(?<![a-z0-9])\(NSRegularExpression.escapedPattern(for: name.lowercased()))(?![a-z0-9])") {
                    return "“\(name)” wasn’t looked up, so don’t say that there is nothing for it."
                }
            }
            if !AnswerVerifier.matches(sentence, #"\d"#),
               AnswerVerifier.matches(sentence, #"\b(higher|lower|more|less|greater|smaller|bigger|above|below|over|under|exceed\w*)\b( than)? (your |the )?(\w+ )?(essentials?|income|budget|balances?|net worth|cash|savings)\b"#) {
                return "Give both figures for that comparison, or leave it out."
            }
            // One category isn't “all of your spending” unless the whole total was read and matches.
            if AnswerVerifier.matches(sentence, #"\b(all( of)?|the (entire|whole|full)|100%|only) (of )?(your |the )?(month['’]s )?(total )?(spending|spend|expenses|purchases|amount|total)\b"#) {
                let isWhole = evidence.contains { item in
                    let parts = Set(item.figures.filter { $0.isDetail && !$0.isChange }.map(\.value))
                    return item.tool == .spending && item.figures.contains { !$0.isDetail && $0.label == "Spending, net of refunds" && $0.subjects.first == "spending" && parts.contains($0.value) }
                }
                if !isWhole { return "The figures don’t show that this was all of the spending." }
            }
            for (pattern, word) in [(#"\b(no|zero|any) (recorded |posted )?income\b"#, "income"), (#"\b(no|zero|any) (recorded |posted )?(spending|purchases)\b|\bspent nothing\b"#, "spending")]
            where AnswerVerifier.matches(sentence, pattern) && AnswerVerifier.matches(sentence, #"\b(no|zero|nothing|n['’]t|not|without)\b"#) {
                let isRecorded = figures.contains { $0.value == 0 && ($0.subjects + [$0.label.lowercased()]).contains { $0.contains(word) } }
                    || evidence.contains { $0.completeness == .missing || $0.hasEmptyPeriod == true }
                if !isRecorded { return "The figures don’t show that there was no \(word)." }
            }
        }
        return nil
    }

    /// A true number next to the wrong name, such as a category nobody looked up.
    private func unreadName(in reply: String) -> String? {
        let context = context, question = question.lowercased()
        func isRead(_ word: String) -> Bool {
            let word = word.lowercased()
            if Self.ordinary.contains(word) || context.contains(word) { return true }
            return word.count > 4 && word.hasSuffix("y") && context.contains(word.dropLast() + "ies")
        }
        for piece in Self.pieces(reply) where AnswerVerifier.matches(piece, #"[$€£]\s?\d|\d\s?%"#) {
            let lower = piece.lowercased()
            for name in knownNames where name.count > 3 && !Self.ordinary.contains(name.lowercased()) && !isRead(name) {
                if AnswerVerifier.matches(lower, "(?<![a-z0-9])\(NSRegularExpression.escapedPattern(for: name.lowercased()))(?![a-z0-9])") {
                    return "“\(name)” wasn’t looked up, so it can’t have an amount."
                }
            }
            for name in merchants where name.count > 3 && piece.contains(name) && !isRead(name) { return "“\(name)” wasn’t looked up, so it can’t have an amount." }
            for pattern in [#"^(?:your |the |then |so )?([a-z][a-z'&-]+) (?:was|were|came|cost|totall?ed|ran|took|hit)\b"#, #"(?:\d|%) (?:on|at) (?:your |the )?([a-z][a-z'&-]+)"#] {
                guard let regex = try? NSRegularExpression(pattern: pattern), let match = regex.firstMatch(in: lower, range: NSRange(lower.startIndex..., in: lower)),
                      let range = Range(match.range(at: 1), in: lower) else { continue }
                let word = String(lower[range])
                let isDate = AnswerVerifier.matches(word, #"^(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*$"#)
                if !isDate, !isRead(word) {
                    return question.contains(word) ? "Nothing that was read is called “\(word)”. Use the name in the figures." : "“\(word)” isn’t in the figures, so it can’t have an amount."
                }
            }
        }
        return nil
    }

    /// “Dining was your biggest category” has to name the one that was.
    private func wrongRanking(_ lower: String) -> String? {
        for piece in Self.pieces(lower) {
            guard AnswerVerifier.matches(piece, #"\b(biggest|largest|highest|top|most of)\b"#),
                  !AnswerVerifier.matches(piece, #"\b(one of|among|second|third|next|after|other|another|also|purchase|month)\b"#) else { continue }
            var named = false, right = false
            for item in evidence where [.spending, .compareSpending].contains(item.tool) {
                let wantsChange = item.tool == .compareSpending
                let group = item.figures.filter { $0.isDetail && $0.isChange == wantsChange }
                let mentioned = group.filter { $0.subjects.contains { piece.contains($0.lowercased()) } }
                guard !mentioned.isEmpty else { continue }
                named = true
                let isDrop = AnswerVerifier.matches(piece, #"\b(drop|decrease|fall|saving|decline)\b"#), isRise = AnswerVerifier.matches(piece, #"\b(rise|increase|jump)\b"#)
                let scores = { (figure: ToolFigure) in !wantsChange || isRise ? figure.value : isDrop ? -figure.value : abs(figure.value) }
                if let best = group.map(scores).max(), mentioned.contains(where: { scores($0) == best }) { right = true }
            }
            if named, !right { return "The one called largest isn’t the largest in the figures." }
        }
        return nil
    }

    // MARK: What a reply must say

    private func missing(from lower: String) -> String? {
        if mayBeQuiet, AnswerVerifier.matches(lower, #"\b(nothing|no|not|n[’']t)\b.{0,40}\b(stands? out|unusual|surpris\w*|concern\w*|problems?|issues?|worr\w*|odd)\b"#) { return nil }
        if !mainFigures.isEmpty, !mainFigures.contains(where: { figure in AnswerVerifier.states(lower, figure) }) {
            return "It never states the result. Include \(mainFigures[0].display)."
        }
        if let mainMonth {
            let label = mainMonth.label()
            guard lower.contains(label.prefix(3).lowercased()) else { return "Name the month, \(label)." }
        }
        if evidence.contains(where: { $0.dataProblem != nil }), !AnswerVerifier.matches(lower, #"\b(filed|misfiled|categor\w*|labell?ed|mislabell?ed)\b"#) {
            return "It leaves out a problem in the records: \(evidence.lazy.compactMap(\.dataProblem).first ?? "")"
        }
        return nil
    }

    /// The figures the app's own answer leads with.
    static func mainFigures(_ evidence: ToolEvidence, onlyFirst: Bool) -> [ToolFigure] {
        let placed = evidence.figures.compactMap { figure in
            evidence.headline.range(of: figure.display.hasPrefix("-") ? String(figure.display.dropFirst()) : figure.display).map { (figure, $0.lowerBound) }
        }.sorted { $0.1 < $1.1 }.map(\.0)
        return onlyFirst ? Array(placed.prefix(1)) : placed
    }
}
