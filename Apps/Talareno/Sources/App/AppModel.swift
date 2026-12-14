// SPDX-License-Identifier: MPL-2.0

import Foundation
import Importing
import Insights
import Money
import Observation
import Receipts
import Storage
import WidgetKit

/// App-wide state. Owns the database and derives everything the screens show.
/// All database work is small and synchronous (GRDB, local SQLite), so the model stays on the main actor.
@MainActor
@Observable
final class AppModel {
    let database: AppDatabase
    let receiptFiles: ReceiptFileStore

    private(set) var accounts: [Account] = []
    private(set) var balances: [UUID: Money] = [:]
    private(set) var transactions: [TransactionRecord] = []
    private(set) var categories: [TransactionCategory] = []
    private(set) var recurring: [RecurringPayment] = []
    /// Detected payments the user marked as "not a contract".
    private(set) var hiddenContracts: [RecurringPayment] = []
    private(set) var forecast: MonthEndForecast?
    private(set) var monthTotals: [CategoryTotal] = []
    private(set) var duplicates: [DuplicateChargeDetector.Finding] = []
    private(set) var budgetStatus: [BudgetStatus] = []
    private(set) var receiptCounts: [UUID: Int] = [:]
    private(set) var savingsGoals: [SavingsGoal] = []

    /// Short, non-blocking feedback shown inline (HIG feedback.md: feedback in the interface, not in alerts).
    var banner: Banner?
    var isPresentingAddTransaction = false
    var isPresentingImport = false

    enum AccountChange { case signedOut, switched }
    /// Set when the iCloud account changed; the UI asks whether to keep or remove local data.
    var pendingAccountChange: AccountChange?

    @ObservationIgnored private(set) lazy var cloud = CloudSync(model: self)
    @ObservationIgnored private(set) lazy var bank = BankConnector(model: self)
    @ObservationIgnored private(set) lazy var groupStore = GroupStore(model: self)
    let exchangeRates = ExchangeRates()

    struct Banner: Identifiable, Equatable {
        let id = UUID()
        let text: String
        let isError: Bool
    }

    init(database: AppDatabase, receiptDirectory: URL = FileManager.default.temporaryDirectory.appending(path: "TalarenoReceipts")) {
        self.database = database
        self.receiptFiles = ReceiptFileStore(directory: receiptDirectory)
        refresh()
    }

    /// Opens the on-disk database in Application Support (shared with extensions later via App Group).
    static func live() -> AppModel {
        do {
            let directory = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            let database = try AppDatabase.onDisk(at: directory.appending(path: "Talareno/talareno.sqlite"))
            return AppModel(database: database, receiptDirectory: directory.appending(path: "Talareno/Receipts"))
        } catch {
            // Fall back to memory so the app stays usable and the problem is visible instead of crashing.
            let model = AppModel(database: try! AppDatabase.inMemory()) // swiftlint:disable:this force_try – in-memory cannot fail in practice
            model.banner = Banner(text: "Die Datenbank konnte nicht geöffnet werden. Änderungen werden nicht gespeichert.", isError: true)
            return model
        }
    }

    // MARK: Derived data

    var today: BankDate { BankDate.today }

    var primaryCurrency: Currency { accounts.first?.currency ?? .eur }

    /// Accounts counted in total balance, net worth and forecast.
    var totalAccounts: [Account] { accounts.filter(\.includeInTotal) }

    var totalBalance: Money? {
        let values = totalAccounts.compactMap { balances[$0.id] }.filter { $0.currency == primaryCurrency }
        return try? Money.sum(values, currency: primaryCurrency)
    }

    /// Assets minus liabilities over all accounts in the primary currency.
    var netWorth: NetWorth {
        NetWorth.make(
            balances: totalAccounts.compactMap { account in balances[account.id].map { (account.kind, $0) } },
            currency: primaryCurrency
        )
    }

    var monthlyFixedCosts: Money? {
        let monthly = recurring.compactMap(\.monthlyCost).filter { $0.currency == primaryCurrency }
        return try? Money.sum(monthly, currency: primaryCurrency)
    }

    func category(_ id: UUID?) -> TransactionCategory? {
        guard let id else { return nil }
        return categories.first { $0.id == id }
    }

    func account(_ id: UUID) -> Account? {
        accounts.first { $0.id == id }
    }

    func refresh() {
        do {
            accounts = try database.accounts()
            categories = try database.categories()
            transactions = try database.transactions(limit: 5000)
            balances = Dictionary(uniqueKeysWithValues: try accounts.compactMap { account in
                try database.balance(accountID: account.id).map { (account.id, $0) }
            })

            let insightInput = transactions.map(\.insight)
            let settings = try database.contractSettings()
            let detected = RecurringDetector.detect(in: insightInput, asOf: today).map { payment in
                var payment = payment
                if let name = settings[payment.payeeKey]?.name, !name.isEmpty { payment.displayName = name }
                return payment
            }
            recurring = detected.filter { settings[$0.payeeKey]?.isHidden != true }
            hiddenContracts = detected.filter { settings[$0.payeeKey]?.isHidden == true }
            let recurringIDs = Set(detected.flatMap(\.transactionIDs))
            duplicates = DuplicateChargeDetector.find(in: insightInput.filter { !recurringIDs.contains($0.id) })
            if let balance = totalBalance {
                forecast = try MonthEndForecast.make(balance: balance, recurring: recurring, today: today)
            } else {
                forecast = nil
            }
            monthTotals = try database.totalsByCategory(from: today.startOfMonth, to: today.endOfMonth)
            budgetStatus = try database.budgetStatus(month: today)
            receiptCounts = try database.receiptCounts()
            savingsGoals = try database.savingsGoals()
            groupStore.refresh()
            writeWidgetSnapshot()
        } catch {
            show("Daten konnten nicht geladen werden: \(error.localizedDescription)", isError: true)
        }
    }

    // MARK: Actions

    func save(_ account: Account) {
        perform { try database.save(account) }
        if account.kind == .cash { moveCashWithdrawals() }
    }

    /// The account cash withdrawals are moved into (the first own cash account).
    var cashAccount: Account? {
        accounts.first { $0.kind == .cash && !DemoData.isDemo($0) } ?? accounts.first { $0.kind == .cash }
    }

    /// With a cash account, withdrawals from bank accounts become transfers into it: they no longer
    /// count as spending, and what is paid in cash is booked from the cash account instead.
    func moveCashWithdrawals() {
        guard let cashAccount else { return }
        do {
            let moved = try database.moveCashWithdrawals(into: cashAccount.id)
            guard moved > 0 else { return }
            cloud.localChangesDidHappen()
            refresh()
            show(moved == 1 ? "Eine Abhebung ins Bargeld übernommen." : "\(moved) Abhebungen ins Bargeld übernommen.")
        } catch {
            show("Bargeld konnte nicht übernommen werden: \(error.localizedDescription)", isError: true)
        }
    }

    /// Moves money between two own accounts (cash withdrawal, savings, paying in cash).
    func bookTransfer(_ amount: Money, from: UUID, to: UUID, date: BankDate) -> Bool {
        do {
            try database.bookTransfer(amount, from: from, to: to, date: date)
            cloud.localChangesDidHappen()
            refresh()
            return true
        } catch {
            show("Umbuchung fehlgeschlagen: \(error.localizedDescription)", isError: true)
            return false
        }
    }

    /// After changes made directly in the database (e.g. balances aligned with the bank).
    func accountsDidChange() {
        cloud.localChangesDidHappen()
        refresh()
    }

    /// Renames a contract or hides it ("not a contract"); `name` nil or empty keeps the detected name.
    func updateContract(_ payment: RecurringPayment, name: String?, hidden: Bool) {
        var setting = (try? database.contractSettings()[payment.payeeKey]) ?? ContractSetting(payeeKey: payment.payeeKey)
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        setting.name = trimmed?.isEmpty == false ? trimmed : nil
        setting.isHidden = hidden
        perform { try database.save(setting) }
    }

    /// The name the user gave a contract, if any.
    func contractSettingName(_ payment: RecurringPayment) -> String? {
        (try? database.contractSettings()[payment.payeeKey])?.name
    }

    /// Puts every booking of a contract into one category; future ones follow (the categoriser learns per payee).
    func setCategory(_ categoryID: UUID?, for payment: RecurringPayment) {
        perform {
            for id in payment.transactionIDs { try database.setCategory(categoryID, forTransaction: id) }
        }
    }

    func deleteAccount(_ id: UUID) {
        perform { try database.deleteAccount(id: id) }
    }

    func addTransaction(_ transaction: TransactionRecord) {
        var transaction = transaction
        if transaction.categoryID == nil, let key = categorizer().suggest(for: transaction.insight)?.categoryKey {
            transaction.categoryID = categories.first { $0.systemKey == key }?.id
        }
        perform { try database.save(transaction) }
    }

    func setCategory(_ categoryID: UUID?, for transactionID: UUID) {
        perform { try database.setCategory(categoryID, forTransaction: transactionID) }
    }

    // MARK: Widgets

    /// Pre-formatted, minimal data for widgets; only rewritten (and timelines reloaded) on change.
    func writeWidgetSnapshot() {
        writeWatchPayload()
        let snapshot = WidgetSnapshot(
            updatedAt: Date(),
            balanceText: totalBalance?.formatted(),
            projectedText: forecast?.projectedBalance.formatted(),
            monthEnd: forecast?.endOfMonth.date,
            upcoming: (forecast?.upcoming ?? []).prefix(5).map { .init(name: $0.name, date: $0.date.date, amountText: $0.amount.formatted()) },
            discreet: UserDefaults.standard.bool(forKey: "discreetMode")
        )
        var comparable = snapshot
        var previous = WidgetSnapshot.load()
        comparable.updatedAt = .distantPast
        previous?.updatedAt = .distantPast
        guard comparable != previous else { return }
        snapshot.save()
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// Picks up a request from the Control Center control.
    func consumePendingQuickEntry() {
        guard AppGroup.defaults?.bool(forKey: "pendingQuickEntry") == true else { return }
        AppGroup.defaults?.set(false, forKey: "pendingQuickEntry")
        if !accounts.isEmpty { isPresentingAddTransaction = true }
    }

    // MARK: Receipts

    func receipts(for transactionID: UUID) -> [ReceiptRecord] {
        (try? database.receipts(forTransaction: transactionID)) ?? []
    }

    /// Adds a receipt to a transaction. Returns a hint about the recognised total for the footer.
    func addReceipt(_ input: Data, to transaction: TransactionRecord) async -> String? {
        do {
            let processed = try await ReceiptService.process(input, currency: transaction.amount.currency)
            try database.addReceipt(
                data: processed.data, thumbnail: processed.thumbnail, contentType: processed.contentType.identifier,
                transactionID: transaction.id, recognizedText: processed.text, files: receiptFiles
            )
            refresh()
            guard let total = processed.suggestion.total else { return "Kein Betrag auf dem Beleg erkannt." }
            if total.minorUnits.magnitude == transaction.amount.minorUnits.magnitude {
                return "Erkannter Betrag \(total.formatted()) passt zum Umsatz."
            }
            return "Achtung: Auf dem Beleg steht \(total.formatted()), der Umsatz beträgt \(transaction.amount.formatted())."
        } catch ReceiptError.unsupportedFormat {
            show("Dieses Dateiformat wird nicht unterstützt. Erlaubt sind JPEG, PNG, HEIC und PDF.", isError: true)
        } catch ReceiptError.tooLarge {
            show("Die Datei ist zu groß (maximal 25 MB).", isError: true)
        } catch {
            show("Beleg konnte nicht gespeichert werden: \(error.localizedDescription)", isError: true)
        }
        return nil
    }

    /// Sets the warranty end of a receipt and schedules a local reminder 30 days before.
    func setWarranty(until date: Date?, receipt: ReceiptRecord, label: String) {
        perform { try database.setWarranty(until: date.map(BankDate.init(date:)), forReceipt: receipt.id) }
        Task { await WarrantyReminders.schedule(receiptID: receipt.id, until: date, label: label) }
    }

    // MARK: Tax and savings

    func setTaxTag(_ tag: TaxTag?, for transactionID: UUID) {
        perform { try database.setTaxTag(tag, forTransaction: transactionID) }
    }

    func save(_ goal: SavingsGoal) {
        perform { try database.save(goal) }
    }

    func deleteSavingsGoal(_ id: UUID) {
        perform { try database.deleteSavingsGoal(id: id) }
    }

    func deleteReceipt(_ id: UUID) {
        perform { try database.deleteReceipt(id, files: receiptFiles) }
    }

    func setBudget(_ limit: Money, for categoryID: UUID) {
        perform { try database.setBudget(categoryID: categoryID, limit: limit) }
    }

    func deleteBudget(_ id: UUID) {
        perform { try database.deleteBudget(id: id) }
    }


    func deleteTransaction(_ id: UUID) {
        perform { try database.deleteTransaction(id: id) }
    }

    /// Imports a CSV or CAMT file into an account and categorises the new entries.
    func importStatement(from url: URL, into accountID: UUID) {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            let format = StatementImporter.detectFormat(data)
            let currency = account(accountID)?.currency ?? .eur
            let result = try StatementImporter.read(data, options: ImportOptions(defaultCurrency: currency))
            let summary = try database.importTransactions(result.transactions, into: accountID, source: format == .camt ? .camt : .csv)
            categorizeUncategorized()
            if let cashAccount { _ = try? database.moveCashWithdrawals(into: cashAccount.id) }
            cloud.localChangesDidHappen()
            refresh()
            var text = String(localized: "\(summary.inserted) Umsätze importiert")
            if summary.duplicates > 0 { text += String(localized: ", \(summary.duplicates) bereits vorhanden") }
            if !result.skipped.isEmpty { text += String(localized: ", \(result.skipped.count) Zeilen übersprungen") }
            show(verbatim: text)
        } catch ImportError.noHeaderFound {
            show("Das Dateiformat wurde nicht erkannt. Exportiere die Umsätze als CSV oder CAMT aus dem Online-Banking.", isError: true)
        } catch ImportError.fileTooLarge {
            show("Die Datei ist zu groß (maximal 20 MB).", isError: true)
        } catch {
            show("Import fehlgeschlagen: \(error.localizedDescription)", isError: true)
        }
    }

    /// Imports transactions that came from Enable Banking.
    func importFromBank(_ imported: [ImportedTransaction], into accountID: UUID) throws -> ImportSummary {
        let summary = try database.importTransactions(imported, into: accountID, source: .enableBanking)
        categorizeUncategorized()
        if let cashAccount { _ = try? database.moveCashWithdrawals(into: cashAccount.id) }
        cloud.localChangesDidHappen()
        refresh()
        return summary
    }

    var hasDemoData: Bool { accounts.contains(where: DemoData.isDemo) }

    /// Removes the sample accounts and their transactions; real accounts stay untouched.
    func removeDemoData() {
        let demoAccounts = accounts.filter(DemoData.isDemo)
        perform {
            for account in demoAccounts { try database.deleteAccount(id: account.id) }
        }
        show("Beispieldaten entfernt")
    }

    func loadDemoData() {
        perform { try DemoData.load(into: database, categories: categories) }
        categorizeUncategorized()
        cloud.localChangesDidHappen()
        refresh()
        show("Beispieldaten geladen")
    }

    /// After an iCloud sign-out: remove the data of the previous account from this device.
    func eraseLocalData() {
        perform { try database.eraseAllData() }
        pendingAccountChange = nil
    }

    func show(_ text: String.LocalizationValue, isError: Bool = false) {
        banner = Banner(text: String(localized: text), isError: isError)
    }

    /// For text that is already localised (or comes from the system).
    func show(verbatim text: String, isError: Bool = false) {
        banner = Banner(text: text, isError: isError)
    }

    // MARK: Helpers

    private func perform(_ work: () throws -> Void) {
        do {
            try work()
            cloud.localChangesDidHappen()
            refresh()
        } catch {
            show("Speichern fehlgeschlagen: \(error.localizedDescription)", isError: true)
        }
    }

    private func categorizer() -> Categorizer {
        let history = transactions.filter { $0.categoryID != nil }.map(\.insight).map { transaction in
            var copy = transaction
            copy.categoryKey = category(transactions.first { $0.id == transaction.id }?.categoryID)?.systemKey
            return copy
        }
        return Categorizer(history: history)
    }

    /// Assigns suggested categories to new, uncategorised transactions. Never overrides the user.
    private func categorizeUncategorized() {
        // Transfers between own accounts first: a booking to an own IBAN is a transfer whatever it says.
        _ = try? database.markTransfersToOwnIBANs()
        defer { _ = try? database.markMatchingTransferPairs() }
        guard let all = try? database.transactions() else { return }
        transactions = all
        let categorizer = categorizer()
        for transaction in all where transaction.categoryID == nil {
            guard let suggestion = categorizer.suggest(for: transaction.insight), suggestion.confidence >= 0.6,
                  let categoryID = categories.first(where: { $0.systemKey == suggestion.categoryKey })?.id
            else { continue }
            try? database.setCategory(categoryID, forTransaction: transaction.id)
        }
    }
}

extension TransactionRecord {
    var insight: InsightTransaction {
        InsightTransaction(id: id, date: bankDate, amount: amount, counterparty: counterpartyName, counterpartyIBAN: counterpartyIBAN, purpose: purpose)
    }

    var bankDate: BankDate {
        BankDate(isoString: bookingDate) ?? .today
    }
}

extension BankDate {
    static var today: BankDate {
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        return BankDate(year: parts.year!, month: parts.month!, day: parts.day!)!
    }

    init?(isoString: String) {
        let parts = isoString.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        self.init(year: parts[0], month: parts[1], day: parts[2])
    }

    init(date: Date) {
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: date)
        self = BankDate(year: parts.year!, month: parts.month!, day: parts.day!)!
    }

    var date: Date {
        Calendar.current.date(from: DateComponents(year: year, month: month, day: day)) ?? Date()
    }

    var startOfMonth: BankDate { BankDate(year: year, month: month, day: 1)! }

    var endOfMonth: BankDate {
        let start = Calendar.current.date(from: DateComponents(year: year, month: month, day: 1))!
        let end = Calendar.current.date(byAdding: DateComponents(month: 1, day: -1), to: start)!
        return BankDate(date: end)
    }
}
