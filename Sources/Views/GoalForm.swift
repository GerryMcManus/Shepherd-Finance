import SwiftUI

/// A number the user types. It updates on every keystroke, so Save never uses an older value.
struct DecimalField: View {
    let title: String
    @Binding var value: Decimal?
    var unit = ""
    var prompt = ""
    @State private var text: String

    init(_ title: String, value: Binding<Decimal?>, unit: String = "", prompt: String = "") {
        self.title = title; _value = value; self.unit = unit; self.prompt = prompt
        _text = State(initialValue: value.wrappedValue.map { "\($0)" } ?? "")
    }

    /// Nil for anything that isn’t one plain number, so “12abc” is never read as 12.
    static func parse(_ text: String) -> Decimal? {
        let plain = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "").replacingOccurrences(of: #"^\$|%$"#, with: "", options: .regularExpression)
        guard plain.range(of: #"^-?(\d+(\.\d*)?|\.\d+)$"#, options: .regularExpression) != nil else { return nil }
        return Decimal(string: plain, locale: Locale(identifier: "en_US_POSIX"))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.callout)
            HStack(spacing: 6) {
                TextField(title, text: $text, prompt: Text(prompt))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .monospacedDigit()
                    .accessibilityLabel(unit.isEmpty ? title : "\(title), \(unit)")
                if !unit.isEmpty { Text(unit).font(.callout).foregroundStyle(ShepherdPalette.secondary).accessibilityHidden(true) }
            }
            if !text.trimmingCharacters(in: .whitespaces).isEmpty, Self.parse(text) == nil {
                Text("Enter a number.").font(.caption).foregroundStyle(ShepherdPalette.accent)
            }
        }
        .onChange(of: text) { _, next in value = Self.parse(next) }
    }
}

struct MonthField: View {
    let title: String
    @Binding var value: LedgerYearMonth?
    let firstYear: Int
    @State private var month: Int
    @State private var year: Int

    init(_ title: String, value: Binding<LedgerYearMonth?>, firstYear: Int) {
        self.title = title; _value = value; self.firstYear = min(firstYear, value.wrappedValue?.year ?? firstYear)
        _month = State(initialValue: value.wrappedValue?.month ?? 0)
        _year = State(initialValue: value.wrappedValue?.year ?? 0)
    }

    private static let names = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.callout)
            HStack(spacing: 6) {
                Picker("\(title), month", selection: $month) {
                    Text("Month").tag(0)
                    ForEach(1...12, id: \.self) { Text(Self.names[$0 - 1]).tag($0) }
                }
                Picker("\(title), year", selection: $year) {
                    Text("Year").tag(0)
                    ForEach(firstYear...(firstYear + 82), id: \.self) { Text(verbatim: "\($0)").tag($0) }
                }
                .frame(maxWidth: 100)
            }
            .labelsHidden()
        }
        .onChange(of: month) { update() }
        .onChange(of: year) { update() }
    }

    private func update() { value = month > 0 && year > 0 ? LedgerYearMonth(year: year, month: month) : nil }
}

/// Every input behind a goal. A blank stays blank until the user fills it in.
struct GoalFields: View {
    @Binding var goal: FinancialGoal
    let accounts: [Account]
    let today: LedgerDay
    @State private var usesAccounts: Bool
    @State private var filled = 0
    @State private var showsOwn: Bool
    /// Tickers in the goal’s accounts, for choosing where new money goes.
    let symbols: [String]

    init(goal: Binding<FinancialGoal>, accounts: [Account], today: LedgerDay, symbols: [String] = []) {
        _goal = goal; self.today = today; self.symbols = symbols
        _showsOwn = State(initialValue: goal.wrappedValue.hasOwnAssumptions)
        self.accounts = accounts.filter { ($0.isActive || goal.wrappedValue.accountIDs.contains($0.id)) && $0.kind != .creditCard && $0.kind != .loan }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        _usesAccounts = State(initialValue: !goal.wrappedValue.accountIDs.isEmpty || goal.wrappedValue.enteredStart == nil && !self.accounts.isEmpty)
    }

    private let columns = [GridItem(.adaptive(minimum: 210), spacing: 16, alignment: .topLeading)]

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            section("Goal") {
                grid {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Name").font(.callout)
                        TextField("Name", text: $goal.name, prompt: Text("House fund")).labelsHidden().textFieldStyle(.roundedBorder)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Type").font(.callout)
                        Picker("Type", selection: $goal.kind) {
                            Text("Save an amount").tag(FinancialGoal.Kind.savings)
                            Text("Retirement").tag(FinancialGoal.Kind.retirement)
                        }
                        .labelsHidden()
                    }
                    if goal.kind == .savings {
                        DecimalField("Target amount", value: $goal.target, unit: goal.currency)
                        MonthField("Reach it by the end of", value: $goal.date, firstYear: today.year)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("The target is").font(.callout)
                            Picker("The target is", selection: $goal.targetBasis) {
                                Text("This exact amount").tag(FinancialGoal.TargetBasis.fixed)
                                Text("In today’s money").tag(FinancialGoal.TargetBasis.todaysMoney)
                            }
                            .labelsHidden()
                        }
                    } else {
                        MonthField("Retire at the start of", value: $goal.date, firstYear: today.year)
                        MonthField("Money must last through", value: $goal.planThrough, firstYear: today.year)
                        DecimalField("Yearly spending, today’s money", value: $goal.yearlySpending, unit: goal.currency)
                        DecimalField("Other yearly income, today’s money", value: $goal.yearlyIncome, unit: goal.currency, prompt: "Pension, for example")
                    }
                }
            }
            section("Starting amount") {
                Picker("Starting amount", selection: $usesAccounts) {
                    Text("From accounts").tag(true)
                    Text("Enter an amount").tag(false)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                if usesAccounts {
                    if accounts.isEmpty { note("No accounts are available. Enter an amount instead.") }
                    else {
                        LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
                            ForEach(accounts) { account in
                                Toggle(isOn: Binding(get: { goal.accountIDs.contains(account.id) },
                                                     set: { if $0 { goal.accountIDs.insert(account.id) } else { goal.accountIDs.remove(account.id) } })) {
                                    Text(verbatim: "\(account.name) (\(account.kind.label))")
                                }
                            }
                        }
                        note("Shepherd reads the recorded balances. The whole balance of each account counts toward this goal.")
                    }
                } else {
                    DecimalField("Amount today", value: $goal.enteredStart, unit: goal.currency).frame(maxWidth: 260)
                    note("Odds from market history need an investment account. With a typed amount, only your own estimates below give a result.")
                }
            }
            section("Contributions") {
                grid {
                    DecimalField("Each month", value: $goal.monthlyContribution, unit: goal.currency)
                    NewMoneyPicker(choice: Binding(get: { goal.newMoney ?? .sameMix }, set: { goal.newMoney = $0 }), symbols: symbols)
                    DecimalField("Yearly change", value: $goal.contributionGrowth, unit: "%", prompt: "0 for none")
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                note("Shepherd works out growth, swings and inflation from your holdings and past markets. You don’t need to enter them.")
                DisclosureGroup("Use my own estimates", isExpanded: $showsOwn) {
                    VStack(alignment: .leading, spacing: 20) {
                        note("Optional. Adds a second result that uses your return, volatility and inflation. A yearly fee applies to both. Leave these empty to use market history alone.")
                        assumptions
                        if goal.hasOwnAssumptions {
                            Button("Clear my estimates") { (goal.annualReturn, goal.volatility, goal.inflation, filled) = (nil, nil, nil, filled + 1) }
                        }
                    }
                    .padding(.top, 10)
                }
            }
        }
        .onChange(of: usesAccounts) { _, uses in if uses { goal.enteredStart = nil } else { goal.accountIDs = [] } }
    }

    @ViewBuilder private var assumptions: some View {
        section("Your figures") {
            grid {
                DecimalField("Average yearly return", value: $goal.annualReturn, unit: "%")
                DecimalField("Volatility, the yearly swing", value: $goal.volatility, unit: "%", prompt: "0 for steady")
                DecimalField("Inflation", value: $goal.inflation, unit: "%")
                DecimalField("Yearly fee", value: $goal.fee, unit: "%", prompt: "0 for none")
            }
            .id(filled)
        }
        section("Better and worse cases") {
            note("Points added to your return and inflation. These starting values are examples, not forecasts.")
            grid {
                DecimalField("Better: return", value: required(\.better.annualReturn), unit: "points")
                DecimalField("Better: inflation", value: required(\.better.inflation), unit: "points")
                DecimalField("Worse: return", value: required(\.worse.annualReturn), unit: "points")
                DecimalField("Worse: inflation", value: required(\.worse.inflation), unit: "points")
            }
        }
        section("Simulation") {
            grid {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Trials").font(.callout)
                    Picker("Trials", selection: $goal.trials) {
                        ForEach(Array(Set(FinancialGoal.trialChoices + [goal.trials])).sorted(), id: \.self) { Text($0.formatted()).tag($0) }
                    }
                    .labelsHidden()
                }
                DecimalField("Seed", value: Binding(get: { Decimal(goal.seed) }, set: { goal.seed = $0.flatMap { Int("\($0)") } ?? -1 }))
            }
            note("The same seed and inputs always give the same result.")
        }
    }

    /// An emptied box becomes a value the checks refuse, instead of quietly keeping the old one.
    private func required(_ path: WritableKeyPath<FinancialGoal, Decimal>) -> Binding<Decimal?> {
        Binding(get: { goal[keyPath: path] }, set: { goal[keyPath: path] = $0 ?? .nan })
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            content()
        }
    }
    private func grid(@ViewBuilder content: () -> some View) -> some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 14) { content() }
    }
    private func note(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(ShepherdPalette.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

/// Broad markets, or something already owned. Nothing here can place a trade.
struct NewMoneyPicker: View {
    @Binding var choice: NewMoney
    let symbols: [String]

    /// Keeps a saved choice visible even when that holding has been sold.
    private var owned: [String] {
        if case .holding(let symbol) = choice, !symbols.contains(symbol) { return (symbols + [symbol]).sorted() }
        return symbols
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("New money goes into").font(.callout)
            Picker("New money goes into", selection: $choice) {
                ForEach([NewMoney.sameMix, .stocks, .bonds, .cash], id: \.self) { Text($0.name).tag($0) }
                if !owned.isEmpty {
                    Divider()
                    ForEach(owned, id: \.self) { Text(verbatim: $0).tag(NewMoney.holding($0)) }
                }
            }
            .labelsHidden()
        }
    }
}

/// Lists what is missing once Save is tried, so a new form doesn’t open covered in errors.
struct GoalFormActions: View {
    let goal: FinancialGoal
    let today: LedgerDay
    var error: String?
    var busy = false
    var cancelLabel = "Cancel"
    let save: () -> Void
    let cancel: () -> Void
    @State private var tried = false

    var body: some View {
        let problems = goal.problems(today: today)
        VStack(alignment: .leading, spacing: 10) {
            if tried, !problems.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(problems, id: \.self) { Label($0, systemImage: "exclamationmark.circle").fixedSize(horizontal: false, vertical: true) }
                }
                .font(.callout).foregroundStyle(ShepherdPalette.accent)
            } else if let error {
                Label(error, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(ShepherdPalette.accent).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 10) {
                Button("Save") { tried = true; if problems.isEmpty { save() } }.buttonStyle(ShepherdActionStyle())
                Button(cancelLabel, role: .cancel, action: cancel)
            }
            .disabled(busy)
        }
    }
}

struct GoalEditor: View {
    @State private var draft: FinancialGoal
    let session: GoalsSession

    init(goal: FinancialGoal, session: GoalsSession) { _draft = State(initialValue: goal); self.session = session }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(draft.decidedAt == nil ? "New goal" : "Edit goal").font(.system(size: 24, weight: .semibold, design: .serif)).padding([.horizontal, .top], 24).padding(.bottom, 12)
            ScrollView { GoalFields(goal: $draft, accounts: session.accounts, today: session.today, symbols: session.symbols(for: draft.accountIDs)).padding(.horizontal, 24).padding(.vertical, 8) }
            Divider()
            GoalFormActions(goal: draft, today: session.today, error: session.saveError, busy: session.saving,
                            save: { Task { await session.save(draft) } }, cancel: { session.editing = nil })
                .padding(20)
        }
        .foregroundStyle(ShepherdPalette.ink)
        .background(ShepherdPalette.canvas)
    }
}

/// A goal, or a change to one, that came from a chat. Only Save here writes it.
struct GoalSuggestionView: View {
    let goal: FinancialGoal
    let accounts: [Account]
    var error: String?
    var busy = false
    var today = LedgerDay(from: Date(), in: FinancialCalculationPolicy().calendar)
    let save: (FinancialGoal) -> Void
    let decline: () -> Void
    @State private var draft: FinancialGoal

    init(goal: FinancialGoal, accounts: [Account], error: String? = nil, busy: Bool = false, today: LedgerDay = LedgerDay(from: Date(), in: FinancialCalculationPolicy().calendar),
         save: @escaping (FinancialGoal) -> Void, decline: @escaping () -> Void) {
        self.goal = goal; self.accounts = accounts; self.error = error; self.busy = busy; self.today = today; self.save = save; self.decline = decline
        _draft = State(initialValue: goal)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            switch goal.status {
            case .suggested:
                Text(goal.replaces == nil ? "New goal" : "Change \(goal.name)").font(.title3.weight(.semibold))
                GoalFields(goal: $draft, accounts: accounts, today: today)
                GoalFormActions(goal: draft, today: today, error: error, busy: busy, cancelLabel: "Don’t save", save: { save(draft) }, cancel: decline)
            case .approved:
                Label(goal.replaces == nil ? "Saved. See it in Goals." : "Change saved. See it in Goals.", systemImage: "checkmark.circle.fill").foregroundStyle(ShepherdPalette.inflow)
            case .declined:
                Label("Not saved.", systemImage: "minus.circle").foregroundStyle(ShepherdPalette.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .shepherdPanel()
    }
}
