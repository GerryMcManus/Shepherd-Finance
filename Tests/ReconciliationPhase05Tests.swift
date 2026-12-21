import XCTest
import GRDB
@testable import LocalFinanceApp

final class ReconciliationPhase05Tests: XCTestCase {
    private var utcCalendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .gmt
        return cal
    }

    private func utcDate(_ year: Int, _ month: Int, _ day: Int, hour: Int = 0) -> Date {
        utcCalendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    func testOverlappingFilesIdenticalPurchasesConflictReviewRollbackAndReimport() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let db = DatabaseManager(directory: directory)
        try await db.open(key: Data(repeating: 33, count: 32))

        let checking = Account(name: "Checking", institution: "Bank", kind: .checking, balance: 500)
        try await db.save(accounts: [checking])

        // 1. Two identical legitimate purchases on the same day in File 1.
        let file1 = directory.appendingPathComponent("april_part1.csv")
        try """
        Date,Description,Amount
        04/12/2026,Corner Coffee,-4.50
        04/12/2026,Corner Coffee,-4.50
        04/14/2026,Green Grocer,-30.00
        """.write(to: file1, atomically: true, encoding: .utf8)

        let parsed1 = try BankCSVParser().parse(file1, accountID: checking.id)
        let staged1 = try await db.stageTransactionImport(
            account: checking,
            isNewAccount: false,
            parsed: parsed1,
            sourceType: "Bank",
            sourceName: file1.lastPathComponent,
            fileFingerprint: try ImportStagingEngine.fileFingerprint(for: file1),
            signInterpretation: "Negative = outflow"
        )
        XCTAssertEqual(staged1.parsedCount, 3)
        XCTAssertEqual(staged1.newCount, 3)
        XCTAssertEqual(staged1.duplicateCount, 0)
        XCTAssertEqual(staged1.conflictCount, 0)

        let batch1 = try await db.commitStagedImport(staged1)
        XCTAssertEqual(batch1.newCount, 3)
        let initialSaved = try await db.fetchTransactions()
        XCTAssertEqual(initialSaved.count, 3)
        // Importing transactions must leave account balance unchanged.
        let accountsAfter1 = try await db.fetchAccounts()
        XCTAssertEqual(accountsAfter1.first?.balance, 500)

        // 2. Idempotent repeat import of exact same file.
        let replay = try await db.stageTransactionImport(
            account: checking,
            isNewAccount: false,
            parsed: parsed1,
            sourceType: "Bank",
            sourceName: file1.lastPathComponent,
            fileFingerprint: try ImportStagingEngine.fileFingerprint(for: file1),
            signInterpretation: "Negative = outflow"
        )
        XCTAssertEqual(replay.newCount, 0)
        XCTAssertEqual(replay.duplicateCount, 3)
        XCTAssertEqual(replay.skippedCount, 3)

        // 3. Overlapping file using ISO dates (different raw sourceIDs) + 1 genuinely new row.
        let file2 = directory.appendingPathComponent("april_overlap.csv")
        try """
        Date,Description,Amount
        2026-04-12,Corner Coffee,-4.50
        2026-04-12,Corner Coffee,-4.50
        2026-04-18,Bookstore,-18.00
        """.write(to: file2, atomically: true, encoding: .utf8)

        let parsed2 = try BankCSVParser().parse(file2, accountID: checking.id)
        var staged2 = try await db.stageTransactionImport(
            account: checking,
            isNewAccount: false,
            parsed: parsed2,
            sourceType: "Bank",
            sourceName: file2.lastPathComponent,
            fileFingerprint: try ImportStagingEngine.fileFingerprint(for: file2),
            signInterpretation: "Negative = outflow"
        )
        XCTAssertEqual(staged2.parsedCount, 3)
        XCTAssertEqual(staged2.newCount, 1)
        XCTAssertEqual(staged2.conflictCount, 2)
        XCTAssertTrue(staged2.conflicts.allSatisfy { $0.reason == .possibleOverlap && $0.resolution == .skip })

        // Link a pending item to the incoming Bookstore purchase during commit, then test rollback!
        let pendingBook = PendingTransaction(
            accountID: checking.id,
            day: utcDate(2026, 4, 17),
            merchant: "Bookstore",
            amount: -18,
            sourceID: "pending-book-1"
        )
        try await db.addPending([pendingBook], today: utcDate(2026, 4, 18))
        let batch2 = try await db.commitStagedImport(staged2, today: utcDate(2026, 4, 18))
        let txCount2 = try await db.fetchTransactions().count
        let pendingAfter2 = try await db.fetchPending()
        XCTAssertEqual(txCount2, 4)
        XCTAssertTrue(pendingAfter2.isEmpty)

        // Roll back batch 2: Bookstore is removed and pending item reopens!
        try await db.rollbackImportBatch(id: batch2.id, today: utcDate(2026, 4, 18))
        let txCountRollback = try await db.fetchTransactions().count
        let pendingAfterRollback = try await db.fetchPending()
        XCTAssertEqual(txCountRollback, 3)
        XCTAssertEqual(pendingAfterRollback.map(\.sourceID), ["pending-book-1"])

        // Test replaceExisting conflict & reversible rollback on same sourceID with modified amount.
        let modifiedRow = Transaction(
            accountID: checking.id,
            postedAt: utcDate(2026, 4, 14),
            merchant: "Green Grocer",
            amount: -32,
            sourceID: parsed1[2].sourceID
        )
        var conflictStaged = try await db.stageTransactionImport(
            account: checking,
            isNewAccount: false,
            parsed: [modifiedRow],
            sourceType: "Bank",
            sourceName: "correction.csv",
            fileFingerprint: "corr",
            signInterpretation: "Negative = outflow"
        )
        XCTAssertEqual(conflictStaged.conflictCount, 1)
        XCTAssertEqual(conflictStaged.conflicts[0].reason, .sameSourceDifferentContent)
        conflictStaged.conflicts[0].resolution = .replaceExisting

        let batch3 = try await db.commitStagedImport(conflictStaged)
        let afterReplace = try await db.fetchTransactions().first { $0.sourceID == parsed1[2].sourceID }
        XCTAssertEqual(afterReplace?.amount, -32)

        try await db.rollbackImportBatch(id: batch3.id)
        let restored = try await db.fetchTransactions().first { $0.sourceID == parsed1[2].sourceID }
        XCTAssertEqual(restored?.amount, -30)

        // Reimport batch 2 cleanly after earlier rollback.
        staged2 = try await db.stageTransactionImport(
            account: checking,
            isNewAccount: false,
            parsed: parsed2,
            sourceType: "Bank",
            sourceName: file2.lastPathComponent,
            fileFingerprint: try ImportStagingEngine.fileFingerprint(for: file2),
            signInterpretation: "Negative = outflow"
        )
        XCTAssertEqual(staged2.newCount, 1)
        _ = try await db.commitStagedImport(staged2, today: utcDate(2026, 4, 18))
        let txCountFinal = try await db.fetchTransactions().count
        XCTAssertEqual(txCountFinal, 4)
    }

    func testCrossMonthOneSidedCompetingSplitFeeTransfersAndReversibleApproval() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let db = DatabaseManager(directory: directory)
        try await db.open(key: Data(repeating: 44, count: 32))

        let checking = Account(name: "Checking", institution: "Bank", kind: .checking, balance: 2_000)
        let savings = Account(name: "Savings", institution: "Bank", kind: .savings, balance: 5_000)
        let card = Account(name: "Rewards Card", institution: "Bank", kind: .creditCard, balance: -400)
        try await db.save(accounts: [checking, savings, card])

        // 1. Cross-month transfer (Nov 30 -> Dec 2), with prior manual flag preserved on outflow.
        let crossOut = Transaction(accountID: checking.id, postedAt: utcDate(2026, 11, 30), merchant: "Transfer to Savings", amount: -500, isTransfer: true)
        let crossIn = Transaction(accountID: savings.id, postedAt: utcDate(2026, 12, 2), merchant: "Transfer from Checking", amount: 500, isTransfer: false)

        // 2. Credit card payment pair.
        let cardOut = Transaction(accountID: checking.id, postedAt: utcDate(2026, 11, 15), merchant: "Card Autopay", amount: -300)
        let cardIn = Transaction(accountID: card.id, postedAt: utcDate(2026, 11, 16), merchant: "Payment Thank You", amount: 300)

        // 3. Competing matches ($100 out twice vs $100 in once).
        let compOut1 = Transaction(accountID: checking.id, postedAt: utcDate(2026, 11, 10), merchant: "Transfer A", amount: -100)
        let compOut2 = Transaction(accountID: checking.id, postedAt: utcDate(2026, 11, 11), merchant: "Transfer B", amount: -100)
        let compIn = Transaction(accountID: savings.id, postedAt: utcDate(2026, 11, 11), merchant: "Deposit", amount: 100)

        // 4. Fee difference ($105 out vs $100 in -> $5 fee).
        let feeOut = Transaction(accountID: checking.id, postedAt: utcDate(2026, 11, 20), merchant: "Wire Transfer", amount: -105)
        let feeIn = Transaction(accountID: savings.id, postedAt: utcDate(2026, 11, 21), merchant: "Wire Received", amount: 100)

        // 5. Split payment ($120 + $80 -> $200 card inflow).
        let split1 = Transaction(accountID: checking.id, postedAt: utcDate(2026, 11, 24), merchant: "Part 1", amount: -120)
        let split2 = Transaction(accountID: savings.id, postedAt: utcDate(2026, 11, 24), merchant: "Part 2", amount: -80)
        let splitIn = Transaction(accountID: card.id, postedAt: utcDate(2026, 11, 25), merchant: "Payment Received", amount: 200)

        // 6. One-sided transfer (no matching leg).
        let oneSided = Transaction(accountID: checking.id, postedAt: utcDate(2026, 11, 28), merchant: "ACH Transfer External", amount: -250)

        try await db.save(transactions: [
            crossOut, crossIn, cardOut, cardIn,
            compOut1, compOut2, compIn,
            feeOut, feeIn,
            split1, split2, splitIn,
            oneSided
        ])

        let candidates = try await db.syncTransferCandidates()

        let crossCandidate = try XCTUnwrap(candidates.first { $0.outflowID == crossOut.id && $0.inflowID == crossIn.id })
        XCTAssertTrue(crossCandidate.crossesMonth)
        XCTAssertEqual(crossCandidate.kind, .internalTransfer)

        let cardCandidate = try XCTUnwrap(candidates.first { $0.outflowID == cardOut.id && $0.inflowID == cardIn.id })
        XCTAssertEqual(cardCandidate.kind, .cardPayment)

        let competingCandidates = candidates.filter { $0.inflowID == compIn.id }
        XCTAssertEqual(competingCandidates.count, 2)
        XCTAssertTrue(competingCandidates.allSatisfy { $0.requiresReview && $0.uncertaintyReason == .competingMatches })

        let feeCandidate = try XCTUnwrap(candidates.first { $0.outflowID == feeOut.id && $0.inflowID == feeIn.id })
        XCTAssertEqual(feeCandidate.uncertaintyReason, .feeDifference(5))
        XCTAssertTrue(feeCandidate.requiresReview)

        let splitCandidate = try XCTUnwrap(candidates.first { $0.inflowID == splitIn.id })
        XCTAssertEqual(splitCandidate.uncertaintyReason, .splitPayment)
        XCTAssertNotNil(splitCandidate.secondaryOutflowID)

        let missingCandidate = try XCTUnwrap(candidates.first { $0.outflowID == oneSided.id && $0.inflowID == nil })
        XCTAssertEqual(missingCandidate.kind, .missingLeg)
        XCTAssertEqual(missingCandidate.uncertaintyReason, .missingCounterpart)

        // Approve cross-month candidate -> both legs marked isTransfer = true.
        try await db.resolveTransferCandidate(id: crossCandidate.id, decision: .approved)
        var txs = Dictionary(uniqueKeysWithValues: try await db.fetchTransactions().map { ($0.id, $0) })
        XCTAssertEqual(txs[crossOut.id]?.isTransfer, true)
        XCTAssertEqual(txs[crossIn.id]?.isTransfer, true)

        // Undo approval -> crossOut preserves its original isTransfer == true, while crossIn reverts to false!
        try await db.resolveTransferCandidate(id: crossCandidate.id, decision: .pendingReview)
        txs = Dictionary(uniqueKeysWithValues: try await db.fetchTransactions().map { ($0.id, $0) })
        XCTAssertEqual(txs[crossOut.id]?.isTransfer, true)
        XCTAssertEqual(txs[crossIn.id]?.isTransfer, false)
    }

    func testBalanceReconciliationDebtSignsRefundsDiscrepanciesPendingAndBrokerageValuation() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let db = DatabaseManager(directory: directory)
        try await db.open(key: Data(repeating: 55, count: 32))

        // Credit card reconciliation with debt sign conventions, refunds, transfer payment, and overpayment.
        let card = Account(name: "Card", institution: "Bank", kind: .creditCard, balance: 20)
        let brokerage = Account(name: "Brokerage", institution: "Brokerage", kind: .brokerage, balance: 1_350)
        try await db.save(accounts: [card, brokerage])

        // Opening statement shows $100 owed under positiveMeansDebt -> normalized signed = -100.
        let cardOpening = BalanceObservation(
            accountID: card.id,
            effectiveDate: utcDate(2026, 10, 31, hour: 23),
            cutoffBoundary: .endOfDay,
            rawAmount: 100,
            accountKind: card.kind,
            debtConvention: .positiveMeansDebt,
            sourceKind: .statementImport,
            provenance: "Oct statement"
        )
        // Closing statement shows -$20 (overpayment) under positiveMeansDebt -> normalized signed = +20.
        let cardClosing = BalanceObservation(
            accountID: card.id,
            effectiveDate: utcDate(2026, 11, 30, hour: 23),
            cutoffBoundary: .endOfDay,
            rawAmount: -20,
            accountKind: card.kind,
            debtConvention: .positiveMeansDebt,
            sourceKind: .statementImport,
            provenance: "Nov statement"
        )
        // Signed convention must never double-negate an already negative debt.
        XCTAssertEqual(DebtSignConvention.signed.normalizedSignedBalance(raw: -100, accountKind: .creditCard), -100)
        XCTAssertEqual(cardOpening.signedBalance, -100)
        XCTAssertEqual(cardClosing.signedBalance, 20)

        try await db.saveBalanceObservation(cardOpening)
        try await db.saveBalanceObservation(cardClosing)

        // Movements: purchase -50, refund +10, payment +160 (net +120 => -100 + 120 = +20 exact!).
        let txPurchase = Transaction(accountID: card.id, postedAt: utcDate(2026, 11, 5), merchant: "Store", amount: -50)
        let txRefund = Transaction(accountID: card.id, postedAt: utcDate(2026, 11, 8), merchant: "Store Refund", amount: 10)
        let txPayment = Transaction(accountID: card.id, postedAt: utcDate(2026, 11, 20), merchant: "Payment", amount: 160, isTransfer: true)
        try await db.save(transactions: [txPurchase, txRefund, txPayment])

        // Pending purchase of -$18 must be excluded from posted reconciliation!
        let pendingCard = PendingTransaction(accountID: card.id, day: utcDate(2026, 11, 29), merchant: "Pending Cafe", amount: -18, sourceID: "p-18")
        try await db.addPending([pendingCard], today: utcDate(2026, 11, 29))

        let cardReport = BalanceReconciliationEngine.reconcile(
            account: card,
            observations: try await db.fetchBalanceObservations(accountID: card.id),
            postedTransactions: try await db.fetchTransactions(),
            pendingTransactions: try await db.fetchPending()
        )
        XCTAssertEqual(cardReport.intervals.count, 1)
        let interval = try XCTUnwrap(cardReport.intervals.first)
        XCTAssertTrue(interval.isExact)
        XCTAssertEqual(interval.discrepancy, 0)
        XCTAssertEqual(interval.postedMovementsSum, 120)
        XCTAssertEqual(interval.transferLegCount, 1)
        XCTAssertEqual(interval.excludedPendingCount, 1)
        XCTAssertEqual(interval.excludedPendingSum, -18)

        // Now add a third observation 65 days later that is off by +$18 (visible discrepancy & missing-period warning).
        let cardGapObs = BalanceObservation(
            accountID: card.id,
            effectiveDate: utcDate(2027, 2, 3, hour: 23),
            cutoffBoundary: .endOfDay,
            rawAmount: 38,
            accountKind: card.kind,
            debtConvention: .signed,
            sourceKind: .manual,
            provenance: "Feb check"
        )
        try await db.saveBalanceObservation(cardGapObs)
        let pendingGap = PendingTransaction(accountID: card.id, day: utcDate(2027, 1, 15), merchant: "Late Cafe", amount: -18, sourceID: "p-gap")
        try await db.addPending([pendingGap], today: utcDate(2027, 1, 15))

        let cardReport2 = BalanceReconciliationEngine.reconcile(
            account: card,
            observations: try await db.fetchBalanceObservations(accountID: card.id),
            postedTransactions: try await db.fetchTransactions(),
            pendingTransactions: try await db.fetchPending()
        )
        XCTAssertEqual(cardReport2.intervals.count, 2)
        let secondInterval = cardReport2.intervals[1]
        XCTAssertFalse(secondInterval.isExact)
        XCTAssertEqual(secondInterval.discrepancy, 18)
        XCTAssertTrue(secondInterval.warnings.contains { $0.contains("missing statement period") })
        XCTAssertTrue(secondInterval.candidateCauses.contains { $0.contains("pending") || $0.contains("Pending") })

        // Brokerage valuation separation: opening $1,000 + $200 cash deposit, closing $1,350 -> $150 market gain separated.
        let brokOpening = BalanceObservation(
            accountID: brokerage.id,
            effectiveDate: utcDate(2026, 11, 1),
            cutoffBoundary: .endOfDay,
            rawAmount: 1_000,
            accountKind: .brokerage,
            sourceKind: .brokerageSnapshot,
            provenance: "Positions Nov 1"
        )
        try await db.saveBalanceObservation(brokOpening)
        try await db.save(transactions: [Transaction(accountID: brokerage.id, postedAt: utcDate(2026, 11, 10), merchant: "Cash Deposit", amount: 200)])
        try await db.importBrokeragePositions(
            account: brokerage,
            brokerageNumber: "BRK-99",
            holdings: [Holding(accountID: brokerage.id, symbol: "VTI", name: "Index", quantity: 10, costBasis: 1_200, marketPrice: 135, currentValue: 1_350)],
            importedAt: utcDate(2026, 11, 30, hour: 16)
        )

        let brokReport = BalanceReconciliationEngine.reconcile(
            account: brokerage,
            observations: try await db.fetchBalanceObservations(accountID: brokerage.id),
            postedTransactions: try await db.fetchTransactions(),
            pendingTransactions: []
        )
        let brokInterval = try XCTUnwrap(brokReport.intervals.first)
        XCTAssertEqual(brokInterval.postedMovementsSum, 200)
        XCTAssertEqual(brokInterval.valuationChange, 150)
        XCTAssertEqual(brokInterval.discrepancy, 0)
        XCTAssertTrue(brokInterval.warnings.contains { $0.contains("valuation") })
    }

    func testAtomicCommitRollbackOnFailure() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let db = DatabaseManager(directory: directory)
        try await db.open(key: Data(repeating: 66, count: 32))

        let validAccount = Account(name: "Checking", institution: "Bank", kind: .checking, balance: 100)
        let invalidTx = Transaction(accountID: UUID(), postedAt: Date(), merchant: "Bad FK", amount: -10, sourceID: "bad-fk")
        let staged = StagedTransactionImport(
            account: validAccount,
            isNewAccount: true,
            sourceType: "Bank",
            sourceName: "bad.csv",
            fileFingerprint: "bad",
            parsedCount: 1,
            newTransactions: [invalidTx],
            duplicateTransactions: [],
            conflicts: [],
            dateRange: nil,
            signInterpretation: "Negative = outflow",
            balanceEffect: "Unchanged"
        )
        do {
            _ = try await db.commitStagedImport(staged)
            XCTFail("Expected foreign key failure")
        } catch {}

        // Atomic rollback means neither account, transaction, nor import_batches row was persisted.
        let accountsAfterFail = try await db.fetchAccounts()
        let transactionsAfterFail = try await db.fetchTransactions()
        let batchesAfterFail = try await db.fetchImportBatches()
        XCTAssertTrue(accountsAfterFail.isEmpty)
        XCTAssertTrue(transactionsAfterFail.isEmpty)
        XCTAssertTrue(batchesAfterFail.isEmpty)
    }
}
