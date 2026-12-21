import Foundation

/// Calendar day in the ledger without time-of-day ambiguity.
struct LedgerDay: Hashable, Comparable, Codable, Sendable, CustomStringConvertible {
    let year: Int
    let month: Int
    let day: Int

    init?(year: Int, month: Int, day: Int) {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = .gmt
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = 0
        components.minute = 0
        components.second = 0
        guard let date = utc.date(from: components) else { return nil }
        let verified = utc.dateComponents([.year, .month, .day], from: date)
        guard verified.year == year, verified.month == month, verified.day == day else { return nil }
        self.year = year
        self.month = month
        self.day = day
    }

    init(from date: Date, in calendar: Calendar) {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        self.year = comps.year ?? 1970
        self.month = comps.month ?? 1
        self.day = comps.day ?? 1
    }

    var description: String { isoString }

    var isoString: String {
        String(format: "%04d-%02d-%02d", year, month, day)
    }

    var yearMonth: LedgerYearMonth {
        LedgerYearMonth(year: year, month: month)!
    }

    static func < (lhs: LedgerDay, rhs: LedgerDay) -> Bool {
        if lhs.year != rhs.year { return lhs.year < rhs.year }
        if lhs.month != rhs.month { return lhs.month < rhs.month }
        return lhs.day < rhs.day
    }

    func startOfDay(in calendar: Calendar) -> Date {
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = 0
        components.minute = 0
        components.second = 0
        if let exact = calendar.date(from: components) {
            return calendar.startOfDay(for: exact)
        }
        // Fallback through GMT noon for nonexistent local midnight transitions if any zone ever skips midnight.
        var gmt = Calendar(identifier: .gregorian)
        gmt.timeZone = .gmt
        let approx = gmt.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
        return calendar.startOfDay(for: approx)
    }

    func addingDays(_ offset: Int, in calendar: Calendar = LedgerCalendar.gmt) -> LedgerDay {
        let base = startOfDay(in: calendar)
        let shifted = calendar.date(byAdding: .day, value: offset, to: base) ?? base
        return LedgerDay(from: shifted, in: calendar)
    }

    func exclusiveNextDayStart(in calendar: Calendar) -> Date {
        let start = startOfDay(in: calendar)
        return calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
    }

    func daysCount(through end: LedgerDay) -> Int {
        guard self <= end else { return 0 }
        let startUTC = startOfDay(in: LedgerCalendar.gmt)
        let endUTC = end.startOfDay(in: LedgerCalendar.gmt)
        let diff = LedgerCalendar.gmt.dateComponents([.day], from: startUTC, to: endUTC).day ?? 0
        return diff + 1
    }
}

/// Year-and-month pair for monthly accounting and emergency runway windows.
struct LedgerYearMonth: Hashable, Comparable, Codable, Sendable, CustomStringConvertible {
    let year: Int
    let month: Int

    init?(year: Int, month: Int) {
        guard (1...12).contains(month), year >= 1 else { return nil }
        self.year = year
        self.month = month
    }

    var description: String {
        String(format: "%04d-%02d", year, month)
    }

    static func < (lhs: LedgerYearMonth, rhs: LedgerYearMonth) -> Bool {
        if lhs.year != rhs.year { return lhs.year < rhs.year }
        return lhs.month < rhs.month
    }

    var firstDay: LedgerDay {
        LedgerDay(year: year, month: month, day: 1)!
    }

    var dayCount: Int {
        let gmt = LedgerCalendar.gmt
        let date = firstDay.startOfDay(in: gmt)
        return gmt.range(of: .day, in: .month, for: date)?.count ?? 30
    }

    var lastDay: LedgerDay {
        LedgerDay(year: year, month: month, day: dayCount)!
    }

    func addingMonths(_ offset: Int) -> LedgerYearMonth {
        let totalMonths = (year * 12 + (month - 1)) + offset
        let targetYear = totalMonths >= 0 ? totalMonths / 12 : ((totalMonths - 11) / 12)
        let targetMonth = ((totalMonths % 12) + 12) % 12 + 1
        return LedgerYearMonth(year: targetYear, month: targetMonth)!
    }

    func label(in timeZone: TimeZone = .gmt, locale: Locale = Locale(identifier: "en_US_POSIX")) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let date = firstDay.startOfDay(in: cal)
        let formatter = DateFormatter()
        formatter.calendar = cal
        formatter.timeZone = timeZone
        formatter.locale = locale
        formatter.dateFormat = "MMM yyyy"
        return formatter.string(from: date)
    }
}

enum LedgerDatePreset: Equatable, Hashable, Codable, Sendable {
    case currentMonthToDate
    case previousMonth
    case trailing30Days
    case yearToDate
    case trailing12Months
    case allTime
    case month(year: Int, month: Int)
    case custom(start: LedgerDay, end: LedgerDay)
}

enum LedgerDateInterpretation: String, Codable, CaseIterable, Sendable {
    /// Treats exact midnight-UTC dates (`00:00:00 UTC`, used by CSV parsers and
    /// `PendingTransaction.ledgerDay`) and EOD observation timestamps (`23:59:59 UTC`)
    /// as calendar ledger days rather than shifting them across local timezones, while
    /// comparing wall-clock timestamps against local inclusive start / exclusive next-day end.
    case respectImportedLedgerDays
    /// Evaluates every `Date` strictly as a wall-clock instant in the ledger calendar.
    case localInstantsOnly
}

struct LedgerComparisonScope: Equatable, Codable, Sendable {
    let startDay: LedgerDay
    let endDay: LedgerDay
    let localStart: Date
    let localExclusiveEnd: Date
    let dayCount: Int
    let isPartialElapsed: Bool
    let label: String
}

struct LedgerDateScope: Equatable, Codable, Sendable {
    let preset: LedgerDatePreset
    let startDay: LedgerDay?
    let endDay: LedgerDay?
    let localStart: Date?
    let localExclusiveEnd: Date?
    let timeZoneIdentifier: String
    let isPartial: Bool
    let elapsedDays: Int?
    let totalPeriodDays: Int?
    let label: String
    let comparisonScope: LedgerComparisonScope?
    let isValid: Bool
    let validationMessage: String?
}

enum LedgerCalendar {
    static let gmt: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .gmt
        return cal
    }()

    static func calendar(for timeZoneIdentifier: String) -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: timeZoneIdentifier) ?? .current
        return cal
    }

    /// Detects dates created at exact midnight UTC (`00:00:00 GMT`) by CSV/pending importers.
    static func isMidnightUTCLedgerDay(_ date: Date) -> Bool {
        let seconds = date.timeIntervalSince1970
        guard seconds.isFinite else { return false }
        let rounded = seconds.rounded()
        guard abs(seconds - rounded) < 0.000_001 else { return false }
        let intSeconds = Int64(rounded)
        return ((intSeconds % 86_400) + 86_400) % 86_400 == 0
    }

    /// Detects end-of-day UTC balance observations (`23:59:59 GMT`) stored by `ReconciliationView`.
    static func isEndOfDayUTCObservation(_ date: Date) -> Bool {
        let seconds = date.timeIntervalSince1970
        guard seconds.isFinite else { return false }
        let rounded = seconds.rounded()
        guard abs(seconds - rounded) < 0.000_001 else { return false }
        let intSeconds = Int64(rounded)
        return ((intSeconds % 86_400) + 86_400) % 86_400 == 86_399
    }

    static func ledgerDay(
        for date: Date,
        interpretation: LedgerDateInterpretation = .respectImportedLedgerDays,
        calendar: Calendar
    ) -> LedgerDay {
        switch interpretation {
        case .respectImportedLedgerDays:
            if isMidnightUTCLedgerDay(date) || isEndOfDayUTCObservation(date) {
                return LedgerDay(from: date, in: gmt)
            }
            return LedgerDay(from: date, in: calendar)
        case .localInstantsOnly:
            return LedgerDay(from: date, in: calendar)
        }
    }

    static func contains(
        date: Date,
        in scope: LedgerDateScope,
        interpretation: LedgerDateInterpretation = .respectImportedLedgerDays,
        calendar: Calendar
    ) -> Bool {
        guard scope.isValid else { return false }
        guard let startDay = scope.startDay, let endDay = scope.endDay,
              let localStart = scope.localStart, let localExclusiveEnd = scope.localExclusiveEnd else {
            return true // Unbounded .allTime
        }
        switch interpretation {
        case .respectImportedLedgerDays:
            if isMidnightUTCLedgerDay(date) || isEndOfDayUTCObservation(date) {
                let day = LedgerDay(from: date, in: gmt)
                return day >= startDay && day <= endDay
            }
            return date >= localStart && date < localExclusiveEnd
        case .localInstantsOnly:
            return date >= localStart && date < localExclusiveEnd
        }
    }

    static func resolveScope(
        _ preset: LedgerDatePreset,
        asOf now: Date = Date(),
        calendar: Calendar = .current,
        earliestDataDay: LedgerDay? = nil,
        latestDataDay: LedgerDay? = nil
    ) -> LedgerDateScope {
        let today = LedgerDay(from: now, in: calendar)
        let tzID = calendar.timeZone.identifier

        switch preset {
        case .currentMonthToDate:
            let month = today.yearMonth
            let start = month.firstDay
            let totalDays = month.dayCount
            let elapsed = start.daysCount(through: today)
            let isPartial = today < month.lastDay
            let prevMonth = month.addingMonths(-1)
            let compEndDayNumber = isPartial ? min(today.day, prevMonth.dayCount) : prevMonth.dayCount
            let compStart = prevMonth.firstDay
            let compEnd = LedgerDay(year: prevMonth.year, month: prevMonth.month, day: compEndDayNumber)!
            let compCount = compStart.daysCount(through: compEnd)
            let comparison = LedgerComparisonScope(
                startDay: compStart,
                endDay: compEnd,
                localStart: compStart.startOfDay(in: calendar),
                localExclusiveEnd: compEnd.exclusiveNextDayStart(in: calendar),
                dayCount: compCount,
                isPartialElapsed: isPartial,
                label: isPartial
                    ? "\(prevMonth.label(in: calendar.timeZone)) 1–\(compEnd.day) (elapsed comparison)"
                    : prevMonth.label(in: calendar.timeZone)
            )
            let label = isPartial
                ? "\(month.label(in: calendar.timeZone)) (1–\(today.day), partial)"
                : month.label(in: calendar.timeZone)
            return LedgerDateScope(
                preset: preset,
                startDay: start,
                endDay: today,
                localStart: start.startOfDay(in: calendar),
                localExclusiveEnd: today.exclusiveNextDayStart(in: calendar),
                timeZoneIdentifier: tzID,
                isPartial: isPartial,
                elapsedDays: elapsed,
                totalPeriodDays: totalDays,
                label: label,
                comparisonScope: comparison,
                isValid: true,
                validationMessage: nil
            )

        case .previousMonth:
            let prev = today.yearMonth.addingMonths(-1)
            let prior = prev.addingMonths(-1)
            let start = prev.firstDay
            let end = prev.lastDay
            let comparison = LedgerComparisonScope(
                startDay: prior.firstDay,
                endDay: prior.lastDay,
                localStart: prior.firstDay.startOfDay(in: calendar),
                localExclusiveEnd: prior.lastDay.exclusiveNextDayStart(in: calendar),
                dayCount: prior.dayCount,
                isPartialElapsed: false,
                label: prior.label(in: calendar.timeZone)
            )
            return LedgerDateScope(
                preset: preset,
                startDay: start,
                endDay: end,
                localStart: start.startOfDay(in: calendar),
                localExclusiveEnd: end.exclusiveNextDayStart(in: calendar),
                timeZoneIdentifier: tzID,
                isPartial: false,
                elapsedDays: prev.dayCount,
                totalPeriodDays: prev.dayCount,
                label: prev.label(in: calendar.timeZone),
                comparisonScope: comparison,
                isValid: true,
                validationMessage: nil
            )

        case .trailing30Days:
            let start = today.addingDays(-29, in: gmt)
            let compEnd = start.addingDays(-1, in: gmt)
            let compStart = compEnd.addingDays(-29, in: gmt)
            let comparison = LedgerComparisonScope(
                startDay: compStart,
                endDay: compEnd,
                localStart: compStart.startOfDay(in: calendar),
                localExclusiveEnd: compEnd.exclusiveNextDayStart(in: calendar),
                dayCount: 30,
                isPartialElapsed: false,
                label: "Prior 30 days (\(compStart.isoString) to \(compEnd.isoString))"
            )
            return LedgerDateScope(
                preset: preset,
                startDay: start,
                endDay: today,
                localStart: start.startOfDay(in: calendar),
                localExclusiveEnd: today.exclusiveNextDayStart(in: calendar),
                timeZoneIdentifier: tzID,
                isPartial: false,
                elapsedDays: 30,
                totalPeriodDays: 30,
                label: "Trailing 30 days (\(start.isoString) to \(today.isoString))",
                comparisonScope: comparison,
                isValid: true,
                validationMessage: nil
            )

        case .yearToDate:
            let start = LedgerDay(year: today.year, month: 1, day: 1)!
            let dec31 = LedgerDay(year: today.year, month: 12, day: 31)!
            let isPartial = today < dec31
            let totalDays = start.daysCount(through: dec31)
            let elapsed = start.daysCount(through: today)
            let prevYear = today.year - 1
            let compStart = LedgerDay(year: prevYear, month: 1, day: 1)
            let compEndMonth = LedgerYearMonth(year: prevYear, month: today.month)
            let compEnd = compEndMonth.flatMap { ym in
                LedgerDay(year: prevYear, month: today.month, day: min(today.day, ym.dayCount))
            }
            let comparison: LedgerComparisonScope? = if let compStart, let compEnd {
                LedgerComparisonScope(
                    startDay: compStart,
                    endDay: compEnd,
                    localStart: compStart.startOfDay(in: calendar),
                    localExclusiveEnd: compEnd.exclusiveNextDayStart(in: calendar),
                    dayCount: compStart.daysCount(through: compEnd),
                    isPartialElapsed: isPartial,
                    label: isPartial
                        ? "\(prevYear) YTD through \(compEnd.isoString) (elapsed comparison)"
                        : "\(prevYear) full year"
                )
            } else {
                nil
            }
            return LedgerDateScope(
                preset: preset,
                startDay: start,
                endDay: today,
                localStart: start.startOfDay(in: calendar),
                localExclusiveEnd: today.exclusiveNextDayStart(in: calendar),
                timeZoneIdentifier: tzID,
                isPartial: isPartial,
                elapsedDays: elapsed,
                totalPeriodDays: totalDays,
                label: isPartial ? "\(today.year) YTD through \(today.isoString) (partial)" : "\(today.year) full year",
                comparisonScope: comparison,
                isValid: true,
                validationMessage: nil
            )

        case .trailing12Months:
            let exclusiveNext = today.addingDays(1, in: gmt)
            let exclusiveNextStartUTC = exclusiveNext.startOfDay(in: gmt)
            let startUTC = gmt.date(byAdding: .month, value: -12, to: exclusiveNextStartUTC) ?? exclusiveNextStartUTC
            let start = LedgerDay(from: startUTC, in: gmt)
            let days = start.daysCount(through: today)

            let priorEnd = start.addingDays(-1, in: gmt)
            let priorStartUTC = gmt.date(byAdding: .month, value: -12, to: start.startOfDay(in: gmt)) ?? start.startOfDay(in: gmt)
            let priorStart = LedgerDay(from: priorStartUTC, in: gmt)
            let comparison = LedgerComparisonScope(
                startDay: priorStart,
                endDay: priorEnd,
                localStart: priorStart.startOfDay(in: calendar),
                localExclusiveEnd: priorEnd.exclusiveNextDayStart(in: calendar),
                dayCount: priorStart.daysCount(through: priorEnd),
                isPartialElapsed: false,
                label: "Prior 12 months (\(priorStart.isoString) to \(priorEnd.isoString))"
            )
            return LedgerDateScope(
                preset: preset,
                startDay: start,
                endDay: today,
                localStart: start.startOfDay(in: calendar),
                localExclusiveEnd: today.exclusiveNextDayStart(in: calendar),
                timeZoneIdentifier: tzID,
                isPartial: false,
                elapsedDays: days,
                totalPeriodDays: days,
                label: "Trailing 12 months (\(start.isoString) to \(today.isoString))",
                comparisonScope: comparison,
                isValid: true,
                validationMessage: nil
            )

        case .allTime:
            if let earliestDataDay, let latestDataDay, earliestDataDay <= latestDataDay {
                let days = earliestDataDay.daysCount(through: latestDataDay)
                return LedgerDateScope(
                    preset: preset,
                    startDay: earliestDataDay,
                    endDay: latestDataDay,
                    localStart: earliestDataDay.startOfDay(in: calendar),
                    localExclusiveEnd: latestDataDay.exclusiveNextDayStart(in: calendar),
                    timeZoneIdentifier: tzID,
                    isPartial: false,
                    elapsedDays: days,
                    totalPeriodDays: days,
                    label: "All time (\(earliestDataDay.isoString) to \(latestDataDay.isoString))",
                    comparisonScope: nil,
                    isValid: true,
                    validationMessage: nil
                )
            }
            return LedgerDateScope(
                preset: preset,
                startDay: nil,
                endDay: nil,
                localStart: nil,
                localExclusiveEnd: nil,
                timeZoneIdentifier: tzID,
                isPartial: false,
                elapsedDays: nil,
                totalPeriodDays: nil,
                label: "All time",
                comparisonScope: nil,
                isValid: true,
                validationMessage: nil
            )

        case .month(let year, let month):
            guard let ym = LedgerYearMonth(year: year, month: month) else {
                return LedgerDateScope(
                    preset: preset,
                    startDay: nil,
                    endDay: nil,
                    localStart: nil,
                    localExclusiveEnd: nil,
                    timeZoneIdentifier: tzID,
                    isPartial: false,
                    elapsedDays: nil,
                    totalPeriodDays: nil,
                    label: "Invalid month",
                    comparisonScope: nil,
                    isValid: false,
                    validationMessage: "Invalid year or month (\(year)-\(month))."
                )
            }
            let start = ym.firstDay
            let end = ym.lastDay
            let prior = ym.addingMonths(-1)
            let comparison = LedgerComparisonScope(
                startDay: prior.firstDay,
                endDay: prior.lastDay,
                localStart: prior.firstDay.startOfDay(in: calendar),
                localExclusiveEnd: prior.lastDay.exclusiveNextDayStart(in: calendar),
                dayCount: prior.dayCount,
                isPartialElapsed: false,
                label: prior.label(in: calendar.timeZone)
            )
            return LedgerDateScope(
                preset: preset,
                startDay: start,
                endDay: end,
                localStart: start.startOfDay(in: calendar),
                localExclusiveEnd: end.exclusiveNextDayStart(in: calendar),
                timeZoneIdentifier: tzID,
                isPartial: false,
                elapsedDays: ym.dayCount,
                totalPeriodDays: ym.dayCount,
                label: ym.label(in: calendar.timeZone),
                comparisonScope: comparison,
                isValid: true,
                validationMessage: nil
            )

        case .custom(let start, let end):
            guard start <= end else {
                return LedgerDateScope(
                    preset: preset,
                    startDay: start,
                    endDay: end,
                    localStart: nil,
                    localExclusiveEnd: nil,
                    timeZoneIdentifier: tzID,
                    isPartial: false,
                    elapsedDays: nil,
                    totalPeriodDays: nil,
                    label: "Invalid custom range",
                    comparisonScope: nil,
                    isValid: false,
                    validationMessage: "Start date (\(start.isoString)) must be on or before end date (\(end.isoString))."
                )
            }
            let days = start.daysCount(through: end)
            let compEnd = start.addingDays(-1, in: gmt)
            let compStart = compEnd.addingDays(-(days - 1), in: gmt)
            let comparison = LedgerComparisonScope(
                startDay: compStart,
                endDay: compEnd,
                localStart: compStart.startOfDay(in: calendar),
                localExclusiveEnd: compEnd.exclusiveNextDayStart(in: calendar),
                dayCount: days,
                isPartialElapsed: false,
                label: "Prior \(days)-day period (\(compStart.isoString) to \(compEnd.isoString))"
            )
            return LedgerDateScope(
                preset: preset,
                startDay: start,
                endDay: end,
                localStart: start.startOfDay(in: calendar),
                localExclusiveEnd: end.exclusiveNextDayStart(in: calendar),
                timeZoneIdentifier: tzID,
                isPartial: false,
                elapsedDays: days,
                totalPeriodDays: days,
                label: "\(start.isoString) to \(end.isoString)",
                comparisonScope: comparison,
                isValid: true,
                validationMessage: nil
            )
        }
    }
}
