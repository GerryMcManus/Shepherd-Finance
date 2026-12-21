import Foundation

/// Reads what kind of message this is before anything is looked up. Fixed rules, so none of it depends on the model.
enum ConversationCue {
    enum SmallTalk: Equatable {
        case greeting, thanks, goodbye, about

        /// Shown when the model can't word a reply.
        var template: String {
            switch self {
            case .greeting: "Hi! Ask me anything about your spending, balances or investments."
            case .thanks: "You’re welcome. Ask me anything else about your money."
            case .goodbye: "Talk to you later."
            case .about: Self.facts
            }
        }

        static let facts = "I’m Shepherd. I answer questions about the money records you’ve imported, using a model that runs on this Mac. The app does the math and checks my numbers. I can suggest changes to how transactions are filed, but nothing changes until you choose Apply. I can’t move money, make payments or sign in to your bank."
    }

    /// Greetings, thanks and questions about Shepherd. These never need the ledger.
    static func smallTalk(_ question: String) -> SmallTalk? {
        let text = QuestionRouter.normalize(question)
        let words = Set(text.split(separator: " ").map(String.init))
        guard !words.isEmpty else { return nil }
        let polite: Set<String> = ["there", "shepherd", "again", "so", "much", "a", "lot", "very", "for", "that", "the", "help", "your", "you", "and", "ok", "okay",
                                   "great", "perfect", "nice", "cool", "awesome", "good", "got", "it", "all", "no", "really", "today", "now", "how", "are",
                                   "is", "going", "doing", "s", "this", "was", "helpful", "useful", "right", "makes", "sense", "to", "know"]
        let hello: Set<String> = ["hi", "hello", "hey", "howdy", "hiya", "morning", "afternoon", "evening"]
        let thanks: Set<String> = ["thanks", "thank", "thx", "cheers", "appreciated"]
        let bye: Set<String> = ["bye", "goodbye", "goodnight", "later", "see", "night"]
        let social = polite.union(hello).union(thanks).union(bye)
        // One word outside this list means the message asks for something.
        if words.isSubset(of: social), words.count <= 9 {
            if !words.isDisjoint(with: thanks) { return .thanks }
            if !words.isDisjoint(with: ["bye", "goodbye", "goodnight"]) || text.contains("see you") || text == "good night" { return .goodbye }
            if !words.isDisjoint(with: hello) || text == "how are you" { return .greeting }
            if words.isSubset(of: ["ok", "okay", "great", "perfect", "nice", "cool", "awesome", "good", "got", "it", "makes", "sense", "that", "this", "is", "s", "helpful", "useful", "to", "know", "really", "very", "so"]),
               !words.isDisjoint(with: ["ok", "okay", "great", "perfect", "nice", "cool", "awesome", "good", "got", "sense", "helpful", "useful"]) { return .thanks }
        }
        let about = #"^((hi|hey|hello|ok|so|and) )?(shepherd )?(who|what) (are|is) (you|shepherd)( exactly)?$|\bwhat (can|do|could) (you|shepherd) (do|help)\b|\bhow (can|do|does|could) (you|shepherd) (work|help)\b|^help( me)?$"#
            + #"|\bcan (you|shepherd) (see|access|connect to|log ?in|sign in|change|edit|delete|pay|remember)\b(?! (how|what|why|which|where|when|if|my (spending|total)))"#
            + #"|\b(is|are) (my|this|the|our) (data|information|records|chats?|conversations?|ledger|app) .{0,20}\b(private|safe|secure|encrypted|shared|uploaded|sent)\b"#
            + #"|\bdo (you|shepherd) (send|share|upload|sell|store|save|use) .{0,20}\b(data|information|records|chats?|internet|cloud)\b|\b(what|which) model (are|do) you\b|\bare you (an? )?(ai|human|robot|bot|person|real|chatgpt|claude)\b"#
        return text.range(of: about, options: .regularExpression) != nil ? .about : nil
    }

    /// “How am I doing?” and “Anything I should look at?”.
    static func isOpenQuestion(_ question: String) -> Bool {
        let text = QuestionRouter.normalize(question)
        let when = #"( (this|last) (month|year)| so far| lately| right now| today| overall| with (my )?money| financially| money wise)*"#
        return matches(text, #"^((hi|hey|ok|so|and|well) )?(shepherd )?(how (am i|are we|have i been) doing|how (is|are) (it|things|everything)( going| looking)?|how (do|does|are|is) (my )?(money|finances|things|spending)( look| looking| doing| going)?|how my (money|finances) (look|looking|doing|going))\#(when)$"#)
            || matches(text, #"\b(anything|something|what)( else)? (that )?(i should|should i|i need to|do i need to|worth) (look|looking|know|worry|watch|check|be aware|pay attention|focus)"#)
            || matches(text, #"^(is there |are there |do you see |see )?(any|anything) (surprises|red flags|concerns|problems|issues|unusual|odd|weird|strange|interesting|stand out|stands out|standing out)\#(when)$"#)
            || matches(text, #"^(give me |show me )?(a |an |my )?(quick )?(summary|rundown|check in|recap)\#(when)$"#)
    }

    /// Things no part of the ledger records, so a wider read can't help.
    static func isUnrecorded(_ question: String) -> Bool {
        matches(QuestionRouter.normalize(question), #"\b(credit (score|report|rating|history)|fico)\b"#)
    }

    static func asksForProblems(_ question: String) -> Bool {
        matches(QuestionRouter.normalize(question), #"\b(anything|something|any|what)\b.*\b(look|looking|worry|watch|check|surprises|red flags|concerns|problems|issues|unusual|odd|weird|strange|interesting|stand|stands|standing|attention|focus|aware|know)\b"#)
    }

    /// “Is that normal?” about the last answer.
    static func asksIfNormal(_ question: String) -> Bool {
        let text = QuestionRouter.normalize(question)
        return matches(text, #"^(but |and |so |ok )?(is|was) (that|this|it)( (a|an|about|pretty|really|more or less|considered))?( (lot|normal|usual|typical|unusual|high|low|average|too much|more than usual|less than usual|normal for me|usual for me|typical for me|a lot for me|out of the ordinary))( amount| month)?( for me)?$"#)
            || matches(text, #"^(how does|does) (that|this|it) compare (to|with) (normal|usual|my average|the average|average|my usual|a (normal|typical|usual) month|other months|what i usually spend)$"#)
    }

    /// The words that carry the request, without “no, I meant”.
    static func corrected(_ question: String) -> String? {
        let text = question.replacingOccurrences(of: "’", with: "'")
        let opening = #"(?i)^\s*((no|nope|nah|sorry|oops|wait|actually|hmm|not that)\b[\s,.!–—-]*)+"#
        let meant = #"(?i)\b(i (really |actually )?(meant|mean)( to (say|ask|type))?|i was (asking|talking) about|make that|make it)\b[\s,:]*"#
        let hasOpening = text.range(of: opening, options: .regularExpression) != nil
        guard text.range(of: meant, options: .regularExpression) != nil || hasOpening else { return nil }
        var rest = text.replacingOccurrences(of: opening, with: "", options: .regularExpression)
            .replacingOccurrences(of: meant, with: "", options: .regularExpression)
        // “Dining, not groceries” names what to drop. Without this it would be read as the topic.
        rest = rest.replacingOccurrences(of: #"(?i)[\s,]*\b(not|instead of|rather than) (the )?\w+( (19|20)\d\d)?"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: " ,.;:!–—-"))
        return rest.isEmpty ? nil : rest
    }

    private static func matches(_ text: String, _ pattern: String) -> Bool { text.range(of: pattern, options: .regularExpression) != nil }
}
