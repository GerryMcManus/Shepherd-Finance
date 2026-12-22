import Foundation

/// User-selected limits for one local model. These are deliberately runtime-only:
/// changing a mode never changes the ledger query scope or permissions.
enum AnalystMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case fast = "Fast"
    case balanced = "Balanced"
    case deep = "Deep Analysis"

    var id: String { rawValue }
    var defaultToolBudget: Int {
        switch self { case .fast: 3; case .balanced: 8; case .deep: 16 }
    }
    var defaults: ModelRuntimeSettings {
        switch self {
        case .fast: .init(contextTokens: 2_048, timeoutSeconds: 60, idleUnloadSeconds: 60)
        case .balanced: .init(contextTokens: 6_144, timeoutSeconds: 180, idleUnloadSeconds: 300)
        case .deep: .init(contextTokens: 12_288, timeoutSeconds: 300, idleUnloadSeconds: 600)
        }
    }
}

struct ModelRuntimeSettings: Codable, Equatable, Sendable {
    var contextTokens: Int
    var timeoutSeconds: TimeInterval
    var idleUnloadSeconds: TimeInterval
    var voicePreference: String = "Precise and concise"
    /// The user's own limit on ledger reads per answer. Nil uses the mode's.
    var readLimit: Int?

    static let standard = AnalystMode.balanced.defaults

    func validated() -> ModelRuntimeSettings {
        var result = self
        result.contextTokens = min(max(contextTokens, 256), 32_768)
        result.timeoutSeconds = min(max(timeoutSeconds, 5), 600)
        result.idleUnloadSeconds = min(max(idleUnloadSeconds, 0), 3_600)
        result.readLimit = readLimit.map { min(max($0, 1), 32) }
        result.voicePreference = voicePreference.trimmingCharacters(in: .whitespacesAndNewlines)
        return result
    }
}

struct ModelCapabilities: Equatable, Sendable {
    var supportsStreaming: Bool
    var supportsThinking: Bool
    var supportsUnload: Bool
    static let unavailable = ModelCapabilities(supportsStreaming: false, supportsThinking: false, supportsUnload: false)
}

struct ModelUsage: Equatable, Sendable {
    var promptTokens: Int?
    var completionTokens: Int?
    var promptDuration: Duration?
    var completionDuration: Duration?

    var throughput: Double? {
        guard let completionTokens, let completionDuration, completionDuration > .zero else { return nil }
        return Double(completionTokens) / completionDuration.timeInterval
    }
}

struct ModelCompletion: Sendable {
    var text: String
    var usage: ModelUsage?
    /// A non-streaming provider receives the first complete payload and final payload together.
    var firstResponseLatency: Duration?
}

enum ModelRuntimeStatus: Equatable, Sendable {
    case unloaded
    case loaded(memoryBytes: Int?)
    case unavailable

    var label: String {
        switch self {
        case .unloaded: return "Not loaded"
        case .loaded(let bytes):
            guard let bytes else { return "Loaded" }
            return "Loaded · " + ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .memory)
        case .unavailable: return "Runtime status unavailable"
        }
    }
}

struct ModelRequest: Sendable {
    var prompt: String
    var model: String
    var settings: ModelRuntimeSettings
    var structuredJSON: Bool

    init(prompt: String, model: String, settings: ModelRuntimeSettings = .standard, structuredJSON: Bool = true) {
        self.prompt = prompt
        self.model = model
        self.settings = settings.validated()
        self.structuredJSON = structuredJSON
    }
}

enum AnalystProgress: Equatable, Sendable {
    case generatingQuery
    case repairingQuery
    case readingLedger
    case summarizing
    case calculating
    case projecting
    case reviewing(Int, Int)
    /// The app's own result, ready before the model's optional comment has been checked.
    case calculated(String)
    case choosingStep
    case writing
    case rewording
    case investigating(String, Int, Int)
    /// Verified findings so far, kept if the user stops.
    case investigated(InvestigationDraft)

    var label: String {
        switch self {
        case .generatingQuery: "Choosing how to answer"
        case .repairingQuery: "Correcting the request"
        case .readingLedger: "Reading the ledger"
        case .summarizing: "Checking the wording against the results"
        case .calculating, .calculated, .investigated: "Calculating from your ledger"
        case .projecting: "Running your projection"
        case .choosingStep: "Deciding what to check next"
        case .writing: "Writing a reply"
        case .rewording: "Correcting the wording"
        case .investigating(let title, let read, let limit): "\(title) · read \(read) of up to \(limit)"
        case .reviewing(let step, let total): "Reviewing, step \(step) of \(total)"
        }
    }
}

extension Duration {
    fileprivate var timeInterval: TimeInterval {
        let components = components
        return Double(components.seconds) + Double(components.attoseconds) / 1_000_000_000_000_000_000
    }
}
