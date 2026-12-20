import Foundation
struct PortfolioAdvice: Sendable { let safetyNotes: [String]; let nextDollar: String }
actor PortfolioAdvisorService {
    func advise(metrics: PortfolioMetrics) async -> PortfolioAdvice { var notes: [String] = []; if metrics.runwayMonths < 3 { notes.append("Prioritize a cash reserve before increasing risk.") }; if metrics.maxDrawdown < -0.20 { notes.append("Portfolio has experienced a drawdown over 20%.") }; return PortfolioAdvice(safetyNotes: notes, nextDollar: metrics.runwayMonths < 6 ? "Direct the next dollar to your emergency fund." : "Invest according to your target allocation.") }
}
