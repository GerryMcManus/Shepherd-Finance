import Foundation

extension GoalPlan {
    /// Whole units, because a projection isn’t exact to the cent.
    static func shown(_ value: Double) -> Decimal {
        value.isFinite ? FinancialRounding.round(Decimal(value), scale: 0, mode: .plain) : 0
    }
}

extension GoalProjection {
    /// A percent that never rounds a possible failure up to certainty, or a possible success down to nothing.
    var successPercent: Decimal {
        let whole = FinancialRounding.round(Decimal(successes) * 100 / Decimal(trials), scale: 0, mode: .plain)
        if whole == 100, successes < trials { return 99 }
        if whole == 0, successes > 0 { return 1 }
        return whole
    }
    var successText: String { "\(successes.formatted()) of \(trials.formatted()) trials (\(successPercent)%)" }
    func median(_ point: Point, real: Bool) -> Decimal { GoalPlan.shown(point.value(point.bands[2], real: real)) }
}

/// Goal reads for conversation. They use recorded balances and the assumptions the user saved, and write nothing.
extension FinancialToolRunner {
    static let estimateNotice = "This is an estimate from the assumptions you saved, not a promise."

    private func goalEvidence(_ request: FinancialToolRequest, headline: String, period: String, completeness: CoverageCompleteness, calculation: String) -> ToolEvidence {
        var output = evidence(request, headline: headline, period: period, completeness: completeness, calculation: calculation)
        output.goalsRevision = snapshot.goalsRevision
        output.accounts = "Linked to goals"
        return output
    }

    func goals(_ request: FinancialToolRequest) -> ToolResult {
        let calculation = "Recorded balances of each goal’s accounts, or the amount you entered, compared with its target. No future growth is included."
        let chosen = snapshot.goals.filter { request.goalID == nil || $0.id == request.goalID }
        guard !chosen.isEmpty else {
            return ToolResult(evidence: goalEvidence(request, headline: request.goalID == nil ? "You haven’t saved any goals yet. You can add one in Goals." : "That goal is no longer saved.",
                                                     period: "Today", completeness: .missing, calculation: calculation))
        }
        var sentences: [String] = [], figures: [ToolFigure] = [], notes: [String] = [], rows: [[String: String]] = []
        var isStale = false, missing = 0
        for goal in chosen {
            do {
                let standing = try GoalStanding.read(goal, snapshot: snapshot, now: now, policy: policy)
                let unit = ToolFigure.Unit.money(standing.currency), have = ToolFormat.money(standing.amount, standing.currency)
                let basis: ToolFigure.Basis = goal.accountIDs.isEmpty ? .estimated : .recorded
                figures.append(ToolFigure(label: "\(goal.name), so far", value: standing.amount, unit: unit, basis: basis, subjects: [goal.name], isDetail: chosen.count > 1))
                var row = ["Goal": goal.name, "So far": have, "Date": goal.dateLabel]
                if goal.kind == .savings, let target = goal.target {
                    let share = min(100, FinancialRounding.round(standing.amount / target * 100, scale: 1, mode: .down)), left = max(0, target - standing.amount)
                    sentences.append(left == 0 ? "\(goal.name) has \(have), which meets its \(ToolFormat.money(target, standing.currency)) target."
                        : "\(goal.name) has \(have) of \(ToolFormat.money(target, standing.currency)), or \(share)%, with \(ToolFormat.money(left, standing.currency)) to go by \(goal.dateLabel).")
                    figures += [ToolFigure(label: "\(goal.name), target", value: target, unit: unit, basis: .estimated, subjects: [goal.name], isDetail: chosen.count > 1),
                                ToolFigure(label: "\(goal.name), still needed", value: left, unit: unit, basis: .calculated, subjects: [goal.name], isDetail: chosen.count > 1),
                                ToolFigure(label: "\(goal.name), progress", value: share, unit: .percent, basis: .calculated, subjects: [goal.name], isDetail: chosen.count > 1)]
                    row["Target"] = ToolFormat.money(target, standing.currency)
                    if goal.targetBasis == .todaysMoney { notes.append("\(goal.name)’s target is in today’s money, so the amount needed later rises with inflation.") }
                } else {
                    sentences.append("\(goal.name) has \(have) so far, for retirement in \(goal.dateLabel).")
                }
                if let started = goal.startedWith, let day = goal.startedOn, !goal.accountIDs.isEmpty {
                    figures.append(ToolFigure(label: "\(goal.name), change since \(day.isoString)", value: standing.amount - started, unit: unit, basis: .calculated, subjects: [goal.name], isDetail: chosen.count > 1, isChange: true))
                }
                notes += standing.notes
                isStale = isStale || standing.isStale
                rows.append(row)
            } catch {
                missing += 1
                sentences.append("\(goal.name): \(error.localizedDescription)")
                rows.append(["Goal": goal.name, "So far": "Unavailable", "Date": goal.dateLabel])
            }
        }
        var output = goalEvidence(request, headline: sentences.joined(separator: " "), period: "Today",
                                  completeness: missing == 0 ? .complete : missing == chosen.count ? .missing : .partial, calculation: calculation)
        output.figures = figures
        var seen: Set<String> = []
        output.notes = notes.filter { seen.insert($0).inserted }
        output.hasStaleInputs = isStale
        return ToolResult(evidence: output, rows: rows, totalRows: rows.count)
    }

    func scenario(_ request: FinancialToolRequest) -> ToolResult {
        let calculation = "Monthly steps from today’s starting amount. Each trial draws its own random returns from your average return and volatility."
        func unavailable(_ reason: String) -> ToolResult {
            ToolResult(evidence: goalEvidence(request, headline: reason, period: "No projection", completeness: .missing, calculation: calculation))
        }
        let chosen = request.goalID.flatMap { id in snapshot.goals.first { $0.id == id } } ?? (request.goalID == nil && snapshot.goals.count == 1 ? snapshot.goals[0] : nil)
        guard let goal = chosen else { return unavailable(snapshot.goals.isEmpty ? "You haven’t saved any goals yet, so there is nothing to project." : "That goal is no longer saved.") }
        if !goal.hasOwnAssumptions {
            guard request.goalChanges.map({ $0.annualReturn == nil && $0.volatility == nil && $0.inflation == nil }) ?? true else {
                return unavailable("\(goal.name) works out returns, swings and inflation from market history. To try your own, edit the goal and open Use my own estimates.")
            }
            return afford(affordRequest(goal, request))
        }
        let result: GoalComparison
        do {
            let standing = try GoalStanding.read(goal, snapshot: snapshot, now: now, policy: policy)
            result = try GoalComparison.run(goal, standing: standing, today: today, changes: request.goalChanges)
        } catch is CancellationError {
            return unavailable("You stopped this projection.")
        } catch { return unavailable("\(goal.name) can’t be projected. \(error.localizedDescription)") }

        let saved = result.saved, code = result.standing.currency
        var figures: [ToolFigure] = [ToolFigure(label: "Starting amount", value: result.standing.amount, unit: .money(code), basis: goal.accountIDs.isEmpty ? .estimated : .recorded)]
        for item in result.items {
            let run = item.projection, isDetail = item.role != .saved, unit = ToolFigure.Unit.money(code)
            func add(_ label: String, _ value: Decimal, _ unit: ToolFigure.Unit) {
                figures.append(ToolFigure(label: "\(item.name): \(label)", value: value, unit: unit, basis: .modeled, subjects: [item.name], isDetail: isDetail))
            }
            add("trials that succeed", run.successPercent, .percent)
            add("middle result", run.median(run.end, real: false), unit)
            add("middle result in today’s money", run.median(run.end, real: true), unit)
            add("10th percentile", GoalPlan.shown(run.end.bands[0]), unit)
            add("90th percentile", GoalPlan.shown(run.end.bands[4]), unit)
            add("steady return", GoalPlan.shown(run.end.steady), unit)
            if let needed = run.steadyContributionNeeded { add("monthly amount needed at a steady return", Self.roundedUp(needed), unit) }
        }
        let end = goal.kind == .savings ? goal.date : goal.planThrough
        var output = goalEvidence(request, headline: Self.headline(goal, result, changes: request.goalChanges),
                                  period: "\(saved.plan.firstMonth.label()) to \(end?.label() ?? "the end")", completeness: .complete, calculation: calculation)
        output.accounts = result.standing.accounts
        output.figures = figures
        output.notes = Self.notes(goal, result)
        output.hasStaleInputs = result.standing.isStale
        return ToolResult(evidence: output, support: ToolSupport(goal: result))
    }

    /// Up to the next whole unit, so the amount shown is enough.
    static func roundedUp(_ value: Double) -> Decimal { FinancialRounding.round(Decimal(value), scale: 0, mode: .up) }

    private static func outcome(_ goal: FinancialGoal, _ run: GoalProjection, _ code: String) -> String {
        let nominal = ToolFormat.modeled(run.median(run.end, real: false), code), real = ToolFormat.modeled(run.median(run.end, real: true), code)
        return goal.kind == .savings ? "The middle result is \(nominal), or \(real) in today’s money." : "The middle trial ends with \(nominal) left, or \(real) in today’s money."
    }

    private static func headline(_ goal: FinancialGoal, _ result: GoalComparison, changes: GoalChanges?) -> String {
        let code = result.standing.currency
        func event(_ goal: FinancialGoal) -> String {
            goal.kind == .savings ? "reach \(ToolFormat.modeled(goal.target ?? 0, code))\(goal.targetBasis == .todaysMoney ? " in today’s money" : "") by the end of \(goal.dateLabel)"
                : "pay every planned withdrawal from \(goal.dateLabel) through \(goal.planThrough?.label() ?? "the end")"
        }
        var parts = ["With your saved plan for \(goal.name), \(result.saved.successText) \(event(goal)). \(outcome(goal, result.saved, code))"]
        if let changed = result[.changed], let changes {
            parts.append("With \(ToolFormat.list(changes.describe(code, kind: goal.kind), limit: 9)) instead, \(changed.projection.successText) \(event(changed.goal)). \(outcome(goal, changed.projection, code))")
        } else if let better = result[.better], let worse = result[.worse] {
            parts.append("Your worse case succeeds in \(worse.projection.successPercent)% of trials and your better case in \(better.projection.successPercent)%.")
        }
        parts.append(estimateNotice)
        return parts.joined(separator: " ")
    }

    static func assumptions(_ goal: FinancialGoal, _ code: String) -> String {
        func percent(_ value: Decimal?) -> String { "\(value ?? 0)%" }
        var text = "Assumes \(ToolFormat.money(goal.monthlyContribution ?? 0, code)) a month"
        if let growth = goal.contributionGrowth, growth != 0 { text += ", changing \(percent(growth)) a year" }
        text += ", a \(percent(goal.annualReturn)) average yearly return, \(percent(goal.volatility)) volatility, \(percent(goal.inflation)) inflation and a \(percent(goal.fee)) yearly fee."
        if goal.kind == .retirement {
            text += " Retirement spending is \(ToolFormat.money(goal.yearlySpending ?? 0, code)) a year less \(ToolFormat.money(goal.yearlyIncome ?? 0, code)) of other income, both in today’s money."
        }
        return text
    }

    static func notes(_ goal: FinancialGoal, _ result: GoalComparison) -> [String] {
        let code = result.standing.currency, saved = result.saved
        func shift(_ value: Decimal) -> String { value > 0 ? "+\(value)" : "\(value)" }
        var notes = [
            assumptions(goal, code), GoalComparison.definition(goal, saved),
            "\(saved.trials.formatted()) trials over \(ToolFormat.count(Decimal(saved.plan.months), "month")), with seed \(goal.seed). The same seed and inputs give the same result.",
            "Better case: \(shift(goal.better.annualReturn)) points of return and \(shift(goal.better.inflation)) of inflation. Worse case: \(shift(goal.worse.annualReturn)) and \(shift(goal.worse.inflation))."
        ]
        if goal.volatility == 0 { notes.append("Volatility is 0%, so every trial is the same. This says nothing about market risk.") }
        if goal.kind == .retirement, saved.plan.withdrawal == 0 { notes.append("Other income covers the planned spending, so nothing is withdrawn and every trial succeeds.") }
        if !saved.steadySucceeds, let needed = saved.steadyContributionNeeded {
            notes.append("One option: at a steady return, about \(ToolFormat.modeled(roundedUp(needed), code)) a month would be enough. That alone doesn’t allow for bad years.")
        }
        return notes + result.standing.notes + [GoalComparison.leftOut]
    }
}
